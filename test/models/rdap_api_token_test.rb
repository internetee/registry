require 'test_helper'

class RdapApiTokenTest < ActiveSupport::TestCase
  def test_valid_fixture
    assert rdap_api_tokens(:session_active).valid?
  end

  def test_requires_token_hash_subject_class_and_timestamps
    token = RdapApiToken.new
    assert_not token.valid?
    assert token.errors.key?(:token_hash)
    assert token.errors.key?(:subject)
    assert token.errors.key?(:token_class)
    assert token.errors.key?(:issued_at)
    assert token.errors.key?(:expires_at)
  end

  def test_token_class_inclusion
    token = build_token(token_class: 'admin')
    assert_not token.valid?
    assert token.errors.key?(:token_class)
  end

  def test_token_hash_uniqueness
    dup = build_token(token_hash: rdap_api_tokens(:session_active).token_hash)
    assert_not dup.valid?
    assert dup.errors.key?(:token_hash)
  end

  def test_active_by_hash_returns_active
    token = rdap_api_tokens(:session_active)
    assert_equal token, RdapApiToken.active_by_hash(token.token_hash).first
  end

  def test_active_by_hash_excludes_revoked
    assert_nil RdapApiToken.active_by_hash(rdap_api_tokens(:revoked).token_hash).first
  end

  def test_active_by_hash_excludes_expired
    assert_nil RdapApiToken.active_by_hash(rdap_api_tokens(:expired).token_hash).first
  end

  def test_active_by_hash_unknown_is_nil
    assert_nil RdapApiToken.active_by_hash('no-such-digest').first
  end

  def test_for_subject_scope
    subjects = RdapApiToken.for_subject('EE38001085718').pluck(:subject).uniq
    assert_equal %w[EE38001085718], subjects
  end

  def test_revoke_is_idempotent_and_preserves_time
    token = rdap_api_tokens(:session_active)
    token.revoke!
    first_time = token.reload.revoked_at
    assert_not_nil first_time

    token.revoke!
    assert_equal first_time, token.reload.revoked_at
  end

  def test_touch_last_used_does_not_change_expiry
    token = rdap_api_tokens(:session_active)
    original_expiry = token.expires_at
    token.touch_last_used!
    token.reload
    assert_not_nil token.last_used_at
    assert_equal original_expiry.to_i, token.expires_at.to_i
  end

  def test_save_with_cap_refuses_sixth_active_machine_token
    create_machine_tokens('EE38001085718', 4) # + machine_active fixture = 5

    token = build_token(token_hash: 'digest-sixth', token_class: 'machine')
    assert_raises(RdapApiToken::TokenLimitReached) { token.save_with_cap }
    assert_not token.persisted?
  end

  def test_save_with_cap_never_refuses_session_tokens
    create_machine_tokens('EE38001085718', 4)

    assert build_token(token_hash: 'digest-session-new').save_with_cap
  end

  def test_save_with_cap_ignores_revoked_and_expired_machine_tokens
    create_machine_tokens('EE38001085718', 3)
    create_machine_tokens('EE38001085718', 1, prefix: 'revoked', revoked_at: 1.hour.ago)
    create_machine_tokens('EE38001085718', 1, prefix: 'expired', expires_at: 1.hour.ago)

    assert build_token(token_hash: 'digest-fifth', token_class: 'machine').save_with_cap
  end

  def test_save_with_cap_is_per_subject
    create_machine_tokens('EE38001085718', 4)

    assert build_token(token_hash: 'digest-other', subject: 'EE10001001000', token_class: 'machine').save_with_cap
  end

  def test_save_with_cap_returns_false_on_invalid_token
    assert_not build_token(token_class: 'root').save_with_cap
  end

  private

  def create_machine_tokens(subject, count, prefix: 'cap', **attrs)
    count.times do |i|
      build_token(token_hash: "digest-#{prefix}-#{subject}-#{i}", subject: subject,
                  token_class: 'machine', **attrs).save!
    end
  end

  def build_token(overrides = {})
    RdapApiToken.new({
      token_hash: 'digest-new',
      subject: 'EE38001085718',
      token_class: 'session',
      issued_at: Time.zone.now,
      expires_at: 8.hours.from_now,
    }.merge(overrides))
  end
end

# Real concurrency: committed rows and one DB connection per thread, so the
# advisory lock is what keeps racing creates under the cap.
class RdapApiTokenCapConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  SUBJECT = 'EE00000CAPRACE'.freeze

  def teardown
    RdapApiToken.where(subject: SUBJECT).delete_all
    super
  end

  def test_concurrent_machine_creates_never_exceed_cap
    3.times { |i| new_machine_token("race-seed-#{i}").save! }

    results = Array.new(4) do |i|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          new_machine_token("race-#{i}").save_with_cap
        rescue RdapApiToken::TokenLimitReached
          :limit
        end
      end
    end.map(&:value)

    assert_equal 2, results.count(true)
    assert_equal 2, results.count(:limit)
    assert_equal RdapApiToken::MAX_ACTIVE_MACHINE_TOKENS,
                 RdapApiToken.for_subject(SUBJECT).where(token_class: 'machine').active.count
  end

  private

  def new_machine_token(hash)
    RdapApiToken.new(token_hash: "digest-#{hash}", subject: SUBJECT, token_class: 'machine',
                     issued_at: Time.zone.now, expires_at: 1.day.from_now)
  end
end
