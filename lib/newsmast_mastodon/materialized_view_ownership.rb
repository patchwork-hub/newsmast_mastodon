# frozen_string_literal: true

module NewsmastMastodon
  # Helpers for the migration that prepares the database for Mastodon's
  # UpdateAccountSummariesToVersion3 (20260728145403) and
  # ConvertMaterializedViewsToTables (20260804081821). Both rename and drop
  # indexes of the account_summaries and global_follow_recommendations
  # materialized views, which PostgreSQL only allows the views' owner to do.
  # `instances` is included so that a database restored with the wrong owner
  # is fixed in one go instead of failing again on a later upgrade.
  # Meant to be included in an ActiveRecord::Migration.
  module MaterializedViewOwnership
    class OwnershipError < StandardError; end

    STOCK_MIGRATION_VERSIONS = %w[20260728145403 20260804081821].freeze
    VIEWS = %w[account_summaries global_follow_recommendations instances].freeze

    private

    def ensure_materialized_view_ownership!
      return unless ownership_check_applicable?

      foreign = foreign_owned_views
      return if foreign.empty?

      blocked = foreign.reject { |view| view[:can_take_ownership] }
      raise OwnershipError, ownership_error_message(blocked) if blocked.any?

      foreign.each do |view|
        say_with_time "Changing owner of #{view[:name]} from #{view[:owner]} to #{current_role}" do
          # strong_migrations can't inspect `execute`; changing the owner only
          # takes a brief lock and rewrites no data.
          safely { execute "ALTER MATERIALIZED VIEW #{view[:name]} OWNER TO CURRENT_USER" }
        end
      end
    end

    def ownership_check_applicable?
      connection.adapter_name.match?(/postg/i) && stock_migrations_pending?
    end

    def stock_migrations_pending?
      recorded = connection.pool.schema_migration.versions

      (STOCK_MIGRATION_VERSIONS - recorded).any? do |version|
        migration_directories.any? { |dir| Dir.glob(File.join(dir, "#{version}_*.rb")).any? }
      end
    end

    def migration_directories
      dirs = Array(ActiveRecord::Migrator.migrations_paths) + Array(ActiveRecord::Tasks::DatabaseTasks.migrations_paths)
      dirs += Rails.application.config.paths["db/migrate"].to_a
      dirs.map { |dir| File.expand_path(dir.to_s, Rails.root.to_s) }.uniq
    end

    # Materialized views from VIEWS (resolved through the search path) that
    # the current role doesn't own, with schema-qualified names.
    def foreign_owned_views
      VIEWS.filter_map do |view|
        name, owner, can_take_ownership = select_rows(<<~SQL.squish).first
          SELECT quote_ident(n.nspname) || '.' || quote_ident(c.relname),
                 pg_get_userbyid(c.relowner),
                 (SELECT rolsuper FROM pg_roles WHERE rolname = current_user)
                   OR pg_has_role(current_user, c.relowner, 'MEMBER')
          FROM pg_class c
          JOIN pg_namespace n ON n.oid = c.relnamespace
          WHERE c.oid = to_regclass(#{quote(view)})
            AND c.relkind = 'm'
            AND c.relowner <> (SELECT oid FROM pg_roles WHERE rolname = current_user)
        SQL
        next if name.nil?

        { name: name, owner: owner, can_take_ownership: ActiveModel::Type::Boolean.new.cast(can_take_ownership) }
      end
    end

    def current_role
      select_value("SELECT current_user")
    end

    def safely(&block)
      respond_to?(:safety_assured, true) ? safety_assured(&block) : yield
    end

    def ownership_error_message(views)
      role = select_value("SELECT quote_ident(current_user)")
      statements = views.map { |view| "  ALTER MATERIALIZED VIEW #{view[:name]} OWNER TO #{role};" }
      owners = views.map { |view| "#{view[:name]} (owned by #{view[:owner]})" }

      <<~MSG
        The database role #{current_role} runs the migrations but doesn't own #{owners.join(", ")},
        and isn't allowed to take ownership. Mastodon's migrations #{STOCK_MIGRATION_VERSIONS.join(" and ")}
        rebuild these materialized views and would fail with "must be owner of index".
        Ask a database superuser (or the current owner) to run once:

        #{statements.join("\n")}

        then run the migrations again.
      MSG
    end
  end
end
