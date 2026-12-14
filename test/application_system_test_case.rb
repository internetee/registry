require 'test_helper'

require 'database_cleaner'
require 'selenium/webdriver'
require 'capybara/selenium/driver'
require 'capybara/selenium/nodes/chrome_node'

module CapybaraRetryDetachedChromeNode
  MESSAGE = 'Node with given id does not belong to the document'

  protected

  def catch_error?(error, errors = nil)
    super || (
      error.is_a?(::Selenium::WebDriver::Error::UnknownError) &&
        error.message.include?(MESSAGE)
    )
  end
end

module CapybaraHideDetachedChromeNode
  def visible?
    super
  rescue ::Selenium::WebDriver::Error::UnknownError => e
    raise unless e.message.include?(CapybaraRetryDetachedChromeNode::MESSAGE)
    false
  end
end

Capybara::Node::Base.prepend(CapybaraRetryDetachedChromeNode)
Capybara::Selenium::ChromeNode.prepend(CapybaraHideDetachedChromeNode)

module ChromeResetWithoutWildcard
  private

  def execute_cdp(cmd, params = {})
    return super unless cmd == 'Storage.clearDataForOrigin' && params[:origin] == '*'

    super('Network.clearBrowserCookies')
    return unless params[:storageTypes].to_s.include?('local_storage')

    origin = Capybara.current_session.server&.base_url
    super(cmd, origin: origin, storageTypes: 'local_storage') if origin
  end
end
Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeResetWithoutWildcard)

class ApplicationSystemTestCase < ActionDispatch::IntegrationTest
  include Capybara::DSL
  include Capybara::Minitest::Assertions
  include AbstractController::Translation
  include Devise::Test::IntegrationHelpers

  teardown do
    WebMock.reset!
    Capybara.reset_sessions!
  ensure
    Capybara.use_default_driver
  end
end

class JavaScriptApplicationSystemTestCase < ApplicationSystemTestCase
  self.use_transactional_tests = false
  DatabaseCleaner.strategy = :truncation

  Capybara.register_driver(:chrome) do |app|
    options = ::Selenium::WebDriver::Chrome::Options.new

    options.add_argument('--headless')
    options.add_argument('--no-sandbox')
    options.add_argument('--disable-dev-shm-usage')
    options.add_argument('--window-size=1400,1400')

    Capybara::Selenium::Driver.new(app, browser: :chrome, options: options)
  end

  Capybara.server = :puma, { Silent: true }

  # Webdrivers::Chromedriver.required_version = '114.0.5735.90'

  def setup
    DatabaseCleaner.start
    super

    Capybara.current_driver = :chrome
  end

  def teardown
    super

    DatabaseCleaner.clean
  end
end
