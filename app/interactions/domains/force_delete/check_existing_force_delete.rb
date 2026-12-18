module Domains
  module ForceDelete
    class CheckExistingForceDelete < Base
      def execute
        return unless domain.force_delete_scheduled?
        return if fast_track_replaces_soft_force_delete?

        message = 'Force delete procedure is already scheduled; only fast-track force delete with an earlier deletion date can replace a soft one'
        errors.add(:domain, message)
      end

      private

      def fast_track_replaces_soft_force_delete?
        type == :fast_track &&
          domain.force_delete_type.to_s == 'soft' &&
          fast_track_force_delete_date.to_date < domain.purge_date.to_date
      end
    end
  end
end
