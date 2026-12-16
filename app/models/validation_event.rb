# frozen_string_literal: true

# Class to store validation events. Need to include boolean `success` field - was validation event
# successful or not.
# Types of events supported so far stored in ValidationEvent::EventType::TYPES
# For email_validation event kind also check_level (regex/mx/smtp) is stored in the event_data
class ValidationEvent < ApplicationRecord
  enum event_type: ValidationEvent::EventType::TYPES, _suffix: true
  VALIDATION_PERIOD = ENV.fetch('email_validation_period_days', 365).to_i.days.freeze
  # Ordered from the weakest check to the strongest one: each level includes the previous ones.
  VALID_CHECK_LEVELS = %w[regex mx smtp].freeze
  VALID_EVENTS_COUNT_THRESHOLD = 5
  MX_CHECK = 3
  SMTP_CHECK = 3
  # Greylisting servers ask to come back later; RFC 5321 retries for at least 4-5 days.
  TEMPORARY_ERROR_RETRY_PERIOD = 5.days
  TEMPORARY_ERROR_MIN_RETRY_INTERVAL = 30.minutes
  TEMPORARY_ERROR_MAX_RETRY_INTERVAL = 1.day

  INVALID_EVENTS_COUNT_BY_LEVEL = {
    regex: 1,
    mx: MX_CHECK,
    smtp: SMTP_CHECK,
  }.freeze

  store_accessor :event_data, :check_level, :email

  belongs_to :validation_eventable, polymorphic: true

  scope :old_records, -> { where('created_at < ?', Time.zone.now - VALIDATION_PERIOD) }
  scope :successful, -> { where(success: true) }
  scope :failed, -> { where(success: false) }
  scope :regex, -> { where('event_data @> ?', { 'check_level': 'regex' }.to_json) }
  scope :mx, -> { where('event_data @> ?', { 'check_level': 'mx' }.to_json) }
  scope :smtp, -> { where('event_data @> ?', { 'check_level': 'smtp' }.to_json) }
  scope :by_object, ->(object) { where(validation_eventable: object) }

  def self.level_rank(check_level)
    VALID_CHECK_LEVELS.index(check_level.to_s).to_i
  end

  # Whitelisted emails and email domains (ENV) are never validated and never put into ForceDelete.
  def self.whitelisted_email?(email)
    email = email.to_s.downcase
    config = Truemail.configuration
    config.whitelisted_emails.include?(email) || config.whitelisted_domains.include?(email.split('@').last)
  end

  def self.validated_ids_by(klass)
    old_records
      .successful
      .where('validation_eventable_type = ?', klass)
      .pluck(:validation_eventable_id)
  end

  def failed?
    !success
  end

  def successful?
    success
  end

  def event_type
    @event_type ||= ValidationEvent::EventType.new(self[:event_type])
  end

  def object
    validation_eventable
  end
end
