module Domains
  module ForceDelete
    class Base < ActiveInteraction::Base
      object :domain,
             class: Domain,
             description: 'Domain to set ForceDelete on'
      symbol :type,
             default: :fast_track,
             description: 'Force delete type, might be :fast_track or :soft'
      boolean :notify_by_email,
              default: false,
              description: 'Do we need to send email notification'
      string  :reason,
              default: nil,
              description: 'Which mail template to use explicitly'
      string  :email,
              default: nil,
              description: 'Possible invalid email to notify on'
      string  :notes,
              default: nil,
              description: 'Notes to add reason to the force delete'

      validates :type, inclusion: { in: %i[fast_track soft] }

      private

      def fast_track_force_delete_date
        Time.zone.today + expire_warning_period_days + redemption_grace_period_days
      end

      def fast_track_force_delete_start
        Time.zone.today + 1.day
      end

      def redemption_grace_period_days
        Setting.redemption_grace_period.days + 1.day
      end

      def expire_warning_period_days
        Setting.expire_warning_period.days
      end
    end
  end
end
