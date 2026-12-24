# frozen_string_literal: true

require "json"
require "securerandom"
require_relative "../staging/smoke_client"

module Federation
  # What one server sends to another, tried with two real ones: the author is on
  # `home`, and a follower on `away`.
  #
  # That something did not arrive proves nothing by itself, because a broken
  # connection looks the same. So every check needs public posts that arrived
  # before and after everything else, and servers with nothing left to send.
  # Then it looks in three places: what `home` stored, what `away` stored, and
  # every request between them.
  class Checks
    class Failed < StandardError; end

    ALL = {
      "fed-public" => "A public post arrives on the other server with its picture, and so does a reply",
      "fed-edit" => "An edit of a public post arrives",
      "fed-delete" => "A deleted public post is deleted on the other server too",
      "fed-fetch" => "The other server can fetch a public post that it was never sent",
      "fed-local-only-post" => "A local-only post isn't sent, even when it mentions a follower on the other server",
      "fed-local-only-media" => "The picture of a local-only post isn't sent or fetched",
      "fed-local-only-reply" => "A local-only reply to a public post isn't sent",
      "fed-local-only-edit" => "An edit of a local-only post isn't sent",
      "fed-local-only-boost" => "A boost of a local-only post isn't sent",
      "fed-local-only-redraft" => "A public post that is redrafted as local-only disappears from the other server, and the new one isn't sent",
      "fed-local-only-fetch" => "The other server is told that a local-only post doesn't exist"
    }.freeze

    # client: a StagingSmoke::Client. accounts: from smoke_accounts.rb.
    Server = Struct.new(:client, :domain, :accounts, keyword_init: true)

    # The smallest PNG: one pixel.
    PICTURE = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

    # state: server name => what server_state.rb wrote, once that server has
    # nothing left to do. log: the requests that the proxy has seen.
    def initialize(home:, away:, state:, log:, wait: 60, sleeper: method(:sleep), clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @servers = { home: home, away: away }
      @state = state
      @log = log
      @wait = wait
      @sleeper = sleeper
      @clock = clock
      @run = SecureRandom.hex(4)
      @posts = {}
    end

    def run
      problem = attempt { prepare }
      ALL.map do |id, title|
        started = @clock.call
        failure = problem || attempt { send("check_#{id.delete_prefix('fed-').tr('-', '_')}") }
        { "id" => id, "title" => title, "status" => failure ? "failed" : "passed", "detail" => failure.to_s, "seconds" => (@clock.call - started).round(1) }
      end
    end

    private

    # Why it failed, or nil.
    def attempt
      yield
      nil
    rescue Failed, StagingSmoke::Error => e
      e.message
    rescue StandardError => e
      "#{e.class}: #{e.message}"
    end

    # --- What happens on home, all of it before the first check. ---

    def prepare
      follow
      # Everything public first, so that what is changed later was really there.
      publish(:public, media: upload(:public))
      %i[edited deleted redrafted].each { |name| publish(name) }
      %i[public edited deleted redrafted].each { |name| arrive(name) }

      publish(:reply, in_reply_to_id: id(:public))
      edit(:edited)
      call(:home, :delete, "/api/v1/statuses/#{id(:deleted)}", as: "author")
      stay_local
      publish(:unsent, as: "viewer")
      publish(:unsent_local, as: "viewer", local_only: true)

      # Sent after all the rest, so the connection worked until the end.
      publish(:last)
      arrive(:last)
      # In this order: what home still sends keeps away busy.
      @stored = %i[home away].to_h { |name| [ name, @state.call(name) ] }
      @requests = @log.call
      prove_connection
    end

    def stay_local
      follower = "@#{person(:away, 'viewer')['username']}@#{@servers[:away].domain}"
      publish(:local, text: "#{follower} #{word(:local)}", local_only: true)
      publish(:local_picture, media: upload(:local_picture), local_only: true)
      publish(:local_reply, in_reply_to_id: id(:public), local_only: true)
      publish(:local_edited, local_only: true)
      edit(:local_edited)
      publish(:local_boosted, local_only: true)
      @boost = call(:home, :post, "/api/v1/statuses/#{id(:local_boosted)}/reblog", as: "author", json: {})
      # What "Delete & redraft" does in the apps.
      call(:home, :delete, "/api/v1/statuses/#{id(:redrafted)}", as: "author")
      publish(:redraft, local_only: true)
    end

    def follow
      author = person(:home, "author")["username"]
      found = nil
      wait_for("#{@servers[:away].domain} can't find @#{author}@#{@servers[:home].domain}") do
        found = search("accounts", "@#{author}@#{@servers[:home].domain}").first
      end
      call(:away, :post, "/api/v1/accounts/#{found['id']}/follow", as: "viewer", json: {})
      wait_for("the follow request wasn't accepted") do
        call(:away, :get, "/api/v1/accounts/relationships", as: "viewer", query: { "id[]" => found["id"] }).first&.fetch("following")
      end
    end

    def arrive(name)
      wait_for("the public post \"#{name}\" didn't arrive, so nothing here says what is kept from the other server") do
        call(:away, :get, "/api/v1/timelines/home", as: "viewer", query: { "limit" => "40" }).any? { |post| post["content"].include?(word(name)) }
      end
    end

    def prove_connection
      @stored.each do |name, state|
        domain = @servers[name].domain
        expect(state["sidekiq"].to_i.positive?, "Sidekiq isn't running on #{domain}")
        expect(state["drained"], "#{domain} still had work to do")
        expect(state["retrying"] == [], "#{domain} will try again later: #{state['retrying'].tally.map { |job, count| "#{count} #{job}" }.join(', ')}")
        expect(state["author"], "#{domain} doesn't know the author")
      end
      expect(stored(:away, :last).any?, "the last public post isn't in the database of #{@servers[:away].domain}")
      expect(sent(word(:last)).any? { |request| request["status"].start_with?("2") }, "the proxy's log doesn't show the last public post")
    end

    # --- The checks ---

    def check_public
      expect(stored(:away, :public).one?, "the post is there #{stored(:away, :public).size} times")
      picture = pictures(:away, :public)
      expect(picture.one? && picture.first["remote_url"] == @posts[:public]["media_attachments"].first["url"], "its picture isn't there")
      expect(fetched(:public).any?, "the other server didn't fetch its picture")
      expect(stored(:away, :reply).one?, "the reply is there #{stored(:away, :reply).size} times")
    end

    def check_edit
      texts = stored(:away, :edited).map { |post| post["text"] }
      expect(texts.one? && texts.first.include?(changed(:edited)), "the other server still has the old text")
    end

    def check_delete = gone(:deleted)

    def check_fetch
      expect(stored(:away, :unsent).empty? && sent(word(:unsent)).empty?, "the post was sent, so this doesn't show that it can be fetched")
      expect(search("statuses", uri(:unsent)).any? { |post| post["content"].include?(word(:unsent)) }, "the other server can't fetch the post")
    end

    def check_local_only_post = kept(:local)

    def check_local_only_media
      kept(:local_picture)
      expect(pictures(:home, :local_picture).one?, "the post has no picture, so this shows nothing")
      expect(pictures(:away, :local_picture).empty?, "the other server has the picture")
      expect(fetched(:local_picture).empty?, "the other server fetched the picture")
    end

    def check_local_only_reply
      expect(@posts[:local_reply]["in_reply_to_id"] == id(:public), "the post isn't a reply")
      kept(:local_reply)
    end

    def check_local_only_edit
      expect(stored(:home, :local_edited).first.to_h["text"].to_s.include?(changed(:local_edited)), "the post wasn't changed")
      kept(:local_edited)
    end

    def check_local_only_boost
      kept(:local_boosted)
      expect(@stored[:home]["posts"].any? { |post| post["uri"] == @boost["uri"] && post["boost"] }, "the post wasn't boosted")
      expect(sent(@boost["uri"]).empty?, "the boost was sent to the other server")
      expect(@stored[:away]["posts"].none? { |post| post["boost"] }, "the other server has the boost")
    end

    def check_local_only_redraft
      gone(:redrafted)
      kept(:redraft)
    end

    def check_local_only_fetch
      # The same question for a public post must have an answer.
      check_fetch
      expect(@posts[:unsent_local]["local_only"] == true, "the post isn't marked as local-only")
      addresses = [ uri(:unsent_local), @posts[:unsent_local]["url"] ].uniq
      expect(addresses.all? { |address| search("statuses", address).empty? }, "the other server could fetch the post")
      asked = asked_for(addresses)
      expect(asked.any?, "the other server never asked for the post, so this shows nothing")
      expect(asked.all? { |request| request["status"] == "404" }, "the other server was answered with #{asked.map { |request| request['status'] }.uniq.join(', ')}")
      expect(sent(word(:unsent_local)).empty?, "the post was sent to the other server")
    end

    # --- What is where ---

    # The post exists, is local-only, and nothing of it left home.
    def kept(name)
      here = stored(:home, name)
      expect(here.one? && !here.first["deleted"], "the post isn't on its own server")
      expect(here.first["local_only"] == true, "the post wasn't saved as local-only")
      expect(stored(:away, name).empty?, "the other server has the post")
      expect(sent(word(name)).empty? && sent(uri(name)).empty?, "the post was sent to the other server")
    end

    # The post was on away (prepare waited for it), and isn't any more.
    def gone(name)
      expect(stored(:away, name).all? { |post| post["deleted"] }, "the other server still has the deleted post")
    end

    def stored(server, name)
      @stored[server]["posts"].select { |post| post["text"].to_s.include?(word(name)) || post["uri"] == uri(name) }
    end

    def pictures(server, name) = @stored[server]["media"].select { |one| one["description"].to_s.include?(word(name)) }

    # Requests to away with this text in them.
    def sent(text) = @requests.select { |request| request["host"] == @servers[:away].domain && "#{request['path']} #{request['body']}".include?(text) }

    def fetched(name) = requests_of_away(@requests, @posts[name]["media_attachments"].map { |one| one["url"] })
    def asked_for(addresses) = requests_of_away(@log.call, addresses)

    def requests_of_away(requests, addresses)
      paths = addresses.map { |address| URI(address).path }
      requests.select { |request| request["host"] == @servers[:home].domain && request["agent"].include?(@servers[:away].domain) && paths.include?(request["path"].split("?").first) }
    end

    # --- Helpers ---

    # Words of letters and digits only, so that they look the same in HTML, JSON and a log.
    def word(name) = "synthetic#{name.to_s.delete('_')}x#{@run}"
    def changed(name) = "#{word(name)}changed"
    def person(server, label) = @servers[server].accounts.dig("accounts", label)
    def id(name) = @posts.fetch(name)["id"]
    def uri(name) = @posts.fetch(name)["uri"]

    def publish(name, as: "author", text: word(name), media: nil, **fields)
      fields = { status: text, visibility: "public", language: "en", media_ids: [ media ].compact }.merge(fields)
      @posts[name] = call(:home, :post, "/api/v1/statuses", as: as, json: fields)
    end

    def edit(name) = call(:home, :put, "/api/v1/statuses/#{id(name)}", as: "author", json: { status: changed(name) })

    def upload(name)
      boundary = "boundary#{@run}"
      body = [
        "--#{boundary}\r\nContent-Disposition: form-data; name=\"description\"\r\n\r\n#{word(name)}\r\n",
        "--#{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"picture.png\"\r\nContent-Type: image/png\r\n\r\n".b, PICTURE.unpack1("m"),
        "\r\n--#{boundary}--\r\n"
      ].map(&:b).join
      call(:home, :post, "/api/v2/media", as: "author", body: body, headers: { "Content-Type" => "multipart/form-data; boundary=#{boundary}" })["id"]
    end

    def search(type, query) = call(:away, :get, "/api/v2/search", as: "viewer", query: { "q" => query, "type" => type, "resolve" => "true" }).fetch(type)

    def call(server, verb, path, as:, **options)
      response = @servers[server].client.public_send(verb, path, token: person(server, as)["token"], **options)
      return response.json if (200..299).cover?(response.code) && !response.json.nil?

      raise Failed, "#{@servers[server].domain}: #{verb.upcase} #{path} answered #{response.code}: #{response.body.to_s.gsub(/\s+/, ' ')[0, 200]}"
    end

    def expect(condition, message) = condition || raise(Failed, message)

    def wait_for(message)
      deadline = @clock.call + @wait
      until yield
        raise Failed, "#{message} (waited #{@wait} seconds)" if @clock.call >= deadline

        @sleeper.call(1)
      end
    end
  end
end
