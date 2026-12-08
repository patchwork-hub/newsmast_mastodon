# frozen_string_literal: true

Rails.application.config.after_initialize do
  if NewsmastMastodon::Camfed::Config.placeholder_email_domain.present?
    ActionMailer::Base.register_interceptor(NewsmastMastodon::Camfed::PlaceholderEmailInterceptor)
  end

  if ENV["COGNITO_APP_CLIENT_IDS_TESTING"].present?
    Rails.logger.warn("[Camfed] COGNITO_APP_CLIENT_IDS_TESTING is configured; remove it from production settings.")
  end
end
