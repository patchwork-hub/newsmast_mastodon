# frozen_string_literal: true

require "cgi"
require "json"
require "net/http"
require "uri"

module StagingSmoke
  class Error < StandardError; end

  Response = Struct.new(:code, :headers, :body, keyword_init: true) do
    def json
      JSON.parse(body.to_s)
    rescue JSON::ParserError
      nil
    end
  end

  # Talks to one host only: it never follows a redirect, so no token or
  # password can end up anywhere else.
  class Client
    TIMEOUT = 30

    attr_reader :url

    # proxied: say the request came in over HTTPS, as a deployed host's proxy
    # does. A production Mastodon refuses plain HTTP otherwise.
    def initialize(url, proxied: false, transport: nil)
      @url = URI(url)
      @proxied = proxied
      @transport = transport || method(:send_request)
      @cookies = {}
    end

    # The same host without this client's cookies: a visitor, or an app.
    def anonymous = Client.new(@url.to_s, proxied: @proxied, transport: @transport)

    def get(path, token: nil, query: nil)
      path = "#{path}?#{URI.encode_www_form(query)}" if query
      request("GET", path, token: token)
    end

    def post(path, token: nil, json: nil, form: nil, body: nil, headers: {}) = request("POST", path, token: token, json: json, form: form, body: body, headers: headers)
    def put(path, token: nil, json: nil) = request("PUT", path, token: token, json: json)
    def patch(path, token: nil, json: nil) = request("PATCH", path, token: token, json: json)
    def delete(path, token: nil, json: nil) = request("DELETE", path, token: token, json: json)

    # Signs in through the web form and returns whether that worked.
    def sign_in(email, password)
      page = get("/auth/sign_in")
      form = page.body.to_s[%r{<form[^>]*action="[^"]*/auth/sign_in".*?</form>}m]
      field = form.to_s[/<input[^>]*name="authenticity_token"[^>]*>/]
      token = field.to_s[/value="([^"]*)"/, 1]
      raise Error, "GET /auth/sign_in answered #{page.code} without a sign-in form" if token.nil?

      post("/auth/sign_in", form: { "authenticity_token" => CGI.unescapeHTML(token), "user[email]" => email, "user[password]" => password })
      signed_in?
    end

    def signed_in? = get("/settings/profile").code == 200

    private

    def request(verb, path, token: nil, json: nil, form: nil, body: nil, headers: {})
      headers = { "User-Agent" => "newsmast-smoke-checks", "Accept" => path.start_with?("/api/", "/oauth/") ? "application/json" : "text/html" }.merge(headers)
      headers["Authorization"] = "Bearer #{token}" if token
      headers["X-Forwarded-Proto"] = "https" if @proxied
      headers["Cookie"] = @cookies.map { |name, value| "#{name}=#{value}" }.join("; ") if token.nil? && @cookies.any?
      if json
        headers["Content-Type"] = "application/json"
        body = JSON.generate(json)
      elsif form
        headers["Content-Type"] = "application/x-www-form-urlencoded"
        body = URI.encode_www_form(form)
      end
      response = @transport.call(verb, path, headers, body)
      store_cookies(response) if token.nil?
      response
    end

    def store_cookies(response)
      Array(response.headers["set-cookie"]).each do |cookie|
        name, value = cookie.split(";", 2).first.split("=", 2)
        value.to_s.empty? ? @cookies.delete(name) : @cookies[name] = value
      end
    end

    def send_request(verb, path, headers, body)
      http = Net::HTTP.new(@url.host, @url.port)
      http.use_ssl = @url.scheme == "https"
      http.open_timeout = http.read_timeout = http.write_timeout = TIMEOUT
      response = http.send_request(verb, path, body, headers)
      Response.new(code: response.code.to_i, headers: { "set-cookie" => response.get_fields("set-cookie") || [] }, body: response.body.to_s.dup.force_encoding("UTF-8"))
    end
  end
end
