class VerifyEmailsJob < ApplicationJob
  discard_on StandardError

  # temporary_error_since: when the first temporary SMTP error (greylisting) of this email was seen.
  def perform(email:, check_level: 'mx', single_check: false, temporary_error_since: nil)
    contact = Contact.find_by(email: email)

    return logger.info "Contact #{email} not found!" if contact.nil?

    return unless need_to_verify?(contact)

    validate_check_level(check_level)

    logger.info "Trying to verify contact email #{email} with check_level #{check_level}"
    result = contact.verify_email(check_level: check_level, single_email: single_check,
                                  retry_temporary_error: retry_period_active?(temporary_error_since))
    return unless result.nil?

    retry_later(email: email, check_level: check_level, single_check: single_check,
                temporary_error_since: temporary_error_since || Time.zone.now)
  rescue StandardError => e
    handle_error(e)
  end

  private

  def retry_period_active?(temporary_error_since)
    temporary_error_since.nil? || temporary_error_since > ValidationEvent::TEMPORARY_ERROR_RETRY_PERIOD.ago
  end

  # The interval doubles from 30 minutes up to a day: each retry waits as long as the errors have lasted.
  def retry_later(temporary_error_since:, **args)
    wait = (Time.zone.now - temporary_error_since).clamp(ValidationEvent::TEMPORARY_ERROR_MIN_RETRY_INTERVAL.to_i,
                                                         ValidationEvent::TEMPORARY_ERROR_MAX_RETRY_INTERVAL.to_i)
    self.class.set(wait: wait).perform_later(**args, temporary_error_since: temporary_error_since)
  end

  def validate_check_level(check_level)
    return if valid_check_levels.include? check_level

    raise StandardError, "Check level #{check_level} is invalid"
  end

  def need_to_verify?(contact)
    return true if contact.validation_events.empty?

    last_validation = contact.validation_events.last
    expired_last_validation = last_validation.successful? && last_validation.created_at < validation_expiry_date
    failed_last_regex_validation = last_validation.failed? && last_validation.event_data['check_level'] == 'regex'

    return true if expired_last_validation

    !failed_last_regex_validation
  end

  def logger
    @logger ||= Rails.logger
  end

  def valid_check_levels
    ValidationEvent::VALID_CHECK_LEVELS
  end

  def validation_expiry_date
    Time.zone.now - ValidationEvent::VALIDATION_PERIOD
  end

  def handle_error(error)
    logger.error error.message
    raise error
  end
end
