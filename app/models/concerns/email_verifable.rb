module EmailVerifable
  extend ActiveSupport::Concern

  included do
    scope :recently_not_validated, -> { where.not(id: ValidationEvent.validated_ids_by(name)) }
  end

  def validate_email_by_regex_and_mx(single_email: false)
    verify_email(check_level: 'regex', single_email: single_email)
    verify_email(check_level: 'mx', single_email: single_email)
  end

  def remove_force_delete_for_valid_contact
    domain_with_fd = domains.select(&:force_delete_scheduled?)

    domain_with_fd.each do |domain|
      cancel_force_delete_if_domain_attributes_are_valid?(domain)
    end
  end

  def cancel_force_delete_if_domain_attributes_are_valid?(domain)
    return if domain.template_name == 'invalid_company'

    domain.cancel_force_delete if contact_emails_valid?(domain) && !is_domain_has_invalid_org_contact?(domain)
  end

  def is_domain_has_invalid_org_contact?(domain)
    return false unless domain.force_delete_scheduled?

    note = domain.status_notes[DomainStatus::FORCE_DELETE]
    return false if note.blank?

    note.include?("Company no: #{domain.registrant.ident}")
  end

  def contact_emails_valid?(domain)
    domain.contacts.each do |c|
      return false unless c.need_to_lift_force_delete?
    end

    domain.registrant.need_to_lift_force_delete?
  end

  def email_verification_failed?
    need_to_start_force_delete?
  end

  # Counts events of one level only, so a lower level success (mx) between them does not hide
  # consecutive failures of a stronger check (smtp).
  def validate_email_data(level:, count:)
    events = validation_events.public_send(level).order(created_at: :desc).limit(count).to_a
    events.size == count && events.all?(&:failed?)
  end

  def need_to_start_force_delete?
    return false if ValidationEvent.whitelisted_email?(email)

    ValidationEvent::INVALID_EVENTS_COUNT_BY_LEVEL.any? do |level, count|
      validate_email_data(level: level, count: count)
    end
  end

  def need_to_lift_force_delete?
    return true if ValidationEvent.whitelisted_email?(email)
    return true if validation_events.failed.empty?

    !need_to_start_force_delete? && validation_events.order(created_at: :desc).first.successful?
  end

  def correct_email_format
    return if email.blank?

    result = verify(email: email)
    process_error(:email) unless result
  end

  def correct_billing_email_format
    return if email.blank?

    result = verify(email: billing_email)
    process_error(:billing_email) unless result
  end

  def verify_email(check_level: 'regex', single_email: false, retry_temporary_error: false)
    verify(email: email, check_level: check_level, single_email: single_email,
           retry_temporary_error: retry_temporary_error)
  end

  def verify(email:, check_level: 'regex', single_email: false, retry_temporary_error: false)
    action = Actions::EmailCheck.new(email: email,
                                     validation_eventable: self,
                                     check_level: check_level,
                                     single_email: single_email,
                                     retry_temporary_error: retry_temporary_error)
    action.call
  end

  # rubocop:disable Metrics/LineLength
  def process_error(field)
    errors.add(field, I18n.t('activerecord.errors.models.contact.attributes.email.email_regex_check_error'))
  end
  # rubocop:enable Metrics/LineLength
end
