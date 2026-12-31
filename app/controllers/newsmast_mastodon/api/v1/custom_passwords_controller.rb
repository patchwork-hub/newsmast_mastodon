# frozen_string_literal: true

module NewsmastMastodon::Api::V1
  class CustomPasswordsController < ::Api::BaseController
    include ::NewsmastMastodon::Concerns::ApiResponseHelper

    ACCESS_TOKEN_SCOPES = "read write follow push profile"
    skip_before_action :require_authenticated_user!, except: [ :change_password, :change_email ], raise: false
    # Without this, a revoked or read-only token would do.
    before_action -> { doorkeeper_authorize! :write, :"write:accounts" }, only: [ :change_password, :change_email ]
    before_action :require_authenticated_user!, only: [ :change_password, :change_email ]
    before_action :set_user, only: [ :verify_otp, :request_otp ]
    before_action :set_user_of_reset, only: [ :update ]

    include AccountableConcern if defined?(AccountableConcern)
    include NonChannelHelper
    layout "email"

    def create
      return render_result({}, "errors.429", :too_many_requests) if signup_protection.reset(email: verify_otp_params[:email])

      user = User.find_by(email: verify_otp_params[:email])
      if user
        raw, enc = Devise.token_generator.generate(User, :reset_password_token)
        user.reset_password_token = enc
        user.reset_password_sent_at = Time.now.utc
        user.save!
        mail_reset(user)
      end
      render_response(key: :reset_password_token, data: reset_handle.issue(user&.reload), status: :ok)
    end

    def update
      unless @user && password_params[:password].present? && password_params[:password_confirmation].present? && (access_token_id = otp_guard.confirmed_reset)
        return render_result({}, "api.account.errors.missing_field", :unprocessable_entity)
      end

      unless password_params[:password].eql?(password_params[:password_confirmation])
        return render_result({}, "api.account.errors.password_unmatch", :unprocessable_entity)
      end

      return render_result({}, "api.account.errors.password_update_fail", :unprocessable_entity) unless otp_guard.use_reset!

      @user.password = password_params[:password]
      @user.reset_password_token = nil
      # Whoever knew the old password may have asked for it.
      otp_guard.forget_code!(:email)
      otp_guard.forget_code!(:token)
      @user.unconfirmed_email = nil
      @user.confirmation_token = nil
      @user.skip_password_change_notification = true
      ActiveRecord::Base.transaction do
        @user.save!(validate: false)
        sign_out_others(access_token_id)
      end
      reset_handle.revoke(verify_otp_params[:id])
      render_updated({}, "api.account.messages.password_updated")
    rescue ActiveSupport::MessageVerifier::InvalidSignature
      render_result({}, "api.account.errors.password_update_fail", :unprocessable_entity)
    end

    def request_otp
      resend_target = @user ? "#{@user.id}:#{code_purpose}" : verify_otp_params[:id]
      return render_result({}, "errors.429", :too_many_requests) if signup_protection.resend(target: resend_target)

      if @user
        @reset ? mail_reset(@user) : mail_code(@user, code_purpose)
        # A link instead of a code comes with a new ID.
        if @reset
          reset_handle.revoke(verify_otp_params[:id])
          render_response(key: :access_token, data: reset_handle.issue(@user.reload), status: :ok)
        else
          render_response(key: :access_token, data: verify_otp_params[:id], status: :ok)
        end
      else
        render_not_found("api.account.errors.email_not_found")
      end
    end

    def verify_otp
      return render_result({}, "errors.429", :too_many_requests) if signup_protection.verify(target: verify_otp_params[:id])

      if @user && !(@reset ? otp_guard.reset_attempt?(request.remote_ip) : otp_guard.attempt?(code_purpose))
        return render_result({}, "errors.429", :too_many_requests)
      end

      # The access token would sign in without the second factor.
      unless @user && !(@reset && @user.two_factor_enabled?) && otp_guard.code?(code_purpose, verify_otp_params[:otp_secret])
        return render_result({}, "api.account.errors.otp_invalid", :unprocessable_entity)
      end

      waitlist_entry = is_non_channel? ? nil : find_waitlist_entry
      @can_register = registration_allowed?(waitlist_entry)
      return render_result({}, "api.account.errors.register_not_allow", :unprocessable_entity) unless @can_register

      unless otp_guard.use_code!(code_purpose, verify_otp_params[:otp_secret])
        return render_result({}, "api.account.errors.otp_invalid", :unprocessable_entity)
      end
      otp_guard.right_code_from!(request.remote_ip) if @reset

      email_change = code_purpose == :email
      ActiveRecord::Base.transaction do
        handle_user_confirmation(waitlist_entry)
        handle_email_change if email_change
      end
      access_token = @reset ? new_access_token : find_or_create_access_token
      otp_guard.confirm_reset!(access_token) if @reset

      render_response(key: :message, data: access_token_data(access_token), status: :ok)
    rescue ActiveRecord::RecordInvalid => e
      render_result({}, e.message, :unprocessable_entity)
    end

    def change_password
      @user = current_user

      unless @user && password_params[:password].present? &&
      password_params[:password_confirmation].present? &&
      password_params[:current_password].present?
        return render_result({}, "api.account.errors.missing_field", :unprocessable_entity)
      end

      unless @user.valid_password?(password_params[:current_password])
        return render_result({}, "api.account.errors.password_incorrect", :unprocessable_entity)
      end

      @user.password = password_params[:password]
      @user.skip_password_change_notification = true
      @user.save(validate: false)

      render_updated({}, "api.account.messages.password_updated")
    rescue ActiveSupport::MessageVerifier::InvalidSignature
      render_result({}, "api.account.errors.password_update_fail", :unprocessable_entity)
    end

    def change_email
      @user = current_user
      unless @user && verify_otp_params[:email].present? && password_params[:current_password].present?
        return render_result({}, "api.account.errors.missing_field", :unprocessable_entity)
      end

      unless @user.valid_password?(password_params[:current_password])
        return render_result({}, "api.account.errors.password_incorrect", :unprocessable_entity)
      end

      new_email = verify_otp_params[:email]

      return render_result({}, "api.account.errors.email_taken", :unprocessable_entity) if User.exists?(email: new_email)

      email_regex = /\A[\w+\-.]+@[a-z\d\-.]+\.[a-z]+\z/i
      return render_result({}, "api.account.errors.email_invalid", :unprocessable_entity) unless new_email.match?(email_regex)

      if new_email != @user.email
        # The old address stays confirmed: Mastodon deletes accounts that are
        # unconfirmed for a week. A link that Mastodon mailed for an earlier
        # change would confirm this address too, so it ends here.
        @user.update!(unconfirmed_email: new_email, confirmation_token: nil)
        UserMailer.email_changed(@user).deliver_later
        log_action :change_email, @user

        # Revoke all access tokens and destroy sessions
        @user.revoke_access!
        Devise.sign_out_all_scopes ? sign_out : sign_out(@user)
        mail_code(@user, :email)
      end

      render_response(key: :message, data: generate_access_token, status: :ok)
    rescue ActiveSupport::MessageVerifier::InvalidSignature
      render_result({}, "api.account.errors.email_update_fail", :unprocessable_entity)
    end

    # Creates the account of a member of the Bristol Cable, whose password with
    # the Bristol Cable it is given. The apps call this when the sign-in
    # answered that a registration is required.
    def bristol_cable_sign_in
      return render_not_found unless NewsmastMastodon::BristolcableLoginService.available?
      restriction = signup_protection.signup(email: params[:email], username: params[:username])
      if restriction
        return render_result({}, restriction == :bot_pattern ? "api.account.errors.username_taken" : "errors.429",
                             restriction == :bot_pattern ? :unprocessable_entity : :too_many_requests)
      end
      return render_result({}, "errors.429", :too_many_requests) if signup_protection.bristol(email: params[:email])

      credentials = { username: params[:email].to_s, password: params[:password].to_s }
      unless NewsmastMastodon::BristolcableLoginService.new(credentials).member?
        return render_result({}, "bristolcable_login_service.errors.invalid_credentials", :unauthorized)
      end

      return render_result({}, "api.account.errors.username_taken", :unprocessable_entity) if Account.exists?(username: params[:username])

      return render_result({}, "api.account.errors.email_taken", :unprocessable_entity) if User.exists?(email: params[:email])

      @user = User.create!(email: params[:email], password: params[:password], password_confirmation: params[:password], confirmed_at: Time.now.utc, role: UserRole.find_by(name: ""), agreement: true, approved: true, account_attributes: { username: params[:username] })
      @user.approve!

      render json: generate_access_token
    end

    private

    def password_params
      params.permit(:password, :password_confirmation, :current_password)
    end

    def verify_otp_params
      params.permit(:id, :otp_secret, :is_reset_password, :is_change_email, :invitation_code, :skip_waitlist, :email)
    end

    # By the access token of a sign-up or an email change, or by the ID of a reset.
    def set_user
      return if verify_otp_params[:id].blank?

      token = Doorkeeper::AccessToken.find_by(token: verify_otp_params[:id])
      return set_user_of_reset unless token

      return unless token.accessible?

      @token_application_id = token.application_id
      @user = User.find_by(id: token.resource_owner_id)
    end

    def set_user_of_reset
      return if verify_otp_params[:id].blank?

      @user = reset_handle.user(verify_otp_params[:id])
      @reset = @user.present?
    end

    def reset_handle
      @reset_handle ||= NewsmastMastodon::ResetHandle.new
    end

    def signup_protection
      @signup_protection ||= NewsmastMastodon::SignupProtection.new(ip: request.remote_ip)
    end

    def otp_guard
      @otp_guard ||= NewsmastMastodon::OtpGuard.new(@user)
    end

    # What the caller says the code is for doesn't matter: anyone can start a
    # reset and gets its ID, and a code from the old address proves nothing about
    # the new one.
    def code_purpose
      return :reset if @reset

      @user.unconfirmed_email.present? ? :email : :token
    end

    # A code signs in the app that asked for it. With two-factor sign-in that
    # would leave out the second factor, so then Mastodon's own link is mailed:
    # it only sets a password. The same when no code would be accepted any more,
    # so that nobody can keep a user from a reset by using up the attempts.
    def mail_reset(user)
      guard = NewsmastMastodon::OtpGuard.new(user)
      return mail_code(user, :reset) unless user.two_factor_enabled? || guard.reset_attempts_used_up?

      guard.forget_code!(:reset)
      user.send_reset_password_instructions
    end

    def mail_code(user, purpose)
      NewsmastMastodon::OtpGuard.new(user).new_code!(purpose)
      CustomPasswordsMailer.with(user: user, purpose: purpose).reset_password_confirmation.deliver_later
    end

    # As Mastodon's own reset (Auth::PasswordsController, User#revoke_access!),
    # except for the access token of this reset: the apps go on with it.
    def sign_out_others(access_token_id)
      # The apps register for push notifications again when they open.
      NewsmastMastodon::NotificationToken.where(account_id: @user.account_id).delete_all
      @user.session_activations.destroy_all
      Doorkeeper::AccessGrant.by_resource_owner(@user).where(revoked_at: nil).find_each(&:revoke)
      Doorkeeper::AccessToken.by_resource_owner(@user).where(revoked_at: nil).where.not(id: access_token_id).find_each do |token|
        token.web_push_subscriptions.destroy_all
        token.revoke
      end
    end

    def reset_password?
      truthy_param?(verify_otp_params[:is_reset_password])
    end

    def change_email?
      truthy_param?(verify_otp_params[:is_change_email])
    end

    def generate_access_token
      access_token_data(find_or_create_access_token)
    end

    def find_or_create_access_token
      Doorkeeper::AccessToken.find_or_create_by(access_token_attributes) { |token| token.scopes = ACCESS_TOKEN_SCOPES }
    end

    # For a reset: an existing one may be in the hands of whoever made the reset necessary.
    def new_access_token
      Doorkeeper::AccessToken.create!(access_token_attributes.merge(scopes: ACCESS_TOKEN_SCOPES))
    end

    def access_token_attributes
      { resource_owner_id: @user.id, application_id: Doorkeeper::Application.first.id, revoked_at: nil }
    end

    def access_token_data(access_token)
      { access_token: access_token.token,
        token_type: "Bearer",
        scope: ACCESS_TOKEN_SCOPES,
        created_at: access_token.created_at.to_i }
    end

    def registration_allowed?(waitlist_entry)
      return true if reset_password? || change_email?

      return true if skip_waitlist? || params[:invitation_code].blank? || is_non_channel?

      waitlist_entry.present?
    end

    def skip_waitlist?
      truthy_param?(verify_otp_params[:skip_waitlist])
    end

    def truthy_param?(key)
      ActiveModel::Type::Boolean.new.cast(key)
    end

    def handle_user_confirmation(waitlist_entry)
      # A confirmed user may still be waiting for a moderator, who decides.
      return if @user.confirmed?

      # This stage is known as the user was just registered
      if @user.confirmation_sent_at.present?
        @user.account.update!(discoverable: false)
        @user.assign_attributes(confirmation_sent_at: nil, confirmation_token: nil)
        # Set approval before confirmation so Mastodon runs welcome tasks exactly once.
        @user.approved = true if code_purpose == :token && @user.auto_approve_api_signup?(@token_application_id)
        @user.mark_email_as_confirmed!
        # A password reset proves the address too, but isn't a sign-up.
        create_useage_wait_list(waitlist_entry) if @can_register && !@reset
      end
    end

    def handle_email_change
      new_email = @user.unconfirmed_email
      @user.email = new_email
      @user.skip_reconfirmation!
      @user.unconfirmed_email = nil
      @user.confirmation_token = nil
      @user.save!
      update_bot_email(new_email: new_email) unless is_non_channel?
    end

    def find_waitlist_entry
      return nil unless Object.const_defined?("NewsmastMastodon::WaitList")

      return nil unless defined?(NewsmastMastodon::WaitList) && NewsmastMastodon::WaitList.respond_to?(:find_by)

      NewsmastMastodon::WaitList.find_by(invitation_code: verify_otp_params[:invitation_code], used: false)
    end

    def create_useage_wait_list(waitlist_entry)
      waitlist_entry.update!(used: true, account_id: @user.account.id, confirmed_at: Time.current) if waitlist_entry.present?
    end

    def update_bot_email(new_email: nil)
      return unless Object.const_defined?("NewsmastMastodon::CommunityAdmin")

      if defined?(NewsmastMastodon::CommunityAdmin) && NewsmastMastodon::CommunityAdmin.respond_to?(:find_by)
        community_admin = NewsmastMastodon::CommunityAdmin.find_by(account_id: @user&.account&.id)

        community_admin&.update!(email: new_email)
      end
    end
  end
end
