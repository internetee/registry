require "test_helper"

class VerifyEmailsJobTest < ActiveJob::TestCase
  def setup
    @contact = contacts(:john)
    @invalid_contact = contacts(:invalid_email)
    @default_whitelist = Truemail.configure.whitelisted_domains
    @default_blacklist = Truemail.configure.blacklisted_domains
    Truemail.configure.whitelisted_domains = whitelisted_domains
    Truemail.configure.blacklisted_domains = blacklisted_domains
  end

  def teardown
    Truemail.configure.whitelisted_domains = @default_whitelist
    Truemail.configure.blacklisted_domains = @default_blacklist
  end

  def domain(email)
    Mail::Address.new(email).domain
  rescue Mail::Field::IncompleteParseError
    nil
  end

  def whitelisted_domains
    [domain(@contact.email)].reject(&:blank?)
  end

  def blacklisted_domains
    [domain(@invalid_contact.email)].reject(&:blank?)
  end

  def test_temporary_smtp_error_is_retried_later
    freeze_time do
      Truemail.stub(:validate, greylisted) do
        VerifyEmailsJob.perform_now(email: @contact.email, check_level: 'smtp')
      end

      assert_empty @contact.validation_events
      job = enqueued_jobs.last
      assert_equal (Time.zone.now + ValidationEvent::TEMPORARY_ERROR_MIN_RETRY_INTERVAL).to_f, job[:at]
      assert_equal Time.zone.now, ActiveJob::Arguments.deserialize(job[:args]).first[:temporary_error_since]
    end
  end

  def test_retry_interval_grows_with_error_duration
    freeze_time do
      Truemail.stub(:validate, greylisted) do
        VerifyEmailsJob.perform_now(email: @contact.email, check_level: 'smtp', temporary_error_since: 2.hours.ago)
      end

      assert_equal 2.hours.from_now.to_f, enqueued_jobs.last[:at]
    end
  end

  def test_temporary_smtp_error_is_saved_as_failure_after_retry_period
    Truemail.stub(:validate, greylisted) do
      VerifyEmailsJob.perform_now(email: @contact.email, check_level: 'smtp',
                                  temporary_error_since: ValidationEvent::TEMPORARY_ERROR_RETRY_PERIOD.ago - 1.minute)
    end

    assert_no_enqueued_jobs only: VerifyEmailsJob
    event = @contact.validation_events.last
    assert event.failed?
    assert event.event_data['temporary_error']
  end

  def greylisted
    request = OpenStruct.new(response: OpenStruct.new(errors: { rcptto: '450 4.2.0 Greylisted, try again later' }))
    OpenStruct.new(validation_type: :smtp,
                   result: OpenStruct.new(success: false, email: @contact.email, domain: 'inbox.test',
                                          errors: { smtp: 'smtp error' }, smtp_debug: [request]))
  end

  # def test_job_checks_if_email_invalid
  #   perform_enqueued_jobs do
  #     VerifyEmailsJob.perform_now(contact_id: @invalid_contact.id, check_level: 'regex')
  #   end
  #   @invalid_contact.reload
  #
  #   refute @invalid_contact.validation_events.last.success
  #   refute ValidationEvent.validated_ids_by(Contact).include? @invalid_contact.id
  # end
end
