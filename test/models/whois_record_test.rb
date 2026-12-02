require 'test_helper'

class WhoisRecordTest < ActiveSupport::TestCase
  fixtures 'whois_records'

  def setup
    super

    @domain = domains(:shop)
    # Assigned by id, otherwise saving @domain would insert a second record of the domain
    @record = WhoisRecord.new(domain_id: @domain.id)
    @record.populate
  end

  def test_generated_json_has_expected_values
    expected_disclaimer_text = SettingEntry.find_by(code: 'registry_whois_disclaimer').retrieve

    expected_partial_hash = {
      disclaimer: expected_disclaimer_text,
      name: 'shop.test',
      expire: '2010-07-05',
      dnssec_keys: [],
    }

    expected_partial_hash.each do |key, value|
      assert_equal(value, @record.generated_json[key])
    end

    ['ns1.bestnames.test', 'ns2.bestnames.test'].each do |item|
      assert(@record.generated_json[:nameservers].include?(item))
    end
  end

  def test_generated_json_has_empty_dnssec_ds_for_unsigned_domain
    assert_equal [], @record.generated_json[:dnssec_ds]
  end

  def test_generated_json_has_dnssec_ds_for_signed_domain
    key = dnskeys(:one)
    key.update_columns(domain_id: @domain.id)
    record = WhoisRecord.new(domain: @domain.reload)

    expected = [{ 'key_tag' => key.ds_key_tag.to_i, 'algorithm' => key.ds_alg,
                  'digest_type' => key.ds_digest_type, 'digest' => key.ds_digest }]
    assert_equal expected, record.generate_json[:dnssec_ds]
    assert_equal [2371, 13, 2, '39456058862EA09DD96992ED2BDAFAEDE8C7E949589E3DA903A46F4F9CD373EA'],
                 expected.first.values
  end

  def test_whois_record_has_no_disclaimer_if_Setting_is_blank
    Setting.stubs(:registry_whois_disclaimer, '') do
      refute(@record.json['disclaimer'])
    end
  end

  def test_generates_json_with_registrant
    contact = contacts(:john)
    contact.update!(name: 'John', kind: 'priv', email: 'john@shop.test',
                    updated_at: Time.zone.parse('2010-07-05'),
                    disclosed_attributes: %w[name])

    domain = domains(:shop)
    domain.update!(registrant: contact.becomes(Registrant))

    whois_record = whois_records(:shop)
    whois_record.update!(json: {})

    generated_json = whois_record.generate_json
    assert_equal 'John', generated_json[:registrant]
    assert_equal 'priv', generated_json[:registrant_kind]
    assert_equal 'john@shop.test', generated_json[:email]
    assert_equal '2010-07-05T00:00:00+03:00', generated_json[:registrant_changed]
    assert_equal %w[name], generated_json[:registrant_disclosed_attributes]
  end

  def test_generates_json_with_admin_contacts
    contact = contacts(:john)
    contact.update!(name: 'John', email: 'john@shop.test',
                    updated_at: Time.zone.parse('2010-07-05'),
                    disclosed_attributes: %w[name])

    domain = domains(:shop)
    domain.admin_contacts = [contact]

    whois_record = whois_records(:shop)
    whois_record.update!(json: {})

    admin_contact_json = whois_record.generate_json[:admin_contacts].first
    assert_equal 'John', admin_contact_json[:name]
    assert_equal 'john@shop.test', admin_contact_json[:email]
    assert_equal '2010-07-05T00:00:00+03:00', admin_contact_json[:changed]
    assert_equal %w[name], admin_contact_json[:disclosed_attributes]
  end

  def test_generates_json_with_tech_contacts
    contact = contacts(:john)
    contact.update!(name: 'John', email: 'john@shop.test',
                    updated_at: Time.zone.parse('2010-07-05'),
                    disclosed_attributes: %w[name])

    domain = domains(:shop)
    domain.tech_contacts = [contact]

    whois_record = whois_records(:shop)
    whois_record.update!(json: {})

    tech_contact_json = whois_record.generate_json[:tech_contacts].first
    assert_equal 'John', tech_contact_json[:name]
    assert_equal 'john@shop.test', tech_contact_json[:email]
    assert_equal '2010-07-05T00:00:00+03:00', tech_contact_json[:changed]
    assert_equal %w[name], tech_contact_json[:disclosed_attributes]
  end

  def test_generates_json_with_registrant_system_disclosed_attributes
    registrant = domains(:shop).registrant
    registrant.update!(system_disclosed_attributes: %w[phone])

    whois_record = whois_records(:shop)
    whois_record.update!(json: {})

    generated_json = whois_record.generate_json
    assert_equal %w[phone], generated_json[:registrant_system_disclosed_attributes]
  end

  def test_generates_json_with_empty_system_disclosed_attributes
    generated_json = @record.generate_json
    assert_equal [], generated_json[:registrant_system_disclosed_attributes]
  end

  def test_generates_json_with_registrar_email_and_address
    generated_json = @record.generate_json

    assert_equal 'info@bestnames.test', generated_json[:registrar_email]
    assert_equal 'Main Street 1, NY', generated_json[:registrar_address]
  end

  def test_generates_json_with_nameserver_records
    generated_json = @record.generate_json
    nameserver_records = generated_json[:nameserver_records]

    assert_equal generated_json[:nameservers],
                 nameserver_records.map { |record| record[:hostname] }

    ns1 = nameserver_records.detect { |record| record[:hostname] == 'ns1.bestnames.test' }
    assert_equal %w[192.0.2.1], ns1[:ipv4]
    assert_equal %w[2001:db8::1], ns1[:ipv6]
  end

  def test_generates_json_with_org_contact_kind_and_reg_no
    org_contact = contacts(:acme_ltd)
    domain = domains(:shop)
    domain.admin_contacts = [org_contact]
    domain.tech_contacts = [org_contact]

    whois_record = whois_records(:shop)
    whois_record.update!(json: {})

    admin_contact_json = whois_record.generate_json[:admin_contacts].first
    assert_equal 'org', admin_contact_json[:kind]
    assert_equal org_contact.ident, admin_contact_json[:reg_no]
    assert_equal org_contact.ident_country_code, admin_contact_json[:ident_country_code]
  end

  def test_generates_json_with_priv_contact_kind_and_no_reg_no
    priv_contact = contacts(:john)
    domain = domains(:shop)
    domain.admin_contacts = [priv_contact]

    whois_record = whois_records(:shop)
    whois_record.update!(json: {})

    admin_contact_json = whois_record.generate_json[:admin_contacts].first
    assert_equal 'priv', admin_contact_json[:kind]
    refute admin_contact_json.key?(:reg_no)
    refute admin_contact_json.key?(:ident_country_code)
  end
end
