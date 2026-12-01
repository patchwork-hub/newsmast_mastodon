# frozen_string_literal: true

# Authenticates a request with an OAuth application's client_id and client_secret.
# Only applications owned by a functional user are accepted, because anyone can
# register an ownerless app via POST /api/v1/apps. The owner's account becomes
# the actor for permission checks and audit logs.
module NewsmastMastodon::Concerns::ClientCredentialsAuthentication
  extend ActiveSupport::Concern

  private

  def authenticate_client_owner!
    client_id = params[:client_id].to_s
    client_secret = params[:client_secret].to_s
    return render_error("api.client_credentials.errors.missing", :bad_request) if client_id.blank? || client_secret.blank?

    application = Doorkeeper::Application.find_by(uid: client_id)
    unless application && ActiveSupport::SecurityUtils.secure_compare(application.secret.to_s, client_secret)
      return render_error("api.client_credentials.errors.invalid", :unauthorized)
    end

    owner = application.owner
    return render_error("api.client_credentials.errors.owner_not_permitted", :forbidden) unless owner.is_a?(User) && owner.functional?

    @client_owner_account = owner.account
  end
end
