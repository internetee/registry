require 'test_helper'

class DnskeyTest < ActiveSupport::TestCase
    include EppErrors

  setup do
    @dnskey = 'AwEAAddt2AkLfYGKgiEZB5SmIF8EvrjxNMH6HtxWEA4RJ9Ao6LCWheg8'
    @domain = domains(:shop)
  end

  def test_valid_dns_key
    dns = Dnskey.new
    dns.domain_id = @domain.id
    dns.flags = 257
    dns.protocol = 3
    dns.alg = 8
    dns.public_key = @dnskey

    assert dns.save
  end

  def test_invalid_algrorithm
    dns = Dnskey.new
    dns.alg = 666
    errors = dns.validate_algorithm.options[:values]
    assert_equal errors, "Valid algorithms are: #{Dnskey::ALGORITHMS.join(', ')}"
  end

  def test_invalid_protocol
    dns = Dnskey.new
    dns.protocol = 666
    errors = dns.validate_protocol.options[:values]
    assert_equal errors, 'Valid protocols are: 3'
  end

  def test_invalid_flags
    dns = Dnskey.new
    dns.flags = 666
    errors = dns.validate_flags.options[:values]
    assert_equal errors, 'Valid flags are: 0, 256, 257'
  end

  def test_ds_digest_type_one
    Setting.ds_digest_type = 1

    dns = Dnskey.new
    dns.domain_id = @domain.id
    dns.flags = 257
    dns.protocol = 3
    dns.alg = 8
    dns.public_key = @dnskey

    assert dns.save

    assert_equal dns.ds_digest_type, 1
    assert_equal dns.ds_digest, '640D173A44D9AF2856FBE282EE64CE11A76DBB84'
  end

  def test_regenerates_ds_record_when_algorithm_changes
    key = create_key

    key.update!(alg: 13)

    assert_ds_record key, '46453', 13, 'E301A04A44956A6D6299D8C39A134EE4196242B7F7E36EEA40FE4DFB2223E73C'
  end

  def test_regenerates_ds_record_when_flags_change
    key = create_key

    key.update!(flags: 256)

    assert_ds_record key, '46447', 8, '8244C4C0F99B9447E3810A048022F864180FB3B5BA5C03193F7E0E3CC650EE86'
  end

  def test_removes_ds_record_when_key_is_no_longer_a_zone_key_and_restores_it_back
    key = create_key

    key.update!(flags: 0)
    key.reload
    assert_equal [nil] * 4, [key.ds_key_tag, key.ds_alg, key.ds_digest_type, key.ds_digest]

    key.update!(flags: 257)
    assert_ds_record key, '46448', 8, '6345998C2A48E16D1BD38DD0A60E743026D22A38E25FFCFE39B4DFDF2F0428AA'
  end

  # Ed448 example from RFC 8080, section 6
  def test_ds_record_for_two_digit_hex_algorithm
    key = Dnskey.new(
      domain: Domain.new(name: 'example.com'), flags: 257, protocol: 3, alg: 16,
      public_key: '3kgROaDjrh0H2iuixWBrc8g2EpBBLCdGzHmn+G2MpTPhpj/OiBVHHSfPodx1FYYUcJKm1MDpJtIA'
    )

    key.generate_digest
    key.generate_ds_key_tag

    assert_equal '9713', key.ds_key_tag
    assert_equal '6CCF18D5BC5D7FC2FCEB1D59D17321402F2AA8D368048DB93DD811F5CB2B19C7', key.ds_digest
  end

  def test_remove_public_key_whitespaces
    dnskey = "  AwEAAddt 2AkLfYGKgiEZ    B5SmIF8Evr jxNMH6HtxWEA4RJ9Ao6LCWheg8 \n "

    dns = Dnskey.new
    dns.domain_id = @domain.id
    dns.flags = 257
    dns.protocol = 3
    dns.alg = 8
    dns.public_key = dnskey
    dns.save

    assert_equal dns.public_key, @dnskey
  end

  private

  def create_key
    Dnskey.create!(domain: @domain, flags: 257, protocol: 3, alg: 8, public_key: @dnskey)
  end

  def assert_ds_record(key, key_tag, alg, digest)
    key.reload
    assert_equal [key_tag, alg, 2, digest], [key.ds_key_tag, key.ds_alg, key.ds_digest_type, key.ds_digest]
  end
end
