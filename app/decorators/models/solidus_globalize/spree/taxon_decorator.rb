# frozen_string_literal: true

module SolidusGlobalize
  module Spree
    module TaxonDecorator
      # Included into Spree::Taxon (below TaxonDecorator in MRO) so host apps
      # can override `slug_candidates` via either `class_eval` or `prepend`.
      module DefaultSlugCandidates
        def slug_candidates
          [:name]
        end
      end

      def self.resolve_friendly_id_column(translatable_fields)
        fields = Array(translatable_fields).map(&:to_sym)
        has_permalink = fields.include?(:permalink)
        has_slug = fields.include?(:slug)

        if has_permalink && has_slug
          raise ArgumentError,
            "Spree::Taxon translatable_fields cannot include both :permalink and :slug " \
            "(#{fields.inspect}). Configure either :permalink (hierarchical) or :slug (flat)."
        end

        return :permalink if has_permalink
        return :slug if has_slug

        nil
      end

      def self.prepended(base)
        translatable_fields = Array(::SolidusGlobalize::Config.translatable_fields[base.to_s]).map(&:to_sym)
        friendly_id_column = resolve_friendly_id_column(translatable_fields)

        base.class_eval do
          translates(*translatable_fields, fallbacks_for_empty_translations: true)
          include SolidusGlobalize::Translatable

          case friendly_id_column
          when :permalink
            friendly_id :permalink, use: [:history, :globalize], slug_column: :permalink

            skip_callback :validation, :before, :set_slug, raise: false
            skip_callback :save, :before, :set_permalink, raise: false
            before_save :set_permalink, prepend: true
            skip_callback :update, :after, :update_child_permalinks, raise: false
            skip_callback :save, :after, :cascade_translated_child_permalinks, raise: false
            after_save :cascade_translated_child_permalinks
          when :slug
            include ::SolidusGlobalize::Spree::TaxonDecorator::DefaultSlugCandidates

            friendly_id :slug_candidates, use: [:history, :globalize], slug_column: :slug

            before_validation :normalize_slug, prepend: true
            before_validation :sync_stashed_translations_for_validation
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
        write_translated_attribute(:permalink, build_permalink_for_locale(value, locale), locale)
      end

      def should_generate_new_friendly_id?
        case friendly_id_config.slug_column&.to_sym
        when :permalink
          return super unless translated?(:permalink)

          locale = ::Globalize.locale.to_sym
          raw_permalink = raw_translated_attribute(locale, :permalink)
          return false if raw_permalink.blank?

          raw_permalink != persisted_translated_attribute(locale, :permalink)
        when :slug
          return super unless translated?(:slug)

          locale = ::Globalize.locale.to_sym
          raw_translated_attribute(locale, :slug).blank? &&
            has_raw_slug_source?(locale)
        else
          super
        end
      end

      def normalize_friendly_id(value)
        case friendly_id_config.slug_column&.to_sym
        when :permalink
          return super unless translated?(:permalink)
          return "" if value.blank?

          parts = value.to_s.split("/")
          last_word = parts.pop
          corrected_last_word = parameterize_localized_segment(last_word, ::Globalize.locale)

          (parts << corrected_last_word).join("/")
        when :slug
          return super unless translated?(:slug)
          return "" if value.blank?

          normalized = parameterize_localized_segment(value, ::Globalize.locale)
          limit = friendly_id_config.slug_limit
          normalized = normalized[0...limit] if limit
          normalized
        else
          super
        end
      end

      private

      def normalize_slug
        return unless friendly_id_config.slug_column&.to_sym == :slug && translated?(:slug)

        locales_for_slug_generation.each do |locale|
          ::Globalize.with_locale(locale) do
            raw_slug = raw_translated_attribute(locale, :slug)
            next if raw_slug.nil?

            normalized = normalize_friendly_id(raw_slug).presence
            write_translated_slug(normalized, locale) if normalized != raw_slug
          end
        end
      end

      def sync_stashed_translations_for_validation
        return unless friendly_id_config.slug_column&.to_sym == :slug && translated?(:slug)
        return if globalize.stash.empty?

        has_pending_attrs = globalize.stash.values.any?(&:present?)
        return unless has_pending_attrs

        translations.load_target if persisted? && !translations.loaded?

        globalize.stash.each do |locale, attrs|
          next if attrs.empty?

          locale_sym = locale.to_sym
          translation = existing_translation_for(locale_sym) || translations.build(locale: locale.to_s)
          translation_caches[locale_sym] = translation
          translation_caches[locale.to_s] = translation

          attrs.each do |attr_name, value|
            value = value.val if value.is_a?(Arel::Nodes::Casted)
            setter = "#{attr_name}="
            translation.public_send(setter, value) if translation.respond_to?(setter)
          end
        end
      end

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

        tail = parameterize_localized_segment(tail_source, locale)
        new_permalink = build_permalink_for_locale(tail, locale)
        if new_permalink != persisted_permalink
          @_changed_permalink_locales ||= []
          @_changed_permalink_locales << locale unless @_changed_permalink_locales.include?(locale)
        end
        return if new_permalink == raw_permalink && new_permalink == persisted_permalink

        write_translated_attribute(:permalink, new_permalink, locale)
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

      def parameterize_localized_segment(text, locale = ::Globalize.locale)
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

        permalinks_by_locale = self.class.translation_class
          .where(
            self.class.translation_options[:foreign_key] => parent_id,
            :locale => candidate_locales.map(&:to_s)
          )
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

      def write_translated_attribute(attr_name, value, locale = ::Globalize.locale)
        locale_sym = locale.to_sym
        write_attribute(attr_name, value, locale: locale_sym)
        translation = if respond_to?(:existing_translation_for, true)
          existing_translation_for(locale_sym)
        else
          translations.target.detect { |t| !t.marked_for_destruction? && t.locale.to_s == locale_sym.to_s } ||
            translation_for(locale_sym, false)
        end
        translation&.public_send("#{attr_name}=", value)
      end

      ::Spree::Taxon.prepend self
    end
  end
end
