# frozen_string_literal: true

require "rails_helper"

RSpec.describe ApplicationController, type: :controller do
  controller(ApplicationController) do
    self.allow_forgery_protection = true

    def index
      render plain: form_authenticity_token
    end

    def create
      session[:saved] = true
      head :no_content
    end
  end

  it "rejects a session write without a token" do
    expect { post :create }.to raise_error(ActionController::InvalidAuthenticityToken)
    expect(session[:saved]).to be_nil
  end

  it "accepts a session write with the form token" do
    get :index
    post :create, params: { authenticity_token: response.body }
    expect(session[:saved]).to be(true)
  end
end unless HOST_ENVIRONMENT_LOADED
