class BouncedMailAddress < ApplicationRecord
  validates :email, :message_id, :bounce_type, :bounce_subtype, :action, :status, presence: true
  after_destroy_commit :lift_force_delete_from_bounce
  after_create :force_delete_from_bounce
  after_create_commit :log_added
  after_destroy_commit :log_removed

  def bounce_reason
    "#{action} (#{status} #{diagnostic})"
  end

  def self.record(json)
    bounced_records = json['bounce']['bouncedRecipients']
    bounced_records.each do |record|
      bounce_record = BouncedMailAddress.new(params_from_json(json, record))

      bounce_record.save
    end
  end

  def self.remove(email)
    count = where(email: email).destroy_all.count
    ses_status = remove_aws_suppression(email)
    Log.write(email: email, event: "ses_suppression_#{ses_status}") unless ses_status == :not_configured
    [count, ses_status]
  end

  def self.params_from_json(json, bounced_record)
    {
      email: bounced_record['emailAddress'],
      message_id: json['mail']['messageId'],
      bounce_type: json['bounce']['bounceType'],
      bounce_subtype: json['bounce']['bounceSubType'],
      action: bounced_record['action'],
      status: bounced_record['status'],
      diagnostic: bounced_record['diagnosticCode'],
    }
  end

  def self.remove_aws_suppression(email)
    return :not_configured unless ses_configured?

    Aws::SESV2::Client.new.delete_suppressed_destination(email_address: email)
    :removed
  rescue Aws::SESV2::Errors::NotFoundException
    :removed
  rescue Aws::SESV2::Errors::ServiceError => e
    logger.warn("Suppression not removed for #{email}. #{e}")
    :failed
  end

  def self.ses_configured?
    ses ||= Aws::SESV2::Client.new
    ses.config.credentials.access_key_id.present?
  rescue Aws::Errors::MissingRegionError
    false
  end

  def log_added
    Log.write(email: email, event: 'added',
              details: "#{bounce_type}/#{bounce_subtype}: #{bounce_reason}, message #{message_id}")
  end

  def log_removed
    Log.write(email: email, event: 'removed', details: bounce_reason)
  end

  def force_delete_from_bounce
    Domains::ForceDeleteEmail::Base.run(email: email)
  end

  def lift_force_delete_from_bounce
    return if BouncedMailAddress.exists?(email: email)

    email_verification_failed = Contact.where(email: email).any?(&:email_verification_failed?)

    Domains::ForceDeleteEmail::Base.find_affected_domains(email).each do |domain|
      Domains::ForceDeleteLift::Base.run(domain: domain)
      next if email_verification_failed || !domain.force_delete_scheduled? || domain.template_name != 'invalid_email'

      notes = domain.status_notes[DomainStatus::FORCE_DELETE]
      next if notes.blank?

      domain.status_notes[DomainStatus::FORCE_DELETE] = notes.split.reject { |note| note == email }.join(' ')
      domain.save(validate: false)
    end
  end
end
