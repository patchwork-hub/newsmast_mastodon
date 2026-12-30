# frozen_string_literal: true

require_relative "host_diff"

module NewsmastUpgrade
  # Inspect the installed release without evaluating the tenant's Gemfile or
  # copying untrusted URLs or lockfile diagnostics into a report.
  module HostPin
    module_function

    def read(host, gem_root, version)
      tag = declared_tag(File.join(host, "Gemfile"))
      unless tag && version && tag.match?(/\Av#{Regexp.escape(version)}\.\d+\z/)
        raise Blocked, "Gemfile must pin the approved repository and a released vX.Y.Z.N tag for the host version."
      end

      source = HostDiff::GemSource.new(gem_root, tag: tag)
      lock = File.read(File.join(host, "Gemfile.lock"))
      entries = lock.scan(/^    newsmast_mastodon \(/)
      unless entries.one? && HostDiff.check_lockfile(lock, source, :release, []).empty?
        raise Blocked, "Gemfile.lock must resolve the approved repository, #{tag}, its revision and gem version."
      end

      section = lock.split(/\n(?=\S)/).find { |s| s.match?(/^    newsmast_mastodon \(/) }
      { "repository" => NewsmastMastodon::InstallInstructions::REPOSITORY, "tag" => tag,
        "version" => tag.delete_prefix("v"), "revision" => section[/^  revision: (\h+)$/, 1], "commit" => source.revision }
    rescue HostDiff::Error
      raise Blocked, "Cannot resolve the host's release tag in the local gem checkout. Check the release and fetch tags."
    rescue SystemCallError
      raise Blocked, "Cannot read the host Gemfile or Gemfile.lock."
    end

    def declared_tag(path)
      result = Prism.parse(File.read(path))
      return unless result.success?

      calls = HostDiff.gem_calls(result.value)
      call = calls.first
      return unless calls.one? && result.value.statements.body.include?(call) && !call.block

      args = call.arguments.arguments
      return unless args.size == 2 && args.last.is_a?(Prism::KeywordHashNode)
      return unless args.last.elements.size == 2 && args.last.elements.all? do |pair|
        pair.is_a?(Prism::AssocNode) && pair.key.is_a?(Prism::SymbolNode) && pair.value.is_a?(Prism::StringNode)
      end

      options = HostDiff.gem_options(call)
      options["tag"] if options["git"] == NewsmastMastodon::InstallInstructions::REPOSITORY
    end
  end
end
