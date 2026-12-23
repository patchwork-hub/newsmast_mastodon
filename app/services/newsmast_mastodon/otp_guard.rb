# frozen_string_literal: true

module NewsmastMastodon
  # The codes that are mailed for a password reset (purpose :reset), or for a
  # sign-up or an email change (:token, as the caller has an access token). They
  # have only 4 digits, because the apps accept no others. So what protects them
  # is how few can be tried.
  #
  # Kept in Redis: the codes, how many were tried for a user, and which password
  # reset was confirmed with its code. The codes don't belong in users.otp_secret:
  # that is the user's secret for two-factor sign-in.
  class OtpGuard
    include Redisable

    ATTEMPTS = 10
    ATTEMPTS_PER_ADDRESS = 50
    PERIOD = 24.hours
    RESET_WITHIN = 30.minutes
    DELETE_IF_EQUAL = "return redis.call('get', KEYS[1]) == ARGV[1] and redis.call('del', KEYS[1]) or 0"
    DECREASE_IF_ANY = "return redis.call('exists', KEYS[1]) == 1 and redis.call('decr', KEYS[1]) or 0"
    CODE_VALID = { reset: RESET_WITHIN, token: 24.hours }.freeze

    def initialize(user)
      @user = user
    end

    def new_code!(purpose)
      code = SecureRandom.random_number(10_000).to_s.rjust(4, "0")
      with_redis { |redis| redis.set(code_key(purpose), code, ex: CODE_VALID.fetch(purpose).to_i) }
      code
    end

    # nil when there is none, or it has expired.
    def code(purpose)
      with_redis { |redis| redis.get(code_key(purpose)) }
    end

    def code?(purpose, given)
      code = code(purpose)
      code.present? && given.present? && ActiveSupport::SecurityUtils.secure_compare(code, given.to_s)
    end

    # False when another request already used it. Leaves a newer code.
    def use_code!(purpose, given)
      with_redis { |redis| redis.eval(DELETE_IF_EQUAL, keys: [ code_key(purpose) ], argv: [ given.to_s ]) }.positive?
    end

    def forget_code!(purpose)
      with_redis { |redis| redis.del(code_key(purpose)) }
    end

    # Counts a try, right or wrong, before the code is compared, and says whether
    # it may go ahead. A new code doesn't give new tries.
    def attempt?
      count("token:#{@user.id}") <= ATTEMPTS
    end

    # For a password reset, which anyone can start: counted apart, so that it
    # can't use up the tries of a signed-in user, and also by address, against
    # trying a few codes on many users.
    def reset_attempt?(ip)
      count(address_key(ip)) <= ATTEMPTS_PER_ADDRESS && count("reset:#{@user.id}") <= ATTEMPTS
    end

    # Many people can share an address, so only wrong codes count against it.
    def right_code_from!(ip)
      with_redis { |redis| redis.eval(DECREASE_IF_ANY, keys: [ "patchwork:otp:attempts:#{address_key(ip)}" ]) }
    end

    # access_token: the one that was issued for the code.
    def confirm_reset!(access_token)
      with_redis { |redis| redis.set(reset_key, "#{access_token.id}:#{@user.reset_password_token}", ex: RESET_WITHIN.to_i) }
    end

    # The ID of that access token. nil unless the code of this very reset was
    # accepted, not that of an earlier or later one.
    def confirmed_reset
      access_token_id, reset = with_redis { |redis| redis.get(reset_key) }.to_s.split(":", 2)
      access_token_id if reset.present? && reset == @user.reset_password_token
    end

    # False when another request already used it.
    def use_reset!
      with_redis { |redis| redis.del(reset_key) }.positive?
    end

    private

    def count(name)
      key = "patchwork:otp:attempts:#{name}"
      with_redis do |redis|
        redis.multi do |transaction|
          transaction.set(key, 0, ex: PERIOD.to_i, nx: true)
          transaction.incr(key)
        end.last
      end
    end

    # As Mastodon's rate limits: an IPv6 user has a whole /64.
    def address_key(ip)
      address = IPAddr.new(ip)
      "reset:ip:#{address.ipv6? ? address.mask(64) : address}"
    end

    def code_key(purpose)
      "patchwork:otp:code:#{purpose}:#{@user.id}"
    end

    def reset_key
      "patchwork:otp:reset:#{@user.id}"
    end
  end
end
