# frozen_string_literal: true

# What this gem adds to Mastodon or changes in it, to compare with what the
# features in config/features cover.
#
# `from_files` reads the source: services, workers, feature flags, installed
# files and the modules of config/initializers/prepend_concerns.rb.
# `from_host` asks a booted Mastodon for what the source doesn't show: the
# routes, with Mastodon's own that they answer instead, and every class that
# has a module of this gem. The host specs write it (spec/rails_helper.rb).
#
# Needs Prism for `from_files`, which comes with Ruby 3.3.

require "yaml"

module FeatureInventory
  ROOT = File.expand_path("../..", __dir__)
  # Modules for Mastodon's classes, which are listed as overrides.
  EXTENSIONS = %r{\A(?:concerns|overrides)/}
  FLAG = /["']([A-Z][A-Z0-9_]*_(?:ENABLED|DISABLED))["']/
  NAMESPACE = %r{\Anewsmast_mastodon/(?:api/v1/)?}

  # Classes of this gem's own namespace, and of the specs that ask.
  NOT_MASTODON = /\A(?:NewsmastMastodon|RSpec)(?:::|\z)/
  # Some classes have a method of their own called name.
  NAME = Module.instance_method(:name)

  module_function

  def name_of(mod) = NAME.bind_call(mod)

  def from_files(root = ROOT)
    { "services" => ruby_files(root, "app/services/newsmast_mastodon"), "workers" => ruby_files(root, "app/workers/newsmast_mastodon"),
      "flags" => flags(root), "overrides" => overrides(root) }.transform_values { |names| named(names) }
  end

  def named(names) = names.uniq.sort.map { |name| { "name" => name } }

  def ruby_files(root, dir)
    Dir.glob("**/*.rb", base: File.join(root, dir)).grep_v(EXTENSIONS).map { |path| path.delete_suffix(".rb") }
  end

  # Settings that turn something on or off, by their name.
  def flags(root)
    Dir.glob("{app,lib,config}/**/*.{rb,rake,haml,erb}", base: root).flat_map { |path| File.read(File.join(root, path), encoding: "UTF-8").scan(FLAG).flatten }
  end

  def overrides(root)
    initializer = File.join(root, "config/initializers/prepend_concerns.rb")
    baselines = File.join(root, "config/override_baselines.yml")
    return [] unless File.file?(initializer) && File.file?(baselines)

    require_relative "../upgrade/method_drift"
    MethodDrift.hooks(initializer).map { |host_class, mod, _| "#{host_class} < #{mod}" } + YAML.safe_load_file(baselines)["overrides"].map { |entry| entry["path"] }
  end

  def from_host(root = ROOT)
    classes = ObjectSpace.each_object(Module).select { |entry| name_of(entry) && !name_of(entry).match?(NOT_MASTODON) && !from_gem?(name_of(entry), root) }
    require_relative "../upgrade/method_drift"
    { "declared" => declared(MethodDrift.hooks), "routes" => routes_of(NewsmastMastodon::Engine.routes, Rails.application.routes), "modules" => modules_in(classes, root) }
  end

  # A module belongs to this gem by its file: some of them have a namespace of
  # their own, like LongPost.
  def modules_in(classes, root = ROOT)
    known = Hash.new { |hash, name| hash[name] = !name.end_with?("::ClassMethods") && from_gem?(name, root) }
    classes.flat_map do |host_class|
      { name_of(host_class) => host_class, "#{name_of(host_class)}.singleton_class" => host_class.singleton_class }.flat_map do |label, receiver|
        inherited = receiver.is_a?(Class) && receiver.superclass ? receiver.superclass.ancestors : []
        own = receiver.ancestors - inherited - [ receiver ]
        added = own.select { |mod| name_of(mod) && known[name_of(mod)] }
        added.reject { |mod| own.any? { |other| other != mod && other.ancestors.include?(mod) } }.map { |mod| "#{label} < #{name_of(mod)}" }
      end
    end.then { |names| named(names) }
  end

  # Whether each module of config/initializers/prepend_concerns.rb is really in
  # effect. Rails silently defers one that is added to a concern (a module like
  # User::HasSettings) that a class has already included. A class that doesn't
  # exist is guarded with const_defined? there.
  def declared(hooks)
    hooks.map do |host_class, mod, _|
      state =
        if !Object.const_defined?(host_class) then "no_class"
        else Object.const_get(host_class).ancestors.include?(Object.const_get(mod)) ? "applied" : "not_applied"
        end
      { "name" => "#{host_class} < #{mod}", "state" => state }
    end
  end

  def from_gem?(name, root)
    Object.const_source_location(name)&.first.to_s.start_with?("#{root}/")
  rescue NameError
    false
  end

  def routes_of(engine, host)
    theirs = host.routes.reject { |route| route.defaults[:controller].nil? || route.path.spec.to_s.include?("*") }
    engine.routes.filter_map do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      next if controller.nil?

      path = route.path.spec.to_s.delete_suffix("(.:format)")
      sample = path.gsub(/:\w+/, "1")
      replaced = theirs.find { |other| (other.verb.empty? || other.verb == route.verb) && other.path.to_regexp.match?(sample) }
      { "name" => "#{controller.sub(NAMESPACE, '')}##{action}", "route" => "#{route.verb} #{path}",
        "replaces" => ("#{replaced.defaults[:controller]}##{replaced.defaults[:action]}" if replaced) }.compact
    end.sort_by { |entry| entry.values_at("name", "route") }
  end
end
