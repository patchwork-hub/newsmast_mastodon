# frozen_string_literal: true

module NewsmastMastodon
  # Counts requests before they reach mail delivery, membership services, or
  # account creation. Redis keys contain only digests, never addresses or tokens.
  class SignupProtection
    include Redisable

    INCREMENT = <<~LUA.freeze
      local count = redis.call('incr', KEYS[1])
      if count == 1 then redis.call('expire', KEYS[1], ARGV[1]) end
      return count
    LUA

    RULES = {
      signup_email: [ "SIGNUP_EMAIL_LIMIT", 3, 86_400 ],
      signup_ip: [ "SIGNUP_IP_LIMIT", 5, 1_800 ],
      signup_domain: [ "SIGNUP_DOMAIN_LIMIT", nil, 3_600 ],
      signup_server: [ "SIGNUP_SERVER_LIMIT", nil, 3_600 ],
      reset_email: [ "RESET_EMAIL_LIMIT", 3, 600 ],
      reset_ip: [ "RESET_IP_LIMIT", 20, 600 ],
      resend_target: [ "OTP_RESEND_TARGET_LIMIT", 3, 600 ],
      resend_ip: [ "OTP_RESEND_IP_LIMIT", 20, 600 ],
      verify_target: [ "OTP_VERIFY_TARGET_LIMIT", 10, 600 ],
      verify_ip: [ "OTP_VERIFY_IP_LIMIT", 100, 600 ],
      bristol_email: [ "BRISTOL_SIGNIN_EMAIL_LIMIT", 5, 600 ],
      bristol_ip: [ "BRISTOL_SIGNIN_IP_LIMIT", 20, 600 ]
    }.freeze

    def initialize(ip:, client_id: nil)
      address = IPAddr.new(ip)
      @ip = (address.ipv6? ? address.mask(64) : address).to_s
      @server = ENV.fetch("LOCAL_DOMAIN", "unknown")
      @client_id = client_id.to_s.gsub(/[^a-zA-Z0-9_-]/, "").first(80)
    end

    def signup(email:, username:)
      patterns = ENV.fetch("SIGNUP_BLOCKED_USERNAME_PATTERNS", '\\Abp[0-9a-f]{16}\\z').split(",").map(&:strip).reject(&:empty?)
      pattern_mode = mode(:bot_pattern)
      if pattern_mode != "off" && patterns.any? { |pattern| username.to_s.match?(Regexp.new(pattern, Regexp::IGNORECASE)) }
        log(:bot_pattern, pattern_mode, email)
        return :bot_pattern if pattern_mode == "enforce"
      end

      canonical = canonical_email(email)
      domain = canonical.split("@", 2).last
      check(email: email, signup_email: canonical, signup_ip: @ip, signup_domain: domain, signup_server: @server)
    end

    def reset(email:)
      check(email: email, reset_email: canonical_email(email), reset_ip: @ip)
    end

    def resend(target:)
      check(resend_target: target.to_s, resend_ip: @ip)
    end

    def verify(target:)
      check(verify_target: target.to_s, verify_ip: @ip)
    end

    def bristol(email:)
      check(email: email, bristol_email: canonical_email(email), bristol_ip: @ip)
    end

    private

    def canonical_email(email)
      CanonicalEmailBlock.canonicalize_email(email.to_s.strip)
    end

    def check(email: nil, **subjects)
      blocked = nil
      subjects.each do |rule, subject|
        rule_mode = mode(rule)
        next if rule_mode == "off"

        setting, default, period = RULES.fetch(rule)
        limit = Integer(ENV.fetch(setting, default), exception: false)
        next unless subject.present?

        key = "patchwork:signup:#{rule}:#{Digest::SHA256.hexdigest("#{@server}:#{subject}")}"
        count = with_redis { |redis| redis.eval(INCREMENT, keys: [ key ], argv: [ period ]) }
        log(rule, rule_mode, email, count) if rule_mode == "report" && rule.in?([ :signup_domain, :signup_server ])
        next unless limit && limit.positive? && count > limit

        log(rule, rule_mode, email, count) unless rule_mode == "report" && rule.in?([ :signup_domain, :signup_server ])
        blocked ||= rule if rule_mode == "enforce"
      end
      blocked
    end

    def mode(rule)
      ENV.fetch("#{rule.to_s.upcase}_MODE", rule.in?([ :signup_domain, :signup_server ]) ? "report" : "enforce")
    end

    def log(rule, rule_mode, email, count = nil)
      domain = email.to_s.split("@", 2).last.to_s.downcase.gsub(/[^a-z0-9.-]/, "").first(100)
      Rails.logger.info("Signup protection rule=#{rule} mode=#{rule_mode} count=#{count} client_id=#{@client_id} email_domain=#{domain}")
    end
  end
end
