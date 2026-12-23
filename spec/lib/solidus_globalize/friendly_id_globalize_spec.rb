# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Internalized FriendlyId::Globalize" do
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

  describe "non-Globalize model with use: :history" do
    let(:model_class) do
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "test_plain_history_items"

        extend FriendlyId

        friendly_id :name, use: :history
      end
      stub_const("TestPlainHistoryItem", klass)
    end

    before do
      ActiveRecord::Base.connection.create_table(:test_plain_history_items, force: true) do |t|
        t.string :name
        t.string :slug
      end
    end

    after do
      FriendlyId::Slug.where(sluggable_type: "TestPlainHistoryItem").delete_all
      ActiveRecord::Base.connection.drop_table(:test_plain_history_items, if_exists: true)
    end

    it "stays on official FriendlyId::History without calling translations" do
      expect(model_class.friendly_id_config.finder_methods).to eq(FriendlyId::History::FinderMethods)
      expect(model_class.friendly_id_config.dependent_value).to eq(:destroy)

      first = model_class.create!(name: "Plain Item")
      expect(first.slug).to eq("plain-item")
      expect(model_class.friendly.find("plain-item")).to eq(first)

      first.update!(name: "Renamed Item", slug: nil)
      expect(first.slug).to eq("renamed-item")
      expect(model_class.friendly.find("plain-item")).to eq(first)
      expect(model_class.friendly.find("renamed-item")).to eq(first)

      second = model_class.create!(name: "Renamed Item")
      expect(second.slug).to start_with("renamed-item-")
      expect(second.slug).not_to eq("renamed-item")

      second.update!(name: "Plain Item", slug: nil)
      expect(second.slug).to start_with("plain-item-")
      expect(second.slug).not_to eq("plain-item")
    end
  end

  describe "Globalize-only model with use: :globalize and custom slug_column:" do
    let(:article_class) do
      klass = stub_const("TestGlobalizeArticle", Class.new(ActiveRecord::Base))
      klass.class_eval do
        self.table_name = "test_globalize_articles"

        translates :title, :my_slug, fallbacks_for_empty_translations: true
        accepts_nested_attributes_for :translations

        extend FriendlyId

        friendly_id :title, use: :globalize, slug_column: :my_slug
      end
      klass
    end

    before do
      ActiveRecord::Base.connection.create_table(:test_globalize_articles, force: true) do |t|
        t.integer :position
      end
      ActiveRecord::Base.connection.create_table(:test_globalize_article_translations, force: true) do |t|
        t.integer :test_globalize_article_id, null: false
        t.string :locale, null: false
        t.string :title
        t.string :my_slug
        t.timestamps null: false
      end
      Globalize.fallbacks = {en: [:en, :es, :de], es: [:es, :en, :de], de: [:de, :en, :es]}
    end

    after do
      ActiveRecord::Base.connection.drop_table(:test_globalize_article_translations, if_exists: true)
      ActiveRecord::Base.connection.drop_table(:test_globalize_articles, if_exists: true)
    end

    it "raises an error when used on a model without translates" do
      expect {
        Class.new(ActiveRecord::Base) do
          self.table_name = "test_globalize_articles"
          extend FriendlyId

          friendly_id :position, use: :globalize
        end
      }.to raise_error(RuntimeError, /Globalize/)
    end

    it "generates per-locale slugs without fabricating untouched locales" do
      article = I18n.with_locale(:en) { article_class.create!(title: "Hello World") }
      expect(I18n.with_locale(:en) { article.my_slug }).to eq("hello-world")
      expect(article.translations.pluck(:locale)).to eq(["en"])

      I18n.with_locale(:es) { article.update!(title: "Hola Mundo") }
      article.reload
      expect(I18n.with_locale(:en) { article.my_slug }).to eq("hello-world")
      expect(I18n.with_locale(:es) { article.my_slug }).to eq("hola-mundo")
      expect(article.translations.pluck(:locale)).to contain_exactly("en", "es")

      # Updating a non-translated column while in :de must NOT fabricate a :de translation
      I18n.with_locale(:de) { article.update!(position: 42) }
      article.reload
      expect(article.translations.pluck(:locale)).to contain_exactly("en", "es")
    end

    it "supports set_friendly_id and nested translations_attributes" do
      article = article_class.create!(
        translations_attributes: {
          a: {locale: "fr", title: "Guerre et Paix"},
          b: {locale: "es", title: "Guerra y Paz"}
        }
      )
      expect(I18n.with_locale(:fr) { article.my_slug }).to eq("guerre-et-paix")
      expect(I18n.with_locale(:es) { article.my_slug }).to eq("guerra-y-paz")

      article.set_friendly_id("Krieg und Frieden", :de)
      article.set_friendly_id("Nueva Guerra", :es)
      article.save!
      article.reload

      expect(I18n.with_locale(:de) { article.my_slug }).to eq("krieg-und-frieden")
      expect(I18n.with_locale(:es) { article.my_slug }).to eq("nueva-guerra")
      expect(I18n.with_locale(:fr) { article.my_slug }).to eq("guerre-et-paix")
    end

    it "avoids cross-locale false conflicts while disambiguating same-locale duplicates" do
      en_article = I18n.with_locale(:en) { article_class.create!(title: "Camera") }
      es_article = I18n.with_locale(:es) { article_class.create!(title: "Camera") }
      en_duplicate = I18n.with_locale(:en) { article_class.create!(title: "Camera") }

      expect(I18n.with_locale(:en) { en_article.my_slug }).to eq("camera")
      expect(I18n.with_locale(:es) { es_article.my_slug }).to eq("camera")
      expect(I18n.with_locale(:en) { en_duplicate.my_slug }).to start_with("camera-")
      expect(I18n.with_locale(:en) { en_duplicate.my_slug }).not_to eq("camera")
    end

    it "preserves locale-only uniqueness when chaining .where and .merge on scope_for_slug_generator" do
      en_only = I18n.with_locale(:en) { article_class.create!(title: "English Camera", position: 1) }
      es_same = I18n.with_locale(:es) { article_class.create!(title: "Camara Local", position: 1) }
      candidate = I18n.with_locale(:es) { article_class.create!(title: "Candidato", position: 2) }

      I18n.with_locale(:es) do
        base_scope = candidate.send(:scope_for_slug_generator)
        expect(base_scope.extending_values).to include(FriendlyId::Globalize::LocaleOnlyScope)
        expect(base_scope.instance_variable_defined?(:@_friendly_id_globalize_locale_only)).to be(false)

        chained_scopes = [
          base_scope.where(position: 1),
          base_scope.merge(article_class.where(position: 1)),
          article_class.where(position: 1).merge(base_scope)
        ]

        chained_scopes.each do |scoped|
          expect(scoped.exists_by_friendly_id?("english-camera")).to be(false)
          expect(scoped.exists_by_friendly_id?("camara-local")).to be(true)
        end

        # Normal friendly lookups still respect configured fallbacks
        expect(article_class.friendly.exists_by_friendly_id?("english-camera")).to be(true)
        expect(article_class.friendly.find("english-camera")).to eq(en_only)
        expect(article_class.friendly.find("camara-local")).to eq(es_same)
      end
    end

    it "resolves friendly.find and friendly.exists? in fallback priority order and retains all translations" do
      en_only = I18n.with_locale(:en) { article_class.create!(title: "Shared Slug") }
      I18n.with_locale(:de) { en_only.update!(title: "Deutscher Titel") }
      es_match = I18n.with_locale(:es) { article_class.create!(title: "Shared Slug") }

      I18n.with_locale(:es) do
        found = article_class.friendly.find("shared-slug")
        expect(found).to eq(es_match)
        expect(article_class.friendly.exists?("shared-slug")).to be(true)
      end

      I18n.with_locale(:de) do
        # :de has no "shared-slug", fallback order is [:de, :en, :es], so :en wins over :es!
        found = article_class.friendly.find("shared-slug")
        expect(found).to eq(en_only)
        expect(found.translations.map(&:locale)).to contain_exactly(:en, :de)
        expect(article_class.friendly.exists?("shared-slug")).to be(true)
        expect(article_class.friendly.exists?("missing-slug")).to be(false)
      end
    end
  end

  describe "Spree::Product with use: [:history, :globalize]" do
    before do
      SolidusGlobalize::Config.supported_locales = [:en, :es, :fr, :de]
      SolidusGlobalize::Fallbacks.config!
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

    it "preserves locale-only uniqueness and translation scope when chaining .where and .merge on scope_for_slug_generator" do
      en_only = I18n.with_locale(:en) { create(:product, name: "English Jacket") }
      I18n.with_locale(:en) { en_only.update!(name: "English Coat", slug: nil) }

      es_active = I18n.with_locale(:es) { create(:product, name: "Chaqueta Roja") }
      es_historic = I18n.with_locale(:es) { create(:product, name: "Abrigo Viejo") }
      I18n.with_locale(:es) { es_historic.update!(name: "Abrigo Nuevo", slug: nil) }

      es_migrated = I18n.with_locale(:es) { create(:product, name: "Chaqueta Migrada") }
      FriendlyId::Slug.where(sluggable: es_migrated).delete_all

      candidate = I18n.with_locale(:es) { create(:product, name: "Producto Candidato") }

      I18n.with_locale(:es) do
        base_scope = candidate.send(:scope_for_slug_generator)
        expect(base_scope.extending_values).to include(FriendlyId::Globalize::LocaleOnlyScope)
        expect(base_scope.extending_values.any? { |mod| mod.is_a?(FriendlyId::Globalize::TranslationScope) }).to be(true)
        expect(base_scope.instance_variable_defined?(:@_friendly_id_globalize_locale_only)).to be(false)
        expect(base_scope.instance_variable_defined?(:@_friendly_id_globalize_translation_scope)).to be(false)

        filter_ids = [en_only.id, es_active.id, es_historic.id, es_migrated.id]
        chained_scopes = [
          base_scope.where(id: filter_ids),
          base_scope.merge(Spree::Product.where(id: filter_ids)),
          Spree::Product.where(id: filter_ids).merge(base_scope)
        ]

        chained_scopes.each do |scoped|
          expect(scoped.exists_by_friendly_id?("english-jacket")).to be(false)
          expect(scoped.exists_by_friendly_id?("english-coat")).to be(false)
          expect(scoped.exists_by_friendly_id?("chaqueta-roja")).to be(true)
          expect(scoped.exists_by_friendly_id?("abrigo-viejo")).to be(true)
          expect(scoped.exists_by_friendly_id?("chaqueta-migrada")).to be(true)
        end

        # Normal friendly lookups still resolve via fallbacks
        expect(Spree::Product.friendly.exists_by_friendly_id?("english-jacket")).to be(true)
        expect(Spree::Product.friendly.exists_by_friendly_id?("english-coat")).to be(true)
      end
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

    it "never pollutes friendly_id_slugs with fallback slugs when a translation has a blank slug" do
      klass = stub_const("TestBlankSlugHistoryItem", Class.new(ActiveRecord::Base))
      ActiveRecord::Base.connection.create_table(:test_blank_slug_history_items, force: true)
      ActiveRecord::Base.connection.create_table(:test_blank_slug_history_item_translations, force: true) do |t|
        t.integer :test_blank_slug_history_item_id, null: false
        t.string :locale, null: false
        t.string :title
        t.string :slug
        t.timestamps null: false
      end

      begin
        klass.class_eval do
          self.table_name = "test_blank_slug_history_items"
          translates :title, :slug, fallbacks_for_empty_translations: true
          extend FriendlyId

          friendly_id :title, use: [:history, :globalize]
        end

        item = I18n.with_locale(:en) { klass.create!(title: "English Only") }
        item.translations.create!(locale: "fr", title: nil, slug: nil)
        item.save!

        expect(FriendlyId::Slug.where(sluggable: item, locale: "en").pluck(:slug)).to eq(["english-only"])
        expect(FriendlyId::Slug.where(sluggable: item, locale: "fr")).to be_empty
      ensure
        FriendlyId::Slug.where(sluggable_type: "TestBlankSlugHistoryItem").delete_all
        ActiveRecord::Base.connection.drop_table(:test_blank_slug_history_item_translations, if_exists: true)
        ActiveRecord::Base.connection.drop_table(:test_blank_slug_history_items, if_exists: true)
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

  describe "module combinations and ordering" do
    before do
      Globalize.fallbacks = {en: [:en, :es], es: [:es, :en]}
      ActiveRecord::Base.connection.create_table(:test_combo_records, force: true) do |t|
        t.integer :tenant_id
      end
      ActiveRecord::Base.connection.create_table(:test_combo_record_translations, force: true) do |t|
        t.integer :test_combo_record_id, null: false
        t.string :locale, null: false
        t.string :title
        t.string :slug
        t.string :permalink
        t.timestamps null: false
      end
    end

    after do
      FriendlyId::Slug.where(
        sluggable_type: %w[
          TestReverseOrderRecord
          TestCustomColumnHistoryRecord
          TestFindersHistoryRecord
          TestScopedHistoryRecord
        ]
      ).delete_all
      ActiveRecord::Base.connection.drop_table(:test_combo_record_translations, if_exists: true)
      ActiveRecord::Base.connection.drop_table(:test_combo_records, if_exists: true)
    end

    it "supports use: [:globalize, :history] in reverse order and preserves finder_methods on re-invocation" do
      klass = stub_const("TestReverseOrderRecord", Class.new(ActiveRecord::Base))
      klass.class_eval do
        self.table_name = "test_combo_records"
        translates :title, :slug,
          table_name: "test_combo_record_translations",
          foreign_key: :test_combo_record_id,
          fallbacks_for_empty_translations: true

        extend FriendlyId

        friendly_id :title, use: [:globalize, :history]
      end

      expect(klass.friendly_id_config.finder_methods).to eq(FriendlyId::Globalize::History::FinderMethods)

      # Re-invoking friendly_id with :history must NOT clobber Globalize::History::FinderMethods
      klass.friendly_id :title, use: [:globalize, :history]
      expect(klass.friendly_id_config.finder_methods).to eq(FriendlyId::Globalize::History::FinderMethods)

      first = I18n.with_locale(:en) { klass.create!(title: "Alpha") }
      I18n.with_locale(:es) { first.update!(title: "Alfa") }
      I18n.with_locale(:es) { first.update!(title: "Alfa Dos", slug: nil) }

      I18n.with_locale(:es) do
        expect(klass.friendly.find("alfa")).to eq(first)
        expect(klass.friendly.find("alfa-dos")).to eq(first)
      end

      second = I18n.with_locale(:en) { klass.create!(title: "Beta") }
      second.update!(title: "Alpha", slug: nil)
      expect(second.slug).to start_with("alpha-")
      expect(second.slug).not_to eq("alpha")
    end

    it "supports use: [:history, :globalize] with custom slug_column: :permalink" do
      klass = stub_const("TestCustomColumnHistoryRecord", Class.new(ActiveRecord::Base))
      klass.class_eval do
        self.table_name = "test_combo_records"
        translates :title, :permalink,
          table_name: "test_combo_record_translations",
          foreign_key: :test_combo_record_id,
          fallbacks_for_empty_translations: true

        extend FriendlyId

        friendly_id :title, use: [:history, :globalize], slug_column: :permalink
      end

      record = I18n.with_locale(:en) { klass.create!(title: "Shoes") }
      I18n.with_locale(:es) { record.update!(title: "Zapatos") }
      I18n.with_locale(:es) { record.update!(title: "Calzado", permalink: nil) }

      expect(I18n.with_locale(:en) { record.permalink }).to eq("shoes")
      expect(I18n.with_locale(:es) { record.permalink }).to eq("calzado")

      I18n.with_locale(:es) do
        expect(klass.friendly.find("zapatos")).to eq(record)
        expect(klass.friendly.find("calzado")).to eq(record)
        expect(klass.friendly.find("shoes")).to eq(record)
      end
    end

    it "supports use: [:finders, :globalize, :history] for direct Model.find lookups" do
      klass = stub_const("TestFindersHistoryRecord", Class.new(ActiveRecord::Base))
      klass.class_eval do
        self.table_name = "test_combo_records"
        translates :title, :slug,
          table_name: "test_combo_record_translations",
          foreign_key: :test_combo_record_id,
          fallbacks_for_empty_translations: true

        extend FriendlyId

        friendly_id :title, use: [:finders, :globalize, :history]
      end

      record = I18n.with_locale(:en) { klass.create!(title: "Direct Find") }
      I18n.with_locale(:en) { record.update!(title: "Direct Find V2", slug: nil) }

      I18n.with_locale(:es) do
        expect(klass.find("direct-find")).to eq(record)
        expect(klass.find("direct-find-v2")).to eq(record)

        candidate = klass.create!(title: "Otro")
        scope = candidate.send(:scope_for_slug_generator)
        expect(scope.where(id: record.id).exists_by_friendly_id?("direct-find-v2")).to be(false)
        expect(klass.where(id: record.id).merge(scope).exists_by_friendly_id?("direct-find-v2")).to be(false)
      end
    end

    it "supports use: [:scoped, :history, :globalize] per scope and locale" do
      klass = stub_const("TestScopedHistoryRecord", Class.new(ActiveRecord::Base))
      klass.class_eval do
        self.table_name = "test_combo_records"
        translates :title, :slug,
          table_name: "test_combo_record_translations",
          foreign_key: :test_combo_record_id,
          fallbacks_for_empty_translations: true

        extend FriendlyId

        friendly_id :title, use: [:scoped, :history, :globalize], scope: :tenant_id
      end

      tenant_one = I18n.with_locale(:en) { klass.create!(tenant_id: 1, title: "Shared") }
      tenant_two = I18n.with_locale(:en) { klass.create!(tenant_id: 2, title: "Shared") }
      tenant_one_dup = I18n.with_locale(:en) { klass.create!(tenant_id: 1, title: "Shared") }

      expect(tenant_one.slug).to eq("shared")
      expect(tenant_two.slug).to eq("shared")
      expect(tenant_one_dup.slug).to start_with("shared-")
      expect(tenant_one_dup.slug).not_to eq("shared")
    end
  end
end
