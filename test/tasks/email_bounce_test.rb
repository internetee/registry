require 'test_helper'

class EmailBounceTaskTest < ActiveSupport::TestCase
  def test_remove_deletes_all_records_for_email
    bounce = bounced_mail_addresses(:one)
    bounce.dup.save!

    output, = capture_io do
      BouncedMailAddress.stub(:remove_aws_suppression, :removed) { run_remove(bounce.email) }
    end

    assert_equal "Removed 2 bounce record(s).\nAWS SES suppression removed or already absent.\n", output
    assert_empty BouncedMailAddress.where(email: bounce.email)
    assert_equal ['rake email_bounce:remove'],
                 BouncedMailAddress::Log.where(email: bounce.email).where.not(event: 'added').distinct.pluck(:actor)
  end

  def test_remove_reports_unknown_email
    output, = capture_io do
      BouncedMailAddress.stub(:remove_aws_suppression, :not_configured) { run_remove('unknown@example.test') }
    end

    assert_equal "No bounce records found.\nAWS SES is not configured; suppression was not checked.\n", output
  end

  def test_remove_requires_an_email
    _output, error = capture_io { assert_raises(SystemExit) { run_remove(nil) } }

    assert_match 'Provide an email address.', error
  end

  def test_remove_aborts_on_ses_failure_after_removing_records
    bounce = bounced_mail_addresses(:one)
    output, error = capture_io do
      BouncedMailAddress.stub(:remove_aws_suppression, :failed) do
        exception = assert_raises(SystemExit) { run_remove(bounce.email) }
        assert_not_equal 0, exception.status
      end
    end

    assert_match 'Removed 1 bounce record(s).', output
    assert_match 'AWS SES suppression removal failed', error
    assert_empty BouncedMailAddress.where(email: bounce.email)
  end

  private

  def run_remove(email)
    task = Rake::Task['email_bounce:remove']
    task.execute(Rake::TaskArguments.new([:email], [email]))
  end
end
