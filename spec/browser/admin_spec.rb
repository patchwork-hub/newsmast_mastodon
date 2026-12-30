# frozen_string_literal: true

require_relative "support/browser_helper"

RSpec.describe "Administration" do
  it "marks local only posts for moderators" do
    as_a_logged_in_admin
    alice = local_account("alice")
    secret = post_by(alice, "Only for us", local_only: true)
    open_one = post_by(alice, "For everybody")

    visit admin_account_status_path(alice.id, secret.id)
    expect(page).to have_content("Only for us").and have_content("Local only")
    expect(page).to have_no_css(".translation_missing")

    visit admin_account_status_path(alice.id, open_one.id)
    expect(page).to have_content("For everybody").and have_no_content("Local only")

    visit admin_account_statuses_path(alice.id)
    expect(page).to have_content("Only for us").and have_content("For everybody").and have_content("Local only", count: 1)
  end

  it "sends visitors of the dashboard and the reports to the sign-in page" do
    [ admin_dashboard_path, admin_reports_path ].each do |path|
      visit path
      expect(page).to have_current_path(new_user_session_path).and have_css("form#new_user")
    end
  end
end
