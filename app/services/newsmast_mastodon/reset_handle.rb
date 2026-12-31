# frozen_string_literal: true

module NewsmastMastodon
  # Public reset IDs are unrelated to Devise's stored reset token. Unknown
  # addresses receive an equally shaped, unmapped handle.
  class ResetHandle
    include Redisable

    VALID_FOR = 30.minutes

    def issue(user = nil)
      value = SecureRandom.urlsafe_base64(32)
      if user && user.reset_password_token.present?
        with_redis { |redis| redis.set(key(value), "#{user.id}:#{user.reset_password_token}", ex: VALID_FOR.to_i) }
      end
      value
    end

    def user(value)
      return if value.blank?

      id, stored_token = with_redis { |redis| redis.get(key(value)) }.to_s.split(":", 2)
      return if id.blank? || stored_token.blank?

      found = User.find_by(id: id)
      return unless found && found.reset_password_token == stored_token
      return unless found.reset_password_sent_at && found.reset_password_sent_at > VALID_FOR.ago

      found
    end

    def revoke(value)
      with_redis { |redis| redis.del(key(value)) } if value.present?
    end

    private

    def key(value)
      "patchwork:reset:handle:#{Digest::SHA256.hexdigest(value.to_s)}"
    end
  end
end
