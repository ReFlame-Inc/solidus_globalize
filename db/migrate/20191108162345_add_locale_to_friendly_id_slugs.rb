# frozen_string_literal: true

class AddLocaleToFriendlyIdSlugs < SolidusSupport::Migration[4.2]
  def up
    # Added default to prevent not null constraint violation.
    add_column :friendly_id_slugs, :locale, :string, limit: 16, default: "en", null: false, after: :scope

    remove_index :friendly_id_slugs, [:slug, :sluggable_type]
    add_index :friendly_id_slugs, [:slug, :sluggable_type, :locale],
      length: {slug: 140, sluggable_type: 50, locale: 16}
    remove_index :friendly_id_slugs, [:slug, :sluggable_type, :scope]
    add_index :friendly_id_slugs, [:slug, :sluggable_type, :scope, :locale],
      length: {slug: 70, sluggable_type: 50, scope: 70, locale: 16}, unique: true, name: :index_friendly_id_slugs_uniqueness
    add_index :friendly_id_slugs, :locale
  end

  def down
    if duplicate_scoped_slugs_across_locales?
      raise ActiveRecord::IrreversibleMigration,
        "Cannot revert AddLocaleToFriendlyIdSlugs because friendly_id_slugs contains " \
        "duplicate (slug, sluggable_type, scope) entries across locales."
    end

    remove_index :friendly_id_slugs, :locale
    remove_index :friendly_id_slugs, name: :index_friendly_id_slugs_uniqueness
    add_index :friendly_id_slugs, [:slug, :sluggable_type, :scope],
      length: {slug: 70, sluggable_type: 50, scope: 70}, unique: true
    remove_index :friendly_id_slugs, [:slug, :sluggable_type, :locale]
    add_index :friendly_id_slugs, [:slug, :sluggable_type],
      length: {slug: 140, sluggable_type: 50}

    remove_column :friendly_id_slugs, :locale
  end

  private

  def duplicate_scoped_slugs_across_locales?
    slug_expr, type_expr, scope_expr = rollback_uniqueness_expressions

    select_value(<<~SQL.squish).present?
      SELECT 1
      FROM #{quote_table_name(:friendly_id_slugs)}
      WHERE #{quote_column_name(:scope)} IS NOT NULL
        AND #{quote_column_name(:sluggable_type)} IS NOT NULL
      GROUP BY #{slug_expr}, #{type_expr}, #{scope_expr}
      HAVING COUNT(*) > 1
      LIMIT 1
    SQL
  end

  def rollback_uniqueness_expressions
    slug_col = quote_column_name(:slug)
    type_col = quote_column_name(:sluggable_type)
    scope_col = quote_column_name(:scope)

    if connection.adapter_name.match?(/mysql/i)
      ["SUBSTR(#{slug_col}, 1, 70)", "SUBSTR(#{type_col}, 1, 50)", "SUBSTR(#{scope_col}, 1, 70)"]
    else
      [slug_col, type_col, scope_col]
    end
  end
end
