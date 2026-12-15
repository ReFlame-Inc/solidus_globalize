# frozen_string_literal: true

require "solidus_globalize/friendly_id/globalize"

module FriendlyId
  module Globalize
    module History
      def self.setup(model_class)
        model_class.instance_eval do
          friendly_id_config.finder_methods = ::FriendlyId::Globalize::History::FinderMethods
          ::FriendlyId::Finders.setup(model_class) if friendly_id_config.uses?(:finders)
        end
      end

      module FinderMethods
        include ::FriendlyId::Globalize::FinderMethods

        def exists_by_friendly_id?(id)
          parsed_id = parse_friendly_id(id)
          return false if parsed_id.nil?

          slug_value = parsed_id.to_s
          locales = friendly_id_lookup_locales
          exists_in_translations?(slug_value, locales) || exists_in_slug_history?(slug_value, locales)
        end

        private

        def first_by_friendly_id(id)
          parsed_id = parse_friendly_id(id)
          return nil if parsed_id.nil?

          slug_value = parsed_id.to_s
          friendly_id_lookup_locales.each do |locale|
            record = translation_record_for_friendly_id(slug_value, locale) ||
              slug_table_record_for_locale(slug_value, locale)
            return record if record
          end
          nil
        end

        def exists_in_slug_history?(slug_value, locales)
          joins(:slugs).where(slug_history_clause(slug_value, locales)).exists?
        end

        def slug_table_record_for_locale(slug_value, locale)
          scoped_ids = unscope(:order, :limit, :offset).distinct(false).reselect(arel_table[primary_key])
          sluggable_id = ::FriendlyId::Slug
            .where(slug_history_clause(slug_value, locale))
            .where(sluggable_id: scoped_ids)
            .order(id: :desc)
            .limit(1)
            .pick(:sluggable_id)
          return nil if sluggable_id.nil?

          unscope(:order).find_by(primary_key => sluggable_id)
        end

        def slug_history_clause(slug_value, locales = [::Globalize.locale.to_s])
          locale_list = Array(locales).map(&:to_s)
          slug_table = ::FriendlyId::Slug.arel_table
          locale_predicate = if locale_list.one?
            slug_table[:locale].eq(locale_list.first)
          else
            slug_table[:locale].in(locale_list)
          end

          slug_table[:sluggable_type].eq(base_class.to_s)
            .and(slug_table[:slug].eq(slug_value.to_s))
            .and(locale_predicate)
        end
      end

      private

      def scope_for_slug_generator
        relation = super.where(::FriendlyId::Slug.arel_table[:locale].eq(::Globalize.locale.to_s))
        relation.instance_variable_set(:@_friendly_id_globalize_locale_only, true)
        relation.instance_variable_set(
          :@_friendly_id_globalize_translation_scope,
          translation_scope_for_slug_generator
        )
        relation
      end

      def translation_scope_for_slug_generator
        base = self.class.base_class.unscoped
        primary_key_name = self.class.primary_key
        scope = base.where(base.arel_table[primary_key_name].not_eq(send(primary_key_name)))
        if friendly_id_config.uses?(:scoped)
          friendly_id_config.scope_columns.each do |column|
            scope = scope.where(column => send(column))
          end
        end
        scope
      end

      def create_slug
        slug_field = friendly_id_config.query_field
        translations.each do |translation|
          next unless translation.persisted?
          next if translation.destroyed?

          locale = translation.locale.to_s
          next if locale.blank?

          slug_value = translation.public_send(slug_field)
          next if slug_value.blank?

          create_slug_for_locale(slug_value.to_s, locale)
        end
      end

      def create_slug_for_locale(slug_value, locale)
        return if history_is_up_to_date_for_locale?(slug_value, locale)

        relation = slugs.where(slug: slug_value, locale: locale)
        if friendly_id_config.uses?(:scoped)
          relation = relation.where(scope: serialized_scope)
        end
        relation.destroy_all unless relation.empty?

        slugs.create! do |record|
          record.slug = slug_value
          record.locale = locale
          record.scope = serialized_scope if friendly_id_config.uses?(:scoped)
        end
      end

      def history_is_up_to_date_for_locale?(slug_value, locale)
        latest_history = slugs.where(locale: locale).first
        check = latest_history&.slug == slug_value
        if friendly_id_config.uses?(:scoped)
          check &&= latest_history.scope == serialized_scope
        end
        check
      end
    end
  end
end

module SolidusGlobalize
  module FriendlyId
    module ConfigurationExtension
      def use(*modules)
        result = super
        if uses?(::FriendlyId::Globalize) && uses?(::FriendlyId::History)
          super(::FriendlyId::Globalize::History)
        end
        result
      end
    end
  end
end

::FriendlyId::Configuration.prepend(SolidusGlobalize::FriendlyId::ConfigurationExtension)
