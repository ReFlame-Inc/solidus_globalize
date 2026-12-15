# frozen_string_literal: true

module SolidusGlobalize
  module Spree
    module ProductDecorator
      module LocalizedNameSortRelation
        def distinct(value = true)
          relation = super
          if value && @_localized_name_sort_sql
            relation = relation.send(:with_localized_name_sort_projection, @_localized_name_sort_sql)
          end
          relation
        end

        private

        def with_localized_name_sort_projection(sort_sql)
          return self if select_values.any? { |value| value.to_s == sort_sql }

          if select_values.empty?
            select(arel_table[Arel.star], Arel.sql(sort_sql))
          else
            select(Arel.sql(sort_sql))
          end
        end
      end

      def self.prepended(base)
        translatable_fields = ::SolidusGlobalize::Config.translatable_fields[base.to_s]
        base.class_eval do
          translates(*translatable_fields, fallbacks_for_empty_translations: true)

          if translatable_fields.include?(:slug)
            friendly_id :slug_candidates, use: [:history, :globalize]
          end

          include SolidusGlobalize::Translatable

          after_discard do
            translations.discard_all
          end

          translation_class.class_eval do
            if defined?(Paranoia)
              acts_as_paranoid
              include ::Spree::ParanoiaDeprecations
            end

            include Discard::Model

            self.discard_column = :deleted_at

            # Paranoid sets the default scope and Globalize rewrites all query methods.
            # Therefore we prefer to unset the default_scopes over injecting 'unscope'
            # in every Globalize query method.
            self.default_scopes = []

            # Punch slug on every translation to allow reuse of original
            after_discard do
              punch_slug
            end

            def punch_slug
              update(slug: "#{Time.now.to_i}_#{slug}")
            end
          end

          if translatable_fields.include?(:name)
            scope :ascend_by_name, -> { order_by_localized_name(:asc) }
            scope :descend_by_name, -> { order_by_localized_name(:desc) }
          end

          # Allow to filter products through their translations, too
          def self.like_any(fields, values)
            translations = ::Spree::Product::Translation.arel_table
            locales = [I18n.locale, I18n.default_locale].compact.map(&:to_s).uniq

            translation_clauses = fields.product(values).map do |(field, value)|
              translations[field].matches("%#{value}%")
            end.inject(:or)

            base_clauses = fields.product(values).map do |(field, value)|
              arel_table[field].matches("%#{value}%")
            end.inject(:or)

            return all unless translation_clauses

            matching_product_ids = ::Spree::Product::Translation
              .where(translations[:locale].in(locales))
              .where(translation_clauses)
              .select(:spree_product_id)

            where(arel_table[:id].in(matching_product_ids.arel).or(base_clauses))
          end

          def self.order_by_localized_name(direction)
            dir = (direction.to_sym == :desc) ? "DESC" : "ASC"
            sort_sql = localized_name_sort_sql
            relation = all.extending(LocalizedNameSortRelation)
            relation.instance_variable_set(:@_localized_name_sort_sql, sort_sql)
            relation = relation.send(:with_localized_name_sort_projection, sort_sql) if relation.distinct_value
            relation.order(Arel.sql("#{sort_sql} #{dir}"))
          end

          def self.localized_name_sort_sql
            locales = [::Globalize.locale, *Array(::Globalize.fallbacks(::Globalize.locale)), I18n.default_locale]
              .compact
              .map(&:to_s)
              .uniq
            t_table = connection.quote_table_name(::Spree::Product::Translation.table_name)
            p_table = connection.quote_table_name(table_name)
            name_col = connection.quote_column_name(:name)
            locale_col = connection.quote_column_name(:locale)
            fk_col = connection.quote_column_name(:spree_product_id)
            pk_col = connection.quote_column_name(primary_key)

            subqueries = locales.map do |loc|
              "(SELECT #{t_table}.#{name_col} FROM #{t_table} " \
                "WHERE #{t_table}.#{fk_col} = #{p_table}.#{pk_col} " \
                "AND #{t_table}.#{locale_col} = #{connection.quote(loc)} " \
                "AND #{t_table}.#{name_col} IS NOT NULL AND #{t_table}.#{name_col} != '' " \
                "LIMIT 1)"
            end
            subqueries << "#{p_table}.#{name_col}"

            "COALESCE(#{subqueries.join(", ")})"
          end
        end
      end

      # Don't punch slug on original product as it prevents bulk deletion.
      # Also we don't need it, as it is translated.
      def punch_slug
      end

      def duplicate_extra(old_product)
        duplicate_translations(old_product)
        self.slug = normalize_friendly_id(name)
      end

      private

      def normalize_slug
        return super unless translated?(:slug)

        locale = ::Globalize.locale
        raw_slug = raw_translated_attribute(locale, :slug)
        return if raw_slug.blank?

        normalized = normalize_friendly_id(raw_slug)
        return if normalized == raw_slug

        write_translated_slug(normalized, locale)
      end

      def duplicate_translations(old_product)
        old_product.translations.each do |translation|
          new_translation = translation.dup
          # we need to override the name of the default locale,
          # otherwise we'll have the name conflicting with the
          # old product. This name is set in Spree::ProductDuplicator
          # and contains the 'COPY OF ...' piece.
          new_translation.name = name if translation.locale == I18n.locale
          translations << new_translation
        end
      end

      ::Spree::Product.prepend self
    end
  end
end
