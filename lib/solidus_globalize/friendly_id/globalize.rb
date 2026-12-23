# frozen_string_literal: true

require "friendly_id"
require "friendly_id/history"
require "globalize"

module FriendlyId
  module Globalize
    class << self
      def setup(model_class)
        model_class.instance_eval do
          friendly_id_config.use :slugged
          friendly_id_config.finder_methods = ::FriendlyId::Globalize::FinderMethods
          ::FriendlyId::Finders.setup(model_class) if friendly_id_config.uses?(:finders)
        end
      end

      def included(model_class)
        advise_against_untranslated_model(model_class)
      end

      private

      def advise_against_untranslated_model(model)
        unless model.respond_to?(:translated_attribute_names)
          raise "[FriendlyId] You need to configure Globalize (`translates ...`) " \
            "in your model '#{model.name}'"
        end
      end
    end

    module LocaleOnlyScope
      def friendly_id_globalize_locale_only?
        true
      end
    end

    class TranslationScope < Module
      def initialize(translation_scope)
        super()
        define_method(:friendly_id_globalize_translation_scope) { translation_scope }
      end
    end

    module FinderMethods
      include ::FriendlyId::FinderMethods

      def exists_by_friendly_id?(id)
        parsed_id = parse_friendly_id(id)
        return false if parsed_id.nil?

        exists_in_translations?(parsed_id.to_s, friendly_id_lookup_locales)
      end

      private

      def first_by_friendly_id(id)
        parsed_id = parse_friendly_id(id)
        return nil if parsed_id.nil?

        slug_value = parsed_id.to_s
        friendly_id_lookup_locales.each do |locale|
          record = translation_record_for_friendly_id(slug_value, locale)
          return record if record
        end
        nil
      end

      def friendly_id_lookup_locales
        if respond_to?(:friendly_id_globalize_locale_only?, true) &&
            friendly_id_globalize_locale_only?
          [::Globalize.locale.to_s]
        else
          ([::Globalize.locale] + Array(::Globalize.fallbacks(::Globalize.locale)))
            .compact
            .map(&:to_s)
            .uniq
        end
      end

      def exists_in_translations?(slug_value, locales)
        scope = if respond_to?(:friendly_id_globalize_translation_scope, true)
          friendly_id_globalize_translation_scope || self
        else
          self
        end

        scope.joins(:translations)
          .where(translation_friendly_id_clause(slug_value, locales))
          .exists?
      end

      def translation_record_for_friendly_id(slug_value, locale)
        joins(:translations)
          .where(translation_friendly_id_clause(slug_value, locale))
          .first
      end

      def translation_friendly_id_clause(slug_value, locales)
        locale_list = Array(locales).map(&:to_s)
        translations_table = translation_class.arel_table
        locale_predicate = if locale_list.one?
          translations_table[:locale].eq(locale_list.first)
        else
          translations_table[:locale].in(locale_list)
        end

        translations_table[friendly_id_config.query_field].eq(slug_value.to_s)
          .and(locale_predicate)
      end
    end

    def set_friendly_id(text, locale = nil)
      target_locale = (locale || ::Globalize.locale).to_sym
      ::Globalize.with_locale(target_locale) do
        normalized = normalize_friendly_id(text)
        return if normalized.blank?

        generate_slug_for_current_locale(normalized, force: true)
      end
    end

    def should_generate_new_friendly_id?
      locale = ::Globalize.locale
      raw_translated_attribute(locale, friendly_id_config.slug_column).blank? &&
        has_raw_slug_source?(locale)
    end

    def raw_translated_attribute(locale, attr_name)
      locale_sym = locale.to_sym
      if globalize.stash.contains?(locale_sym, attr_name)
        globalize.fetch_stash(locale_sym, attr_name)
      else
        existing_translation_for(locale_sym)&.public_send(attr_name)
      end
    end

    def persisted_translated_attribute(locale, attr_name)
      translation = existing_translation_for(locale)
      return nil unless translation&.persisted?

      translation.public_send("#{attr_name}_in_database")
    end

    private

    def set_slug(normalized_slug = nil)
      locales = normalized_slug ? [::Globalize.locale.to_sym] : locales_for_slug_generation
      locales.each do |locale|
        ::Globalize.with_locale(locale) do
          generate_slug_for_current_locale(normalized_slug)
        end
      end
    end

    def generate_slug_for_current_locale(normalized_slug = nil, force: false)
      if force || should_generate_new_friendly_id?
        candidates = ::FriendlyId::Candidates.new(self, normalized_slug || send(friendly_id_config.base))
        slug = slug_generator.generate(candidates) || resolve_friendly_id_conflict(candidates)
        write_translated_slug(slug, ::Globalize.locale)
      else
        resolve_explicit_slug_conflict_for_current_locale
      end
    end

    def resolve_explicit_slug_conflict_for_current_locale
      slug_column = friendly_id_config.slug_column
      locale = ::Globalize.locale.to_sym
      raw_slug = raw_translated_attribute(locale, slug_column)
      return if raw_slug.blank?

      persisted_slug = persisted_translated_attribute(locale, slug_column)
      return if raw_slug == persisted_slug

      raw_slug_str = raw_slug.to_s
      normalized = normalize_friendly_id(raw_slug_str)
      generator = slug_generator
      conflicting = !generator.available?(raw_slug_str) ||
        (normalized.present? && normalized != raw_slug_str && !generator.available?(normalized))
      return unless conflicting

      conflict_base = normalized.presence || raw_slug_str
      write_translated_slug(resolve_friendly_id_conflict([conflict_base]), locale)
    end

    def has_raw_slug_source?(locale)
      base = friendly_id_config.base
      return false if base.nil?

      if base.respond_to?(:to_sym) && translated?(base)
        return raw_translated_attribute(locale, base).present?
      end

      base_value = send(base)
      return false if base_value.nil?

      if base_value.is_a?(Array)
        translated_symbols = base_value.flatten.select do |candidate|
          candidate.is_a?(Symbol) && translated?(candidate)
        end
        if translated_symbols.any?
          return translated_symbols.any? { |sym| raw_translated_attribute(locale, sym).present? }
        end
      end

      true
    end

    def write_translated_slug(slug, locale = ::Globalize.locale)
      slug_column = friendly_id_config.slug_column
      write_attribute(slug_column, slug, locale: locale)
      existing_translation_for(locale)&.public_send("#{slug_column}=", slug)
    end

    def locales_for_slug_generation
      locales = []
      translations.each do |translation|
        next if translation.marked_for_destruction?
        locales << translation.locale.to_sym if translation.locale.present?
      end
      globalize.stash.each do |locale, attrs|
        locales << locale.to_sym if attrs.present?
      end
      locales.uniq!
      locales.presence || [::Globalize.locale.to_sym]
    end

    def existing_translation_for(locale)
      locale_str = locale.to_s
      translations.target.detect { |t| !t.marked_for_destruction? && t.locale.to_s == locale_str } ||
        translation_for(locale.to_sym, false)
    end

    def scope_for_slug_generator
      super.extending(::FriendlyId::Globalize::LocaleOnlyScope)
    end
  end
end
