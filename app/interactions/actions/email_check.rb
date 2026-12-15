module Actions
  class EmailCheck
    attr_reader :email, :validation_eventable, :check_level, :single_email

    SAVE_RESULTS_BATCH_SIZE = 500
    # Only a 5xx reply about the mailbox itself proves that the address does not exist.
    SMTP_INVALID_MAILBOX_ERROR = /\A5\d\d.*(\b5\.1\.\d|user|mailbox|recipient|account)/im.freeze
    # 5.7.x is a policy rejection of the checking host (no PTR, blacklisted IP), not of the address.
    SMTP_POLICY_ERROR = /\b5\.7\.\d/.freeze

    # retry_temporary_error: return nil instead of saving a failure when the SMTP check gets only a
    # temporary error (greylisting 4xx, connection problems), so the caller can retry later.
    def initialize(email:, validation_eventable:, single_email: false, check_level: nil,
                   retry_temporary_error: false)
      @email = email
      @validation_eventable = validation_eventable
      @check_level = check_level || :mx
      @single_email = single_email
      @retry_temporary_error = retry_temporary_error
    end

    def call
      result = check_email(email)
      @temporary_error = temporary_smtp_error?(result)
      return log_temporary_error(result) if @temporary_error && retry_temporary_error?

      single_email ?  save_single_result(validation_eventable: validation_eventable, result: result) : save_result(result)
      remove_bounces if result.success && @validation_type == :smtp
      handle_logging(result)
      result.success
    end

    private

    def check_email(parsed_email)
      validator = Truemail.validate(parsed_email, with: calculate_check_level,
                                                  custom_configuration: smtp_configuration)
      @validation_type = validator.validation_type
      validator.result
    end

    # The registry falls back to A/AAAA records on the mx level itself; for SMTP let Truemail
    # use the RFC flow (MX, CNAME, A) to find the mail server.
    def smtp_configuration
      return unless calculate_check_level == :smtp

      Truemail.configuration.dup.tap { |config| config.not_rfc_mx_lookup_flow = false }
    end

    def temporary_smtp_error?(result)
      return false unless check_level.to_s == 'smtp' && !result.success && result.errors.key?(:smtp)

      Array(result.smtp_debug).none? { |request| invalid_mailbox_error?(request.response.errors[:rcptto]) }
    end

    def invalid_mailbox_error?(error)
      SMTP_INVALID_MAILBOX_ERROR.match?(error.to_s) && !SMTP_POLICY_ERROR.match?(error.to_s)
    end

    # A temporary error right after a failed SMTP check is a failure, without a new retry round.
    def retry_temporary_error?
      return false unless @retry_temporary_error

      last_event = validation_eventable.validation_events.order(created_at: :desc).first
      !(last_event&.failed? && last_event.check_level == 'smtp')
    end

    def log_temporary_error(result)
      logger.info "Temporary SMTP error for #{email} (#{log_object_id}), check will be retried: #{result.errors}"
      nil
    end

    # The bounce list blocks lifting ForceDelete; the mail server has just accepted the address.
    def remove_bounces
      BouncedMailAddress.where(email: email).destroy_all
    end

    def calculate_check_level
      return :mx if Rails.env.test? && check_level == 'smtp'

      check_level.to_sym
    end

    def filter_old_failed_records(result, contact)
      ValidationEvent::INVALID_EVENTS_COUNT_BY_LEVEL.each do |level, limit|
        handle_failed_records(contact: contact, check_level: level, limit: limit, success: result.success)
      end
    end

    def handle_failed_records(contact:, check_level:, limit:, success:)
      return unless @check_level.to_sym == check_level.to_sym && !success

      events = contact.validation_events.public_send(check_level)
      excess_events_count = events.count - limit
      return unless excess_events_count.positive?

      events.order(created_at: :asc).limit(excess_events_count).destroy_all
    end

    def filter_old_records(contact:, success:)
      return unless success

      contact.validation_events.reject { |event| stronger_check_failure?(event) }.each(&:destroy)
    end

    # An mx success does not cancel a failed SMTP check of the same address.
    def stronger_check_failure?(event)
      event.failed? && event.email.to_s.casecmp?(email.to_s) &&
        ValidationEvent.level_rank(event.check_level) > ValidationEvent.level_rank(check_level)
    end

    def save_single_result(validation_eventable:, result:)
      handle_mx_validation(result) if !result.success && @check_level == 'mx'
      result.configuration = nil

      handle_saving_result(validation_eventable, result)
    rescue ActiveRecord::RecordNotSaved
      logger.info "Cannot save validation result for #{log_object_id}" and return true
    end

    def save_result(result)
      contacts = Contact.where(email: email)

      handle_mx_validation(result) if !result.success && @check_level == 'mx'

      result.configuration = nil

      contacts.find_in_batches(batch_size: SAVE_RESULTS_BATCH_SIZE) do |contact_batches|
        contact_batches.each do |contact|
          handle_saving_result(contact, result)
        end
      end
    rescue ActiveRecord::RecordNotSaved
      logger.info "Cannot save validation result for #{log_object_id}" and return true
    end

    def handle_mx_validation(result)
      result_validation = Actions::AAndAaaaEmailValidation.call(email: email, value: 'A')
      output_a_and_aaaa_validation_results(email: email, result: result_validation, type: 'A')

      if result_validation.empty?
        result_validation = Actions::AAndAaaaEmailValidation.call(email: email, value: 'AAAA')
        output_a_and_aaaa_validation_results(email: email, result: result_validation, type: 'AAAA')
      end

      result.success = result_validation.present?
    end

    def handle_saving_result(contact, result)
      filter_old_records(contact: contact, success: result.success)
      contact.validation_events.create!(validation_event_attrs(result))
      filter_old_failed_records(result, contact)
    end

    def output_a_and_aaaa_validation_results(email:, result:, type:)
      return if Rails.env.test?

      logger.info "Validated #{type} record for #{email}. Validation result - #{result}"
    end

    def validation_event_attrs(result)
      {
        event_data: event_data(result),
        event_type: ValidationEvent::EventType::TYPES[:email_validation],
        success: result.success,
      }
    end

    def logger
      @logger ||= Rails.logger
    end

    def event_data(result)
      data = result.to_h.merge(check_level: check_level)
      data[:temporary_error] = true if @temporary_error
      data
    end

    def handle_logging(result)
      if result.success
        logger.info "Successfully validated email #{email} for #{log_object_id}."
      else
        logger.info "Failed to validate email #{email} for #{log_object_id}."
        logger.info "Validation level #{check_level}, the result was #{result}"
      end
    end

    def log_object_id
      "#{validation_eventable.class}: #{validation_eventable.id}"
    end
  end
end
