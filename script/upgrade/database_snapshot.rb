# frozen_string_literal: true

# Records the state of the database a host is connected to, as JSON. Read-only.
# Run inside the booted host, so a snapshot also proves that version boots:
#
#   RAILS_ENV=test bin/rails runner /path/to/database_snapshot.rb OUTPUT.json [SEED.json]
#
# script/ci/check_database_upgrade.rb compares the snapshots. With SEED.json
# (from seed_upgrade_data.rb) it also reads the seeded rows' values. Don't set
# SKIP_POST_DEPLOYMENT_MIGRATIONS here: it would hide migrations still to run.

require "json"
require_relative "../ci/revisions"

output = ARGV.fetch(0) { abort "Usage: bin/rails runner database_snapshot.rb OUTPUT.json [SEED.json]" }
abort "Unset SKIP_POST_DEPLOYMENT_MIGRATIONS to take a snapshot" if ENV["SKIP_POST_DEPLOYMENT_MIGRATIONS"]
seed = ARGV[1] ? JSON.parse(File.read(ARGV[1])) : []

db = ActiveRecord::Base.connection
quote = ->(name) { db.quote_column_name(name) }
yes = ->(value) { ActiveModel::Type::Boolean.new.cast(value) == true }

kinds = { "r" => "table", "p" => "table", "m" => "materialized_view", "v" => "view" }
relations = db.select_rows(<<~SQL).to_h do |name, kind, owner, populated|
  SELECT c.relname, c.relkind::text, pg_get_userbyid(c.relowner), c.relispopulated
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p', 'm', 'v')
    AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype = 'e')
  ORDER BY c.relname
SQL
  rows = db.select_value("SELECT count(*) FROM #{quote.call(name)}").to_i if kind != "v" && yes.call(populated)
  [ name, { "kind" => kinds.fetch(kind), "owner" => owner, "populated" => yes.call(populated), "rows" => rows } ]
end

columns = Hash.new { |hash, table| hash[table] = {} }
db.select_rows(<<~SQL).each do |table, column, type, not_null, default|
  SELECT c.relname, a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull, pg_get_expr(d.adbin, d.adrelid)
  FROM pg_attribute a
  JOIN pg_class c ON c.oid = a.attrelid JOIN pg_namespace n ON n.oid = c.relnamespace
  LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND a.attnum > 0 AND NOT a.attisdropped
  ORDER BY c.relname, a.attname
SQL
  # The sequence's name doesn't matter, only that there is one.
  default = "nextval" if default.to_s.start_with?("nextval(")
  columns[table][column] = [ type, yes.call(not_null) ? "NOT NULL" : "NULL", default ].compact.join(" ")
end

indexes = db.select_rows(<<~SQL).to_h { |name, definition, valid| [ name, { "definition" => definition, "valid" => yes.call(valid) } ] }
  SELECT c.relname, pg_get_indexdef(i.indexrelid), i.indisvalid AND i.indisready
  FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' ORDER BY c.relname
SQL

# Orphans are counted for every foreign key: Mastodon and this gem add many of
# them without validating existing rows.
foreign_keys = db.select_all(<<~SQL).to_h do |key|
  SELECT con.conname AS name, child.relname AS child, parent.relname AS parent, pg_get_constraintdef(con.oid) AS definition,
         (SELECT json_agg(json_build_array(ca.attname, pa.attname) ORDER BY k.position)
          FROM unnest(con.conkey, con.confkey) WITH ORDINALITY AS k(child_column, parent_column, position)
          JOIN pg_attribute ca ON ca.attrelid = con.conrelid AND ca.attnum = k.child_column
          JOIN pg_attribute pa ON pa.attrelid = con.confrelid AND pa.attnum = k.parent_column)::text AS pairs
  FROM pg_constraint con
  JOIN pg_class child ON child.oid = con.conrelid JOIN pg_class parent ON parent.oid = con.confrelid
  JOIN pg_namespace n ON n.oid = con.connamespace
  WHERE con.contype = 'f' AND n.nspname = 'public' ORDER BY child.relname, con.conname
SQL
  pairs = JSON.parse(key["pairs"])
  matches = pairs.map { |child, parent| "p.#{quote.call(parent)} = c.#{quote.call(child)}" }.join(" AND ")
  present = pairs.map { |child, _| "c.#{quote.call(child)} IS NOT NULL" }.join(" AND ")
  orphans = db.select_value("SELECT count(*) FROM #{quote.call(key['child'])} c WHERE #{present} " \
                            "AND NOT EXISTS (SELECT 1 FROM #{quote.call(key['parent'])} p WHERE #{matches})").to_i
  # Validation state is left out: it says nothing about the shape.
  [ "#{key['child']}.#{key['name']}", { "definition" => key["definition"].delete_suffix(" NOT VALID"), "orphans" => orphans } ]
end

records = seed.to_h do |row|
  present = row["columns"].select { |column| columns.fetch(row["table"], {}).key?(column) }
  values = if columns.key?(row["table"])
    list = [ "1", *present.map { |column| "#{quote.call(column)}::text" } ].join(", ")
    db.select_rows("SELECT #{list} FROM #{quote.call(row['table'])} WHERE id = #{Integer(row['id'])}").first
  end
  [ "#{row['table']}/#{row['id']}", values && present.zip(values.drop(1)).to_h ]
end

gem_root = NewsmastMastodon::Engine.root.to_s
directories = (Rails.application.config.paths["db/migrate"].expanded + [ Rails.root.join("db/post_migrate").to_s ]).uniq
files = directories.flat_map { |dir| Dir.glob(File.join(dir, "[0-9]*_*.rb")) }.uniq.sort.map do |path|
  version, name = File.basename(path, ".rb").split("_", 2)
  { "version" => version, "name" => name, "source" => path.start_with?("#{gem_root}/") ? "gem" : "host",
    "post_deployment" => File.basename(File.dirname(path)) == "post_migrate" }
end

spec = Gem.loaded_specs.fetch("newsmast_mastodon")
snapshot = {
  "format" => 1,
  "mastodon_version" => Mastodon::Version.to_s,
  "gem_version" => NewsmastMastodon::VERSION,
  # What Bundler resolved a Git pin to (a tag object for a release tag); nil
  # for a local path.
  "gem_revision" => (spec.source.revision if spec.source.is_a?(Bundler::Source::Git)),
  # The commit of the installed code, which also a local checkout has.
  "gem_commit" => Revisions.commit(gem_root),
  "postgres_version" => db.select_value("SHOW server_version"),
  "database" => db.select_value("SELECT current_database()"),
  "role" => db.select_value("SELECT current_user"),
  "migrations" => { "recorded" => db.select_values("SELECT version FROM schema_migrations ORDER BY version"), "files" => files },
  "relations" => relations, "columns" => columns, "indexes" => indexes, "foreign_keys" => foreign_keys, "records" => records
}
File.write(output, "#{JSON.pretty_generate(snapshot)}\n")
puts "Snapshot of #{snapshot['database']} (Mastodon #{snapshot['mastodon_version']}, gem #{snapshot['gem_version']}): " \
     "#{relations.size} relations, #{snapshot['migrations']['recorded'].size} migrations, #{records.size} seeded records."
