require "erb"
class WhoisRecord < ApplicationRecord
  belongs_to :domain
  belongs_to :registrar

  validates :domain, :name, :json, presence: true

  before_validation :populate
  after_save :update_whois_server
  after_destroy :destroy_whois_record

  def self.find_by_name(name)
    WhoisRecord.where("lower(name) = ?", name.downcase)
  end

  def generated_json
    @generated_json ||= generate_json
  end

  def generate_json
    h = HashWithIndifferentAccess.new
    return h if domain.blank?

    if domain.discarded?
      h[:name] = domain.name
      h[:status] = ['deleteCandidate']
      return h
    end

    status_map = {
      'ok' => 'ok (paid and in zone)'
    }

    registrant = domain.registrant

    h[:disclaimer] = disclaimer_text if disclaimer_text.present?
    h[:name]       = domain.name
    h[:status]     = domain.statuses.map { |x| status_map[x] || x }
    h[:registered] = domain.registered_at.iso8601
    h[:changed]    = domain.updated_at.try(:to_s, :iso8601)
    h[:expire]     = domain.valid_to.to_date.to_s
    h[:outzone]    = domain.outzone_at.try(:to_date).try(:to_s)
    h[:delete] = [domain.delete_date, domain.force_delete_date].compact.min.try(:to_s)

    h[:registrant] = registrant.name
    h[:registrant_kind] = registrant.kind

    if registrant.org?
      h[:registrant_reg_no] = registrant.reg_no
      h[:registrant_ident_country_code] = registrant.ident_country_code
    end

    h[:email] = registrant.email
    h[:phone] = registrant.phone
    h[:registrant_publishable] = registrant.publishable?
    h[:registrant_changed] = registrant.updated_at.try(:to_s, :iso8601)
    h[:registrant_disclosed_attributes] = registrant.disclosed_attributes
    h[:registrant_system_disclosed_attributes] = registrant.system_disclosed_attributes || []

    h[:admin_contacts] = []

    domain.admin_contacts.each do |contact|
      h[:admin_contacts] << contact_json_hash(contact)
    end

    h[:tech_contacts] = []

    domain.tech_contacts.each do |contact|
      h[:tech_contacts] << contact_json_hash(contact)
    end

    # update registar triggers when adding new attributes
    h[:registrar]         = domain.registrar.name
    h[:registrar_website] = domain.registrar.website
    h[:registrar_phone]   = domain.registrar.phone
    h[:registrar_email]   = domain.registrar.email
    h[:registrar_address] = domain.registrar.address
    h[:registrar_changed] = domain.registrar.updated_at.try(:to_s, :iso8601)

    nameservers = domain.nameservers.select { |ns| ns.hostname.present? }.uniq(&:hostname)
    h[:nameservers]         = nameservers.map(&:hostname)
    h[:nameserver_records]  = nameservers.map { |ns| nameserver_json_hash(ns) }
    h[:nameservers_changed] = domain.nameservers.pluck(:updated_at).max.try(:to_s, :iso8601)

    h[:dnssec_keys]    = domain.dnskeys.map { |key| "#{key.flags} #{key.protocol} #{key.alg} #{key.public_key}" }
    h[:dnssec_ds]      = domain.dnskeys.select { |key| key.ds_digest.present? }.map do |key|
      { key_tag: key.ds_key_tag.to_i, algorithm: key.ds_alg, digest_type: key.ds_digest_type, digest: key.ds_digest }
    end
    h[:dnssec_changed] = domain.dnskeys.pluck(:updated_at).max.try(:to_s, :iso8601) rescue nil

    h
  end

  def populate
    return if domain_id.blank?

    self.json = generated_json
    self.name = json['name']
    self.registrar_id = domain.registrar_id if domain # for faster registrar updates
  end

  def update_whois_server
    wd = Whois::Record.find_or_initialize_by(name: name)
    wd.json = json
    wd.save
  end

  def destroy_whois_record
    return if Auction.find_by(domain: name).present?

    Whois::Record.where(name: name).delete_all
  end

  private

  def disclaimer_text
    Setting.registry_whois_disclaimer
  end

  def contact_json_hash(contact)
    hash = {
      name: contact.name,
      email: contact.email,
      phone: contact.phone,
      changed: contact.updated_at.try(:to_s, :iso8601),
      disclosed_attributes: contact.disclosed_attributes,
      contact_publishable: contact.registrant_publishable?,
      kind: contact.ident_type,
    }

    if contact.org?
      hash[:reg_no] = contact.reg_no
      hash[:ident_country_code] = contact.ident_country_code
    end

    hash
  end

  def nameserver_json_hash(nameserver)
    {
      hostname: nameserver.hostname,
      ipv4: Array(nameserver.ipv4),
      ipv6: Array(nameserver.ipv6),
    }
  end
end
