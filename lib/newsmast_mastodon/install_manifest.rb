# frozen_string_literal: true

module NewsmastMastodon
  # What `bin/rails newsmast_mastodon:install` writes into a Mastodon host:
  # which gem files are copied where, and how. The install task and
  # bin/check-host-diff both read it, so the checker always knows exactly
  # which host files the installer may change.
  #
  # Plain Ruby with no Rails dependency, so it loads outside a host.
  module InstallManifest
    MARKER = ".newsmast_mastodon_installed"

    MARKER_TEMPLATE = <<~CONTENT
      # This file indicates that newsmast_mastodon has been installed
      # Generated at: %<generated_at>s
      # Do not delete this file unless you want to re-run the installation
    CONTENT

    # Chewy indexes: every gem file here is copied to CHEWY_TARGET with the
    # NewsmastMastodon:: namespace removed from the class name.
    CHEWY_SOURCE = "app/chewy/newsmast_mastodon"
    CHEWY_TARGET = "app/chewy"

    # Frontend and view overrides, copied byte for byte.
    COPIES = [
      {
        label: "JS",
        source_root: "app/javascript/newsmast_mastodon/mastodon",
        target_root: "app/javascript/mastodon",
        files: %w[
          actions/compose.js
          reducers/compose.js
          features/compose/components/compose_form.jsx
          features/compose/containers/compose_form_container.js
          features/status/components/detailed_status.tsx
          features/compose/components/federated_dropdown.jsx
          features/compose/containers/federated_dropdown_container.js
        ]
      },
      {
        label: "VIEW",
        source_root: "app/views",
        target_root: "app/views",
        files: %w[admin/shared/_status.html.haml]
      }
    ].freeze

    Entry = Struct.new(:label, :source, :target, :transform, keyword_init: true)

    module_function

    # Every file the installer writes, as gem-relative source and
    # host-relative target paths. chewy_files: the gem's CHEWY_SOURCE/*.rb
    # file names (the installer globs them).
    def entries(chewy_files)
      chewy = chewy_files.sort.map do |name|
        Entry.new(label: "CHEWY", source: File.join(CHEWY_SOURCE, name), target: File.join(CHEWY_TARGET, name), transform: :chewy)
      end
      copies = COPIES.flat_map do |group|
        group[:files].map do |file|
          Entry.new(label: group[:label], source: File.join(group[:source_root], file),
                    target: File.join(group[:target_root], file), transform: nil)
        end
      end
      chewy + copies
    end

    # The content the installer writes for an entry, from the gem file's content.
    def installed_content(entry, source_content)
      entry.transform == :chewy ? chewy_transform(source_content) : source_content
    end

    # The host consumes the indexes as top-level constants.
    def chewy_transform(content)
      content.gsub(/class\s+NewsmastMastodon::(\w+Index)\s+</, 'class \1 <')
    end

    def marker_content(generated_at)
      format(MARKER_TEMPLATE, generated_at: generated_at)
    end

    # True when text is a marker the installer wrote, at any time.
    def marker?(text)
      text.sub(/^# Generated at: .*$/, "# Generated at: %<generated_at>s") == MARKER_TEMPLATE
    end
  end
end
