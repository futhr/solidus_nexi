# frozen_string_literal: true

require_relative "dev/load_env"
require "bundler/gem_tasks"
require "rake/clean"
require "rspec/core/rake_task"
require "spree/testing_support/extension_rake"

ENV["DUMMY_PATH"] = File.expand_path(ENV.fetch("DUMMY_PATH", "spec/dummy"), __dir__)
ENV["LIB_NAME"] = "solidus_nexi"
CLOBBER.include ENV.fetch("DUMMY_PATH")

# The Solidus generator leaves the working directory inside the dummy app.
Rake::Task["extension:test_app"].enhance { cd __dir__ }

namespace :extension do
  directory ENV.fetch("DUMMY_PATH") do
    Rake::Task["extension:test_app"].invoke
  end

  RSpec::Core::RakeTask.new(specs: ENV.fetch("DUMMY_PATH")) do |task|
    if ENV["TEST_RESULTS_PATH"]
      task.rspec_opts = ["--format", "progress", "--format", "RspecJunitFormatter", "--out", ENV.fetch("TEST_RESULTS_PATH")]
    end
  end
end

Rake::Task["release"].clear
desc "Disabled: follow docs/releasing.md after explicit release approval"
# This guard must run before loading a host application.
# rubocop:disable Rails/RakeEnvironment
task :release do
  raise "Automatic release is disabled; follow docs/releasing.md after explicit approval"
end
# rubocop:enable Rails/RakeEnvironment

task default: "extension:specs"
