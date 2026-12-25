# frozen_string_literal: true

require "spec_helper"
require "open3"
require "securerandom"

RSpec.describe "Spree::Taxon flat :slug mode", type: :model do
  let(:default_flat_slug_fields) do
    [:name, :description, :meta_title, :meta_description, :meta_keywords, :slug]
  end

  def build_isolated_taxon_class(const_name: "FlatSlugTaxon", translatable_fields: default_flat_slug_fields, &extra_eval)
    klass = stub_const(const_name, Class.new(::Spree::Base))
    SolidusGlobalize::Config.translatable_fields[const_name] = translatable_fields

    klass.class_eval do
      self.table_name = "flat_slug_taxons"

      extend FriendlyId

      friendly_id :permalink, use: :history, slug_column: :permalink

      acts_as_nested_set dependent: :destroy

      before_save :set_permalink
      after_update :update_child_permalinks, if: :saved_change_to_permalink?

      def set_permalink
        permalink_tail = permalink.present? ? permalink.split("/").last : name
        self.permalink_part = ::Spree::Config.taxon_url_parametizer_class.parameterize(permalink_tail)
      end

      def update_permalinks
        set_permalink
        save!
      end

      def update_child_permalinks
        children.each(&:update_permalinks)
      end

      def child_index=(idx)
        move_to_child_with_index(parent, idx.to_i) unless new_record?
      end

      def permalink_part
        permalink.split("/").last
      end

      def permalink_part=(value)
        self.permalink = if parent.present?
          "#{parent.permalink}/#{value}"
        else
          value
        end
      end

      def should_generate_new_friendly_id?
        permalink_changed? || super
      end

      def normalize_friendly_id(value)
        return "" if value.blank?

        parts = value.to_s.split("/")
        last_word = parts.pop
        corrected_last_word = ::Spree::Config.taxon_url_parametizer_class.parameterize(last_word)

        (parts << corrected_last_word).join("/")
      end
    end

    klass.prepend(SolidusGlobalize::Spree::TaxonDecorator)
    klass.class_eval(&extra_eval) if extra_eval
    klass
  end

  before(:all) do
    connection = ActiveRecord::Base.connection
    connection.create_table :flat_slug_taxons, force: :cascade do |t|
      t.string :name
      t.string :permalink
      t.text :description
      t.string :meta_title
      t.string :meta_description
      t.string :meta_keywords
      t.integer :parent_id
      t.integer :position, default: 0
      t.integer :lft
      t.integer :rgt
      t.integer :depth
      t.integer :taxonomy_id
      t.timestamps null: false
    end

    connection.create_table :flat_slug_taxon_translations, force: :cascade do |t|
      t.integer :flat_slug_taxon_id, null: false
      t.string :locale, null: false
      t.string :name
      t.text :description
      t.string :meta_title
      t.string :meta_description
      t.string :meta_keywords
      t.string :slug
      t.timestamps null: false
      t.index [:flat_slug_taxon_id, :locale],
        unique: true,
        name: "index_flat_slug_taxon_translations_on_taxon_and_locale"
      t.index [:locale, :slug],
        name: "index_flat_slug_taxon_translations_on_locale_and_slug"
    end
  end

  after(:all) do
    connection = ActiveRecord::Base.connection
    connection.drop_table :flat_slug_taxon_translations, if_exists: true
    connection.drop_table :flat_slug_taxons, if_exists: true
  end

  around do |example|
    previous_supported_locales = SolidusGlobalize::Config.supported_locales
    previous_translatable_fields = SolidusGlobalize::Config.translatable_fields.transform_values(&:dup)
    previous_fallbacks = Globalize.storage[:globalize_fallbacks]&.dup
    previous_locale = I18n.locale
    previous_globalize_locale = Globalize.storage[:globalize_locale]
    previous_available_locales = I18n.available_locales.dup
    example.run
  ensure
    FriendlyId::Slug.where(sluggable_type: "FlatSlugTaxon").delete_all
    connection = ActiveRecord::Base.connection
    connection.execute("DELETE FROM flat_slug_taxon_translations") if connection.table_exists?(:flat_slug_taxon_translations)
    connection.execute("DELETE FROM flat_slug_taxons") if connection.table_exists?(:flat_slug_taxons)
    SolidusGlobalize::Config.supported_locales = previous_supported_locales
    SolidusGlobalize::Config.translatable_fields = previous_translatable_fields
    Globalize.storage[:globalize_fallbacks] = previous_fallbacks
    I18n.locale = previous_locale
    Globalize.storage[:globalize_locale] = previous_globalize_locale
    I18n.available_locales = previous_available_locales
  end

  describe "SolidusGlobalize::Spree::TaxonDecorator.resolve_friendly_id_column" do
    it "returns :permalink when only :permalink is configured" do
      expect(
        SolidusGlobalize::Spree::TaxonDecorator.resolve_friendly_id_column([:name, :permalink])
      ).to eq(:permalink)
    end

    it "returns :slug when only :slug is configured (including string keys)" do
      expect(
        SolidusGlobalize::Spree::TaxonDecorator.resolve_friendly_id_column(["name", "slug"])
      ).to eq(:slug)
    end

    it "returns nil when neither :permalink nor :slug is configured" do
      expect(
        SolidusGlobalize::Spree::TaxonDecorator.resolve_friendly_id_column([:name, :description])
      ).to be_nil
    end

    it "raises ArgumentError when both :permalink and :slug are configured" do
      expect {
        SolidusGlobalize::Spree::TaxonDecorator.resolve_friendly_id_column([:name, :permalink, :slug])
      }.to raise_error(ArgumentError, /cannot include both :permalink and :slug/)
    end

    it "raises ArgumentError when decorating a model configured with both :permalink and :slug" do
      expect {
        build_isolated_taxon_class(translatable_fields: [:name, :permalink, :slug])
      }.to raise_error(ArgumentError, /cannot include both :permalink and :slug/)
    end
  end

  describe "multi-locale flat slug generation and history purity" do
    before do
      I18n.available_locales = (I18n.available_locales + [:es, :fr, :de, :"pt-BR"]).uniq
      SolidusGlobalize::Config.supported_locales = [:en, :es, :fr, :de, :"pt-BR"]
      SolidusGlobalize::Fallbacks.config!
    end

    it "generates transliterated flat slugs across en, es, fr, de, pt-BR and keeps friendly_id_slugs free of '/' paths" do
      taxon_class = build_isolated_taxon_class

      root = I18n.with_locale(:en) { taxon_class.create!(name: "Categories") }
      child = I18n.with_locale(:en) { taxon_class.create!(parent: root, name: "Shirts / Tops") }

      I18n.with_locale(:es) { child.update!(name: "Niños y Baño") }
      I18n.with_locale(:fr) { child.update!(name: "Vêtements d'Été & Cœur") }
      I18n.with_locale(:de) { child.update!(name: "Mäntel, Bücher & Größe") }
      I18n.with_locale(:"pt-BR") { child.update!(name: "Calçados & Tênis") }
      child.reload

      expect(I18n.with_locale(:en) { child.slug }).to eq("shirts-tops")
      expect(I18n.with_locale(:es) { child.slug }).to eq("ninos-y-bano")
      expect(I18n.with_locale(:fr) { child.slug }).to eq("vetements-d-ete-coeur")
      expect(I18n.with_locale(:de) { child.slug }).to eq("mantel-bucher-grosse")
      expect(I18n.with_locale(:"pt-BR") { child.slug }).to eq("calcados-tenis")

      # Single-locale permalink on base table stays hierarchical for /admin
      expect(child.permalink).to eq("categories/shirts-tops")

      # friendly_id_slugs contains only flat slugs without '/' hierarchical paths
      slug_rows = FriendlyId::Slug.where(sluggable: child).pluck(:locale, :slug).to_h
      expect(slug_rows).to eq(
        "en" => "shirts-tops",
        "es" => "ninos-y-bano",
        "fr" => "vetements-d-ete-coeur",
        "de" => "mantel-bucher-grosse",
        "pt-BR" => "calcados-tenis"
      )
      expect(FriendlyId::Slug.where(sluggable: child).pluck(:slug)).to all(satisfy { |s| !s.include?("/") })
    end

    it "applies locale-specific I18n transliteration rules (e.g. custom :de rules) and respects slug_limit" do
      previous_backend = I18n.backend
      custom_backend = I18n::Backend::Simple.new
      custom_backend.store_translations(:de, i18n: {transliterate: {rule: {"ü" => "ue", "ö" => "oe", "ä" => "ae", "ß" => "ss"}}})
      I18n.backend = I18n::Backend::Chain.new(custom_backend, previous_backend)

      taxon_class = build_isolated_taxon_class do
        friendly_id_config.slug_limit = 23
      end

      taxon = I18n.with_locale(:en) { taxon_class.create!(name: "Outerwear Spring Collection") }
      I18n.with_locale(:en) do
        taxon.update!(translations_attributes: [{locale: "de", name: "Mäntel, Bücher & Größe"}])
      end
      taxon.reload

      expect(I18n.with_locale(:en) { taxon.slug }).to eq("outerwear-spring-collec")
      expect(I18n.with_locale(:de) { taxon.slug }).to eq("maentel-buecher-groesse")
    ensure
      I18n.backend = previous_backend
    end
  end

  describe "explicit slug normalization (normalize_slug)" do
    before do
      SolidusGlobalize::Config.supported_locales = [:en, :es]
      SolidusGlobalize::Fallbacks.config!
    end

    it "normalizes explicit slug inputs via direct assignment and translations_attributes" do
      taxon_class = build_isolated_taxon_class

      taxon = I18n.with_locale(:en) { taxon_class.create!(name: "Coats", slug: "  Winter / Outerwear! ") }
      taxon.update!(
        translations_attributes: [
          {locale: "es", name: "Abrigos", slug: "  Abrigos / Invierno! "}
        ]
      )
      taxon.reload

      expect(I18n.with_locale(:en) { taxon.slug }).to eq("winter-outerwear")
      expect(I18n.with_locale(:es) { taxon.slug }).to eq("abrigos-invierno")
      expect(FriendlyId::Slug.where(sluggable: taxon, locale: "en").pluck(:slug)).to eq(["winter-outerwear"])
      expect(FriendlyId::Slug.where(sluggable: taxon, locale: "es").pluck(:slug)).to eq(["abrigos-invierno"])

      # Updating an existing locale with an un-normalized custom slug archives prior history
      I18n.with_locale(:en) { taxon.update!(slug: "  Winter / Coats! ") }
      taxon.reload
      expect(I18n.with_locale(:en) { taxon.slug }).to eq("winter-coats")
      expect(FriendlyId::Slug.where(sluggable: taxon, locale: "en").pluck(:slug))
        .to contain_exactly("winter-outerwear", "winter-coats")

      # Updating another taxon with an un-normalized slug colliding with normalized active/historic slug disambiguates
      other = I18n.with_locale(:en) { taxon_class.create!(name: "Jackets") }
      I18n.with_locale(:en) { other.update!(slug: "  Winter / Coats! ") }
      other.reload
      expect(I18n.with_locale(:en) { other.slug }).to start_with("winter-coats-")
      expect(I18n.with_locale(:en) { other.slug }).not_to eq("winter-coats")
    end

    it "falls back to generating slug from name when explicit slug normalizes to blank, and stores nil for partial drafts" do
      taxon_class = build_isolated_taxon_class

      taxon = I18n.with_locale(:en) { taxon_class.create!(name: "Winter Coats", slug: "!!!") }
      taxon.update!(
        translations_attributes: [
          {locale: "es", name: "Abrigos de Invierno", slug: "!!!"}
        ]
      )
      taxon.reload

      expect(I18n.with_locale(:en) { taxon.slug }).to eq("winter-coats")
      expect(I18n.with_locale(:es) { taxon.slug }).to eq("abrigos-de-invierno")

      # Partial drafts without name store nil (not "") so UNIQUE (locale, slug) indexes stay safe
      draft_a = I18n.with_locale(:en) { taxon_class.create!(name: "Draft A") }
      draft_b = I18n.with_locale(:en) { taxon_class.create!(name: "Draft B") }
      I18n.with_locale(:es) { draft_a.update!(description: "Borrador A", slug: "!!!") }
      draft_b.update!(translations_attributes: [{locale: "es", description: "Borrador B", slug: ""}])

      expect(draft_a.reload.translation_for(:es, false).slug).to be_nil
      expect(draft_b.reload.translation_for(:es, false).slug).to be_nil
    end
  end

  describe "partial translations and untouched locale protection" do
    before do
      SolidusGlobalize::Config.supported_locales = [:en, :de, :fr, :it]
      SolidusGlobalize::Fallbacks.config!
    end

    it "does not fabricate slug from fallback when only description is filled, and leaves untouched locales clean" do
      taxon_class = build_isolated_taxon_class

      taxon = I18n.with_locale(:en) { taxon_class.create!(name: "Outerwear") }

      # Direct partial translation with blank name
      I18n.with_locale(:de) { taxon.update!(description: "Warm") }
      # Nested partial translation with blank name
      taxon.update!(translations_attributes: [{locale: "fr", description: "Chaud"}])
      # Non-translated attribute update in an untouched locale
      I18n.with_locale(:it) { taxon.update!(position: 3) }
      taxon.reload

      de_translation = taxon.translation_for(:de, false)
      expect(de_translation).to be_present
      expect(de_translation.description).to eq("Warm")
      expect(de_translation.name).to be_nil
      expect(de_translation.slug).to be_nil

      fr_translation = taxon.translation_for(:fr, false)
      expect(fr_translation).to be_present
      expect(fr_translation.description).to eq("Chaud")
      expect(fr_translation.name).to be_nil
      expect(fr_translation.slug).to be_nil

      expect(taxon.translation_for(:it, false)).to be_nil
      expect(taxon.translations.pluck(:locale)).to contain_exactly("en", "de", "fr")
      expect(FriendlyId::Slug.where(sluggable: taxon).pluck(:locale, :slug)).to eq([["en", "outerwear"]])

      # Filling :de name later generates :de slug cleanly
      I18n.with_locale(:de) { taxon.update!(name: "Oberbekleidung") }
      taxon.reload
      expect(I18n.with_locale(:de) { taxon.slug }).to eq("oberbekleidung")
      expect(FriendlyId::Slug.where(sluggable: taxon, locale: "de").pluck(:slug)).to eq(["oberbekleidung"])
    end
  end

  describe ".friendly.find_by_friendly_id SQL precision, history, and fallbacks" do
    before do
      SolidusGlobalize::Config.supported_locales = [:en, :es, :de]
      SolidusGlobalize::Fallbacks.config!
    end

    def capture_sql
      queries = []
      callback = ->(_name, _started, _finished, _unique_id, payload) do
        next if payload[:name] == "SCHEMA"
        next if payload[:sql].blank? || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/i)

        queries << payload[:sql]
      end

      result = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
      [result, queries]
    end

    it "hits translations.slug on the first SQL without querying friendly_id_slugs, resolves historic slugs after rename, respects fallbacks, and rejects numeric IDs" do
      taxon_class = build_isolated_taxon_class

      taxon = I18n.with_locale(:en) { taxon_class.create!(name: "Outerwear") }
      I18n.with_locale(:es) { taxon.update!(name: "Ropa Exterior") }

      # Name change alone keeps existing slug stable
      I18n.with_locale(:en) { taxon.update!(name: "Outerwear Plus") }
      taxon.reload
      expect(I18n.with_locale(:en) { taxon.slug }).to eq("outerwear")

      # First SQL hits flat_slug_taxon_translations.slug directly and never queries friendly_id_slugs
      found, queries = I18n.with_locale(:en) do
        capture_sql { taxon_class.friendly.find_by_friendly_id("outerwear") }
      end

      expect(found).to eq(taxon)
      expect(queries).not_to be_empty
      expect(queries.first).to match(/flat_slug_taxon_translations["`]?\.["`]?slug["`]?/i)
      expect(queries.none? { |sql| sql.include?("friendly_id_slugs") }).to be(true)

      # Renaming with slug: nil archives old slug in friendly_id_slugs and keeps old URL resolvable
      I18n.with_locale(:en) { taxon.update!(name: "Jackets", slug: nil) }
      taxon.reload
      expect(I18n.with_locale(:en) { taxon.slug }).to eq("jackets")
      expect(FriendlyId::Slug.where(sluggable: taxon, locale: "en").pluck(:slug))
        .to contain_exactly("outerwear", "jackets")

      # Renaming with slug: "" also regenerates slug from new name and preserves history
      I18n.with_locale(:en) { taxon.update!(name: "Parkas", slug: "") }
      taxon.reload
      expect(I18n.with_locale(:en) { taxon.slug }).to eq("parkas")
      expect(FriendlyId::Slug.where(sluggable: taxon, locale: "en").pluck(:slug))
        .to contain_exactly("outerwear", "jackets", "parkas")

      found_from_history, history_queries = I18n.with_locale(:en) do
        capture_sql { taxon_class.friendly.find_by_friendly_id("outerwear") }
      end
      expect(found_from_history).to eq(taxon)
      expect(history_queries.any? { |sql| sql.include?("friendly_id_slugs") }).to be(true)

      # Cross-locale priority under Fallbacks.config!:
      # :es has historic slug "shared-slug" (taxon_es) while :en has active slug "shared-slug" (taxon_en)
      taxon_en = I18n.with_locale(:en) { taxon_class.create!(name: "Shared Slug") }
      taxon_es = I18n.with_locale(:es) { taxon_class.create!(name: "Shared Slug") }
      I18n.with_locale(:es) { taxon_es.update!(name: "Nuevo Slug", slug: nil) }

      # In :es, :es history beats :en active translation
      I18n.with_locale(:es) do
        expect(taxon_class.friendly.find_by_friendly_id("shared-slug")).to eq(taxon_es)
      end

      # In :de (fallback order [:de, :en, :es]), :en active translation beats :es history
      I18n.with_locale(:de) do
        expect(taxon_class.friendly.find_by_friendly_id("shared-slug")).to eq(taxon_en)
        expect(taxon_class.friendly.find_by_friendly_id("outerwear")).to eq(taxon)
      end

      # Numeric ID and stringified numeric ID strictly raise ActiveRecord::RecordNotFound
      expect { taxon_class.friendly.find_by_friendly_id(taxon.id) }
        .to raise_error(ActiveRecord::RecordNotFound)
      expect { taxon_class.friendly.find_by_friendly_id(taxon.id.to_s) }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe "hierarchy movement and single-locale permalink compatibility" do
    before do
      SolidusGlobalize::Config.supported_locales = [:en, :es, :fr]
      SolidusGlobalize::Fallbacks.config!
    end

    it "cascades single-locale permalink on parent change, move_to_child_with_index, and permalink_part= while keeping all localized slugs and friendly_id_slugs stable" do
      taxon_class = build_isolated_taxon_class

      root_a = I18n.with_locale(:en) { taxon_class.create!(name: "Categories") }
      root_b = I18n.with_locale(:en) { taxon_class.create!(name: "Collections") }

      parent_taxon = I18n.with_locale(:en) { taxon_class.create!(parent: root_a, name: "Apparel") }
      I18n.with_locale(:es) { parent_taxon.update!(name: "Ropa") }
      I18n.with_locale(:fr) { parent_taxon.update!(name: "Vêtements") }

      child_taxon = I18n.with_locale(:en) { taxon_class.create!(parent: parent_taxon, name: "Outerwear") }
      I18n.with_locale(:es) { child_taxon.update!(name: "Abrigos") }
      # Leave :fr untranslated on child to ensure permalink cascade never fabricates :fr slug

      [parent_taxon, child_taxon].each(&:reload)
      expect(parent_taxon.permalink).to eq("categories/apparel")
      expect(child_taxon.permalink).to eq("categories/apparel/outerwear")

      slug_snapshot = lambda do |record|
        {
          translations: record.translations.order(:locale).pluck(:locale, :slug),
          history: FriendlyId::Slug.where(sluggable: record).order(:id).pluck(:locale, :slug)
        }
      end

      parent_before = slug_snapshot.call(parent_taxon)
      child_before = slug_snapshot.call(child_taxon)

      # 1) Re-parent via parent= + update_permalinks
      I18n.with_locale(:en) do
        parent_taxon.parent = root_b
        parent_taxon.update_permalinks
      end
      [parent_taxon, child_taxon].each(&:reload)
      expect(parent_taxon.permalink).to eq("collections/apparel")
      expect(child_taxon.permalink).to eq("collections/apparel/outerwear")
      expect(slug_snapshot.call(parent_taxon)).to eq(parent_before)
      expect(slug_snapshot.call(child_taxon)).to eq(child_before)

      # 2) Move via acts_as_nested_set move_to_child_with_index (as Solidus /admin drag-and-drop does)
      I18n.with_locale(:en) do
        root_a.reload
        parent_taxon.move_to_child_with_index(root_a, 0)
        parent_taxon.update_permalinks
      end
      [parent_taxon, child_taxon].each(&:reload)
      expect(parent_taxon.permalink).to eq("categories/apparel")
      expect(child_taxon.permalink).to eq("categories/apparel/outerwear")
      expect(slug_snapshot.call(parent_taxon)).to eq(parent_before)
      expect(slug_snapshot.call(child_taxon)).to eq(child_before)

      # 3) Explicit permalink_part= edit (as Solidus /admin single-taxon edit form does)
      I18n.with_locale(:en) do
        parent_taxon.permalink_part = "clothing-line"
        parent_taxon.save!
      end
      [parent_taxon, child_taxon].each(&:reload)
      expect(parent_taxon.permalink).to eq("categories/clothing-line")
      expect(parent_taxon.permalink_part).to eq("clothing-line")
      expect(child_taxon.permalink).to eq("categories/clothing-line/outerwear")
      expect(slug_snapshot.call(parent_taxon)).to eq(parent_before)
      expect(slug_snapshot.call(child_taxon)).to eq(child_before)
      expect(child_taxon.translation_for(:fr, false)).to be_nil
    end
  end

  describe "slug_candidates override compatibility" do
    it "honors host overrides defined via class_eval" do
      taxon_class = build_isolated_taxon_class do
        def slug_candidates
          [[:name, :taxonomy_id]]
        end
      end

      taxon = taxon_class.create!(name: "Outerwear", taxonomy_id: 42)
      expect(taxon.slug).to eq("outerwear-42")
    end

    it "honors host overrides defined via prepend" do
      override_mod = Module.new do
        def slug_candidates
          [[:name, "custom"]]
        end
      end

      taxon_class = build_isolated_taxon_class
      taxon_class.prepend(override_mod)

      taxon = taxon_class.create!(name: "Outerwear")
      expect(taxon.slug).to eq("outerwear-custom")
    end
  end

  describe "disabling UUID suffix and syncing stashed translations for validation" do
    before do
      SolidusGlobalize::Config.supported_locales = [:en, :es]
      SolidusGlobalize::Fallbacks.config!
    end

    def build_strict_slug_taxon_class
      build_isolated_taxon_class do
        define_method(:resolve_friendly_id_conflict) do |candidates|
          candidates.first
        end

        translation_class.class_eval do
          validates :name, presence: true, uniqueness: {scope: :locale}
          validates :slug, uniqueness: {scope: :locale}, allow_blank: true
          validate :slug_not_used_in_history_by_other_taxon

          private

          define_method(:slug_not_used_in_history_by_other_taxon) do
            return if slug.blank?

            scope = ::FriendlyId::Slug.where(
              sluggable_type: "FlatSlugTaxon",
              locale: locale.to_s,
              slug: slug
            )
            owner_id = flat_slug_taxon_id || globalized_model&.id
            scope = scope.where.not(sluggable_id: owner_id) if owner_id.present?
            errors.add(:slug, :taken) if scope.exists?
          end
        end
      end
    end

    it "returns false without raising RecordInvalid on active collision, historic collision, and duplicate name across save and translations_attributes, while allowing self-reversion" do
      taxon_class = build_strict_slug_taxon_class

      first = I18n.with_locale(:en) { taxon_class.create!(name: "Outerwear") }
      I18n.with_locale(:es) { first.update!(name: "Abrigos") }

      # 1) Active collision on new record via non-bang save (no UUID appended, no RecordInvalid 500)
      duplicate_new = I18n.with_locale(:en) { taxon_class.new(name: "Outerwear") }
      expect(duplicate_new.valid?).to be(false)
      expect(duplicate_new.errors.full_messages).not_to be_empty
      expect { expect(duplicate_new.save).to be(false) }.not_to raise_error
      expect(duplicate_new).not_to be_persisted
      expect(duplicate_new.errors.full_messages).not_to be_empty
      expect(I18n.with_locale(:en) { duplicate_new.slug }).to eq("outerwear")

      # 2) Duplicate name with distinct slug via non-bang save & translations_attributes
      same_name_new = I18n.with_locale(:en) { taxon_class.new(name: "Outerwear", slug: "outerwear-alt") }
      expect { expect(same_name_new.save).to be(false) }.not_to raise_error
      expect(same_name_new).not_to be_persisted
      expect(same_name_new.errors.full_messages).not_to be_empty

      second = I18n.with_locale(:en) { taxon_class.create!(name: "Knitwear") }
      expect {
        expect(
          second.update(translations_attributes: [{locale: "es", name: "Abrigos", slug: "abrigos-alt"}])
        ).to be(false)
      }.not_to raise_error
      expect(second.errors.full_messages).not_to be_empty

      # 3) Active collision on persisted record with unloaded translations in another locale
      second.reload
      expect(second.translations.loaded?).to be(false)
      expect {
        expect(I18n.with_locale(:es) { second.update(name: "Abrigos Exclusivos", slug: "abrigos") }).to be(false)
      }.not_to raise_error
      expect(second.errors.full_messages).not_to be_empty
      expect(second.reload.translation_for(:es, false)).to be_nil

      # 4) Active collision via translations_attributes
      expect {
        expect(
          second.update(translations_attributes: [{locale: "es", name: "Abrigos Exclusivos", slug: "abrigos"}])
        ).to be(false)
      }.not_to raise_error
      expect(second.errors.full_messages).not_to be_empty

      # 5) Historic collision: rename first so "outerwear" becomes historic, then second tries to claim it
      I18n.with_locale(:en) { first.update!(name: "Jackets", slug: nil) }
      expect(I18n.with_locale(:en) { first.reload.slug }).to eq("jackets")

      second.reload
      expect {
        expect(I18n.with_locale(:en) { second.update(name: "Outerwear", slug: nil) }).to be(false)
      }.not_to raise_error
      expect(second.errors.full_messages).not_to be_empty

      # Recovering on the same in-memory instance after failed validation saves cleanly without duplicates
      expect(I18n.with_locale(:en) { second.update(name: "Knitwear Updated", slug: nil) }).to be(true)
      expect(I18n.with_locale(:en) { second.reload.slug }).to eq("knitwear-updated")

      second.reload
      expect {
        expect(
          second.update(
            translations_attributes: [
              {id: second.translations.find_by!(locale: "en").id, locale: "en", name: "Outerwear Classic", slug: "outerwear"}
            ]
          )
        ).to be(false)
      }.not_to raise_error
      expect(second.errors.full_messages).not_to be_empty

      expect(I18n.with_locale(:en) { taxon_class.friendly.find_by_friendly_id("outerwear") }).to eq(first)

      # 6) Valid retry on persisted record creates exactly one translation row without duplicate inserts
      second.reload
      expect(I18n.with_locale(:es) { second.update(name: "Punto") }).to be(true)
      expect(second.reload.translations.where(locale: "es").count).to eq(1)
      expect(I18n.with_locale(:es) { second.slug }).to eq("punto")

      # 7) Self-reversion to own historic slug succeeds without appending UUID
      first.reload
      expect(I18n.with_locale(:en) { first.update(slug: "outerwear") }).to be(true)
      expect(I18n.with_locale(:en) { first.reload.slug }).to eq("outerwear")
    end
  end

  describe "Spree::PermittedAttributes.taxon_attributes synchronization" do
    around do |example|
      original_taxon_attributes = Spree::PermittedAttributes.taxon_attributes.map do |attr|
        if attr.is_a?(Hash)
          attr.transform_values { |v| v.is_a?(Array) ? v.dup : v }
        else
          attr
        end
      end
      example.run
    ensure
      Spree::PermittedAttributes.taxon_attributes.replace(original_taxon_attributes)
    end

    def sync_initializer
      SolidusGlobalize::Engine.initializers.find do |initializer|
        initializer.name == "solidus_globalize.sync_taxon_permitted_attributes"
      end
    end

    def nested_taxon_translations_attributes
      entry = Spree::PermittedAttributes.taxon_attributes.find do |attr|
        attr.is_a?(Hash) && attr.key?(:translations_attributes)
      end
      entry&.fetch(:translations_attributes)
    end

    it "does not add :slug in default :permalink mode" do
      expect(sync_initializer).not_to be_nil
      SolidusGlobalize::Config.translatable_fields["Spree::Taxon"] = [:name, :description, :permalink]

      sync_initializer.run(Rails.application)

      expect(Spree::PermittedAttributes.taxon_attributes).not_to include(:slug)
      expect(nested_taxon_translations_attributes).not_to include(:slug)
    end

    it "idempotently adds :slug to both top-level taxon_attributes and nested translations_attributes in :slug mode" do
      expect(sync_initializer).not_to be_nil
      SolidusGlobalize::Config.translatable_fields["Spree::Taxon"] = [:name, :description, :slug]

      2.times { sync_initializer.run(Rails.application) }

      expect(Spree::PermittedAttributes.taxon_attributes.count(:slug)).to eq(1)
      expect(nested_taxon_translations_attributes.count(:slug)).to eq(1)
    end
  end

  describe "real Spree::Taxon subprocess boot smoke test" do
    it "boots Rails with Spree::Taxon configured in :slug mode and works end-to-end" do
      repo_root = File.expand_path("../..", __dir__)
      script = <<~RUBY
        # frozen_string_literal: true

        ENV["RAILS_ENV"] = "test"

        require "fileutils"
        require "securerandom"
        require "tmpdir"
        require File.expand_path("spec/dummy/config/application", #{repo_root.inspect})

        repo_root = #{repo_root.inspect}
        created_pg_schema = nil
        sqlite_tmpdir = nil
        original_pg_config = nil

        Rails.application.initializer(
          "smoke_test.configure_taxon_flat_slug",
          after: "solidus_globalize.environment",
          before: "solidus_globalize.sync_taxon_permitted_attributes"
        ) do
          SolidusGlobalize::Config.translatable_fields["Spree::Taxon"] = [
            :name, :description, :meta_title, :meta_description, :meta_keywords, :slug
          ]
        end

        Rails.application.initializer(
          "smoke_test.isolate_schema",
          after: "active_record.initialize_database",
          before: :finisher_hook
        ) do
          connection = ActiveRecord::Base.lease_connection
          if connection.adapter_name.match?(/sqlite/i)
            sqlite_tmpdir = Dir.mktmpdir("taxon_flat_slug_smoke_")
            ActiveRecord::Base.establish_connection(
              adapter: "sqlite3",
              database: File.join(sqlite_tmpdir, "smoke.sqlite3")
            )
            connection = ActiveRecord::Base.lease_connection
          elsif connection.adapter_name.match?(/postg/i)
            original_pg_config = ActiveRecord::Base.connection_db_config.configuration_hash.dup
            created_pg_schema = "taxon_flat_slug_smoke_\#{Process.pid}_\#{SecureRandom.hex(4)}"
            connection.execute("CREATE SCHEMA \#{connection.quote_table_name(created_pg_schema)}")
            ActiveRecord::Base.establish_connection(
              original_pg_config.merge(schema_search_path: created_pg_schema)
            )
            connection = ActiveRecord::Base.lease_connection
          end

          ActiveRecord::Schema.verbose = false
          load File.expand_path("spec/dummy/db/schema.rb", repo_root)
          unless connection.column_exists?(:spree_taxon_translations, :slug)
            connection.add_column(:spree_taxon_translations, :slug, :string)
          end
        end

        begin
          Rails.application.initialize!

          def assert!(condition, message)
            raise "Assertion failed: \#{message}" unless condition
          end

          assert!(
            Spree::PermittedAttributes.taxon_attributes.include?(:slug),
            "expected top-level Spree::PermittedAttributes.taxon_attributes to include :slug"
          )
          nested_entry = Spree::PermittedAttributes.taxon_attributes.find do |attr|
            attr.is_a?(Hash) && attr.key?(:translations_attributes)
          end
          assert!(
            nested_entry && nested_entry[:translations_attributes].include?(:slug),
            "expected nested taxon translations_attributes to include :slug"
          )
          assert!(
            Spree::Taxon.friendly_id_config.slug_column.to_sym == :slug,
            "expected Spree::Taxon slug_column to be :slug, got \#{Spree::Taxon.friendly_id_config.slug_column.inspect}"
          )
          assert!(Spree::Taxon.translated?(:slug), "expected Spree::Taxon to translate :slug")
          assert!(!Spree::Taxon.translated?(:permalink), "expected Spree::Taxon not to translate :permalink")

          I18n.available_locales = (I18n.available_locales + [:es, :de]).uniq
          SolidusGlobalize::Config.supported_locales = [:en, :es, :de]
          SolidusGlobalize::Fallbacks.config!

          categories = I18n.with_locale(:en) { Spree::Taxonomy.create!(name: "Categories") }
          collections = I18n.with_locale(:en) { Spree::Taxonomy.create!(name: "Collections") }

          taxon = I18n.with_locale(:en) do
            Spree::Taxon.create!(taxonomy: categories, parent: categories.root, name: "Shirts / Tops")
          end
          I18n.with_locale(:es) { taxon.update!(name: "Niños y Baño") }
          I18n.with_locale(:de) { taxon.update!(name: "Bücher & Größe") }
          taxon.reload

          assert!(I18n.with_locale(:en) { taxon.slug } == "shirts-tops", "unexpected :en slug")
          assert!(I18n.with_locale(:es) { taxon.slug } == "ninos-y-bano", "unexpected :es slug")
          assert!(I18n.with_locale(:de) { taxon.slug } == "bucher-grosse", "unexpected :de slug")
          assert!(taxon.permalink == "categories/shirts-tops", "unexpected single-locale permalink: \#{taxon.permalink.inspect}")

          slug_values = FriendlyId::Slug.where(sluggable: taxon).pluck(:slug)
          assert!(slug_values.none? { |s| s.include?("/") }, "expected flat slugs only in friendly_id_slugs: \#{slug_values.inspect}")

          assert!(
            I18n.with_locale(:en) { Spree::Taxon.friendly.find_by_friendly_id("shirts-tops") } == taxon,
            "expected active :en find_by_friendly_id to resolve taxon"
          )
          assert!(
            I18n.with_locale(:es) { Spree::Taxon.friendly.find_by_friendly_id("ninos-y-bano") } == taxon,
            "expected active :es find_by_friendly_id to resolve taxon"
          )

          I18n.with_locale(:en) { taxon.update!(name: "Tops & Tees", slug: nil) }
          taxon.reload
          assert!(I18n.with_locale(:en) { taxon.slug } == "tops-tees", "unexpected regenerated :en slug")
          assert!(
            I18n.with_locale(:en) { Spree::Taxon.friendly.find_by_friendly_id("shirts-tops") } == taxon,
            "expected historic :en slug to resolve taxon"
          )

          numeric_not_found = begin
            Spree::Taxon.friendly.find_by_friendly_id(taxon.id)
            false
          rescue ActiveRecord::RecordNotFound
            true
          end
          assert!(numeric_not_found, "expected numeric ID to raise RecordNotFound")

          before_translations = taxon.translations.order(:locale).pluck(:locale, :slug)
          before_history = FriendlyId::Slug.where(sluggable: taxon).order(:id).pluck(:locale, :slug)

          I18n.with_locale(:en) do
            collections.root.reload
            taxon.taxonomy = collections
            taxon.move_to_child_with_index(collections.root, 0)
            taxon.update_permalinks
          end
          taxon.reload

          assert!(taxon.permalink == "collections/shirts-tops", "unexpected moved permalink: \#{taxon.permalink.inspect}")
          assert!(
            taxon.translations.order(:locale).pluck(:locale, :slug) == before_translations,
            "expected translated slugs to remain unchanged after parent move"
          )
          assert!(
            FriendlyId::Slug.where(sluggable: taxon).order(:id).pluck(:locale, :slug) == before_history,
            "expected friendly_id_slugs to remain unchanged after parent move"
          )

          I18n.with_locale(:en) do
            taxon.permalink_part = "shirts-admin"
            taxon.save!
          end
          taxon.reload

          assert!(taxon.permalink == "collections/shirts-admin", "unexpected updated permalink_part: \#{taxon.permalink.inspect}")
          assert!(
            taxon.translations.order(:locale).pluck(:locale, :slug) == before_translations,
            "expected translated slugs to remain unchanged after permalink_part= edit"
          )
          assert!(
            FriendlyId::Slug.where(sluggable: taxon).order(:id).pluck(:locale, :slug) == before_history,
            "expected friendly_id_slugs to remain unchanged after permalink_part= edit"
          )

          puts "SMOKE_TEST_OK"
        ensure
          if created_pg_schema && original_pg_config
            ActiveRecord::Base.establish_connection(original_pg_config)
            conn = ActiveRecord::Base.lease_connection
            conn.execute("DROP SCHEMA IF EXISTS \#{conn.quote_table_name(created_pg_schema)} CASCADE")
          end
          FileUtils.rm_rf(sqlite_tmpdir) if sqlite_tmpdir
        end
      RUBY

      stdout, stderr, status = Open3.capture3("bundle", "exec", "ruby", "-e", script, chdir: repo_root)
      expect(status.success?).to be(true), "Subprocess failed (exit #{status.exitstatus}):\nSTDOUT:\n#{stdout}\nSTDERR:\n#{stderr}"
      expect(stdout).to include("SMOKE_TEST_OK")
    end
  end
end
