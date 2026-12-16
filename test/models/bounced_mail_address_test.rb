require 'test_helper'

class BouncedMailAddressTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  def setup
    @bounced_mail = BouncedMailAddress.new
    @bounced_mail.email = 'recipient@registry.test'
    @bounced_mail.message_id = '010f0174a0c7d348-ea6e2fc1-0854-4073-b71f-5cecf9b0d0b2-000000'
    @bounced_mail.bounce_type = 'Permanent'
    @bounced_mail.bounce_subtype = 'General'
    @bounced_mail.action = 'failed'
    @bounced_mail.status = '5.1.1'
    @bounced_mail.diagnostic =  'smtp; 550 5.1.1 user unknown'

    @contact_email = "john@inbox.test"
  end

  def test_remove_bounced_email_after_changed_related_email
    @bounced_mail.update(email: @contact_email)
    @bounced_mail.save

    contacts_with_bounced_mails = Contact.where(email: @contact_email)
    contacts_with_bounced_mails.each do |contact|
      contact.email = "sara@inbox.com"
      contact.save
    end

    BouncedEmailsCleanerJob.perform_now

    assert_nil BouncedMailAddress.find_by(email: @contact_email)
  end

  def test_soft_force_delete_related_domains
    domain_contacts = Contact.where(email: @contact_email).map(&:domain_contacts).flatten

    domain_contacts.each do |domain_contact|
      domain_contact.domain.update(valid_to: Time.zone.now + 5.years)
      assert_not domain_contact.domain.statuses.include? DomainStatus::FORCE_DELETE
      assert_not domain_contact.domain.statuses.include? DomainStatus::SERVER_RENEW_PROHIBITED
      assert_not domain_contact.domain.statuses.include? DomainStatus::SERVER_TRANSFER_PROHIBITED
    end

    @bounced_mail.email = @contact_email
    @bounced_mail.save

    domain_contacts.each do |domain_contact|
      domain_contact.reload
      assert_equal 'soft', domain_contact.domain.force_delete_type
      assert domain_contact.domain.force_delete_scheduled?
      assert domain_contact.domain.statuses.include? DomainStatus::FORCE_DELETE
      assert domain_contact.domain.statuses.include? DomainStatus::SERVER_RENEW_PROHIBITED
      assert domain_contact.domain.statuses.include? DomainStatus::SERVER_TRANSFER_PROHIBITED
    end
  end

  def test_soft_force_delete_if_domain_has_force_delete_status
    domain_contacts = Contact.where(email: @contact_email).map(&:domain_contacts).flatten
    perform_enqueued_jobs do
      domain_contacts.each do |domain_contact|
        domain_contact.domain.update(valid_to: Time.zone.now + 5.years)
        domain_contact.domain.schedule_force_delete(type: :soft, notify_by_email: false, reason: 'test')
      end
    end
    force_delete_date = domain_contacts.map(&:domain).each.pluck(:force_delete_date).sample
    assert_not_nil force_delete_date

    @bounced_mail.email = @contact_email
    @bounced_mail.save

    domain_contacts.all? do |domain_contact|
      assert_equal force_delete_date, domain_contact.domain.force_delete_date
      assert_equal 'soft', domain_contact.domain.force_delete_type
      assert domain_contact.domain.force_delete_scheduled?
    end
  end

  def test_destroy_lifts_force_delete_for_contact_and_registrant
    travel_to Time.zone.parse('2010-07-05')
    domain = domains(:shop)
    domain.update!(valid_to: Time.zone.parse('2012-08-05'))
    ValidationEvent.destroy_all

    [domain.admin_contacts.first.email, domain.registrant.email].each do |email|
      bounce = @bounced_mail.dup
      bounce.update!(email: email)
      assert domain.reload.force_delete_scheduled?

      bounce.destroy!
      assert_not domain.reload.force_delete_scheduled?
    end
  end

  def test_destroy_keeps_force_delete_and_removes_only_cleared_email_from_notes
    travel_to Time.zone.parse('2010-07-05')
    domain = domains(:shop)
    domain.update!(valid_to: Time.zone.parse('2012-08-05'))
    first = @bounced_mail.dup
    first.update!(email: domain.admin_contacts.first.email)
    second = @bounced_mail.dup
    second.update!(email: domain.registrant.email)
    assert domain.reload.force_delete_scheduled?
    assert_includes domain.status_notes[DomainStatus::FORCE_DELETE], first.email
    assert_includes domain.status_notes[DomainStatus::FORCE_DELETE], second.email

    first.destroy!

    assert domain.reload.force_delete_scheduled?
    assert_equal second.email, domain.status_notes[DomainStatus::FORCE_DELETE]
  end

  def test_destroy_keeps_force_delete_and_notes_when_duplicate_bounce_remains
    travel_to Time.zone.parse('2010-07-05')
    domain = domains(:shop)
    domain.update!(valid_to: Time.zone.parse('2012-08-05'))
    first = @bounced_mail.dup
    first.update!(email: domain.admin_contacts.first.email)
    first.dup.save!

    first.destroy!

    assert domain.reload.force_delete_scheduled?
    assert_equal first.email, domain.status_notes[DomainStatus::FORCE_DELETE]
  end

  def test_destroy_keeps_email_in_notes_when_validation_still_fails
    travel_to Time.zone.parse('2010-07-05')
    domain = domains(:shop)
    domain.update!(valid_to: Time.zone.parse('2012-08-05'))
    contact = domain.admin_contacts.first
    bounce = @bounced_mail.dup
    bounce.update!(email: contact.email)
    contact.validation_events.create!(event_type: :email_validation, success: false,
                                      event_data: { 'check_level' => 'regex', 'email' => contact.email })
    assert contact.email_verification_failed?

    bounce.destroy!

    assert domain.reload.force_delete_scheduled?
    assert_equal contact.email, domain.status_notes[DomainStatus::FORCE_DELETE]
  end

  def test_remove_destroys_all_duplicates_and_removes_ses_suppression
    first = bounced_mail_addresses(:one)
    first.dup.save!
    client = Aws::SESV2::Client.new(stub_responses: true, region: 'us-east-1',
                                    credentials: Aws::Credentials.new('test', 'test'))
    client.stub_responses(:delete_suppressed_destination, {})

    BouncedMailAddress.stub(:ses_configured?, true) do
      Aws::SESV2::Client.stub(:new, client) do
        assert_equal [2, :removed], BouncedMailAddress.remove(first.email)
      end
    end

    assert_empty BouncedMailAddress.where(email: first.email)
    requests = client.api_requests.select { |request| request[:operation_name] == :delete_suppressed_destination }
    assert_equal 1, requests.size
    assert requests.all? { |request| request[:params][:email_address] == first.email }
  end

  def test_remove_treats_ses_not_found_as_removed
    client = Aws::SESV2::Client.new(stub_responses: true, region: 'us-east-1',
                                    credentials: Aws::Credentials.new('test', 'test'))
    client.stub_responses(:delete_suppressed_destination, 'NotFoundException')
    BouncedMailAddress.stub(:ses_configured?, true) do
      Aws::SESV2::Client.stub(:new, client) do
        assert_equal [0, :removed], BouncedMailAddress.remove('unknown@example.test')
      end
    end
    assert_equal 1, client.api_requests.size
  end

  def test_remove_reports_ses_failure_after_deleting_records
    bounce = bounced_mail_addresses(:one)
    client = Aws::SESV2::Client.new(stub_responses: true, region: 'us-east-1',
                                    credentials: Aws::Credentials.new('test', 'test'))
    client.stub_responses(:delete_suppressed_destination, 'TooManyRequestsException')
    BouncedMailAddress.stub(:ses_configured?, true) do
      Aws::SESV2::Client.stub(:new, client) do
        assert_equal [1, :failed], BouncedMailAddress.remove(bounce.email)
      end
    end
    assert_empty BouncedMailAddress.where(email: bounce.email)
  end

  def test_remove_reports_unconfigured_ses_without_creating_client
    BouncedMailAddress.stub(:ses_configured?, false) do
      Aws::SESV2::Client.stub(:new, -> { flunk 'SES client should not be created' }) do
        assert_equal [0, :not_configured], BouncedMailAddress.remove('unknown@example.test')
      end
    end
  end

  def test_email_is_required
    assert @bounced_mail.valid?
    @bounced_mail.email = nil
    assert @bounced_mail.invalid?
  end

  def test_message_id_is_required
    assert @bounced_mail.valid?
    @bounced_mail.message_id = nil
    assert @bounced_mail.invalid?
  end

  def test_bounce_type_is_required
    assert @bounced_mail.valid?
    @bounced_mail.bounce_type = nil
    assert @bounced_mail.invalid?
  end

  def test_bounce_subtype_is_required
    assert @bounced_mail.valid?
    @bounced_mail.bounce_subtype = nil
    assert @bounced_mail.invalid?
  end

  def test_action_is_required
    assert @bounced_mail.valid?
    @bounced_mail.action = nil
    assert @bounced_mail.invalid?
  end

  def test_status_is_required
    assert @bounced_mail.valid?
    @bounced_mail.status = nil
    assert @bounced_mail.invalid?
  end

  def test_diagnostic_is_not_required
    assert @bounced_mail.valid?
    @bounced_mail.diagnostic = nil
    assert @bounced_mail.valid?
  end

  def test_bounce_reason_is_determined_dynamically
    assert @bounced_mail.valid?
    assert_equal 'failed (5.1.1 smtp; 550 5.1.1 user unknown)', @bounced_mail.bounce_reason
  end

  def test_creates_objects_from_sns_json
    BouncedMailAddress.record(sns_bounce_payload)

    bounced_mail = BouncedMailAddress.last
    assert_equal domains(:shop).registrant.email, bounced_mail.email
    assert_equal 'failed', bounced_mail.action
    assert_equal '5.1.1', bounced_mail.status
    assert_equal 'smtp; 550 5.1.1 user unknown', bounced_mail.diagnostic
  end

  def test_email_with_bounce_considered_nonverified
    BouncedMailAddress.record(sns_bounce_payload)
    bounced_mail = BouncedMailAddress.last
    registrant = domains(:shop).registrant
    registrant.verify_email(check_level: 'smtp')

    assert_equal registrant.email, bounced_mail.email
  end

  def test_logs_added_and_removed_bounces_with_actor
    BouncedMailAddress::Audit.set(actor: 'tester') { @bounced_mail.save! }
    BouncedMailAddress.stub(:remove_aws_suppression, :failed) do
      BouncedMailAddress::Audit.set(actor: 'remover') { BouncedMailAddress.remove(@bounced_mail.email) }
    end

    logs = BouncedMailAddress::Log.where(email: @bounced_mail.email).order(:id)
    assert_equal [%w[added tester], %w[removed remover], %w[ses_suppression_failed remover]],
                 logs.map { |log| [log.event, log.actor] }
    assert_match 'Permanent/General: failed (5.1.1 smtp; 550 5.1.1 user unknown)', logs.first.details
    assert_match @bounced_mail.message_id, logs.first.details
  end

  def test_log_actor_is_unknown_when_not_set_and_ses_not_configured_is_not_logged
    @bounced_mail.save!
    BouncedMailAddress.stub(:remove_aws_suppression, :not_configured) { BouncedMailAddress.remove(@bounced_mail.email) }

    logs = BouncedMailAddress::Log.where(email: @bounced_mail.email).order(:id)
    assert_equal [%w[added unknown], %w[removed unknown]], logs.map { |log| [log.event, log.actor] }
  end

  def sns_bounce_payload
    {
      "notificationType": "Bounce",
      "mail": {
        "source": "noreply@registry.test",
        "sourceIp": "195.43.86.5",
        "messageId": "010f0174a0c7d348-ea6e2fc1-0854-4073-b71f-5cecf9b0d0b2-000000",
        "sourceArn": "arn:aws:ses:us-east-2:65026820000:identity/noreply@registry.test",
        "timestamp": "2020-09-18T10:34:44.000Z",
        "destination": [ "#{domains(:shop).registrant.email}" ],
        "sendingAccountId": "650268220000"
      },
      "bounce": {
        "timestamp": "2020-09-18T10:34:44.911Z",
        "bounceType": "Permanent",
        "feedbackId": "010f0174a0c7d4f9-27d59756-6111-4d5f-xxxx-26bee0d55fa2-000000",
        "remoteMtaIp": "127.0.01",
        "reportingMTA": "dsn; xxx.amazonses.com",
        "bounceSubType": "General",
        "bouncedRecipients": [
          {
            "action": "failed",
            "status": "5.1.1",
            "emailAddress": "#{domains(:shop).registrant.email}",
            "diagnosticCode": "smtp; 550 5.1.1 user unknown"
          }
        ]
      }
    }.as_json
  end
end
