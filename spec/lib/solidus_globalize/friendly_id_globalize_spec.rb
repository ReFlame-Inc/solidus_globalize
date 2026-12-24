# frozen_string_literal: true

require "spec_helper"

RSpec.describe "FriendlyId::Globalize integration" do
  around do |example|
    previous_supported_locales = SolidusGlobalize::Config.supported_locales
    previous_fallbacks = Globalize.storage[:globalize_fallbacks]&.dup
    previous_locale = I18n.locale
    previous_globalize_locale = Globalize.storage[:globalize_locale]
    example.run
  ensure
    SolidusGlobalize::Config.supported_locales = previous_supported_locales
    Globalize.storage[:globalize_fallbacks] = previous_fallbacks
    I18n.locale = previous_locale
    Globalize.storage[:globalize_locale] = previous_globalize_locale
  end

  describe "Spree::Product with use: [:history, :globalize]" do
    before do
      SolidusGlobalize::Config.supported_locales = [:en, :es, :fr, :de]
      SolidusGlobalize::Fallbacks.config!
    end

    it "loads FriendlyId::Globalize::History from the external friendly_id-globalize gem" do
      expect(defined?(SolidusGlobalize::FriendlyId)).to be_nil
      expect(Spree::Product.friendly_id_config.finder_methods).to eq(FriendlyId::Globalize::History::FinderMethods)
      expect(Spree::Taxon.friendly_id_config.finder_methods).to eq(FriendlyId::Globalize::History::FinderMethods)
    end

    it "generates per-locale slugs across en, es, fr, de and avoids cross-locale false conflicts" do
      product = I18n.with_locale(:en) { create(:product, name: "Running Shoes") }
      I18n.with_locale(:es) { product.update!(name: "Zapatillas Deportivas") }
      I18n.with_locale(:fr) { product.update!(name: "Chaussures de Course") }
      I18n.with_locale(:de) { product.update!(name: "Laufschuhe") }
      product.reload

      expect(I18n.with_locale(:en) { product.slug }).to eq("running-shoes")
      expect(I18n.with_locale(:es) { product.slug }).to eq("zapatillas-deportivas")
      expect(I18n.with_locale(:fr) { product.slug }).to eq("chaussures-de-course")
      expect(I18n.with_locale(:de) { product.slug }).to eq("laufschuhe")

      # Same slug in a different locale must NOT conflict with :en
      other_product = I18n.with_locale(:es) { create(:product, name: "Running Shoes") }
      expect(I18n.with_locale(:es) { other_product.slug }).to eq("running-shoes")
    end

    it "disambiguates colliding slug on update with a valid friendly_id_slugs join and locale filter" do
      first = create(:product, name: "Classic Mug")
      second = create(:product, name: "Travel Mug")

      # Verify scope_for_slug_generator SQL joins friendly_id_slugs and filters by locale on AR 8.1
      scope_sql = I18n.with_locale(:en) { second.send(:scope_for_slug_generator).to_sql }
      expect(scope_sql).to include("friendly_id_slugs")
      expect(scope_sql).to include("locale")

      # Updating existing product to collide with another product's active slug
      second.update!(name: "Classic Mug", slug: nil)
      expect(second.slug).not_to eq(first.slug)
      expect(second.slug).to start_with("classic-mug-")
      expect(Spree::Product.friendly.find("classic-mug")).to eq(first)
      expect(Spree::Product.friendly.find(second.slug)).to eq(second)
    end

    it "detects collisions against migrated records without friendly_id_slugs rows and against historic slugs" do
      migrated = create(:product, name: "Legacy Lamp")
      FriendlyId::Slug.where(sluggable_id: migrated.id, sluggable_type: "Spree::Product").delete_all

      renamed = create(:product, name: "Historic Lamp")
      renamed.update!(name: "Modern Lamp", slug: nil)

      candidate = create(:product, name: "Temporary Lamp")

      # Collides with migrated record that has NO friendly_id_slugs rows
      candidate.update!(name: "Legacy Lamp", slug: nil)
      expect(candidate.slug).not_to eq("legacy-lamp")
      expect(candidate.slug).to start_with("legacy-lamp-")

      # Collides with another product's historic slug in the same locale
      candidate.update!(name: "Historic Lamp", slug: nil)
      expect(candidate.slug).not_to eq("historic-lamp")
      expect(candidate.slug).to start_with("historic-lamp-")
    end

    it "allows an existing product to revert back to its own historic slug" do
      product = create(:product, name: "Original Mug")
      expect(product.slug).to eq("original-mug")

      product.update!(name: "Updated Mug", slug: nil)
      expect(product.slug).to eq("updated-mug")

      product.update!(name: "Original Mug", slug: nil)
      expect(product.slug).to eq("original-mug")

      expect(Spree::Product.friendly.find("original-mug")).to eq(product)
      expect(Spree::Product.friendly.find("updated-mug")).to eq(product)
    end

    it "prevents explicit slug and nested translation updates from stealing another product's historic slug" do
      product1 = I18n.with_locale(:en) { create(:product, name: "First Mug") }
      I18n.with_locale(:es) { product1.update!(name: "Taza Antigua") }
      old_es_slug = I18n.with_locale(:es) { product1.slug }
      expect(old_es_slug).to eq("taza-antigua")
      I18n.with_locale(:es) { product1.update!(name: "Taza Moderna", slug: nil) }

      product2 = I18n.with_locale(:en) { create(:product, name: "Second Mug") }
      I18n.with_locale(:es) { product2.update!(name: "Otra Taza") }

      # Explicit slug update in :es must not steal product1's historic :es slug
      I18n.with_locale(:es) { product2.update!(slug: old_es_slug) }
      product2.reload
      expect(I18n.with_locale(:es) { product2.slug }).to start_with("#{old_es_slug}-")
      expect(I18n.with_locale(:es) { product2.slug }).not_to eq(old_es_slug)
      I18n.with_locale(:es) do
        expect(Spree::Product.friendly.find(old_es_slug)).to eq(product1)
        expect(Spree::Product.friendly.find(product2.slug)).to eq(product2)
      end

      # Nested translations_attributes update (including mixed case) must also disambiguate
      product3 = I18n.with_locale(:en) { create(:product, name: "Third Mug") }
      product3.update!(
        translations_attributes: [
          {locale: "es", name: "Tercera Taza", slug: "Taza-Antigua"}
        ]
      )
      product3.reload
      expect(I18n.with_locale(:es) { product3.slug }).to start_with("#{old_es_slug}-")
      expect(I18n.with_locale(:es) { product3.slug }).not_to eq(old_es_slug)
      I18n.with_locale(:es) do
        expect(Spree::Product.friendly.find(old_es_slug)).to eq(product1)
      end

      # Self-reversion via explicit slug update still succeeds with original historic slug
      I18n.with_locale(:es) { product1.update!(slug: old_es_slug) }
      product1.reload
      expect(I18n.with_locale(:es) { product1.slug }).to eq(old_es_slug)

      # Non-conflicting custom casing in nested translation update stays untouched
      previous_available_locales = I18n.available_locales
      I18n.available_locales = (previous_available_locales + [:"pt-BR"]).uniq
      product2.update!(
        translations_attributes: [
          {locale: "pt-BR", name: "Produtos", slug: "pt-BR_link"}
        ]
      )
      product2.reload
      expect(I18n.with_locale(:"pt-BR") { product2.slug }).to eq("pt-BR_link")
    ensure
      I18n.available_locales = previous_available_locales if defined?(previous_available_locales) && previous_available_locales
    end

    it "persists exact locale strings (including BCP-47) in friendly_id_slugs and resolves per-locale history" do
      previous_available_locales = I18n.available_locales
      I18n.available_locales = (previous_available_locales + [:es, :fr, :de, :"pt-BR", :"es-MX", :"zh-CN"]).uniq
      SolidusGlobalize::Config.supported_locales = [:en, :es, :fr, :de, :"pt-BR", :"es-MX", :"zh-CN"]
      SolidusGlobalize::Fallbacks.config!

      product = I18n.with_locale(:en) { create(:product, name: "Global Hat") }
      {
        es: "Sombrero Global",
        fr: "Chapeau Global",
        de: "Globaler Hut",
        "pt-BR": "Chapeu Global",
        "es-MX": "Gorra Global",
        "zh-CN": "quanqiu-mao"
      }.each do |locale, localized_name|
        I18n.with_locale(locale) { product.update!(name: localized_name) }
      end

      slug_locales = FriendlyId::Slug.where(sluggable: product).pluck(:locale)
      expect(slug_locales).to contain_exactly("en", "es", "fr", "de", "pt-BR", "es-MX", "zh-CN")

      I18n.with_locale(:"pt-BR") { product.update!(name: "Chapeu Novo", slug: nil) }
      pt_slugs = FriendlyId::Slug.where(sluggable: product, locale: "pt-BR").pluck(:slug)
      expect(pt_slugs).to contain_exactly("chapeu-global", "chapeu-novo")

      I18n.with_locale(:"pt-BR") do
        expect(Spree::Product.friendly.find("chapeu-global")).to eq(product)
        expect(Spree::Product.friendly.find("chapeu-novo")).to eq(product)
      end
    ensure
      I18n.available_locales = previous_available_locales
    end

    it "resolves friendly.find in strict priority: current translation, current history, then fallbacks in order" do
      Globalize.fallbacks = {es: [:es, :en, :de], en: [:en, :es, :de], de: [:de, :en, :es]}

      # Product A has active :en slug "shared-hat"
      product_a = I18n.with_locale(:en) { create(:product, name: "Shared Hat") }
      # Product B had historic :es slug "shared-hat", now renamed to "sombrero-nuevo"
      product_b = I18n.with_locale(:es) { create(:product, name: "Shared Hat") }
      I18n.with_locale(:es) { product_b.update!(name: "Sombrero Nuevo", slug: nil) }

      # In :es, :es history (product_b) MUST win over :en active translation (product_a)
      I18n.with_locale(:es) do
        expect(Spree::Product.friendly.find("shared-hat")).to eq(product_b)
      end

      # In :de (fallbacks: [:de, :en, :es]), :en active translation (product_a) MUST win over :es history (product_b)
      I18n.with_locale(:de) do
        expect(Spree::Product.friendly.find("shared-hat")).to eq(product_a)
      end

      # Now rename product_a in :en too; in :de, :en historic slug MUST still beat :es historic slug
      I18n.with_locale(:en) { product_a.update!(name: "Renamed Hat", slug: nil) }
      I18n.with_locale(:de) do
        expect(Spree::Product.friendly.find("shared-hat")).to eq(product_a)
      end
    end

    it "does not fabricate a localized translation or history when updating an en-only product in another locale" do
      product = I18n.with_locale(:en) { create(:product, name: "Wool Coat") }

      I18n.with_locale(:de) do
        product.update!(price: 49.99, updated_at: 1.minute.from_now)
      end
      product.reload

      expect(product.translations.pluck(:locale)).to eq(["en"])
      expect(FriendlyId::Slug.where(sluggable: product, locale: "de")).to be_empty

      I18n.with_locale(:de) { product.update!(name: "Wollmantel") }
      product.reload

      expect(I18n.with_locale(:de) { product.slug }).to eq("wollmantel")
      expect(I18n.with_locale(:en) { product.slug }).to eq("wool-coat")
      expect(FriendlyId::Slug.where(sluggable: product, locale: "de").pluck(:slug)).to eq(["wollmantel"])
    end

    it "does not fabricate a localized slug from fallback name when saving a partial translation with blank name" do
      product = I18n.with_locale(:en) { create(:product, name: "Wool Coat") }

      I18n.with_locale(:de) { product.update!(description: "Warm") }
      product.reload

      de_translation = product.translation_for(:de, false)
      expect(de_translation).to be_present
      expect(de_translation.description).to eq("Warm")
      expect(de_translation.name).to be_nil
      expect(de_translation.slug).to be_nil
      expect(FriendlyId::Slug.where(sluggable: product, locale: "de")).to be_empty

      product.update!(translations_attributes: [{locale: "fr", description: "Chaud"}])
      product.reload

      fr_translation = product.translation_for(:fr, false)
      expect(fr_translation).to be_present
      expect(fr_translation.name).to be_nil
      expect(fr_translation.slug).to be_nil
      expect(FriendlyId::Slug.where(sluggable: product, locale: "fr")).to be_empty

      I18n.with_locale(:de) { product.update!(name: "Wollmantel") }
      product.reload
      expect(I18n.with_locale(:de) { product.slug }).to eq("wollmantel")
      expect(FriendlyId::Slug.where(sluggable: product, locale: "de").pluck(:slug)).to eq(["wollmantel"])
    end

    it "regenerates slug from updated nested translations_attributes even after reading cached translation" do
      product = I18n.with_locale(:en) { create(:product, name: "Blue Cup") }
      I18n.with_locale(:es) { product.update!(name: "Taza Azul") }
      product.reload

      # Prime Globalize's translation_caches[:es] before nested attributes update
      expect(I18n.with_locale(:es) { product.name }).to eq("Taza Azul")
      es_translation = product.translations.find_by!(locale: "es")

      product.update!(
        translations_attributes: [
          {id: es_translation.id, locale: "es", name: "Taza Roja", slug: ""}
        ]
      )
      product.reload

      expect(I18n.with_locale(:es) { product.slug }).to eq("taza-roja")
      I18n.with_locale(:es) do
        expect(Spree::Product.friendly.find("taza-roja")).to eq(product)
        expect(Spree::Product.friendly.find("taza-azul")).to eq(product)
      end
    end

    it "handles numeric and string IDs safely for PostgreSQL-compatible string bindings" do
      product = create(:product, name: "Numeric Safe Product")

      expect(Spree::Product.friendly.find(product.id)).to eq(product)
      expect(Spree::Product.friendly.find(product.id.to_s)).to eq(product)
      expect(Spree::Product.friendly.exists?(product.id)).to be(true)
      expect(Spree::Product.friendly.exists?(product.id.to_s)).to be(true)
      expect { Spree::Product.friendly.find_by_friendly_id(product.id) }
        .to raise_error(ActiveRecord::RecordNotFound)
    end

    it "returns true from friendly.exists? for migrated translations without friendly_id_slugs rows and for historic slugs" do
      migrated = I18n.with_locale(:en) { create(:product, name: "Migrated Boots") }
      FriendlyId::Slug.where(sluggable: migrated).delete_all
      expect(FriendlyId::Slug.where(sluggable: migrated)).to be_empty

      renamed = I18n.with_locale(:en) { create(:product, name: "Old Boots") }
      I18n.with_locale(:en) { renamed.update!(name: "New Boots", slug: nil) }

      I18n.with_locale(:en) do
        expect(Spree::Product.friendly.exists?("migrated-boots")).to be(true)
        expect(Spree::Product.friendly.exists?("old-boots")).to be(true)
        expect(Spree::Product.friendly.exists?("new-boots")).to be(true)
        expect(Spree::Product.friendly.exists?("nonexistent-boots")).to be(false)
      end

      # Fallback locale also sees migrated translation and historic slug
      I18n.with_locale(:es) do
        expect(Spree::Product.friendly.exists?("migrated-boots")).to be(true)
        expect(Spree::Product.friendly.exists?("old-boots")).to be(true)
        expect(Spree::Product.friendly.exists?("nonexistent-boots")).to be(false)
      end
    end

    it "resolves historic slugs on distinct and with_translations scopes without invalid PostgreSQL DISTINCT ORDER BY SQL" do
      product = I18n.with_locale(:en) { create(:product, name: "Vintage Scarf") }
      I18n.with_locale(:de) { product.update!(name: "Alter Schal") }
      I18n.with_locale(:de) { product.update!(name: "Neuer Schal", slug: nil) }

      queries = []
      callback = ->(_name, _started, _finished, _unique_id, payload) do
        queries << payload[:sql] if payload[:sql]
      end

      I18n.with_locale(:de) do
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          expect(Spree::Product.distinct.friendly.find("alter-schal")).to eq(product)
          expect(Spree::Product.with_translations(:de, :en).friendly.find("alter-schal")).to eq(product)
        end

        expect(Spree::Product.where.not(id: product.id).friendly.find("alter-schal", allow_nil: true)).to be_nil
      end

      invalid_distinct_order_queries = queries.select do |sql|
        sql.match?(/SELECT\s+DISTINCT\b.*ORDER\s+BY\b.*friendly_id_slugs/im)
      end
      expect(invalid_distinct_order_queries).to be_empty
    end
  end
end
