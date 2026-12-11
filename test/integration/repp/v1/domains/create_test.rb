require 'test_helper'

class ReppV1DomainsCreateTest < ActionDispatch::IntegrationTest
  def setup
    @user = users(:api_bestnames)
    @domain = domains(:shop)
    token = Base64.encode64("#{@user.username}:#{@user.plain_text_password}")
    token = "Basic #{token}"

    @auth_headers = { 'Authorization' => token }
    
    # Mock DNSValidator to return success by default
    # Individual tests can override this if they need to test DNS validation
    @original_validate = DNSValidator.method(:validate)
    DNSValidator.define_singleton_method(:validate) { |**args| { errors: [] } }
  end
  
  def teardown
    # Restore original validate method
    DNSValidator.define_singleton_method(:validate, @original_validate)
  end

  def test_creates_new_domain_successfully
    @auth_headers['Content-Type'] = 'application/json'
    contact = contacts(:john)

    payload = {
      domain: {
        name: 'domeener.test',
        registrant: contact.code,
        period: 1,
        period_unit: 'y'
      }
    }

    post "/repp/v1/domains", headers: @auth_headers, params: payload.to_json
    json = JSON.parse(response.body, symbolize_names: true)
    assert_response :ok
    assert_equal 1000, json[:code]
    assert_equal 'Command completed successfully', json[:message]

    assert @user.registrar.domains.find_by(name: 'domeener.test').present?
  end

  def test_validates_price_on_domain_create
    @auth_headers['Content-Type'] = 'application/json'
    contact = contacts(:john)

    payload = {
      domain: {
        name: 'domeener.test',
        registrant: contact.code,
        period: 3,
        period_unit: 'y'
      }
    }

    post "/repp/v1/domains", headers: @auth_headers, params: payload.to_json
    json = JSON.parse(response.body, symbolize_names: true)
    assert_response :bad_request
    assert_equal 2104, json[:code]
    assert_equal 'Active price missing for this operation!', json[:message]

    refute @user.registrar.domains.find_by(name: 'domeener.test').present?
  end

  def test_creates_domain_with_predefined_nameservers
    @auth_headers['Content-Type'] = 'application/json'
    contact = contacts(:john)

    payload = {
      domain: {
        name: 'domeener.test',
        registrant: contact.code,
        period: 1,
        period_unit: 'y',
        nameservers_attributes: [
          { hostname: 'ns1.domeener.ee' },
          { hostname: 'ns2.domeener.ee' }
        ]
      }
    }

    post "/repp/v1/domains", headers: @auth_headers, params: payload.to_json
    json = JSON.parse(response.body, symbolize_names: true)
    assert_response :ok
    assert_equal 1000, json[:code]
    assert_equal 'Command completed successfully', json[:message]

    domain = @user.registrar.domains.find_by(name: 'domeener.test')
    assert domain.present?
    assert_empty ['ns1.domeener.ee', 'ns2.domeener.ee'] - domain.nameservers.collect(&:hostname)
  end

  def test_creates_domain_with_custom_contacts
    @auth_headers['Content-Type'] = 'application/json'
    contact = contacts(:john)
    admin_contact = contacts(:william)
    tech_contact = contacts(:jane)

    payload = {
      domain: {
        name: 'domeener.test',
        registrant: contact.code,
        period: 1,
        period_unit: 'y',
        admin_contacts: [ admin_contact.code ],
        tech_contacts: [ tech_contact.code ],
      }
    }

    post "/repp/v1/domains", headers: @auth_headers, params: payload.to_json
    json = JSON.parse(response.body, symbolize_names: true)
    assert_response :ok
    assert_equal 1000, json[:code]
    assert_equal 'Command completed successfully', json[:message]

    domain = @user.registrar.domains.find_by(name: 'domeener.test')
    assert domain.present?
    assert_equal tech_contact, domain.tech_domain_contacts.first.contact
    assert_equal admin_contact, domain.admin_domain_contacts.first.contact
  end

  def test_registers_reserved_domain_with_reserved_password
    @auth_headers['Content-Type'] = 'application/json'
    contact = contacts(:john)
    reserved_domain = reserved_domains(:one)
    registration_code = reserved_domain.registration_code

    payload = {
      domain: {
        name: reserved_domain.name,
        registrant: contact.code,
        period: 1,
        period_unit: 'y',
        reserved_pw: registration_code
      }
    }

    assert_difference 'Domain.count' do
      post "/repp/v1/domains", headers: @auth_headers, params: payload.to_json
    end
    json = JSON.parse(response.body, symbolize_names: true)
    assert_response :ok
    assert_equal 1000, json[:code]
    assert_equal 'Command completed successfully', json[:message]

    assert @user.registrar.domains.find_by(name: reserved_domain.name).present?

    reserved_domain.reload
    assert_not_equal registration_code, reserved_domain.registration_code

    version = Version::ReservedDomainVersion.where(item_id: reserved_domain.id).order(:id).last
    assert_equal 'update', version.event
    assert_equal 'registrar', version.source
    assert_equal 'domain_registered', version.reason
    assert_equal @user.registrar.id, version.registrar_id
    assert_equal reserved_domain.name, version.domain_name
  end

  def test_creates_new_domain_with_desired_transfer_code
    @auth_headers['Content-Type'] = 'application/json'
    contact = contacts(:john)

    payload = {
      domain: {
        name: 'domeener.test',
        registrant: contact.code,
        transfer_code: 'ABADIATS',
        period: 1,
        period_unit: 'y'
      }
    }

    post "/repp/v1/domains", headers: @auth_headers, params: payload.to_json
    json = JSON.parse(response.body, symbolize_names: true)
    assert_response :ok
    assert_equal 1000, json[:code]
    assert_equal 'Command completed successfully', json[:message]

    assert @user.registrar.domains.find_by(name: 'domeener.test').present?
    assert_equal 'ABADIATS', @user.registrar.domains.find_by(name: 'domeener.test').transfer_code
  end

  def test_creates_domain_with_nameservers_validates_dns
    ENV['DNS_VALIDATION_ENABLED'] = 'true'
    
    @auth_headers['Content-Type'] = 'application/json'
    contact = contacts(:john)

    # Mock successful DNS validation
    DNSValidator.stub :validate, { errors: [] } do
      payload = {
      domain: {
        name: 'domeener.test',
        registrant: contact.code,
        period: 1,
        period_unit: 'y',
        nameservers_attributes: [
          { hostname: 'ns1.example.com' },
          { hostname: 'ns2.example.com' }
        ]
      }
    }

    post "/repp/v1/domains", headers: @auth_headers, params: payload.to_json
    json = JSON.parse(response.body, symbolize_names: true)
    assert_response :ok
    assert_equal 1000, json[:code]
    assert_equal 'Command completed successfully', json[:message]

      domain = @user.registrar.domains.find_by(name: 'domeener.test')
      assert domain.present?
      assert_equal 2, domain.nameservers.count
    end
  ensure
    ENV.delete('DNS_VALIDATION_ENABLED')
  end

  def test_fails_to_create_domain_with_invalid_nameservers
    ENV['DNS_VALIDATION_ENABLED'] = 'true'
    
    @auth_headers['Content-Type'] = 'application/json'
    contact = contacts(:john)

    # Mock DNS validation failure
    DNSValidator.stub :validate, { errors: ['Nameserver ns1.example.com is not authoritative for domain'] } do
      payload = {
        domain: {
          name: 'domeener.test',
          registrant: contact.code,
          period: 1,
          period_unit: 'y',
          nameservers_attributes: [
            { hostname: 'ns1.example.com' },
            { hostname: 'ns2.example.com' }
          ]
        }
      }

      post "/repp/v1/domains", headers: @auth_headers, params: payload.to_json
      json = JSON.parse(response.body, symbolize_names: true)
      assert_response :bad_request
      assert_equal 2306, json[:code]
      assert json[:message].include?('Nameserver ns1.example.com is not authoritative')

      refute @user.registrar.domains.find_by(name: 'domeener.test').present?
    end
  ensure
    ENV.delete('DNS_VALIDATION_ENABLED')
  end

  def test_creates_domain_with_dnssec_validates_dnskey
    ENV['DNS_VALIDATION_ENABLED'] = 'true'
    
    @auth_headers['Content-Type'] = 'application/json'
    contact = contacts(:john)

    # Mock successful DNSSEC validation
    DNSValidator.stub :validate, { errors: [] } do
      payload = {
        domain: {
          name: 'domeener.test',
          registrant: contact.code,
          period: 1,
          period_unit: 'y',
          dnskeys_attributes: [
            {
              flags: '257',
              protocol: '3',
              alg: '8',
              public_key: 'AwEAAddt2AkLfYGKgiEZB5SmIF8EvrjxNMH6HtxWEA4RJ9Ao6LCWheg8'
            }
          ]
        }
      }

      post "/repp/v1/domains", headers: @auth_headers, params: payload.to_json
      json = JSON.parse(response.body, symbolize_names: true)
      assert_response :ok
      assert_equal 1000, json[:code]
      assert_equal 'Command completed successfully', json[:message]

      domain = @user.registrar.domains.find_by(name: 'domeener.test')
      assert domain.present?
      assert_equal 1, domain.dnskeys.count
    end
  ensure
    ENV.delete('DNS_VALIDATION_ENABLED')
  end

  def test_fails_to_create_domain_with_invalid_dnskey
    ENV['DNS_VALIDATION_ENABLED'] = 'true'
    
    @auth_headers['Content-Type'] = 'application/json'
    contact = contacts(:john)

    # Mock DNSSEC validation failure
    DNSValidator.stub :validate, { errors: ['DNSKEY record not found in DNS'] } do
      payload = {
        domain: {
          name: 'domeener.test',
          registrant: contact.code,
          period: 1,
          period_unit: 'y',
          dnskeys_attributes: [
            {
              flags: '257',
              protocol: '3',
              alg: '8',
              public_key: 'AwEAAddt2AkLfYGKgiEZB5SmIF8EvrjxNMH6HtxWEA4RJ9Ao6LCWheg8'
            }
          ]
        }
      }

      post "/repp/v1/domains", headers: @auth_headers, params: payload.to_json
      json = JSON.parse(response.body, symbolize_names: true)
      assert_response :bad_request
      assert_equal 2306, json[:code]
      assert json[:message].include?('DNSKEY record not found')

      refute @user.registrar.domains.find_by(name: 'domeener.test').present?
    end
  ensure
    ENV.delete('DNS_VALIDATION_ENABLED')
  end
end
