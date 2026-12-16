class BouncedEmailsCleanerJob < ApplicationJob
  queue_as :default

  def perform
    BouncedMailAddress::Audit.set(actor: 'BouncedEmailsCleanerJob: email not used by any contact') do
      BouncedMailAddress.distinct.pluck(:email).each do |email|
        next if Contact.exists?(email: email)

        count, ses_status = BouncedMailAddress.remove(email)
        logger.info "#{count} bounce record(s) for #{email.inspect} ARE DELETED! SES: #{ses_status}"
      end
    end
  end

  private

  def logger
    @logger ||= Rails.logger
  end
end
