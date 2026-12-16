# frozen_string_literal: true

require_relative "support/browser_helper"

RSpec.describe "Accounts" do
  it "signs in with the right password only" do
    as_a_registered_user
    visit new_user_session_path
    fill_in_auth_details(email, "a wrong password")
    expect(page).to have_content(I18n.t("devise.failure.invalid", authentication_keys: I18n.t("auth.description.prefix_sign_up", default: "E-mail address"))).or have_css(".flash-message.alert")
    expect(page).to have_no_css(".app-holder")

    fill_in_auth_details(email, password)
    expect(page).to have_css(".app-holder")
  end

  it "signs up, confirms the address and reaches the home feed" do
    Fabricate(:rule)
    # The form looks up whether the name is taken. The answer for a free one is 404.
    ignore_js_error(/status of 404/)
    visit new_user_registration_path
    click_on I18n.t("auth.rules.accept") if page.has_link?(I18n.t("auth.rules.accept")) || page.has_button?(I18n.t("auth.rules.accept"))
    within("form#new_user") do
      fill_in "user_account_attributes_username", with: "newcomer"
      fill_in "user_email", with: "newcomer@example.com"
      fill_in "user_password", with: password
      fill_in "user_password_confirmation", with: password
      fill_in "user_date_of_birth_3i", with: "1" if page.has_field?("user_date_of_birth_3i", wait: 0)
      find("#user_agreement", visible: :all).check if page.has_css?("#user_agreement", visible: :all, wait: 0)
      # Mastodon refuses forms that were sent within three seconds.
      sleep 3.5
      click_on I18n.t("auth.register")
    end
    expect(page).to have_content("newcomer@example.com")
    user = User.find_by!(email: "newcomer@example.com")
    expect(user).to_not be_confirmed

    visit user_confirmation_path(confirmation_token: user.confirmation_token)
    expect(page).to have_no_css("form#new_user")
    expect(user.reload).to be_confirmed
    open_page "/home"
  end

  it "changes the password, and mails a notice" do
    as_a_logged_in_user
    visit edit_user_registration_path
    ActionMailer::Base.deliveries.clear
    within("#edit_user") do
      fill_in "user_password", with: "another long password"
      fill_in "user_password_confirmation", with: "another long password"
      fill_in "user_current_password", with: password
      click_on I18n.t("generic.save_changes")
    end
    expect(page).to have_content(I18n.t("devise.registrations.updated").split(".").first).or have_css(".flash-message.notice")
    expect(bob.reload.valid_password?("another long password")).to be(true)
    expect(ActionMailer::Base.deliveries.map(&:subject)).to include(I18n.t("devise.mailer.password_change.subject"))
  end
end
