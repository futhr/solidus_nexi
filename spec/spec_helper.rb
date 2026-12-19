# frozen_string_literal: true

ENV["RAILS_ENV"] = "test"
ENV["SOLIDUS_PREFERENCES_MASTER_KEY"] ||= "0123456789abcdef0123456789abcdef"

require "simplecov"
if ENV["CI"]
  require "simplecov-lcov"
  SimpleCov::Formatter::LcovFormatter.config.report_with_single_file = true
  SimpleCov::Formatter::LcovFormatter.config.lcov_file_name = "lcov.info"
  SimpleCov.formatter = SimpleCov::Formatter::LcovFormatter
end
SimpleCov.start("rails") do
  enable_coverage :branch
  if ENV["CI"]
    minimum_coverage line: 94, branch: 72
    minimum_coverage_by_file 80
  end
  # Templates are copied into the host app; their behavior is covered by generator specs.
  add_filter %r{/lib/generators/.*/templates/}
  add_filter %r{/lib/.*/factories.rb}
  add_filter %r{/lib/.*/version.rb}
end

require_relative "../dev/load_env"

dummy_environment = "#{__dir__}/dummy/config/environment.rb"
system("bin/rake", "extension:test_app") unless File.exist?(dummy_environment)
require dummy_environment

require "rspec/rails"
require "capybara/rspec"
require "database_cleaner/active_record"
require "ffaker"
require "spree/testing_support/authorization_helpers"
require "spree/testing_support/factory_bot"
require "spree/testing_support/preferences"
require "spree/testing_support/url_helpers"
require "webmock/rspec"

Dir["#{__dir__}/support/**/*.rb"].sort.each { |file| require file }

Spree::TestingSupport::FactoryBot.add_paths_and_load!

RSpec.configure do |config|
  unless ENV["NEXI_TEST_ENVIRONMENT"] == "1"
    config.filter_run_excluding nexi_test_environment: true
  end

  config.order = :random
  config.raise_errors_for_deprecations!
  config.filter_run_when_matching :focus unless ENV["CI"]
  config.example_status_persistence_file_path = "./spec/examples.txt"
  config.include FactoryBot::Syntax::Methods
  config.include Spree::TestingSupport::Preferences
  config.include Spree::TestingSupport::UrlHelpers
  config.before(:suite) { DatabaseCleaner[:active_record].clean_with(:truncation) }
  config.after(:suite) { Rails.autoloaders.main.eager_load }
  config.infer_spec_type_from_file_location!
  config.use_transactional_fixtures = true
  config.include ActiveJob::TestHelper

  config.before do
    ActiveJob::Base.queue_adapter = :test
    SolidusNexi.reset_configuration!
  end

  config.before(:each, :nexi_test_environment) do
    unless ENV["NEXI_CHECKOUT_ENVIRONMENT"] == "test"
      raise "Provider specs are restricted to NEXI_CHECKOUT_ENVIRONMENT=test"
    end
    SolidusNexi::DevelopmentEnvironment.validate!(public_urls: false)

    WebMock.allow_net_connect!
  end

  config.after(:each, :nexi_test_environment) do
    WebMock.disable_net_connect!(allow_localhost: true)
  end
end
