# frozen_string_literal: true

require "spec_helper"
require "securerandom"
require File.expand_path("../../db/migrate/20191108162345_add_locale_to_friendly_id_slugs", __dir__)

RSpec.describe AddLocaleToFriendlyIdSlugs do
  let(:isolated_base) do
    Class.new(ActiveRecord::Base) do
      self.abstract_class = true

      def self.name
        "AddLocaleToFriendlyIdSlugsTestBase"
      end
    end
  end

  let(:connection) { isolated_base.lease_connection }
  let(:migration) { described_class.new }
  let(:pg_schema_name) { "add_locale_slugs_spec_#{Process.pid}_#{SecureRandom.hex(4)}" }

  before do
    if ActiveRecord::Base.connection.adapter_name.match?(/sqlite/i)
      isolated_base.establish_connection(adapter: "sqlite3", database: ":memory:")
    elsif ActiveRecord::Base.connection.adapter_name.match?(/postg/i)
      isolated_base.establish_connection(ActiveRecord::Base.connection_db_config.configuration_hash)
      @created_pg_schema = pg_schema_name
      connection.execute("CREATE SCHEMA #{connection.quote_table_name(@created_pg_schema)}")
      connection.schema_search_path = @created_pg_schema
    else
      isolated_base.establish_connection(ActiveRecord::Base.connection_db_config.configuration_hash)
    end

    connection.create_table :friendly_id_slugs, force: :cascade do |t|
      t.string :slug, null: false
      t.integer :sluggable_id, null: false
      t.string :sluggable_type, limit: 50
      t.string :scope
      t.datetime :created_at
      t.datetime :updated_at
      t.index [:slug, :sluggable_type, :scope],
        name: "index_friendly_id_slugs_on_slug_and_sluggable_type_and_scope",
        unique: true
      t.index [:slug, :sluggable_type],
        name: "index_friendly_id_slugs_on_slug_and_sluggable_type"
      t.index [:sluggable_id], name: "index_friendly_id_slugs_on_sluggable_id"
      t.index [:sluggable_type], name: "index_friendly_id_slugs_on_sluggable_type"
    end
  end

  after do
    if @created_pg_schema
      connection.schema_search_path = "public"
      connection.execute("DROP SCHEMA IF EXISTS #{connection.quote_table_name(@created_pg_schema)} CASCADE")
    end
    isolated_base.remove_connection
  end

  def run_migration(direction)
    migration.suppress_messages { migration.exec_migration(connection, direction) }
  end

  it "adds a non-null locale string column with limit 16 and default 'en'" do
    run_migration(:up)

    locale_column = connection.columns(:friendly_id_slugs).find { |col| col.name == "locale" }

    expect(locale_column).not_to be_nil
    expect(locale_column.type).to eq(:string)
    expect(locale_column.limit).to eq(16)
    expect(locale_column.default).to eq("en")
    expect(locale_column.null).to be(false)
  end

  it "replaces composite indexes with locale-aware indexes using MySQL utf8mb4-safe prefix lengths" do
    recorder = ActiveRecord::Migration::CommandRecorder.new(connection)
    migration.suppress_messages { migration.exec_migration(recorder, :up) }

    add_index_commands = recorder.commands.select { |cmd, *, _| cmd == :add_index }
    composite_options = add_index_commands.each_with_object({}) do |(_, args, _), acc|
      _table, columns, options = args
      acc[Array(columns)] = options || {}
    end

    lookup_lengths = composite_options.fetch([:slug, :sluggable_type, :locale])[:length]
    unique_lengths = composite_options.fetch([:slug, :sluggable_type, :scope, :locale])[:length]

    expect(lookup_lengths).to eq(slug: 140, sluggable_type: 50, locale: 16)
    expect(unique_lengths).to eq(slug: 70, sluggable_type: 50, scope: 70, locale: 16)

    run_migration(:up)

    indexes = connection.indexes(:friendly_id_slugs)
    expect(indexes.map(&:columns)).not_to include(["slug", "sluggable_type"])
    expect(indexes.map(&:columns)).not_to include(["slug", "sluggable_type", "scope"])

    lookup_index = indexes.find { |idx| idx.columns == ["slug", "sluggable_type", "locale"] }
    unique_index = indexes.find { |idx| idx.name == "index_friendly_id_slugs_uniqueness" }
    locale_index = indexes.find { |idx| idx.columns == ["locale"] }

    expect(lookup_index).not_to be_nil
    expect(lookup_index.unique).to be(false)
    expect(unique_index).not_to be_nil
    expect(unique_index.columns).to eq(["slug", "sluggable_type", "scope", "locale"])
    expect(unique_index.unique).to be(true)
    expect(locale_index).not_to be_nil
  end

  it "stores BCP-47 locales longer than 2 characters and enforces per-locale uniqueness" do
    run_migration(:up)

    slug_model = Class.new(isolated_base) do
      self.table_name = "friendly_id_slugs"
    end

    locales = %w[pt-BR es-MX es-ES en-GB zh-CN]
    locales.each do |locale|
      slug_model.create!(
        slug: "summer-shirt",
        sluggable_id: 1,
        sluggable_type: "Spree::Product",
        scope: "default",
        locale: locale
      )
    end

    expect(slug_model.pluck(:locale)).to match_array(locales)

    default_slug = slug_model.create!(
      slug: "summer-shirt",
      sluggable_id: 1,
      sluggable_type: "Spree::Product",
      scope: "default"
    )
    expect(default_slug.reload.locale).to eq("en")

    expect do
      slug_model.create!(
        slug: "summer-shirt",
        sluggable_id: 2,
        sluggable_type: "Spree::Product",
        scope: "default",
        locale: "pt-BR"
      )
    end.to raise_error(ActiveRecord::RecordNotUnique)

    expect do
      slug_model.create!(
        slug: "null-locale-slug",
        sluggable_id: 3,
        sluggable_type: "Spree::Product",
        scope: "default",
        locale: nil
      )
    end.to raise_error(ActiveRecord::NotNullViolation)
  end

  it "reverts cleanly on migrate down when no conflicting non-null scoped rows exist" do
    run_migration(:up)

    slug_model = Class.new(isolated_base) do
      self.table_name = "friendly_id_slugs"
    end
    slug_model.create!(slug: "shared", sluggable_id: 1, sluggable_type: "Spree::Product", scope: nil, locale: "en")
    slug_model.create!(slug: "shared", sluggable_id: 2, sluggable_type: "Spree::Product", scope: nil, locale: "es")

    run_migration(:down)

    expect(connection.column_exists?(:friendly_id_slugs, :locale)).to be(false)

    indexes = connection.indexes(:friendly_id_slugs)
    index_columns = indexes.map(&:columns)
    expect(index_columns).not_to include(["locale"])
    expect(index_columns).not_to include(["slug", "sluggable_type", "locale"])
    expect(index_columns).not_to include(["slug", "sluggable_type", "scope", "locale"])
    expect(index_columns).to include(["slug", "sluggable_type"])

    restored_unique_index = indexes.find { |idx| idx.columns == ["slug", "sluggable_type", "scope"] }
    expect(restored_unique_index).not_to be_nil
    expect(restored_unique_index.unique).to be(true)

    run_migration(:up)
    expect(connection.column_exists?(:friendly_id_slugs, :locale)).to be(true)
  end

  it "raises IrreversibleMigration without mutating schema when duplicate scoped slugs exist across locales" do
    run_migration(:up)

    slug_model = Class.new(isolated_base) do
      self.table_name = "friendly_id_slugs"
    end
    slug_model.create!(slug: "summer-shirt", sluggable_id: 1, sluggable_type: "Spree::Product", scope: "tenant-1", locale: "en")
    slug_model.create!(slug: "summer-shirt", sluggable_id: 2, sluggable_type: "Spree::Product", scope: "tenant-1", locale: "es")

    expect { run_migration(:down) }.to raise_error(ActiveRecord::IrreversibleMigration, /duplicate/i)

    expect(connection.column_exists?(:friendly_id_slugs, :locale)).to be(true)

    indexes = connection.indexes(:friendly_id_slugs)
    expect(indexes.find { |idx| idx.columns == ["locale"] }).not_to be_nil
    expect(indexes.find { |idx| idx.columns == ["slug", "sluggable_type", "locale"] }).not_to be_nil
    unique_index = indexes.find { |idx| idx.name == "index_friendly_id_slugs_uniqueness" }
    expect(unique_index).not_to be_nil
    expect(unique_index.columns).to eq(["slug", "sluggable_type", "scope", "locale"])
    expect(unique_index.unique).to be(true)
  end

  it "raises IrreversibleMigration on MySQL when scoped slugs collide within the 70/50/70 rollback index prefix" do
    run_migration(:up)

    slug_model = Class.new(isolated_base) do
      self.table_name = "friendly_id_slugs"
    end
    prefix = "a" * 70
    slug_model.create!(slug: "#{prefix}-en", sluggable_id: 1, sluggable_type: "Spree::Product", scope: "tenant-1", locale: "en")
    slug_model.create!(slug: "#{prefix}-es", sluggable_id: 2, sluggable_type: "Spree::Product", scope: "tenant-1", locale: "es")

    allow(connection).to receive(:adapter_name).and_return("Mysql2")

    expect { run_migration(:down) }.to raise_error(ActiveRecord::IrreversibleMigration, /duplicate/i)
    expect(connection.column_exists?(:friendly_id_slugs, :locale)).to be(true)
    expect(connection.indexes(:friendly_id_slugs).find { |idx| idx.name == "index_friendly_id_slugs_uniqueness" }).not_to be_nil
  end
end
