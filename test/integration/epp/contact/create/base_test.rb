require 'test_helper'

class EppContactCreateBaseTest < EppTestCase
  setup do
    adapter = ENV["shunter_default_adapter"].constantize.new
    adapter&.clear!
    @original_legal_docs_dir = ENV['legal_documents_dir']
    @test_legal_docs_dir = Dir.mktmpdir
    ENV['legal_documents_dir'] = @test_legal_docs_dir
  end

  teardown do
    ENV['legal_documents_dir'] = @original_legal_docs_dir
    FileUtils.remove_entry @test_legal_docs_dir
  end

  def test_creates_single_file_on_filesystem_for_single_legaldoc
    name = 'John Doe'
    email = 'doc@registrar.test'
    phone = '+1.2'
    doc_content = "test" * 2000 
    doc_type = "pdf"

    request_xml = <<-XML
      <?xml version="1.0" encoding="UTF-8" standalone="no"?>
      <epp xmlns="#{Xsd::Schema.filename(for_prefix: 'epp-ee', for_version: '1.0')}">
        <command>
          <create>
            <contact:create xmlns:contact="#{Xsd::Schema.filename(for_prefix: 'contact-ee', for_version: '1.1')}">
              <contact:postalInfo>
                <contact:name>#{name}</contact:name>
              </contact:postalInfo>
              <contact:voice>#{phone}</contact:voice>
              <contact:email>#{email}</contact:email>
            </contact:create>
          </create>
          <extension>
            <eis:extdata xmlns:eis="#{Xsd::Schema.filename(for_prefix: 'eis', for_version: '1.0')}">
              <eis:ident type="priv" cc="US">any</eis:ident>
              <eis:legalDocument type="#{doc_type}">#{doc_content}</eis:legalDocument>
            </eis:extdata>
          </extension>
        </command>
      </epp>
    XML

    assert_difference 'LegalDocument.count', 1 do
      mock_result = OpenStruct.new(success: true, to_h: {}, configuration: nil)
      mock_validator = OpenStruct.new(result: mock_result)
      
      Truemail.stub :validate, mock_validator do
        Rails.env.stub :test?, false do
          post epp_create_path, params: { frame: request_xml },
               headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }
        end
      end
    end

    assert_epp_response :completed_successfully

    # Check filesystem
    files = Dir[File.join(@test_legal_docs_dir, '**', '*.pdf')]
    assert_equal 1, files.count, "Expected 1 legal document file, found #{files.count}. Files: #{files}"
  end

  def test_creates_new_contact_with_required_attributes
    name = 'new'
    email = 'new@registrar.test'
    phone = '+1.2'

    request_xml = <<-XML
      <?xml version="1.0" encoding="UTF-8" standalone="no"?>
      <epp xmlns="#{Xsd::Schema.filename(for_prefix: 'epp-ee', for_version: '1.0')}">
        <command>
          <create>
            <contact:create xmlns:contact="#{Xsd::Schema.filename(for_prefix: 'contact-ee', for_version: '1.1')}">
              <contact:postalInfo>
                <contact:name>#{name}</contact:name>
              </contact:postalInfo>
              <contact:voice>#{phone}</contact:voice>
              <contact:email>#{email}</contact:email>
            </contact:create>
          </create>
          <extension>
            <eis:extdata xmlns:eis="#{Xsd::Schema.filename(for_prefix: 'eis', for_version: '1.0')}">
              <eis:ident type="priv" cc="US">any</eis:ident>
            </eis:extdata>
          </extension>
        </command>
      </epp>
    XML

    assert_difference 'Contact.count' do
      post epp_create_path, params: { frame: request_xml },
           headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }
    end

    response_xml = Nokogiri::XML(response.body)
    assert_correct_against_schema response_xml
    assert_epp_response :completed_successfully
    contact = Contact.find_by(name: name)
    assert_equal name, contact.name
    assert_equal email, contact.email
    assert_equal phone, contact.phone
    assert_not_empty contact.code
  end

  def test_responses_with_error_on_birthday
    name = 'new'
    email = 'new@registrar.test'
    phone = '+1.2'

    request_xml = <<-XML
      <?xml version="1.0" encoding="UTF-8" standalone="no"?>
      <epp xmlns="https://epp.tld.ee/schema/epp-ee-1.0.xsd">
        <command>
          <create>
            <contact:create xmlns:contact="https://epp.tld.ee/schema/contact-ee-1.1.xsd">
              <contact:postalInfo>
                <contact:name>#{name}</contact:name>
              </contact:postalInfo>
              <contact:voice>#{phone}</contact:voice>
              <contact:email>#{email}</contact:email>
            </contact:create>
          </create>
          <extension>
            <eis:extdata xmlns:eis="https://epp.tld.ee/schema/eis-1.0.xsd">
              <eis:ident type="birthday" cc="LV">31-12-2000</eis:ident>
            </eis:extdata>
          </extension>
        </command>
      </epp>
    XML


    assert_no_difference 'Contact.count' do
      post epp_create_path, params: { frame: request_xml },
          headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }
    end

    response_xml = Nokogiri::XML(response.body)
    assert_correct_against_schema response_xml
    assert_epp_response :parameter_value_syntax_error
  end

  def test_responses_with_error_on_invalid_birthday_date
    name = 'new'
    email = 'new@registrar.test'
    phone = '+1.2'
    birthday_wrong_format = '1111-22-33'
    birthday_above_valid_range = '1800-01-01'
    birthday_below_valid_range = '2050-07-09'

    request_xml = <<-XML
      <?xml version="1.0" encoding="UTF-8" standalone="no"?>
      <epp xmlns="https://epp.tld.ee/schema/epp-ee-1.0.xsd">
        <command>
          <create>
            <contact:create xmlns:contact="https://epp.tld.ee/schema/contact-ee-1.1.xsd">
              <contact:postalInfo>
                <contact:name>#{name}</contact:name>
              </contact:postalInfo>
              <contact:voice>#{phone}</contact:voice>
              <contact:email>#{email}</contact:email>
            </contact:create>
          </create>
          <extension>
            <eis:extdata xmlns:eis="https://epp.tld.ee/schema/eis-1.0.xsd">
              <eis:ident type="birthday" cc="LV">#{birthday_wrong_format}</eis:ident>
            </eis:extdata>
          </extension>
        </command>
      </epp>
    XML


    assert_no_difference 'Contact.count' do
      post epp_create_path, params: { frame: request_xml },
                            headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }
    end

    response_xml = Nokogiri::XML(response.body)
    assert_correct_against_schema response_xml
    assert_epp_response :parameter_value_syntax_error

    request_xml.sub! ">#{birthday_wrong_format}<", ">#{birthday_above_valid_range}<"
    assert_no_difference 'Contact.count' do
      post epp_create_path, params: { frame: request_xml },
                            headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }
    end

    response_xml = Nokogiri::XML(response.body)
    assert_correct_against_schema response_xml
    assert_epp_response :parameter_value_syntax_error

    request_xml.sub! ">#{birthday_above_valid_range}<", ">#{birthday_below_valid_range}<"
    assert_no_difference 'Contact.count' do
      post epp_create_path, params: { frame: request_xml },
                            headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }
    end

    response_xml = Nokogiri::XML(response.body)
    assert_correct_against_schema response_xml
    assert_epp_response :parameter_value_syntax_error
  end

  # def test_responces_error_with_email_error
  #   name = 'new'
  #   email = 'new@registrar@test'
  #   phone = '+1.2'

  #   request_xml = <<-XML
  #     <?xml version="1.0" encoding="UTF-8" standalone="no"?>
  #     <epp xmlns="#{Xsd::Schema.filename(for_prefix: 'epp-ee', for_version: '1.0')}">
  #       <command>
  #         <create>
  #           <contact:create xmlns:contact="#{Xsd::Schema.filename(for_prefix: 'contact-ee', for_version: '1.1')}">
  #             <contact:postalInfo>
  #               <contact:name>#{name}</contact:name>
  #             </contact:postalInfo>
  #             <contact:voice>#{phone}</contact:voice>
  #             <contact:email>#{email}</contact:email>
  #           </contact:create>
  #         </create>
  #         <extension>
  #           <eis:extdata xmlns:eis="#{Xsd::Schema.filename(for_prefix: 'eis', for_version: '1.0')}">
  #             <eis:ident type="priv" cc="US">any</eis:ident>
  #           </eis:extdata>
  #         </extension>
  #       </command>
  #     </epp>
  #   XML

  #   assert_no_difference 'Contact.count' do
  #     post epp_create_path, params: { frame: request_xml },
  #          headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }
  #   end

  #   response_xml = Nokogiri::XML(response.body)
  #   assert_correct_against_schema response_xml
  #   assert_epp_response :parameter_value_syntax_error
  # end

  def test_returns_error_when_org_ident_contains_country_prefix
    request_xml = <<-XML
      <?xml version="1.0" encoding="UTF-8" standalone="no"?>
      <epp xmlns="#{Xsd::Schema.filename(for_prefix: 'epp-ee', for_version: '1.0')}">
        <command>
          <create>
            <contact:create xmlns:contact="#{Xsd::Schema.filename(for_prefix: 'contact-ee', for_version: '1.1')}">
              <contact:postalInfo>
                <contact:name>Test Org</contact:name>
              </contact:postalInfo>
              <contact:voice>+372.1234567</contact:voice>
              <contact:email>org@registrar.test</contact:email>
            </contact:create>
          </create>
          <extension>
            <eis:extdata xmlns:eis="#{Xsd::Schema.filename(for_prefix: 'eis', for_version: '1.0')}">
              <eis:ident type="org" cc="EE">EE10294687</eis:ident>
            </eis:extdata>
          </extension>
        </command>
      </epp>
    XML

    assert_no_difference 'Contact.count' do
      post epp_create_path, params: { frame: request_xml },
           headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }
    end

    response_xml = Nokogiri::XML(response.body)
    assert_correct_against_schema response_xml
    assert_epp_response :parameter_value_syntax_error
  end

  def test_respects_custom_code
    name = 'new'
    code = 'custom-id'
    session = epp_sessions(:api_bestnames)

    request_xml = <<-XML
      <?xml version="1.0" encoding="UTF-8" standalone="no"?>
      <epp xmlns="#{Xsd::Schema.filename(for_prefix: 'epp-ee', for_version: '1.0')}">
        <command>
          <create>
            <contact:create xmlns:contact="#{Xsd::Schema.filename(for_prefix: 'contact-ee', for_version: '1.1')}">
              <contact:id>#{code}</contact:id>
              <contact:postalInfo>
                <contact:name>#{name}</contact:name>
              </contact:postalInfo>
              <contact:voice>+1.2</contact:voice>
              <contact:email>any@any.test</contact:email>
            </contact:create>
          </create>
          <extension>
            <eis:extdata xmlns:eis="#{Xsd::Schema.filename(for_prefix: 'eis', for_version: '1.0')}">
              <eis:ident type="priv" cc="US">any</eis:ident>
            </eis:extdata>
          </extension>
        </command>
      </epp>
    XML

    post epp_create_path, params: { frame: request_xml },
         headers: { 'HTTP_COOKIE' => "session=#{session.session_id}" }

    response_xml = Nokogiri::XML(response.body)
    assert_correct_against_schema response_xml
    contact = Contact.find_by(name: name)
    assert_equal "#{session.user.registrar.code}:#{code}".upcase, contact.code
  end

  def test_fails_when_required_attributes_are_missing
    request_xml = <<-XML
      <?xml version="1.0" encoding="UTF-8" standalone="no"?>
      <epp xmlns="#{Xsd::Schema.filename(for_prefix: 'epp-ee', for_version: '1.0')}">
        <command>
          <create>
            <contact:create xmlns:contact="#{Xsd::Schema.filename(for_prefix: 'contact-ee', for_version: '1.1')}">
              <contact:postalInfo>
                <contact:name>\s</contact:name>
              </contact:postalInfo>
              <contact:voice>+123.4</contact:voice>
              <contact:email>new@inbox.test</contact:email>
            </contact:create>
          </create>
          <extension>
            <eis:extdata xmlns:eis="#{Xsd::Schema.filename(for_prefix: 'eis', for_version: '1.0')}">
              <eis:ident type="priv" cc="US">test</eis:ident>
            </eis:extdata>
          </extension>
        </command>
      </epp>
    XML

    assert_no_difference 'Contact.count' do
      post epp_create_path, params: { frame: request_xml },
           headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }
    end
    response_xml = Nokogiri::XML(response.body)
    assert_correct_against_schema response_xml
    assert_epp_response :required_parameter_missing
  end

  def test_does_not_save_address_when_address_processing_turned_off
    name = 'new'
    email = 'new@registrar.test'
    phone = '+1.2'

    request_xml = <<-XML
      <?xml version="1.0" encoding="UTF-8" standalone="no"?>
      <epp xmlns="#{Xsd::Schema.filename(for_prefix: 'epp-ee', for_version: '1.0')}">
        <command>
          <create>
            <contact:create xmlns:contact="#{Xsd::Schema.filename(for_prefix: 'contact-ee', for_version: '1.1')}">
              <contact:postalInfo>
                <contact:name>#{name}</contact:name>
                <contact:addr>
                  <contact:street>123 Example</contact:street>
                  <contact:city>Tallinn</contact:city>
                  <contact:sp>FFF</contact:sp>
                  <contact:pc>123456</contact:pc>
                  <contact:cc>EE</contact:cc>
                </contact:addr>
              </contact:postalInfo>
              <contact:voice>#{phone}</contact:voice>
              <contact:email>#{email}</contact:email>
            </contact:create>
          </create>
          <extension>
            <eis:extdata xmlns:eis="#{Xsd::Schema.filename(for_prefix: 'eis', for_version: '1.0')}">
              <eis:ident type="priv" cc="US">123</eis:ident>
            </eis:extdata>
          </extension>
        </command>
      </epp>
    XML

    assert_difference 'Contact.count' do
      post epp_create_path, params: { frame: request_xml },
           headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }
    end

    response_xml = Nokogiri::XML(response.body)
    assert_correct_against_schema response_xml
    assert_epp_response :completed_without_address
    contact = Contact.find_by(name: name)
    assert_equal name, contact.name
    assert_equal email, contact.email
    assert_equal phone, contact.phone
    assert_not_empty contact.code
    assert_nil contact.city
    assert_nil contact.street
    assert_nil contact.zip
    assert_nil contact.country_code
    assert_nil contact.state
  end

  def test_saves_address_when_address_processing_turned_on
    Setting.address_processing = true

    name = 'new'
    email = 'new@registrar.test'
    phone = '+1.2'
    street = '123 Example'
    city = 'Tallinn'
    state = 'Harjumaa'
    zip = '123456'
    country_code = 'EE'

    request_xml = <<-XML
      <?xml version="1.0" encoding="UTF-8" standalone="no"?>
      <epp xmlns="#{Xsd::Schema.filename(for_prefix: 'epp-ee', for_version: '1.0')}">
        <command>
          <create>
            <contact:create xmlns:contact="#{Xsd::Schema.filename(for_prefix: 'contact-ee', for_version: '1.1')}">
              <contact:postalInfo>
                <contact:name>#{name}</contact:name>
                <contact:addr>
                  <contact:street>#{street}</contact:street>
                  <contact:city>#{city}</contact:city>
                  <contact:sp>#{state}</contact:sp>
                  <contact:pc>#{zip}</contact:pc>
                  <contact:cc>#{country_code}</contact:cc>
                </contact:addr>
              </contact:postalInfo>
              <contact:voice>#{phone}</contact:voice>
              <contact:email>#{email}</contact:email>
            </contact:create>
          </create>
          <extension>
            <eis:extdata xmlns:eis="#{Xsd::Schema.filename(for_prefix: 'eis', for_version: '1.0')}">
              <eis:ident type="priv" cc="US">123</eis:ident>
            </eis:extdata>
          </extension>
        </command>
      </epp>
    XML

    assert_difference 'Contact.count' do
      post epp_create_path, params: { frame: request_xml },
           headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }
    end

    response_xml = Nokogiri::XML(response.body)
    assert_correct_against_schema response_xml
    assert_epp_response :completed_successfully
    contact = Contact.find_by(name: name)
    assert_equal name, contact.name
    assert_equal email, contact.email
    assert_equal phone, contact.phone
    assert_not_empty contact.code
    assert_equal city, contact.city
    assert_equal street, contact.street
    assert_equal zip, contact.zip
    assert_equal country_code, contact.country_code
    assert_equal state, contact.state
  end

  def test_returns_valid_response_if_not_throttled
    name = 'new'
    email = 'new@registrar.test'
    phone = '+1.2'

    request_xml = <<-XML
      <?xml version="1.0" encoding="UTF-8" standalone="no"?>
      <epp xmlns="#{Xsd::Schema.filename(for_prefix: 'epp-ee', for_version: '1.0')}">
        <command>
          <create>
            <contact:create xmlns:contact="#{Xsd::Schema.filename(for_prefix: 'contact-ee', for_version: '1.1')}">
              <contact:postalInfo>
                <contact:name>#{name}</contact:name>
              </contact:postalInfo>
              <contact:voice>#{phone}</contact:voice>
              <contact:email>#{email}</contact:email>
            </contact:create>
          </create>
          <extension>
            <eis:extdata xmlns:eis="#{Xsd::Schema.filename(for_prefix: 'eis', for_version: '1.0')}">
              <eis:ident type="priv" cc="US">any</eis:ident>
            </eis:extdata>
          </extension>
        </command>
      </epp>
    XML

    post epp_create_path, params: { frame: request_xml },
         headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }

    response_xml = Nokogiri::XML(response.body)
    assert_epp_response :completed_successfully
    assert_correct_against_schema response_xml
  end

  def test_returns_command_failed_when_company_register_is_unavailable
    request_xml = <<-XML
      <?xml version="1.0" encoding="UTF-8" standalone="no"?>
      <epp xmlns="#{Xsd::Schema.filename(for_prefix: 'epp-ee', for_version: '1.0')}">
        <command>
          <create>
            <contact:create xmlns:contact="#{Xsd::Schema.filename(for_prefix: 'contact-ee', for_version: '1.1')}">
              <contact:postalInfo>
                <contact:name>new</contact:name>
              </contact:postalInfo>
              <contact:voice>+1.2</contact:voice>
              <contact:email>new@registrar.test</contact:email>
            </contact:create>
          </create>
          <extension>
            <eis:extdata xmlns:eis="#{Xsd::Schema.filename(for_prefix: 'eis', for_version: '1.0')}">
              <eis:ident type="org" cc="EE">70000313</eis:ident>
            </eis:extdata>
          </extension>
        </command>
      </epp>
    XML

    client = CompanyRegister::Client.new
    assert_no_difference 'Contact.count' do
      client.stub :simple_data, ->(**) { raise CompanyRegister::NotAvailableError } do
        CompanyRegister::Client.stub :new, client do
          post epp_create_path, params: { frame: request_xml },
               headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }
        end
      end
    end

    response_xml = Nokogiri::XML(response.body)
    assert_epp_response :command_failed
    assert_correct_against_schema response_xml
    assert_includes response.body, 'Business registry is currently unavailable, please try again later'
  end

  def test_returns_error_response_if_throttled
    ENV["shunter_default_threshold"] = '1'
    ENV["shunter_enabled"] = 'true'
    name = 'new'
    email = 'new@registrar.test'
    phone = '+1.2'

    request_xml = <<-XML
      <?xml version="1.0" encoding="UTF-8" standalone="no"?>
      <epp xmlns="#{Xsd::Schema.filename(for_prefix: 'epp-ee', for_version: '1.0')}">
        <command>
          <create>
            <contact:create xmlns:contact="#{Xsd::Schema.filename(for_prefix: 'contact-ee', for_version: '1.1')}">
              <contact:postalInfo>
                <contact:name>#{name}</contact:name>
              </contact:postalInfo>
              <contact:voice>#{phone}</contact:voice>
              <contact:email>#{email}</contact:email>
            </contact:create>
          </create>
          <extension>
            <eis:extdata xmlns:eis="#{Xsd::Schema.filename(for_prefix: 'eis', for_version: '1.0')}">
              <eis:ident type="priv" cc="US">any</eis:ident>
            </eis:extdata>
          </extension>
        </command>
      </epp>
    XML

    post epp_create_path, params: { frame: request_xml },
         headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }

    post epp_create_path, params: { frame: request_xml },
         headers: { 'HTTP_COOKIE' => 'session=api_bestnames' }

    response_xml = Nokogiri::XML(response.body)
    assert_epp_response :session_limit_exceeded_server_closing_connection
    assert_correct_against_schema response_xml
    assert response.body.include?(Shunter.default_error_message)
    ENV["shunter_default_threshold"] = '10000'
    ENV["shunter_enabled"] = 'false'
  end
end
