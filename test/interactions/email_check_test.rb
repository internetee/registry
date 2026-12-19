require 'test_helper'

class EmailCheckTest < ActiveSupport::TestCase
  setup do
    WebMock.disable_net_connect!

    @contact = contacts(:john)
  end

  def test_validates_regex_email_format
    valid_emails = [
      'user@domain.com',
      'user_@domain.com',
      'user.name@domain.com',
      'hello.world@example.com',
      '_user.email@domain.com',
      '__user.email@domain.com',
      'smth@e.ee',
      'smth@a.domain.ee',
      'smth@sub.b.domain.ee',
      'smth@1.ee',
    ]

    valid_emails.each_with_index do |email, index|
      assert Actions::EmailCheck.new(email: email, validation_eventable: @contact, check_level: 'regex').call
    end

    invalid_emails = [
      '@@domain.com',
      '`@domain.com',
      'user..name@domain.com',
      '.user@domain.com',
      'user.@domain.com',
      'us"er@domain.com',
      'user@domain..com',
      '~@internet.ee',
      'smth@domain.e',
      'smth@a.domain.e',
      'smth@-.ee',
      'smth@a-.ee'
    ]

    invalid_emails.each do |email|
      refute Actions::EmailCheck.new(email: email, validation_eventable: @contact, check_level: 'regex').call
    end
  end

  def test_invalid_email_in_mx_level_with_a_and_aaaa_records
    Spy.on_instance_method(Actions::EmailCheck, :check_email).and_return(trumail_result)
    Spy.on_instance_method(Actions::AAndAaaaEmailValidation, :call).and_return([true])

    Actions::EmailCheck.new(email: @contact.email,
                            validation_eventable: @contact,
                            check_level: 'mx').call

    assert_equal @contact.validation_events.count, 1
    assert @contact.validation_events.last.success
  end

  def test_invalid_email_in_mx_level_with_empty_a_and_aaaa_records
    Spy.on_instance_method(Actions::EmailCheck, :check_email).and_return(trumail_result)
    Spy.on_instance_method(Actions::AAndAaaaEmailValidation, :call).and_return([])

    Actions::EmailCheck.new(email: @contact.email,
                            validation_eventable: @contact,
                            check_level: 'mx').call

    assert_equal @contact.validation_events.count, 1
    refute @contact.validation_events.last.success
  end

  def test_should_remove_invalid_validation_records_if_there_count_more_than_three
    Spy.on_instance_method(Actions::EmailCheck, :check_email).and_return(trumail_result)
    Spy.on_instance_method(Actions::AAndAaaaEmailValidation, :call).and_return([])

    action = Actions::EmailCheck.new(email: @contact.email,
                                     validation_eventable: @contact,
                                     check_level: 'mx')
    3.times { action.call }

    assert_equal @contact.validation_events.count, 3
    refute @contact.validation_events.last.success

    3.times { action.call }

    assert_equal @contact.validation_events.count, 3
    refute @contact.validation_events.last.success
  end

  def test_should_remove_valid_validation_record_if_there_count_more_than_one
    Spy.on_instance_method(Actions::EmailCheck, :check_email).and_return(trumail_result)
    Spy.on_instance_method(Actions::AAndAaaaEmailValidation, :call).and_return([true])

    action = Actions::EmailCheck.new(email: @contact.email,
                                     validation_eventable: @contact,
                                     check_level: 'mx')

    3.times { action.call }

    assert_equal @contact.validation_events.count, 1
    assert @contact.validation_events.last.success
  end

  def test_should_remove_old_record_if_validation_pass_the_limit
    action = Actions::EmailCheck.new(email: @contact.email,
                                     validation_eventable: @contact,
                                     check_level: 'mx')

    action.stub :check_email, trumail_result do
      4.times do
        action.call
      end
    end

    assert_equal @contact.validation_events.count, 3
  end

  def test_should_remove_old_record_if_multiple_contacts_has_the_same_email
    contact_two = contacts(:william)
    contact_two.update(email: @contact.email)
    contact_two.reload

    action = Actions::EmailCheck.new(email: @contact.email,
                                     validation_eventable: @contact,
                                     check_level: 'mx')

    action.stub :check_email, trumail_result do
      4.times do
        action.call
      end
    end

    assert_equal @contact.validation_events.count, 3
    assert_equal contact_two.validation_events.count, 3
  end

  def test_should_test_email_with_punnycode
    email = "info@xn--energiathus-mfb.ee"
    result = Actions::SimpleMailValidator.run(email: email, level: :mx)

    assert result
  end

  def test_smtp_greylisting_is_not_saved_when_retry_is_allowed
    assert_nil smtp_check(smtp_failure('450 4.2.0 <john@inbox.test>: Recipient address rejected: Greylisted'))
    assert_empty @contact.validation_events
  end

  def test_smtp_policy_rejection_is_temporary
    assert_nil smtp_check(smtp_failure("550-5.7.25 The IP address sending this message does not have a PTR record setup\n" \
                                       '550 5.7.25 user mailbox not checked'))
    assert_empty @contact.validation_events
  end

  def test_smtp_connection_error_is_temporary
    assert_nil smtp_check(smtp_failure(nil, connection: 'connection timed out'))
    assert_empty @contact.validation_events
  end

  def test_smtp_unknown_user_is_saved_as_failure_at_once
    assert_equal false, smtp_check(smtp_failure('550 5.1.1 <john@inbox.test>: Recipient address rejected: User unknown'))

    event = @contact.validation_events.last
    assert event.failed?
    assert_equal 'smtp', event.check_level
    assert_nil event.event_data['temporary_error']
  end

  def test_temporary_error_after_failed_smtp_check_is_saved_as_failure
    smtp_check(smtp_failure('550 5.1.1 user unknown'))
    travel 1.minute

    assert_equal false, smtp_check(smtp_failure('450 4.7.1 Try again later'))
    assert_equal 2, @contact.validation_events.count
    assert @contact.validation_events.order(:created_at).last.event_data['temporary_error']
  end

  def test_temporary_error_is_saved_as_failure_when_retry_is_not_allowed
    assert_equal false, smtp_check(smtp_failure('450 4.7.1 Try again later'), retry_temporary_error: false)
    assert @contact.validation_events.last.event_data['temporary_error']
  end

  def test_smtp_success_removes_email_from_bounce_list
    bounce = bounced_mail_addresses(:one)
    bounce.update_columns(email: @contact.email)

    assert smtp_check(truemail_validator(success: true, validation_type: :smtp))
    assert_nil BouncedMailAddress.find_by(id: bounce.id)
  end

  def test_whitelisted_success_keeps_email_in_bounce_list
    bounce = bounced_mail_addresses(:one)
    bounce.update_columns(email: @contact.email)

    assert smtp_check(truemail_validator(success: true, validation_type: :whitelist))
    assert BouncedMailAddress.find_by(id: bounce.id)
  end

  def test_mx_success_keeps_failed_smtp_checks_of_the_same_email
    smtp_check(smtp_failure('550 5.1.1 user unknown'))
    travel 1.minute

    Truemail.stub(:validate, truemail_validator(success: true)) do
      Actions::EmailCheck.new(email: @contact.email, validation_eventable: @contact, check_level: 'mx').call
    end

    assert_equal %w[mx smtp], @contact.validation_events.map(&:check_level).sort
  end

  private

  def smtp_check(validator, retry_temporary_error: true)
    Truemail.stub(:validate, validator) do
      Actions::EmailCheck.new(email: @contact.email, validation_eventable: @contact,
                              check_level: 'smtp', retry_temporary_error: retry_temporary_error).call
    end
  end

  def smtp_failure(rcptto_error, **errors)
    errors[:rcptto] = rcptto_error if rcptto_error
    request = OpenStruct.new(host: '127.0.0.1', response: OpenStruct.new(errors: errors))
    truemail_validator(success: false, errors: { smtp: 'smtp error' }, smtp_debug: [request])
  end

  def truemail_validator(success:, validation_type: :smtp, errors: {}, smtp_debug: nil)
    OpenStruct.new(validation_type: validation_type,
                   result: OpenStruct.new(success: success, email: @contact.email, domain: 'inbox.test',
                                          errors: errors, smtp_debug: smtp_debug))
  end

  def trumail_result
    OpenStruct.new(success: false,
                   email: @contact.email,
                   domain: 'box.tests',
                   errors: { mx: 'target host(s) not found' })
  end
end
