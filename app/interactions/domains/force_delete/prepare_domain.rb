module Domains
  module ForceDelete
    class PrepareDomain < Base
      STATUSES_TO_SET = [DomainStatus::FORCE_DELETE,
                         DomainStatus::SERVER_RENEW_PROHIBITED,
                         DomainStatus::SERVER_TRANSFER_PROHIBITED].freeze

      def execute
        if domain.force_delete_scheduled?
          prepare_replacement
        else
          domain.force_delete_domain_statuses_history = domain.statuses
        end

        domain.statuses |= STATUSES_TO_SET
        domain.skip_whois_record_update = true
      end

      private

      def prepare_replacement
        domain.force_delete_data = (domain.force_delete_data || {}).except(
          'template_name', 'contact_notification_sent_date'
        )
        domain.status_notes[DomainStatus::FORCE_DELETE] = nil
      end
    end
  end
end
