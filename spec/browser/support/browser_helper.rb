# frozen_string_literal: true

# Browser tests of what this gem changes. They run in a Mastodon that has the
# gem installed and its frontend built, with Mastodon's own test setup
# (spec/rails_helper.rb there, not the one of this repository):
#
#   cd <host> && ruby <gem>/script/ci/run_host_core.rb --dir DIR --gem-browser 5
#
# Mastodon's setup fails a test on errors in the browser's console. This adds
# the server's side: errors it answered with, jobs that failed, and anything it
# logged as an error.

require "rails_helper"

module GemBrowser
  # What went wrong on the server during one test.
  class ServerProblems
    def initialize
      @lock = Mutex.new
      @list = []
    end

    def add(text) = @lock.synchronize { @list << text.to_s.scrub[0, 600] }
    def list = @lock.synchronize { @list.dup }
    def clear = @lock.synchronize { @list.clear }
  end

  PROBLEMS = ServerProblems.new

  # Takes errors from Rails.logger, whatever level the host logs.
  class ErrorLog < Logger
    def initialize
      super(nil, level: Logger::ERROR)
    end

    def add(severity, message = nil, progname = nil)
      severity ||= Logger::UNKNOWN
      return true if severity < Logger::ERROR

      PROBLEMS.add("Logged as an error: #{message || (block_given? ? yield : progname)}")
      true
    end
  end

  class JobErrors
    def call(_worker, job, _queue)
      yield
    rescue StandardError => e
      PROBLEMS.add("Job #{job['class']} failed: #{e.class}: #{e.message}")
      raise
    end
  end

  def self.watch_server
    Rails.logger.broadcast_to(ErrorLog.new)
    Sidekiq::Testing.server_middleware { |chain| chain.add JobErrors }
    ActiveSupport::Notifications.subscribe("process_action.action_controller") do |event|
      status = event.payload[:status]
      error = event.payload[:exception]
      next unless status.to_i >= 500 || (error && ActionDispatch::ExceptionWrapper.status_code_for_exception(error.first) >= 500)

      PROBLEMS.add("#{event.payload[:method]} #{event.payload[:path]} answered #{status || 500} #{error&.join(': ')}".strip)
    end
  end

  module Helpers
    include ProfileStories

    def email = "bob@example.com"
    def password = "a long password for tests"
    def finished_onboarding = true

    # The settings that the Patchwork dashboard writes.
    def server_setting(name, value, optional_value: nil)
      NewsmastMastodon::ServerSetting.where(name: name).first_or_initialize.update!(value: value, optional_value: optional_value)
    end

    # Hides posts with the keyword, like the dashboard's content filters.
    def filter_keyword(keyword, type: "both")
      server_setting("Content filters", true)
      server_setting("Spam filters", true)
      redis.hset("content_filters", keyword, { keyword: keyword, filter_type: type, is_active: true }.to_json)
    end

    def local_account(username, **)
      Fabricate(:user, account: Fabricate(:account, username: username, **)).account
    end

    def post_by(account, text, **)
      PostStatusService.new.call(account, text: text, **)
    end

    def open_page(path)
      visit path
      expect(page).to have_css("div.app-holder")
    end

    def compose(text)
      within(".compose-form") { fill_in frontend_translations("compose_form.placeholder"), with: text }
    end

    def publish
      within(".compose-form") { click_on frontend_translations("compose_form.publish") }
    end

    def have_post(text) = have_css(".status__content__text", text: text)
    def have_no_post(text) = have_no_css(".status__content__text", text: text)

    # Server problems that a test causes on purpose.
    def ignore_server_problem(pattern)
      (@ignored_server_problems ||= []) << pattern
    end
  end
end

RSpec.configure do |config|
  config.define_derived_metadata(file_path: %r{/spec/browser/}) do |metadata|
    metadata.merge!(type: :system, js: true, streaming: true, inline_jobs: true, gem_browser: true)
  end
  config.include GemBrowser::Helpers, :gem_browser

  config.before(:suite) { GemBrowser.watch_server }
  config.before(:each, :gem_browser) { GemBrowser::PROBLEMS.clear }

  # A recording of each failed test: the page at every step, the requests and
  # the console. Open it with `yarn run playwright show-trace FILE`.
  config.before(:each, :gem_browser) { page.driver.start_tracing(screenshots: true, snapshots: true) }
  config.after(:each, :gem_browser) do |example|
    name = "#{File.basename(example.file_path, '_spec.rb')}-#{example.description.parameterize}.zip"
    failed = example.exception || GemBrowser::PROBLEMS.list.any?
    page.driver.stop_tracing(path: (Rails.root.join("tmp/capybara", name).to_s if failed))
  end

  config.after(:each, :gem_browser) do
    problems = GemBrowser::PROBLEMS.list.reject { |text| Array(@ignored_server_problems).any? { |pattern| pattern.match?(text) } }
    expect(problems).to be_empty, "The server had problems during this test:\n#{problems.join("\n")}"
  end
end
