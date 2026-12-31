# frozen_string_literal: true

module NewsmastMastodon
  # The codes that are mailed for a password reset (purpose :reset), a sign-up
  # (:token, as the caller has an access token) or an email change (:email, sent
  # to the new address). They have only 4 digits, because the published apps
  # accept no others. So what protects them is how few can be tried. Once the
  # apps accept longer ones, set OTP_CODE_LENGTH.
  #
  # Kept in Redis: the codes, how many were tried for a user, and which password
  # reset was confirmed with its code. The codes don't belong in users.otp_secret:
  # that is the user's secret for two-factor sign-in.
  class OtpGuard
    include Redisable

    ATTEMPTS = 10
    ATTEMPTS_PER_CODE = 5
    ATTEMPTS_PER_ADDRESS = 50
    PERIOD = 24.hours
    # Ten a day would be enough to guess one in three codes within a year.
    RESET_ATTEMPTS = 20
    RESET_PERIOD = 30.days
    CODE_LENGTHS = (4..8)
    RESET_WITHIN = 30.minutes
    DELETE_IF_EQUAL = "return redis.call('get', KEYS[1]) == ARGV[1] and redis.call('del', KEYS[1]) or 0"
    DECREASE_IF_ANY = "return redis.call('exists', KEYS[1]) == 1 and redis.call('decr', KEYS[1]) or 0"
    CODE_VALID = { reset: RESET_WITHIN, token: 10.minutes, email: 24.hours }.freeze

    def self.code_length
      length = Integer(ENV.fetch("OTP_CODE_LENGTH", nil).to_s, 10, exception: false)
      CODE_LENGTHS.cover?(length) ? length : CODE_LENGTHS.min
    end

    def initialize(user)
      @user = user
    end

    def new_code!(purpose)
      length = self.class.code_length
      code = SecureRandom.random_number(10**length).to_s.rjust(length, "0")
      with_redis do |redis|
        redis.multi do |transaction|
          transaction.set(code_key(purpose), code, ex: CODE_VALID.fetch(purpose).to_i)
          transaction.del(code_attempts_key(purpose))
        end
      end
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
      with_redis { |redis| redis.del(code_key(purpose), code_attempts_key(purpose)) }
    end

    # Counts a try, right or wrong, before the code is compared, and says whether
    # it may go ahead. A new code doesn't give new tries.
    def attempt?(purpose = :token)
      count("token:#{@user.id}") <= ATTEMPTS && count_code(purpose) <= ATTEMPTS_PER_CODE
    end

    # For a password reset, which anyone can start: counted apart, so that it
    # can't use up the tries of a signed-in user, and also by address, against
    # trying a few codes on many users.
    def reset_attempt?(ip)
      count(address_key(ip)) <= ATTEMPTS_PER_ADDRESS && count("reset:#{@user.id}") <= ATTEMPTS &&
        count("reset:long:#{@user.id}", RESET_PERIOD) <= RESET_ATTEMPTS && count_code(:reset) <= ATTEMPTS_PER_CODE
    end

    # Whether a code for a password reset would be of no use now.
    def reset_attempts_used_up?
      day, long = with_redis { |redis| redis.mget(attempts_key("reset:#{@user.id}"), attempts_key("reset:long:#{@user.id}")) }
      day.to_i >= ATTEMPTS || long.to_i >= RESET_ATTEMPTS
    end

    # Many people can share an address, so only wrong codes count against it.
    def right_code_from!(ip)
      with_redis { |redis| redis.eval(DECREASE_IF_ANY, keys: [ attempts_key(address_key(ip)) ]) }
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

    def attempts_key(name) = "patchwork:otp:attempts:#{name}"

    def code_attempts_key(purpose) = "patchwork:otp:attempts:code:#{code_key(purpose)}"

    def count_code(purpose)
      key = code_attempts_key(purpose)
      with_redis do |redis|
        redis.multi do |transaction|
          transaction.set(key, 0, ex: CODE_VALID.fetch(purpose).to_i, nx: true)
          transaction.incr(key)
        end.last
      end
    end

    def count(name, period = PERIOD)
      key = attempts_key(name)
      with_redis do |redis|
        redis.multi do |transaction|
          transaction.set(key, 0, ex: period.to_i, nx: true)
          transaction.incr(key)
        end.last
      end
    end

    # As Mastodon's rate limits: an IPv6 user has a whole /64.
    def address_key(ip)
      address = IPAddr.new(ip)
      "reset:ip:#{address.ipv6? ? address.mask(64) : address}"
    end

    # The code of an email change counts only for the address that it went to.
    def code_key(purpose)
      address = ":#{Digest::SHA256.hexdigest(@user.unconfirmed_email.to_s)}" if purpose == :email
      "patchwork:otp:code:#{purpose}:#{@user.id}#{address}"
    end

    def reset_key
      "patchwork:otp:reset:#{@user.id}"
    end
  end
end
