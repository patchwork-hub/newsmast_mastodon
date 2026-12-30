# frozen_string_literal: true

# Install task: copy Chewy indexes and frontend overrides from the
# newsmast_mastodon gem into the host Mastodon application.
require "fileutils"
require "newsmast_mastodon/install_manifest"

namespace :newsmast_mastodon do
  desc "Install newsmast_mastodon Chewy indexes and frontend overrides into the host Mastodon app"
  task install: :environment do
    # Verify running in a Mastodon host app context
    unless Object.const_defined?("Mastodon::Version")
      abort(
        "ERROR: newsmast_mastodon:install must be run in a Mastodon host application.\n" \
        "This command copies UI-related files and Chewy indexes from the gem into the host app.\n" \
        "\n" \
        "Setup steps:\n" \
        "  1. Add to your Mastodon app's Gemfile:\n" \
        "       #{NewsmastMastodon::InstallInstructions.gemfile_pin}\n" \
        "  2. Run: bundle install\n" \
        "  3. Run: bin/rails newsmast_mastodon:install\n" \
        "  4. Run: bin/rails db:migrate\n"
      )
    end

    spec = Gem.loaded_specs["newsmast_mastodon"]
    abort "newsmast_mastodon gem not found" unless spec

    gem_root = spec.full_gem_path

    install_chewy_indexes!(gem_root)
    install_frontend_overrides!(gem_root)
    create_marker_file!

    puts "\nnewsmast_mastodon has been successfully installed."
    puts "\n" + "=" * 70
    puts "NEXT STEPS"
    puts "=" * 70
    puts "1. Run database migrations:"
    puts "     bin/rails db:migrate"
    puts "\n2. Rebuild frontend assets with the updated files:"
    puts "     yarn build:development  # or yarn build:production"
    puts "\n3. Restart your Mastodon instance"
    puts "=" * 70
  end

  # =============================================
  # Chewy indexes installation
  # =============================================
  # What gets copied, and how, is in NewsmastMastodon::InstallManifest, which
  # bin/check-host-diff also reads.
  def install_chewy_indexes!(gem_root)
    manifest         = NewsmastMastodon::InstallManifest
    source_path      = File.join(gem_root, manifest::CHEWY_SOURCE)
    destination_path = Rails.root.join(manifest::CHEWY_TARGET)

    unless Dir.exist?(source_path)
      puts "Skipping Chewy install (source directory not found: #{source_path})"
      return
    end

    FileUtils.mkdir_p(destination_path)
    puts "Copying and transforming Chewy index files from newsmast_mastodon gem..."

    chewy_files = Dir.glob(File.join(source_path, "*.rb")).map { |file| File.basename(file) }
    manifest.entries(chewy_files).select { |entry| entry.transform == :chewy }.each do |entry|
      content = manifest.installed_content(entry, File.read(File.join(gem_root, entry.source)))
      File.write(Rails.root.join(entry.target), content)
      puts "  ✓ Transformed #{File.basename(entry.target)}"
    end

    puts "✓ Chewy indexes copied to #{destination_path}/"
  end

  # =============================================
  # Frontend overrides installation
  # =============================================
  def install_frontend_overrides!(gem_root)
    puts "\nApplying newsmast_mastodon frontend overrides..."

    missing_files = []

    NewsmastMastodon::InstallManifest::COPIES.each do |group|
      puts "\n#{group[:label]} overrides"

      group[:files].each do |file|
        source = File.join(gem_root, group[:source_root], file)
        target = Rails.root.join(group[:target_root], file)

        unless File.exist?(source)
          puts "  ❌ Missing: #{file}"
          missing_files << { group: group[:label], file: file, path: source }
          next
        end

        FileUtils.mkdir_p(File.dirname(target))
        FileUtils.cp(source, target)

        puts "  ✓ Copied: #{file}"
      end
    end

    # Fail if critical UI files are missing
    if missing_files.any?
      puts "\n" + "=" * 70
      puts "ERROR: Missing critical UI files"
      puts "=" * 70
      missing_files.each do |file_info|
        puts "  - [#{file_info[:group]}] #{file_info[:file]}"
        puts "    Path: #{file_info[:path]}"
      end
      abort(
        "\nThe newsmast_mastodon gem appears to be incomplete or corrupted.\n" \
        "Please verify the gem installation and try again."
      )
    end
  end

  def create_marker_file!
    marker_path = Rails.root.join(NewsmastMastodon::InstallManifest::MARKER)
    File.write(marker_path, NewsmastMastodon::InstallManifest.marker_content(Time.current))
    puts "✓ Created installation marker: #{NewsmastMastodon::InstallManifest::MARKER}"
  end
end

# ============================================
# Backward-compatibility aliases
# ============================================
# These tasks maintain compatibility with existing documentation
# and scripts that use older task names.

namespace :local_only_posts do
  desc "Alias: Install local_only_posts features (delegates to newsmast_mastodon:install)"
  task install: "newsmast_mastodon:install"
end

namespace :content_filters do
  desc "Alias: Install content_filters features (delegates to newsmast_mastodon:install)"
  task install: "newsmast_mastodon:install"
end
