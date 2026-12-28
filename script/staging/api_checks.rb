# frozen_string_literal: true

require "openssl"
require_relative "smoke_checks"

module StagingSmoke
  # Sends the requests of docs/newsmast-api.postman_collection.json to a real
  # Mastodon, and looks at the exact status, the answer and what is there
  # afterwards. Only for the rehearsal on this machine: it turns settings on and
  # off, and suspends and deletes accounts that it made.
  #
  # Every request in the collection is either in REQUESTS or, with a reason, in
  # NOT_SENT. A check passes only if each of its requests was sent and answered
  # with success, so one that a disabled feature refuses is never counted.
  class ApiChecks < Checks
    # Check ID => title and requests.
    CHECKS = {
      "api-phones" => [ "A phone is stored, muted and removed, alone or with all of its kind", [
        "POST /api/v1/notification_tokens", "GET /api/v1/notification_tokens/get_mute_status", "POST /api/v1/notification_tokens/update_mute",
        "POST /api/v1/notification_tokens/revoke_token", "DELETE /api/v1/notification_tokens/reset_device_tokens/:platform_type"
      ] ],
      "api-mail-choice" => [ "The choice of mails is stored", [
        "GET /api/v1/patchwork/email_settings", "POST /api/v1/patchwork/email_settings/notification"
      ] ],
      "api-alttext" => [ "The choice of picture descriptions is stored", [
        "GET /api/v1/patchwork/alttext_settings", "POST /api/v1/patchwork/alttext_settings/alttext"
      ] ],
      "api-language" => [ "The language is stored, and an unknown one is refused", [ "POST /api/v1/user_locales" ] ],
      "api-newsroom-news" => [ "The news of a newsroom is turned on and off for one app only", [
        "GET /api/v1/accounts/leicester_notification", "POST /api/v1/accounts/leicester_notification",
        "GET /api/v1/accounts/article_notifications", "POST /api/v1/accounts/article_notifications"
      ] ],
      "api-badge" => [ "The badge of a new member leaves the profile, and other fields stay", [ "DELETE /api/v1/accounts/remove_badge" ] ],
      "api-private-messages" => [ "A private message is found, and marked as read for its reader", [
        "GET /api/v1/patchwork/conversations/check_conversation", "POST /api/v1/patchwork/conversations/read_all"
      ] ],
      "api-reactions" => [ "A reaction is added to a post, changed and removed", [
        "PATCH /api/v1/patchwork/statuses/:status_id/reactions/:id", "PUT /api/v1/patchwork/statuses/:status_id/reactions/:id",
        "DELETE /api/v1/patchwork/statuses/:status_id/reactions/:id"
      ] ],
      "api-drafts" => [ "A draft is saved, listed, changed, published and deleted, and only by its author", [
        "POST /api/v1/drafted_statuses", "GET /api/v1/drafted_statuses", "GET /api/v1/drafted_statuses/:id", "PATCH /api/v1/drafted_statuses/:id",
        "PUT /api/v1/drafted_statuses/:id", "DELETE /api/v1/drafted_statuses/:id", "POST /api/v1/drafted_statuses/:id/publish"
      ] ],
      "api-for-you" => [ "The For You feed shows a chosen post until it is taken out", [
        "GET /api/v1/timelines/for_you_custom_timeline", "POST /api/v1/custom_statuses/add_custom_boost_bot_status",
        "POST /api/v1/custom_statuses/remove_custom_boost_bot_status"
      ] ],
      "api-servers-feed" => [ "The feed of several servers has the reader's own posts, and refuses an unknown server", [ "GET /api/v1/timelines/instances_timeline" ] ],
      "api-video-feed" => [ "The video feed shows a post that links to the video host, and no other", [ "GET /api/v1/timelines/video_local_timeline" ] ],
      "api-starter-packs" => [ "The starter packs are listed, and each has its accounts", [
        "GET /api/v1/channels/starter_packs_channels", "GET /api/v1/channels/:id/starter_packs_detail"
      ] ],
      "api-local-only-setting" => [ "The setting for local-only posts is readable", [ "GET /api/v1/local_only_posts/getLocalOnlySetting" ] ],
      "api-suspension" => [ "An app of an admin suspends and unsuspends an account, and another secret can't", [
        "POST /api/v1/patchwork/accounts/:id/suspend", "POST /api/v1/patchwork/accounts/:id/unsuspend"
      ] ],
      "api-webhooks" => [ "A newsroom's article is accepted only with the right signature or token", [
        "POST /api/v1/ghost_webhooks", "POST /api/v1/wordpress_webhooks"
      ] ],
      "api-members" => [ "A member is created, accepted, suspended and deleted, and only by a signed request", [
        "GET /api/v1/camfed/usernames/:username/availability", "POST /api/v1/camfed/provision", "POST /api/v1/camfed/members/:sub/role",
        "POST /api/v1/camfed/members/:sub/suspend", "DELETE /api/v1/camfed/members/:sub"
      ] ],
      "api-relays" => [ "Only the owner of the server can add or remove a relay", [] ],
      "api-visitors" => [ "Without a token, the requests of a user are refused", [] ]
    }.freeze
    ALL = CHECKS.map { |id, (title, _)| Check.new(id: id, title: title) }.freeze
    REQUESTS = CHECKS.transform_values(&:last).freeze

    # What the collection has and these checks don't send, and why.
    REQUEST_TESTS = "The request tests cover it"
    NOT_SENT = {
      "POST /api/v1/custom_passwords" => "Sends a mail, and none leaves the rehearsal. #{REQUEST_TESTS}.",
      "PATCH /api/v1/custom_passwords/:id" => "Needs a code from a mail. #{REQUEST_TESTS}.",
      "PUT /api/v1/custom_passwords/:id" => "Needs a code from a mail. #{REQUEST_TESTS}.",
      "POST /api/v1/custom_passwords/verify_otp" => "Needs a code from a mail. #{REQUEST_TESTS}.",
      "GET /api/v1/custom_passwords/request_otp" => "Sends a mail, and none leaves the rehearsal. #{REQUEST_TESTS}.",
      "POST /api/v1/custom_passwords/change_password" => "Changes how an account signs in, which other checks need. #{REQUEST_TESTS}.",
      "POST /api/v1/custom_passwords/change_email" => "Sends a mail, and none leaves the rehearsal. #{REQUEST_TESTS}.",
      "POST /api/v1/custom_passwords/bristol_cable_sign_in" => "Needs the newsroom's own service.",
      "DELETE /api/v1/patchwork/account_deletion/:id" => "Deletes an account that other checks need. #{REQUEST_TESTS}.",
      "POST /api/v1/delete_account" => "Deletes an account that other checks need. ACCT-003 has the open gap.",
      "POST /api/v1/accounts/subscribe_leicester" => "Needs the newsroom's own service. NOTE-008 has the open gap.",
      "GET /api/v1/utilities/link_preview" => "Reads a page of another server. POST-007 has the open gap.",
      "GET /api/v1/timelines/image_local_timeline" => "The rehearsal does not upload images. #{REQUEST_TESTS}.",
      "GET /api/v1/timelines/@:username/feed" => "Needs the channel dashboard, which the rehearsal doesn't have. #{REQUEST_TESTS}.",
      "POST /api/v1/patchwork/relays" => "Would contact a relay. api-relays checks who may not.",
      "DELETE /api/v1/patchwork/relays/:id" => "Would contact a relay. api-relays checks who may not.",
      "POST /api/v1/camfed/session" => "Needs a token that Cognito signed. #{REQUEST_TESTS}."
    }.freeze

    # The host must have the same values, and FOR_YOU_TIMELINE_ENABLED unset.
    SETTINGS = %w[GHOST_WEBHOOK_SECRET WP_WEBHOOK_TOKEN COMMUNITY_HMAC_SECRET VIDEO_LOCAL_TIMELINE_URL_PREFIXES].freeze
    # A user's requests answer 401 without a token, or 422 where the gem asks for the user first.
    REFUSED_WITH_422 = %w[notification_tokens user_locales channels].freeze
    # These know the caller by something else than a user's token.
    OTHER_CALLERS = %w[api-suspension api-webhooks api-members].freeze
    OTHER_CALLER = %r{ /api/v1/custom_statuses/}

    def initialize(client, accounts, revision, settings: ENV.to_h.slice(*SETTINGS), **options)
      super(client, accounts, revision, **options)
      missing = SETTINGS.select { |name| settings[name].to_s.empty? }
      raise Error, "Set #{missing.join(', ')} to the values of the host" if missing.any?
      raise Error, "Create the accounts with: smoke_accounts.rb create ACCOUNTS.json DOMAIN live-api" unless accounts["member"]

      @settings = settings
      @sent = []
    end

    private

    # Nothing here waits for the search index.
    def publish_searchable_posts = nil
    def not_applicable(_check) = nil

    def outcome(check)
      @sent = []
      result = super
      missing = REQUESTS.fetch(check.id) - @sent
      return result unless result.first == "passed" && missing.any?

      [ "failed", "never answered with success: #{missing.join(', ')}" ]
    end

    # --- The checks ---

    def check_api_phones
      mute = "GET /api/v1/notification_tokens/get_mute_status"
      phones = %w[android huawei].to_h { |kind| [ kind, "smoke-#{kind}-#{@run}" ] }
      api(mute, as: "author", status: 404)
      phones.each { |kind, token| api("POST /api/v1/notification_tokens", as: "author", json: { "notification_token" => token, "platform_type" => kind, "mute" => false }) }
      same("the phones are muted", api(mute, as: "author")["mute"], false)
      api("POST /api/v1/notification_tokens/update_mute", as: "author", json: { "mute" => true })
      same("the phones are muted", api(mute, as: "author")["mute"], true)
      api(mute, as: "viewer", status: 404)

      api("DELETE /api/v1/notification_tokens/reset_device_tokens/:platform_type", as: "author", ids: { platform_type: "android" })
      revoke = "POST /api/v1/notification_tokens/revoke_token"
      api(revoke, as: "author", json: { "notification_token" => phones["android"] }, status: 404)
      api(revoke, as: "viewer", json: { "notification_token" => phones["huawei"] }, status: 404)
      api(revoke, as: "author", json: { "notification_token" => phones["huawei"] })
      api(mute, as: "author", status: 404)
      nil
    end

    def check_api_mail_choice = switched("GET /api/v1/patchwork/email_settings", "POST /api/v1/patchwork/email_settings/notification", "allowed")
    def check_api_alttext = switched("GET /api/v1/patchwork/alttext_settings", "POST /api/v1/patchwork/alttext_settings/alttext", "enabled")

    def check_api_language
      # Mastodon offers the user's language for new posts.
      stored = -> { call(:get, "/api/v1/preferences", as: "author")["posting:default:language"] }
      %w[fr cy].each do |language|
        same("the answered language", api("POST /api/v1/user_locales", as: "author", json: { "lang" => language }).dig("data", "locale"), language)
        same("the stored language", stored.call, language)
      end
      api("POST /api/v1/user_locales", as: "author", json: { "lang" => "xx-smoke" }, status: 400)
      same("the language after an unknown one", stored.call, "cy")
      nil
    end

    def check_api_newsroom_news
      %w[leicester_notification article_notifications].each do |setting|
        path = "/api/v1/accounts/#{setting}"
        read = ->(app) { api("GET #{path}", as: "author", query: { "app_name" => app }).dig("data", setting) }
        same("#{setting} before", read.call("newsmast"), false)
        [ true, false, true ].each do |choice|
          api("POST #{path}", as: "author", json: { "app_name" => "newsmast", "allowed" => choice })
          same(setting, read.call("newsmast"), choice)
          same("#{setting} of another app", read.call("leicester"), false)
        end
        api("POST #{path}", as: "author", json: { "app_name" => "unknown", "allowed" => true }, status: 400)
      end
      # Neither setting may replace the other.
      same("leicester_notification at the end", api("GET /api/v1/accounts/leicester_notification", as: "author", query: { "app_name" => "newsmast" }).dig("data", "leicester_notification"), true)
      nil
    end

    def check_api_badge
      fields = { "0" => { "name" => "Status", "value" => "Pending" }, "1" => { "name" => "Pronouns", "value" => "they/them" } }
      expect_status(200, "PATCH", "/api/v1/accounts/update_credentials", token_of("author"), json: { "fields_attributes" => fields })
      stored = -> { call(:get, "/api/v1/accounts/verify_credentials", as: "author").dig("source", "fields").map { |field| field["name"] } }
      same("the profile's fields before", stored.call, %w[Status Pronouns])
      api("DELETE /api/v1/accounts/remove_badge", as: "author")
      same("the profile's fields", stored.call, %w[Pronouns])
      nil
    end

    def check_api_private_messages
      author, viewer = %w[author viewer].map { |label| @accounts.fetch(label) }
      find = "GET /api/v1/patchwork/conversations/check_conversation"
      # A message from somebody the reader doesn't follow waits as a request.
      call(:post, "/api/v1/accounts/#{author['id']}/follow", as: "viewer", json: {})
      same("the conversation before", api(find, as: "viewer", query: { "target_account_id" => author["id"] }), {})
      text = "Synthetic private message #{@run}"
      publish({ "status" => "@#{viewer['username']} #{text}", "visibility" => "direct" })
      found = nil
      wait_for(FEED_WAIT, "the message didn't arrive; is Sidekiq running?") { (found = api(find, as: "viewer", query: { "target_account_id" => author["id"] })).any? }
      expect(found.dig("last_status", "content").to_s.include?(text), "the conversation has another message")
      same("the conversation is unread", found["unread"], true)
      read_all = "POST /api/v1/patchwork/conversations/read_all"
      same("conversations that somebody else marked", api(read_all, as: "admin")["updated_count"], 0)
      unread = -> { call(:get, "/api/v1/conversations", as: "viewer").map { |one| one["unread"] } }
      same("the reader's unread conversations", unread.call, [ true ])
      same("marked conversations", api(read_all, as: "viewer").slice("success", "updated_count"), { "success" => true, "updated_count" => 1 })
      same("the reader's unread conversations", unread.call, [ false ])
      nil
    end

    def check_api_reactions
      status = publish({ "status" => "Synthetic post with reactions #{@run}" })
      path = "/api/v1/patchwork/statuses/:status_id/reactions/:id"
      react = ->(verb, name, **options) { api("#{verb} #{path}", as: "viewer", ids: { status_id: status["id"], id: CGI.escape(name) }, **options) }
      shown = lambda do |reader|
        posts = call(:get, "/api/v1/accounts/#{@accounts.dig('author', 'id')}/statuses", as: reader)
        posts.find { |one| one["id"] == status["id"] }.to_h["patchwork_post_reactions"]
      end
      same("the reactions before", shown.call("viewer"), [])
      same("the answered reaction", react.call("PUT", "👍").dig("data", "name"), "👍")
      same("the reactions", shown.call("viewer"), [ { "name" => "👍", "count" => 1, "me" => true } ])
      same("the reactions for the author", shown.call("author"), [ { "name" => "👍", "count" => 1, "me" => false } ])
      react.call("PATCH", "😂")
      react.call("PUT", "smoke", status: 422)
      same("the reactions after a change", shown.call("viewer"), [ { "name" => "😂", "count" => 1, "me" => true } ])
      react.call("DELETE", "👍", status: 404)
      react.call("DELETE", "😂")
      same("the reactions after removing it", shown.call("viewer"), [])
      nil
    end

    def check_api_drafts
      one = "/api/v1/drafted_statuses/:id"
      save = lambda do |request, text, **options|
        draft = api(request, as: "author", json: { "status" => text, "visibility" => "unlisted" }, **options)
        created("drafted_statuses", draft)
        same("the text of the draft", api("GET #{one}", as: "author", ids: { id: draft["id"] }).dig("params", "text"), text)
        same("the drafts", api("GET /api/v1/drafted_statuses", as: "author").flat_map { |day| day["datas"].map { |item| item["id"] } }, [ draft["id"] ])
        draft["id"]
      end
      id = save.call("POST /api/v1/drafted_statuses", "Synthetic draft one #{@run}")
      id = save.call("PATCH #{one}", "Synthetic draft two #{@run}", ids: { id: id })
      id = save.call("PUT #{one}", "Synthetic draft three #{@run}", ids: { id: id })

      other = { "status" => "Synthetic theft #{@run}", "visibility" => "unlisted" }
      api("GET #{one}", as: "viewer", ids: { id: id }, status: 404)
      api("PUT #{one}", as: "viewer", ids: { id: id }, json: other, status: 404)
      api("DELETE #{one}", as: "viewer", ids: { id: id }, status: 404)
      api("POST #{one}/publish", as: "viewer", ids: { id: id }, json: other, status: 404)
      same("the drafts of somebody else", api("GET /api/v1/drafted_statuses", as: "viewer"), [])

      text = "Synthetic published draft #{@run}"
      status = created("statuses", api("POST #{one}/publish", as: "author", ids: { id: id }, json: { "status" => text, "visibility" => "unlisted" }))
      expect(call(:get, "/api/v1/statuses/#{status['id']}", as: "viewer")["content"].to_s.include?(text), "the published draft has another text")
      same("the drafts after publishing", api("GET /api/v1/drafted_statuses", as: "author"), [])
      id = save.call("POST /api/v1/drafted_statuses", "Synthetic unwanted draft #{@run}")
      api("DELETE #{one}", as: "author", ids: { id: id })
      same("the drafts after deleting", api("GET /api/v1/drafted_statuses", as: "author"), [])
      nil
    end

    def check_api_for_you
      # The admin follows nobody, so only the choice brings the post there.
      chosen, other = Array.new(2) { |number| publish({ "status" => "Synthetic chosen post #{number} #{@run}", "visibility" => "public", "local_only" => true }) }
      feed = -> { api("GET /api/v1/timelines/for_you_custom_timeline", as: "admin").map { |status| status["id"] } & [ chosen["id"], other["id"] ] }
      add = "POST /api/v1/custom_statuses/add_custom_boost_bot_status"
      remove = "POST /api/v1/custom_statuses/remove_custom_boost_bot_status"
      same("the feed before", feed.call, [])
      api(add, json: { "status_url" => chosen["url"], "client_id" => @accounts["client_id"], "client_secret" => "wrong" }, status: 401)
      same("the feed after a wrong secret", feed.call, [])
      api(add, as: "author", json: app_credentials.merge("status_url" => chosen["url"]))
      same("the feed", feed.call, [ chosen["id"] ])
      api(remove, json: { "status_id" => chosen["id"], "client_id" => @accounts["client_id"], "client_secret" => "wrong" }, status: 401)
      same("the feed after a wrong secret", feed.call, [ chosen["id"] ])
      api(remove, json: app_credentials.merge("status_id" => chosen["id"]))
      same("the feed after removing the post", feed.call, [])
      nil
    end

    def check_api_servers_feed
      path = "GET /api/v1/timelines/instances_timeline"
      status = publish({ "status" => "Synthetic post for the servers feed #{@run}" })
      wait_for(FEED_WAIT, "the author's own post didn't arrive; is Sidekiq running?") { api(path, as: "author").any? { |one| one["id"] == status["id"] } }
      expect(api(path, as: "admin").none? { |one| one["id"] == status["id"] }, "somebody who doesn't follow the author got the post")
      api(path, as: "author", query: { "domain" => "unknown.example.com" }, status: 400)
      "that posts of another server arrive isn't checked here"
    end

    def check_api_video_feed
      prefix = @settings["VIDEO_LOCAL_TIMELINE_URL_PREFIXES"].split(",").first
      feed = -> { api("GET /api/v1/timelines/video_local_timeline", as: "viewer").map { |status| status["id"] } }
      video, other = [ "#{prefix}/w/#{@run}", "https://other.invalid/w/#{@run}" ].map do |link|
        publish({ "status" => "Synthetic video #{link}", "visibility" => "public", "local_only" => true })
      end
      same("the feed", feed.call & [ video["id"], other["id"] ], [ video["id"] ])
      expect_status(200, "DELETE", "/api/v1/statuses/#{video['id']}", token_of("author"))
      wait_for(FEED_WAIT, "a deleted post is still in the feed") { !feed.call.include?(video["id"]) }
      nil
    end

    def check_api_starter_packs
      packs = api("GET /api/v1/channels/starter_packs_channels", as: "viewer").fetch("data")
      expect(packs.any?, "there is no starter pack")
      packs.each do |pack|
        detail = api("GET /api/v1/channels/:id/starter_packs_detail", as: "viewer", ids: { id: pack["id"] })
        same("the pack #{pack['id']}", detail["channel"], pack)
        expect(detail["followers"].is_a?(Array) && detail["followers"].any?, "the pack #{pack['id']} has no accounts")
      end
      api("GET /api/v1/channels/:id/starter_packs_detail", as: "viewer", ids: { id: "0" }, status: 404)
      "#{packs.size} packs"
    end

    def check_api_local_only_setting
      # Without the dashboard's record, the setting is off.
      same("the setting", api("GET /api/v1/local_only_posts/getLocalOnlySetting", as: "viewer"), { "local_only" => false })
      "off, as on a server without the setting"
    end

    def check_api_suspension
      member = @accounts.fetch("member")
      ids = { id: member["id"] }
      suspend, unsuspend = %w[suspend unsuspend].map { |action| "POST /api/v1/patchwork/accounts/:id/#{action}" }
      own = "/api/v1/accounts/verify_credentials"
      quiet = { "text" => "Synthetic suspension", "send_email_notification" => false }
      api(suspend, ids: ids, json: quiet, status: 400)
      api(suspend, ids: ids, json: quiet.merge("client_id" => @accounts["client_id"], "client_secret" => "wrong"), status: 401)
      expect_status(200, "GET", own, member["token"])
      same("the answer", api(suspend, ids: ids, json: quiet.merge(app_credentials))["data"], { "id" => member["id"], "username" => member["username"], "acct" => member["username"], "suspended" => true })
      expect_status(403, "GET", own, member["token"])
      same("the account for others", call(:get, "/api/v1/accounts/#{member['id']}", as: "viewer")["suspended"], true)
      api(suspend, ids: ids, json: quiet.merge(app_credentials), status: 422)
      api(unsuspend, ids: ids, json: { "client_id" => @accounts["client_id"], "client_secret" => "wrong" }, status: 401)
      expect_status(403, "GET", own, member["token"])
      same("the account is suspended", api(unsuspend, ids: ids, json: app_credentials).dig("data", "suspended"), false)
      expect_status(200, "GET", own, member["token"])
      nil
    end

    def check_api_webhooks
      now = Time.now.to_i.to_s
      article = { "post" => { "current" => { "id" => "smoke-#{@run}", "title" => "Synthetic article" } } }
      signed = ->(secret) { { "X-Ghost-Signature" => "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', secret, "#{JSON.generate(article)}#{now}")}, t=#{now}" } }
      ghost = "POST /api/v1/ghost_webhooks"
      api(ghost, json: article, status: 401)
      api(ghost, json: article, headers: signed.call("wrong"), status: 401)
      same("the answer", api(ghost, json: article, headers: signed.call(@settings["GHOST_WEBHOOK_SECRET"])), { "message" => "Webhook received" })

      wordpress = "POST /api/v1/wordpress_webhooks"
      post = { "post_id" => 1, "post" => { "post_title" => "Synthetic article" } }
      api(wordpress, json: post, status: 401)
      api(wordpress, json: post.merge("auth_token" => "wrong"), status: 401)
      same("the answer", api(wordpress, json: post.merge("auth_token" => @settings["WP_WEBHOOK_TOKEN"])), { "message" => "Webhook received" })
      "that phones get the article isn't checked here"
    end

    def check_api_members
      sub = SecureRandom.uuid
      name = "member_#{@run}"
      free = -> { api("GET /api/v1/camfed/usernames/:username/availability", ids: { username: name }) }
      person = { "sub" => sub, "username" => name, "email" => nil, "display_name" => "Synthetic member" }
      provision = "POST /api/v1/camfed/provision"
      same("the name is free", free.call, { "available" => true })
      api(provision, json: person, headers: member_signature(person, secret: "wrong"), status: 401)
      api(provision, json: person, headers: member_signature(person, at: Time.now.to_i - 400), status: 401)
      same("the name after refused requests", free.call, { "available" => true })

      made = api(provision, json: person, headers: member_signature(person))
      same("the new member", made.slice("username", "created", "status"), { "username" => name, "created" => true, "status" => "active" })
      same("the name", free.call, { "available" => false, "reason" => "taken" })
      same("the member again", api(provision, json: person, headers: member_signature(person)).slice("account_id", "created"), { "account_id" => made["account_id"], "created" => false })

      accept = "POST /api/v1/camfed/members/:sub/role"
      member = { "role" => "member" }
      stored_role = -> { call(:get, "/api/v1/admin/accounts/#{made['account_id']}", as: "admin").dig("role", "name").to_s }
      expect(stored_role.call.end_with?("pending"), "a new member has the role #{stored_role.call.inspect}")
      api(accept, ids: { sub: sub }, json: member, headers: member_signature(member, secret: "wrong"), status: 401)
      expect(stored_role.call.end_with?("pending"), "a wrong signature changed the role")
      api(accept, ids: { sub: sub }, json: member, headers: member_signature(member))
      same("the role of an accepted member", stored_role.call, "")

      profile = -> { call(:get, "/api/v1/accounts/#{made['account_id']}", as: "viewer")["suspended"] == true }
      suspend = "POST /api/v1/camfed/members/:sub/suspend"
      api(suspend, ids: { sub: sub }, json: { "client_id" => @accounts["client_id"], "client_secret" => "wrong" }, status: 401)
      same("the member is suspended", profile.call, false)
      api(suspend, ids: { sub: sub }, json: app_credentials.merge("send_email_notification" => false))
      same("the member is suspended", profile.call, true)

      remove = "DELETE /api/v1/camfed/members/:sub"
      api(remove, ids: { sub: sub }, json: { "client_id" => @accounts["client_id"], "client_secret" => "wrong" }, status: 401)
      same("the name before deleting", free.call["available"], false)
      same("the answer", api(remove, ids: { sub: sub }, json: app_credentials, status: 202), { "account_id" => made["account_id"], "status" => "deleting" })
      wait_for(FEED_WAIT, "the member wasn't deleted; is Sidekiq running?") { free.call["available"] }
      nil
    end

    def check_api_relays
      # The check's own admin isn't the owner either.
      %w[author admin].each do |label|
        api("POST /api/v1/patchwork/relays", as: label, json: { "inbox_url" => "https://relay.invalid/inbox" }, status: 403)
        api("DELETE /api/v1/patchwork/relays/:id", as: label, ids: { id: "0" }, status: 403)
      end
      "adding one isn't checked: it would contact the relay"
    end

    def check_api_visitors
      requests = REQUESTS.except(*OTHER_CALLERS).values.flatten.grep_v(OTHER_CALLER)
      wrong = requests.filter_map do |request|
        verb, path = request.split(" ", 2)
        code = send_request_as(nil, verb, path.gsub(/:\w+/, "0"), json: verb == "GET" ? nil : {}).code
        wanted = REFUSED_WITH_422.include?(path.split("/")[3]) ? 422 : 401
        "#{request} answered #{code}, not #{wanted}" unless code == wanted
      end
      expect(wrong.empty?, wrong.join("; "))
      "#{requests.size} requests"
    end

    # --- Helpers ---

    # Sends a request of the collection, named as there, and returns its answer.
    # Only a request that was answered with success counts as sent.
    def api(request, as: nil, ids: {}, status: 200, **options)
      verb, path = request.split(" ", 2)
      path = path.gsub(/:(\w+)/) { ids.fetch(Regexp.last_match(1).to_sym) }
      answer = expect_status(status, verb, path, as && token_of(as), **options)
      @sent |= [ request ] if (200..299).cover?(status)
      answer
    end

    def expect_status(status, verb, path, token, **options)
      response = send_request_as(token, verb, path, **options)
      shown = path.split("?").first
      raise Failed, "#{verb} #{shown} answered #{response.code}, not #{status}: #{response.body.to_s.gsub(/\s+/, ' ')[0, 200]}" unless response.code == status

      response.json.nil? ? raise(Failed, "#{verb} #{shown} didn't answer with JSON") : response.json
    end

    def send_request_as(token, verb, path, **options)
      (token ? @client : @client.anonymous).public_send(verb.downcase, path, token: token, **options.compact)
    end

    def same(what, actual, wanted) = expect(actual == wanted, "#{what}: got #{actual.inspect[0, 200]}, expected #{wanted.inspect[0, 200]}")
    def token_of(label) = @accounts.fetch(label).fetch("token")
    def app_credentials = @accounts.slice("client_id", "client_secret")

    # Each way twice, so that the setting's value before doesn't matter.
    def switched(read, write, name)
      [ true, false, true, false ].each do |choice|
        api(write, as: "author", json: { name => choice })
        same("the stored choice", api(read, as: "author")["data"], choice)
      end
      nil
    end

    def member_signature(body, secret: @settings["COMMUNITY_HMAC_SECRET"], at: Time.now.to_i)
      { "X-CAMA-Timestamp" => at.to_s, "X-CAMA-Signature" => OpenSSL::HMAC.hexdigest("SHA256", secret, "#{at}.#{JSON.generate(body)}") }
    end
  end
end
