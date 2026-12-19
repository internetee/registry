require 'optparse'
require 'rake_option_parser_boilerplate'
require 'syslog/logger'
require 'active_record'

namespace :verify_email do
  # bundle exec rake verify_email:check_all -- --check_level=mx
  # bundle exec rake verify_email:check_all -- -dshop.test -cmx
  # Custom list, 10 emails every 10 minutes not to flood mail servers:
  # bundle exec rake verify_email:check_all -- --emails=a@shop.test,b@shop.test --check_level=smtp --batch_size=10 --batch_interval=10
  desc 'Starts verifying email jobs with optional email list, check level and batches'
  task check_all: :environment do
    options = {
      domain_name: nil,
      emails: nil,
      check_level: 'mx',
      batch_size: nil,
      batch_interval: 10,
    }
    banner = 'Usage: rake verify_email:check_all -- [options]'
    options = RakeOptionParserBoilerplate.process_args(options: options,
                                                       banner: banner,
                                                       hash: opts_hash)

    ValidationEvent.old_records.destroy_all
    email_contacts = prepare_contacts(options)
    enqueue_email_verification(email_contacts, options)
  end
end

def enqueue_email_verification(email_contacts, options)
  email_contacts.each_with_index do |email, index|
    VerifyEmailsJob.set(wait: batch_delay(index, options))
                   .perform_later(email: email, check_level: options[:check_level])
  end
end

# Batch N starts N * batch_interval minutes after the first one; no batches run everything at once.
def batch_delay(index, options)
  return 0 unless options[:batch_size].to_i.positive?

  (index / options[:batch_size]) * options[:batch_interval].minutes
end

def prepare_contacts(options)
  if options[:emails].present?
    options[:emails].map(&:strip).reject(&:empty?).uniq
  elsif options[:domain_name].present?
    contacts_by_domain(options[:domain_name])
  else
    unvalidated_and_failed_contacts_emails
  end
end

def unvalidated_and_failed_contacts_emails
  time = Time.zone.now - ValidationEvent::VALIDATION_PERIOD
  validation_events_ids = ValidationEvent.where('created_at >= ?', time)
                                         .distinct.pluck(:validation_eventable_id)
  unvalidated_contacts_emails = Contact.where.not(id: validation_events_ids).pluck(:email)
  (unvalidated_contacts_emails + failed_contacts_emails).uniq
end

def failed_contacts_emails(emails: [])
  failed_validations_ids = ValidationEvent.failed.distinct.pluck(:validation_eventable_id)

  Contact.where(id: failed_validations_ids).find_each(batch_size: 10_000) do |contact|
    emails << contact.email
  end

  emails.uniq
end

def contacts_by_domain(domain_name)
  domain = ::Domain.find_by(name: domain_name)
  return unless domain

  domain.contacts.pluck(:email).uniq
end

def opts_hash
  {
    domain_name: ['-d [DOMAIN_NAME]', '--domain_name [DOMAIN_NAME]', String],
    emails: ['-e [EMAILS]', '--emails [EMAILS]', Array],
    check_level: ['-c [CHECK_LEVEL]', '--check_level [CHECK_LEVEL]', String],
    batch_size: ['-b [BATCH_SIZE]', '--batch_size [BATCH_SIZE]', Integer],
    batch_interval: ['-i [MINUTES]', '--batch_interval [MINUTES]', Integer],
  }
end
