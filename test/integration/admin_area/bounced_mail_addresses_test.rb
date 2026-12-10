require 'test_helper'

class AdminAreaBouncedMailAddressesIntegrationTest < ApplicationIntegrationTest
  setup do
    @bounced_mail = bounced_mail_addresses(:one)
    sign_in users(:admin)
  end

  def test_index_returns_success
    get admin_bounced_mail_addresses_path

    assert_response :success
    assert_match @bounced_mail.email, response.body
  end

  def test_show_returns_success
    get admin_bounced_mail_address_path(@bounced_mail)

    assert_response :success
    assert_match @bounced_mail.message_id, response.body
  end

  def test_destroy_deletes_bounced_mail_address
    duplicate = @bounced_mail.dup
    duplicate.save!
    BouncedMailAddress.stub(:remove_aws_suppression, :removed) do
      assert_difference('BouncedMailAddress.count', -2) do
        delete admin_bounced_mail_address_path(@bounced_mail)
      end
    end

    assert_redirected_to admin_bounced_mail_addresses_path
    assert_match 'Removed 2 bounce record(s)', flash[:notice]
    assert_raises(ActiveRecord::RecordNotFound) { duplicate.reload }
    assert_raises(ActiveRecord::RecordNotFound) { @bounced_mail.reload }
  end

  def test_destroy_alerts_when_ses_removal_fails
    BouncedMailAddress.stub(:remove_aws_suppression, :failed) do
      delete admin_bounced_mail_address_path(@bounced_mail)
    end

    assert_redirected_to admin_bounced_mail_addresses_path
    assert_match 'Removed 1 bounce record(s)', flash[:notice]
    assert_match 'AWS SES suppression removal failed', flash[:alert]
    assert_match 'rake email_bounce:remove', flash[:alert]
    assert_raises(ActiveRecord::RecordNotFound) { @bounced_mail.reload }
  end
end
