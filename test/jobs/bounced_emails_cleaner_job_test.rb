require 'test_helper'

class BouncedEmailsCleanerJobTest < ActiveJob::TestCase
  def test_removes_orphaned_emails_once_and_keeps_emails_in_use
    orphan = bounced_mail_addresses(:one)
    orphan.dup.save!
    in_use = orphan.dup
    in_use.update!(email: contacts(:jane).email)
    ses_emails = []

    BouncedMailAddress.stub(:remove_aws_suppression, ->(email) { ses_emails << email; :removed }) do
      BouncedEmailsCleanerJob.perform_now
    end

    assert_empty BouncedMailAddress.where(email: orphan.email)
    assert BouncedMailAddress.exists?(id: in_use.id)
    assert_equal [orphan.email], ses_emails
    assert_equal ['BouncedEmailsCleanerJob: email not used by any contact'],
                 BouncedMailAddress::Log.where(email: orphan.email, event: 'removed').distinct.pluck(:actor)
  end
end
