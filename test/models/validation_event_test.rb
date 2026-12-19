require 'test_helper'

class ValidationEventTest < ActiveSupport::TestCase

  setup do
    @domain = domains(:shop)
    Setting.redemption_grace_period = 30
    ActionMailer::Base.deliveries.clear
  end

  teardown do

  end

  def test_if_fd_need_to_be_set_if_invalid_email
    @domain.update(valid_to: Time.zone.parse('2012-08-05'))
    assert_not @domain.force_delete_scheduled?
    travel_to Time.zone.parse('2010-07-05')
    email = '~@internet.ee'

    contact = @domain.admin_contacts.first
    contact.update_attribute(:email, email)
    (ValidationEvent::VALID_EVENTS_COUNT_THRESHOLD).times do
      contact.verify_email
    end
    contact.reload

    refute contact.validation_events.last.success?
    assert contact.need_to_start_force_delete?
  end

  def test_fd_didnt_set_if_mx_interation_less_then_value
    @domain.update(valid_to: Time.zone.parse('2012-08-05'))
    assert_not @domain.force_delete_scheduled?
    travel_to Time.zone.parse('2010-07-05')

    email = 'email@somestrangedomain12345.ee'
    contact = @domain.admin_contacts.first
    contact.update_attribute(:email, email)
    (ValidationEvent::VALID_EVENTS_COUNT_THRESHOLD - 4).times do
      contact.verify_email(check_level: 'mx')
    end
    contact.reload

    refute contact.validation_events.limit(ValidationEvent::VALID_EVENTS_COUNT_THRESHOLD)
                  .any?(&:success?)
    assert_not contact.need_to_start_force_delete?
  end

  def test_if_fd_need_to_be_set_if_invalid_mx
    @domain.update(valid_to: Time.zone.parse('2012-08-05'))
    assert_not @domain.force_delete_scheduled?
    travel_to Time.zone.parse('2010-07-05')

    email = 'email@somestrangedomain12345.ee'
    contact = @domain.admin_contacts.first
    contact.update_attribute(:email, email)
    ValidationEvent::VALID_EVENTS_COUNT_THRESHOLD.times do
      contact.verify_email(check_level: 'mx')
    end
    contact.reload

    refute contact.validation_events.limit(ValidationEvent::VALID_EVENTS_COUNT_THRESHOLD)
                  .any?(&:success?)
    assert contact.need_to_start_force_delete?
  end

  def test_if_fd_need_to_be_set_if_invalid_smtp
    @domain.update(valid_to: Time.zone.parse('2012-08-05'))
    assert_not @domain.force_delete_scheduled?
    travel_to Time.zone.parse('2010-07-05')

    email = 'email@somestrangedomain12345.ee'
    contact = @domain.admin_contacts.first
    contact.update_attribute(:email, email)
    (ValidationEvent::SMTP_CHECK - 1).times { contact.verify_email(check_level: 'smtp') }

    assert_not contact.reload.need_to_start_force_delete?

    contact.verify_email(check_level: 'smtp')
    contact.reload

    refute contact.validation_events.limit(ValidationEvent::VALID_EVENTS_COUNT_THRESHOLD)
                  .any?(&:success?)
    assert contact.need_to_start_force_delete?
  end

  def test_mx_success_between_smtp_failures_does_not_reset_force_delete_count
    contact = contacts(:john)
    smtp_failure = truemail_validator(contact, success: false, errors: { smtp: 'smtp error' },
                                               smtp_debug: [smtp_request('550 5.1.1 user unknown')])

    ValidationEvent::SMTP_CHECK.times do
      Truemail.stub(:validate, smtp_failure) { contact.verify_email(check_level: 'smtp') }
      travel 1.minute
      Truemail.stub(:validate, truemail_validator(contact, success: true)) { contact.verify_email(check_level: 'mx') }
      travel 1.minute
    end

    assert contact.need_to_start_force_delete?
    assert_not contact.need_to_lift_force_delete?

    Truemail.stub(:validate, truemail_validator(contact, success: true)) { contact.verify_email(check_level: 'smtp') }

    assert_not contact.need_to_start_force_delete?
    assert contact.need_to_lift_force_delete?
  end

  def test_whitelisted_email_never_needs_force_delete
    contact = contacts(:john)
    ValidationEvent::MX_CHECK.times do
      contact.validation_events.create!(event_type: 'email_validation', success: false,
                                        event_data: { 'check_level' => 'mx', 'email' => contact.email })
    end
    assert contact.need_to_start_force_delete?

    with_whitelisted_domains(['inbox.test']) do
      assert_not contact.need_to_start_force_delete?
      assert contact.need_to_lift_force_delete?
    end
  end

  private

  def with_whitelisted_domains(domains)
    default = Truemail.configure.whitelisted_domains
    Truemail.configure.whitelisted_domains = domains
    yield
  ensure
    Truemail.configure.whitelisted_domains = default
  end

  def smtp_request(rcptto_error)
    OpenStruct.new(response: OpenStruct.new(errors: { rcptto: rcptto_error }))
  end

  def truemail_validator(contact, success:, errors: {}, smtp_debug: nil)
    OpenStruct.new(validation_type: :smtp,
                   result: OpenStruct.new(success: success, email: contact.email, domain: 'inbox.test',
                                          errors: errors, smtp_debug: smtp_debug))
  end
end
