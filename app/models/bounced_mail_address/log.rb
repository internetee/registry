# Append-only log of bounce list changes for the admin log view. Every entry
# is also written to the Rails log, so syslog/ELK keep the same records.
class BouncedMailAddress::Log < ApplicationRecord
  self.table_name = 'bounced_mail_address_logs'

  EVENTS = %w[added removed ses_suppression_removed ses_suppression_failed].freeze

  def readonly? = persisted?

  def self.write(email:, event:, details: nil)
    actor = BouncedMailAddress::Audit.actor.presence || 'unknown'
    create!(email: email, event: event, actor: actor, details: details)
    Rails.logger.info("Bounce list #{event}: #{email} by #{actor}. #{details}")
  end

  def self.ransackable_attributes(*)
    %w[email event actor details created_at]
  end

  def self.ransackable_associations(*)
    []
  end
end
