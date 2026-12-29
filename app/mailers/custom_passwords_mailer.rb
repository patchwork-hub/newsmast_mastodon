# frozen_string_literal: true

class CustomPasswordsMailer < ApplicationMailer
  layout "email"

  helper BrandColorHelper
  helper LogoHelper

  def reset_password_confirmation
    @user = params[:user]
    # Read here, so that the code isn't in the job and the log.
    @code = NewsmastMastodon::OtpGuard.new(@user).code(params[:purpose]) if @user.present?

    if @code.present?
      @subject = "OTP verification code"
      mail(
        to: params[:purpose] == :email ? @user.unconfirmed_email : @user.email,
        subject: @subject
      )
    end
  end
end
