# frozen_string_literal: true

class ReserveDomainInvoice < ApplicationRecord
  class InvoiceStruct < Struct.new(:total, :number, :buyer_name, :buyer_email,
    :description, :initiator, :reference_no, :reserved_domain_names, :user_unique_id,
    :vat_rate, :vat_amount, keyword_init: true)
  end

  class InvoiceResponseStruct < Struct.new(:status_code_success, :linkpay_url, :invoice_number, :details, :reserved_domain_names, :user_unique_id,
    :reference_no, :due_date, keyword_init: true)
  end

  INITIATOR = 'business_registry'
  HTTP_OK = '200'
  HTTP_CREATED = '201'
  ONE_OFF_CUSTOMER_URL = 'https://registry.test/eis_billing/callback'
  # The published price is 10 EUR + VAT per domain
  NET_PRICE_PER_DOMAIN = BigDecimal('10')
  BUYER_ATTRIBUTES = %i[buyer_name buyer_email buyer_address buyer_country_code buyer_vat_no].freeze

  enum status: { pending: 0, paid: 1, cancelled: 2, failed: 3 }

  # Directo picks the VAT treatment by the buyer country
  validates :buyer_country_code, iso31661_alpha2: true, allow_nil: true

  def self.ransackable_attributes(*)
    %w[invoice_number buyer_name status created_at paid_at]
  end

  def self.ransackable_associations(*)
    []
  end

  # The price is fixed when the invoice is issued, later price or VAT changes must not alter it
  before_create do
    self.vat_rate ||= Setting.registry_vat_prc
    self.total ||= self.class.gross_total(domain_names.size, vat_rate)
  end

  class << self
    def gross_total(domain_count, vat_rate)
      (domain_count * NET_PRICE_PER_DOMAIN * (1 + vat_rate.to_d)).round(2)
    end

    def create_list_of_domains(domain_names, buyer = {})
      # TODO: need to refactor this
      normalized_names = normalize_domain_names(domain_names)
      available_names = filter_available_domains(normalized_names)

      return build_error_response('No available domains') if available_names.empty?
      check_state_of_intersecting_invoices(available_names) if are_domains_intersect?(available_names)

      return build_error_response('Some intersecting invoices are paid') if is_any_intersecting_invoice_paid?(available_names)

      user_unique_id = generate_unique_id
      reference_no = fetch_reference_no(user_unique_id)

      invoice = if are_domains_intersect?(available_names)
        invoice_number = get_invoice_number_from_intersecting_invoice(available_names).to_i
        create_invoice_with_domains(available_names, invoice_number: invoice_number, user_unique_id: user_unique_id,
                                                     reference_no: reference_no, buyer: buyer)
      else
        create_invoice_with_domains(available_names, user_unique_id: user_unique_id, reference_no: reference_no,
                                                     buyer: buyer)
      end

      result = process_invoice(invoice)
      reserve_domain_invoice = create_reserve_domain_invoice(invoice, available_names, buyer)
      build_response(result, invoice, reserve_domain_invoice)
    end

    def are_domains_intersect?(domain_names)
      pending_invoices = ReserveDomainInvoice.pending.where('domain_names && ARRAY[?]::varchar[]', domain_names)
      pending_invoices.any?
    end

    def get_invoice_number_from_intersecting_invoice(domain_names)
      pending_invoices = ReserveDomainInvoice.pending.where('domain_names && ARRAY[?]::varchar[]', domain_names)
      pending_invoices.first.invoice_number
    end

    def is_any_intersecting_invoice_paid?(domain_names)
      intersecting_invoices = ReserveDomainInvoice.paid.where('domain_names && ARRAY[?]::varchar[]', domain_names)
      intersecting_invoices.any?
    end

    def cancel_intersecting_invoices(domain_names)
      intersecting_invoices = ReserveDomainInvoice.pending.where('domain_names && ARRAY[?]::varchar[]', domain_names)
      intersecting_invoices.update_all(status: :cancelled)
    end

    def check_state_of_intersecting_invoices(domain_names)
      intersecting_invoices = ReserveDomainInvoice.pending.where('domain_names && ARRAY[?]::varchar[]', domain_names)
      intersecting_invoices.each do |invoice|
        
        result = invoice.invoice_state

        if invoice.pending? && result.paid?

          invoice.update!(status: :paid, paid_at: Time.zone.now)
          invoice.create_paid_reserved_domains
          ReserveDomainInvoice.cancel_intersecting_invoices(domain_names)

          return true
        end
      end
    end

    def is_any_available_domains?(domain_names)
      normalized_names = normalize_domain_names(domain_names)
      filter_available_domains(normalized_names).any?
    end

    def filter_available_domains(names)
      BusinessRegistry::DomainAvailabilityCheckerService.filter_available(names)
    end

    private

    def normalize_domain_names(names)
      names.map { |name| normalize_name(name) }
    end

    def normalize_name(name)
      SimpleIDN.to_unicode(name).mb_chars.downcase.strip.to_s
    end

    def create_invoice_with_domains(domain_names, invoice_number: nil, user_unique_id: nil, reference_no: nil, buyer: {})
      invoice_number = fetch_invoice_number if invoice_number.nil?
      vat_rate = Setting.registry_vat_prc.to_d

      build_invoice(
        total: gross_total(domain_names.size, vat_rate),
        vat_rate: vat_rate,
        number: invoice_number,
        reference_no: reference_no,
        reserved_domain_names: domain_names,
        user_unique_id: user_unique_id,
        buyer: buyer
      )
    end

    def fetch_invoice_number
      response = EisBilling::GetInvoiceNumber.call
      JSON.parse(response.body).fetch('invoice_number').to_i
    end

    def fetch_reference_no(owner)
      response = EisBilling::GetReferenceNumber.call(owner: owner, initiator: INITIATOR)
      JSON.parse(response.body).fetch('reference_number')
    end

    def build_invoice(attributes)
      reservation = new(total: attributes[:total], domain_names: attributes[:reserved_domain_names],
                        vat_rate: attributes[:vat_rate])
      InvoiceStruct.new(
        total: attributes[:total],
        number: attributes[:number],
        buyer_name: attributes[:buyer][:buyer_name],
        buyer_email: attributes[:buyer][:buyer_email],
        description: 'description',
        initiator: INITIATOR,
        reference_no: attributes[:reference_no],
        reserved_domain_names: attributes[:reserved_domain_names],
        user_unique_id: attributes[:user_unique_id],
        vat_rate: reservation.vat_rate * 100,
        vat_amount: reservation.vat_amount
      )
    end

    def generate_unique_id
      SecureRandom.uuid[0..9]
    end

    def process_invoice(invoice)
      EisBilling::AddDeposits.new(invoice).call
    end

    def create_reserve_domain_invoice(invoice, domain_names, buyer)
      create(
        invoice_number: invoice.number,
        domain_names: domain_names,
        metainfo: invoice.user_unique_id,
        reference_no: invoice.reference_no,
        total: invoice.total,
        vat_rate: invoice.vat_rate / 100,
        due_date: (Time.zone.now + Setting.days_to_keep_invoices_active.days).to_date,
        **buyer.slice(*BUYER_ATTRIBUTES)
      )
    end

    def build_response(result, invoice, reserve_domain_invoice)
      parsed_result = JSON.parse(result.body)
      # link = JSON.parse(result.body)['everypay_link']
      
      InvoiceResponseStruct.new(
        status_code_success: success_status?(result.code),
        linkpay_url: parsed_result['everypay_link'],
        invoice_number: invoice.number,
        user_unique_id: invoice.user_unique_id,
        reserved_domain_names: invoice.reserved_domain_names,
        reference_no: reserve_domain_invoice.reference_no,
        due_date: reserve_domain_invoice.due_date,
        details: parsed_result
      )
    end

    def build_error_response(message)
      InvoiceResponseStruct.new(
        status_code_success: false,
        details: message
      )
    end

    def success_status?(status_code)
      status_code == HTTP_OK || status_code == HTTP_CREATED
    end
  end

  def invoice_state
    EisBilling::GetReservedDomainsInvoiceStatus.call(invoice_number: invoice_number, user_unique_id: metainfo)
  end

  def as_pdf(context = {})
    PdfGenerator.new(self, context).as_pdf
  end

  def create_paid_reserved_domains
    ReservedDomain::Audit.set(reason: 'paid_reservation', reason_note: nil, registrar_id: nil) do
      domain_names.map do |name|
        next if ReservedDomain.find_by(name: name).present?

        ReservedDomain.create(
          name: name,
          expire_at: ReservedDomain.expire_at_for(ReservedDomain::PAID_RESERVATION_EXPIRY)
        )
      end
    end
  end

  # Returns :reserved, :already_paid or :unavailable (nothing is reserved when any domain is taken)
  def reserve_paid_domains(paid_at: Time.zone.now)
    result = with_lock do
      if paid?
        :already_paid
      elsif all_domains_available?
        create_paid_reserved_domains
        update!(status: :paid, paid_at: paid_at)
        self.class.cancel_intersecting_invoices(domain_names)
        :reserved
      else
        :unavailable
      end
    end

    DirectoReserveDomainInvoiceForwardJob.perform_later if result == :reserved
    result
  end

  # Lines are net per domain and the VAT is the remainder, so lines + VAT always equal the paid total
  def net_price_per_domain
    (total / domain_names.size / (1 + vat_rate)).round(2)
  end

  def subtotal
    net_price_per_domain * domain_names.size
  end

  def vat_amount
    total - subtotal
  end

  def as_directo_json
    {
      'number' => invoice_number.to_i,
      'issue_date' => created_at.to_date.iso8601,
      'transaction_date' => paid_at.to_date.iso8601,
      'language' => '',
      'currency' => 'EUR',
      'total_wo_vat' => subtotal.to_s,
      'vat_amount' => vat_amount.to_s,
      # 'ERA' is the Directo code for one-off customers, as auction invoices use it
      'customer' => { 'name' => buyer_name, 'code' => 'ERA', 'destination' => buyer_country_code || 'EE',
                      'vat_reg_no' => buyer_vat_no },
      'invoice_lines' => domain_names.map do |name|
        { 'product_id' => Setting.directo_business_registry_reservation_product_code, 'description' => name,
          'quantity' => 1, 'unit' => 1, 'price' => net_price_per_domain.to_s }
      end
    }
  end

  def build_reserved_domains_output
    domain_names.map do |name|
      domain = ReservedDomain.find_by(name: name)
      registered = Domain.exists?(name: name)

      if registered
        { name: name, status: 'registered' }
      elsif domain
        { name: name, password: domain.password, expire_at: domain.expire_at, status: 'reserved' }
      else
        { name: name, status: 'expired' }
      end
    end
  end

  private

  def all_domains_available?
    self.class.filter_available_domains(domain_names).size == domain_names.size
  end
end
