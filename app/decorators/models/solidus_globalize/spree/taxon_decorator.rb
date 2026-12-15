# frozen_string_literal: true

module SolidusGlobalize
  module Spree
    module TaxonDecorator
      def self.prepended(base)
        translatable_fields = ::SolidusGlobalize::Config.translatable_fields[base.to_s]
        base.class_eval do
          translates(*translatable_fields, fallbacks_for_empty_translations: true)
          include SolidusGlobalize::Translatable

          if translatable_fields.include?(:permalink)
            friendly_id :permalink, use: [:history, :globalize], slug_column: :permalink

            skip_callback :validation, :before, :set_slug, raise: false
            skip_callback :save, :before, :set_permalink, raise: false
            before_save :set_permalink, prepend: true
            skip_callback :update, :after, :update_child_permalinks, raise: false
            skip_callback :save, :after, :cascade_translated_child_permalinks, raise: false
            after_save :cascade_translated_child_permalinks
          end
        end
      end

      def set_permalink
        return super unless translated?(:permalink)

        @_changed_permalink_locales = []
        locales = @_cascade_permalink_locales || permalink_target_locales
        locales.each do |locale|
          set_permalink_for_locale(locale)
        end
      end

      def update_permalinks
        return super unless translated?(:permalink)

        set_permalink
        save!
      end

      def update_child_permalinks(locales = nil)
        return super() unless translated?(:permalink)

        target_locales = if locales
          Array(locales).map(&:to_sym).uniq
        else
          translations.where.not(permalink: [nil, ""]).pluck(:locale).map(&:to_sym).uniq
        end
        return if target_locales.empty?

        children.reload.each do |child|
          child.send(:cascade_permalinks_for_locales, target_locales)
        end
      end

      def permalink_part
        return super unless translated?(:permalink)

        permalink&.split("/")&.last
      end

      def permalink_part=(value)
        unless translated?(:permalink)
          super
          return
        end

        locale = ::Globalize.locale.to_sym
        write_translated_slug(build_permalink_for_locale(value, locale), locale)
      end

      def should_generate_new_friendly_id?
        return super unless translated?(:permalink)

        locale = ::Globalize.locale.to_sym
        raw_permalink = raw_translated_attribute(locale, :permalink)
        return false if raw_permalink.blank?

        raw_permalink != persisted_translated_attribute(locale, :permalink)
      end

      def normalize_friendly_id(value)
        return super unless translated?(:permalink)
        return "" if value.blank?

        parts = value.to_s.split("/")
        last_word = parts.pop
        corrected_last_word = parameterize_permalink_segment(last_word, ::Globalize.locale)

        (parts << corrected_last_word).join("/")
      end

      private

      def permalink_target_locales
        locales = []
        translations.each do |translation|
          next if translation.marked_for_destruction?
          locales << translation.locale.to_sym if translation.locale.present?
        end
        globalize.stash.each do |locale, attrs|
          locales << locale.to_sym if attrs.present?
        end
        locales.uniq!
        locales
      end

      def set_permalink_for_locale(locale)
        raw_name = raw_translated_attribute(locale, :name)
        raw_permalink = raw_translated_attribute(locale, :permalink)
        return if raw_name.blank? && raw_permalink.blank?

        persisted_name = persisted_translated_attribute(locale, :name)
        persisted_permalink = persisted_translated_attribute(locale, :permalink)
        name_changed = raw_name != persisted_name
        permalink_changed = raw_permalink != persisted_permalink

        tail_source = if raw_permalink.blank? || (name_changed && !permalink_changed)
          raw_name
        else
          raw_permalink.to_s.split("/").last
        end

        tail = parameterize_permalink_segment(tail_source, locale)
        new_permalink = build_permalink_for_locale(tail, locale)
        if new_permalink != persisted_permalink
          @_changed_permalink_locales ||= []
          @_changed_permalink_locales << locale unless @_changed_permalink_locales.include?(locale)
        end
        return if new_permalink == raw_permalink && new_permalink == persisted_permalink

        write_translated_slug(new_permalink, locale)
      end

      def cascade_translated_child_permalinks
        changed_locales = @_changed_permalink_locales
        @_changed_permalink_locales = nil
        return if previously_new_record?
        return if changed_locales.blank?

        update_child_permalinks(changed_locales)
      end

      def cascade_permalinks_for_locales(changed_parent_locales)
        changed_locales = Array(changed_parent_locales).map(&:to_sym).uniq
        matching_locales = existing_child_permalink_locales.select do |child_locale|
          changed_locales.include?(child_locale) ||
            changed_locales.include?(parent_permalink_locale_for(child_locale))
        end
        return if matching_locales.empty?

        ::Globalize.with_locale(matching_locales.first) do
          @_cascade_permalink_locales = matching_locales
          set_permalink
          save! if @_changed_permalink_locales.present?
        end
      ensure
        @_cascade_permalink_locales = nil
        @_changed_permalink_locales = nil
      end

      def existing_child_permalink_locales
        locales = []
        if persisted?
          locales.concat(
            translations
              .where.not(permalink: [nil, ""])
              .or(translations.where.not(name: [nil, ""]))
              .pluck(:locale)
          )
        end
        translations.target.each do |translation|
          next if translation.marked_for_destruction?
          if translation.locale.present? && (translation.permalink.present? || translation.name.present?)
            locales << translation.locale
          end
        end
        locales.map(&:to_sym).uniq
      end

      def parameterize_permalink_segment(text, locale = ::Globalize.locale)
        return "" if text.blank?

        transliterate_locale = ::I18n.locale_available?(locale) ? locale : ::I18n.default_locale
        transliterated = ::I18n.transliterate(text.to_s, locale: transliterate_locale)
        ::Spree::Config.taxon_url_parametizer_class.parameterize(transliterated)
      end

      def build_permalink_for_locale(segment, locale)
        return "" if segment.blank?

        parent_permalink = parent_permalink_for(locale)
        if parent_permalink.present?
          "#{parent_permalink}/#{segment}"
        else
          segment
        end
      end

      def parent_permalink_for(locale)
        resolved_parent_permalink_entry(locale)&.last
      end

      def parent_permalink_locale_for(locale)
        resolved_parent_permalink_entry(locale)&.first
      end

      def resolved_parent_permalink_entry(locale)
        candidate_locales = [locale, ::I18n.default_locale, *Array(::Globalize.fallbacks(locale))]
          .compact
          .map(&:to_sym)
          .uniq

        if in_memory_parent?
          candidate_locales.each do |candidate_locale|
            value = parent.raw_translated_attribute(candidate_locale, :permalink)
            return [candidate_locale, value] if value.present?
          end
          return nil
        end

        return nil if parent_id.blank?

        permalinks_by_locale = ::Spree::Taxon::Translation
          .where(spree_taxon_id: parent_id, locale: candidate_locales.map(&:to_s))
          .pluck(:locale, :permalink)
          .to_h

        candidate_locales.each do |candidate_locale|
          value = permalinks_by_locale[candidate_locale.to_s]
          return [candidate_locale, value] if value.present?
        end

        nil
      end

      def in_memory_parent?
        return false unless association(:parent).loaded? && parent.present?
        return false if parent_id.present? && parent.persisted? && parent.id != parent_id

        !parent.persisted? ||
          parent.changed? ||
          parent.globalize.stash.values.any?(&:present?) ||
          parent.translations.target.any? { |t| t.new_record? || t.changed? }
      end

      ::Spree::Taxon.prepend self
    end
  end
end
