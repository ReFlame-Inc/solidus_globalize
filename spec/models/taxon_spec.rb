# frozen_string_literal: true

module Spree
  RSpec.describe Taxon, type: :model do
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

    describe ".ransack" do
      let!(:taxon) { create(:taxon, name: "find-me") }
      let!(:other_taxon) { create(:taxon, name: "no-thanks") }

      it "handles translation" do
        result = described_class.ransack(name_cont: taxon.name[0..2]).result
        expect(result.to_a).to eq [taxon]

        result = described_class.search(name_cont: taxon.name[0..2]).result
        expect(result.to_a).to eq [taxon]
      end
    end

    describe "multi-locale permalinks" do
      before do
        SolidusGlobalize::Config.supported_locales = [:en, :es, :fr, :de, :it]
        SolidusGlobalize::Fallbacks.config!
      end

      it "generates hierarchical localized permalinks with transliteration across en, es, fr, de without fallback pollution" do
        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Categories") }
        root = taxonomy.root
        I18n.with_locale(:es) { root.update!(name: "Categorías") }
        I18n.with_locale(:fr) { root.update!(name: "Catégories") }
        I18n.with_locale(:de) { root.update!(name: "Kategorien") }

        taxon = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Shirts & Tops") }
        I18n.with_locale(:es) { taxon.update!(name: "Niños y Baño") }
        I18n.with_locale(:fr) { taxon.update!(name: "Vêtements d'Été & Cœur") }
        Globalize.with_locale(:de) { taxon.update!(name: "Bücher & Größe") }

        taxon.reload

        expect(I18n.with_locale(:en) { taxon.permalink }).to eq("categories/shirts-tops")
        expect(I18n.with_locale(:es) { taxon.permalink }).to eq("categorias/ninos-y-bano")
        expect(I18n.with_locale(:fr) { taxon.permalink }).to eq("categories/vetements-d-ete-coeur")
        expect(I18n.with_locale(:de) { taxon.permalink }).to eq("kategorien/bucher-grosse")

        expect(I18n.with_locale(:es) { taxon.permalink_part }).to eq("ninos-y-bano")
        expect(I18n.with_locale(:de) { taxon.permalink_part }).to eq("bucher-grosse")

        # Updating a non-translated field in an untouched locale must not fabricate translations
        I18n.with_locale(:it) { taxon.update!(updated_at: 1.minute.from_now) }
        taxon.reload
        expect(taxon.translations.pluck(:locale)).to contain_exactly("en", "es", "fr", "de")
      end

      it "supports explicit permalink_part= and preserves explicit permalink updates while regenerating on name change" do
        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Categories") }
        root = taxonomy.root
        I18n.with_locale(:es) { root.update!(name: "Categorías") }

        taxon = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Shoes") }
        I18n.with_locale(:es) { taxon.update!(name: "Zapatos") }

        # Explicit permalink_part= in :es
        I18n.with_locale(:es) do
          taxon.permalink_part = "calzado-especial"
          taxon.save!
        end
        taxon.reload
        expect(I18n.with_locale(:es) { taxon.permalink }).to eq("categorias/calzado-especial")
        expect(I18n.with_locale(:en) { taxon.permalink }).to eq("categories/shoes")

        # Updating both name and explicit permalink preserves explicit tail
        I18n.with_locale(:es) { taxon.update!(name: "Botas", permalink: "categorias/botas-oferta") }
        taxon.reload
        expect(I18n.with_locale(:es) { taxon.permalink }).to eq("categorias/botas-oferta")

        # Renaming without changing permalink regenerates tail from new name
        I18n.with_locale(:es) { taxon.update!(name: "Sandalias de Verano") }
        taxon.reload
        expect(I18n.with_locale(:es) { taxon.permalink }).to eq("categorias/sandalias-de-verano")
        expect(I18n.with_locale(:en) { taxon.permalink }).to eq("categories/shoes")
      end

      it "generates localized permalinks via translations_attributes without fabricating blank locales" do
        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Categories") }
        root = taxonomy.root
        root.update!(
          translations_attributes: [
            {locale: "es", name: "Categorías"},
            {locale: "de", name: "Kategorien"}
          ]
        )

        taxon = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Books") }
        taxon.update!(
          translations_attributes: [
            {locale: "es", name: "Libros de Diseño", permalink: ""},
            {locale: "de", name: "Bücher & Straße", permalink: ""},
            {locale: "fr", name: "", permalink: ""}
          ]
        )
        taxon.reload

        expect(I18n.with_locale(:en) { taxon.permalink }).to eq("categories/books")
        expect(I18n.with_locale(:es) { taxon.permalink }).to eq("categorias/libros-de-diseno")
        expect(I18n.with_locale(:de) { taxon.permalink }).to eq("kategorien/bucher-strasse")
        expect(taxon.translation_for(:fr, false)&.permalink).to be_blank
      end

      it "falls back to parent default-locale permalink when parent is untranslated and cascades once parent is translated" do
        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Categories") }
        root = taxonomy.root
        shirts = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Shirts") }
        hats = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Hats") }

        # Parent only has :en, so translating child to :es falls back to parent's :en permalink prefix
        I18n.with_locale(:es) { shirts.update!(name: "Camisas") }
        shirts.reload
        expect(I18n.with_locale(:es) { shirts.permalink }).to eq("categories/camisas")
        expect(I18n.with_locale(:en) { shirts.permalink }).to eq("categories/shirts")

        # Translating parent to :es cascades to translated children, leaves :en untouched, and skips untranslated siblings
        I18n.with_locale(:es) { root.update!(name: "Categorías") }
        shirts.reload
        hats.reload

        expect(I18n.with_locale(:es) { root.permalink }).to eq("categorias")
        expect(I18n.with_locale(:es) { shirts.permalink }).to eq("categorias/camisas")
        expect(I18n.with_locale(:en) { shirts.permalink }).to eq("categories/shirts")
        expect(FriendlyId::Slug.where(sluggable: shirts, locale: "es").pluck(:slug))
          .to contain_exactly("categories/camisas", "categorias/camisas")

        expect(hats.translation_for(:es, false)).to be_nil
        expect(I18n.with_locale(:en) { hats.permalink }).to eq("categories/hats")
      end

      it "cascades default-locale parent rename to child and grandchild locales that rely on parent fallback" do
        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Books") }
        root = taxonomy.root
        I18n.with_locale(:fr) { root.update!(name: "Livres") }

        kids = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Kids") }
        I18n.with_locale(:es) { kids.update!(name: "Niños") }
        I18n.with_locale(:fr) { kids.update!(name: "Enfants") }

        stories = I18n.with_locale(:es) { create(:taxon, taxonomy: taxonomy, parent: kids, name: "Cuentos") }
        untranslated_sibling = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Fiction") }

        [kids, stories].each(&:reload)
        expect(I18n.with_locale(:es) { kids.permalink }).to eq("books/ninos")
        expect(I18n.with_locale(:fr) { kids.permalink }).to eq("livres/enfants")
        expect(I18n.with_locale(:es) { stories.permalink }).to eq("books/ninos/cuentos")

        # Rename parent in :en; :es child/grandchild falling back to :en must update while :fr stays on "livres"
        I18n.with_locale(:en) { root.update!(name: "New Books") }

        [root, kids, stories, untranslated_sibling].each(&:reload)

        expect(I18n.with_locale(:en) { root.permalink }).to eq("new-books")
        expect(I18n.with_locale(:en) { kids.permalink }).to eq("new-books/kids")
        expect(I18n.with_locale(:es) { kids.permalink }).to eq("new-books/ninos")
        expect(I18n.with_locale(:fr) { kids.permalink }).to eq("livres/enfants")
        expect(I18n.with_locale(:es) { stories.permalink }).to eq("new-books/ninos/cuentos")
        expect(FriendlyId::Slug.where(sluggable: kids, locale: "es").pluck(:slug))
          .to contain_exactly("books/ninos", "new-books/ninos")

        expect(untranslated_sibling.translation_for(:es, false)).to be_nil
        expect(I18n.with_locale(:en) { untranslated_sibling.permalink }).to eq("new-books/fiction")
      end

      it "uses fresh parent permalinks from the database when updating a child with a stale cached parent" do
        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Store") }
        root = taxonomy.root
        I18n.with_locale(:es) { root.update!(name: "Tienda") }

        child = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Art") }
        I18n.with_locale(:es) { child.update!(name: "Arte") }

        # Load child and prime its cached parent association and parent translations in memory
        loaded_child = Spree::Taxon.find(child.id)
        expect(I18n.with_locale(:es) { loaded_child.parent.permalink }).to eq("tienda")

        # Update parent via a separate instance in the database
        I18n.with_locale(:es) { Spree::Taxon.find(root.id).update!(name: "Nuevo") }
        expect(I18n.with_locale(:es) { Spree::Taxon.find(child.id).permalink }).to eq("nuevo/arte")

        # Updating the already-loaded child must NOT overwrite the prefix with stale "tienda"
        I18n.with_locale(:es) { loaded_child.update!(name: "Nuevo Arte") }
        loaded_child.reload

        expect(I18n.with_locale(:es) { loaded_child.permalink }).to eq("nuevo/nuevo-arte")
      end

      it "falls back through Globalize.fallbacks when parent has neither target nor default locale permalink" do
        Globalize.fallbacks = {de: [:de, :fr, :en], fr: [:fr, :en], en: [:en, :fr]}

        taxonomy = I18n.with_locale(:fr) { create(:taxonomy, name: "Maison") }
        root = taxonomy.root
        child = I18n.with_locale(:de) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Möbel") }
        child.reload

        expect(I18n.with_locale(:fr) { root.permalink }).to eq("maison")
        expect(I18n.with_locale(:de) { child.permalink }).to eq("maison/mobel")
      end

      it "cascades parent rename in :de recursively to children and grandchildren while preserving custom tails and history" do
        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Categories") }
        root = taxonomy.root
        I18n.with_locale(:de) { root.update!(name: "Kategorien") }

        clothing = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Clothing") }
        I18n.with_locale(:de) { clothing.update!(name: "Bekleidung", permalink: "kategorien/mode-bekleidung") }

        shirts = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: clothing, name: "Shirts") }
        I18n.with_locale(:de) { shirts.update!(name: "Hemden") }

        untranslated_child = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Accessories") }
        untranslated_grandchild = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: clothing, name: "Ties") }

        # Rename root in :de
        I18n.with_locale(:de) { root.update!(name: "Abteilungen") }

        [root, clothing, shirts, untranslated_child, untranslated_grandchild].each(&:reload)

        expect(I18n.with_locale(:de) { root.permalink }).to eq("abteilungen")
        expect(I18n.with_locale(:de) { clothing.permalink }).to eq("abteilungen/mode-bekleidung")
        expect(I18n.with_locale(:de) { shirts.permalink }).to eq("abteilungen/mode-bekleidung/hemden")

        # :en permalinks remain untouched
        expect(I18n.with_locale(:en) { root.permalink }).to eq("categories")
        expect(I18n.with_locale(:en) { clothing.permalink }).to eq("categories/clothing")
        expect(I18n.with_locale(:en) { shirts.permalink }).to eq("categories/clothing/shirts")

        # Untranslated descendants do NOT get fabricated :de translations
        expect(untranslated_child.translation_for(:de, false)).to be_nil
        expect(untranslated_grandchild.translation_for(:de, false)).to be_nil

        # Old and new permalinks are preserved in friendly_id_slugs with exact locale "de"
        expect(FriendlyId::Slug.where(sluggable: root, locale: "de").pluck(:slug))
          .to contain_exactly("kategorien", "abteilungen")
        expect(FriendlyId::Slug.where(sluggable: clothing, locale: "de").pluck(:slug))
          .to contain_exactly("kategorien/mode-bekleidung", "abteilungen/mode-bekleidung")
        expect(FriendlyId::Slug.where(sluggable: shirts, locale: "de").pluck(:slug))
          .to contain_exactly("kategorien/mode-bekleidung/hemden", "abteilungen/mode-bekleidung/hemden")
      end

      it "cascades parent rename via translations_attributes even after priming translation_caches" do
        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Categories") }
        root = taxonomy.root
        I18n.with_locale(:es) { root.update!(name: "Categorías") }

        clothing = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Clothing") }
        I18n.with_locale(:es) { clothing.update!(name: "Ropa") }

        shirts = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: clothing, name: "Shirts") }
        I18n.with_locale(:es) { shirts.update!(name: "Camisas") }

        root.reload
        expect(I18n.with_locale(:es) { root.name }).to eq("Categorías")
        es_translation = root.translations.find_by!(locale: "es")

        root.update!(
          translations_attributes: [
            {id: es_translation.id, locale: "es", name: "Departamentos", permalink: "categorias"}
          ]
        )

        [root, clothing, shirts].each(&:reload)

        expect(I18n.with_locale(:es) { root.permalink }).to eq("departamentos")
        expect(I18n.with_locale(:es) { clothing.permalink }).to eq("departamentos/ropa")
        expect(I18n.with_locale(:es) { shirts.permalink }).to eq("departamentos/ropa/camisas")
        expect(I18n.with_locale(:en) { shirts.permalink }).to eq("categories/clothing/shirts")

        expect(FriendlyId::Slug.where(sluggable: shirts, locale: "es").pluck(:slug))
          .to contain_exactly("categorias/ropa/camisas", "departamentos/ropa/camisas")
      end

      it "uses target locale I18n transliteration rules when updating via translations_attributes" do
        previous_backend = I18n.backend
        custom_backend = I18n::Backend::Simple.new
        custom_backend.store_translations(:de, i18n: {transliterate: {rule: {"ü" => "ue", "ö" => "oe", "ä" => "ae", "ß" => "ss"}}})
        I18n.backend = I18n::Backend::Chain.new(custom_backend, previous_backend)

        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Categories") }
        root = taxonomy.root
        root.update!(translations_attributes: [{locale: "de", name: "Kategorien"}])

        taxon = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Books") }
        I18n.with_locale(:en) do
          taxon.update!(translations_attributes: [{locale: "de", name: "Bücher & Größe"}])
        end
        taxon.reload

        expect(I18n.with_locale(:de) { taxon.permalink }).to eq("kategorien/buecher-groesse")
      ensure
        I18n.backend = previous_backend
      end
    end

    describe ".friendly" do
      before do
        SolidusGlobalize::Config.supported_locales = [:en, :es, :fr, :de, :"pt-BR"]
        SolidusGlobalize::Fallbacks.config!
      end

      it "resolves exact localized permalinks, falls back via Globalize.fallbacks, and finds historic BCP-47 permalinks" do
        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Categories") }
        root = taxonomy.root
        I18n.with_locale(:es) { root.update!(name: "Categorías") }
        I18n.with_locale(:"pt-BR") { root.update!(name: "Categorias") }

        taxon = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Shoes") }
        I18n.with_locale(:es) { taxon.update!(name: "Zapatos") }
        I18n.with_locale(:"pt-BR") { taxon.update!(name: "Calçados") }

        # Rename in pt-BR and cascade parent rename in es to populate localized history
        I18n.with_locale(:"pt-BR") { taxon.update!(name: "Tênis") }
        I18n.with_locale(:es) { root.update!(name: "Departamentos") }
        taxon.reload

        I18n.with_locale(:en) do
          expect(described_class.friendly.find("categories/shoes")).to eq(taxon)
        end

        I18n.with_locale(:es) do
          expect(described_class.friendly.find("departamentos/zapatos")).to eq(taxon)
          expect(described_class.friendly.find("categorias/zapatos")).to eq(taxon)
        end

        I18n.with_locale(:"pt-BR") do
          expect(described_class.friendly.find("categorias/tenis")).to eq(taxon)
          expect(described_class.friendly.find("categorias/calcados")).to eq(taxon)
          expect(FriendlyId::Slug.where(sluggable: taxon, locale: "pt-BR").pluck(:slug))
            .to contain_exactly("categorias/calcados", "categorias/tenis")
        end

        # Fallback from :de (untranslated) -> :en via Globalize.fallbacks
        I18n.with_locale(:de) do
          expect(described_class.friendly.find("categories/shoes")).to eq(taxon)
        end

        # Numeric ID lookup remains safe
        expect(described_class.friendly.find(taxon.id)).to eq(taxon)
      end

      it "returns true from friendly.exists? for migrated taxon translations without friendly_id_slugs rows" do
        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Catalog") }
        root = taxonomy.root
        I18n.with_locale(:es) { root.update!(name: "Catálogo") }

        migrated = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Jackets") }
        I18n.with_locale(:es) { migrated.update!(name: "Chaquetas") }

        # Simulate migrated translations with no friendly_id_slugs rows
        FriendlyId::Slug.where(sluggable: migrated).delete_all
        expect(FriendlyId::Slug.where(sluggable: migrated)).to be_empty

        I18n.with_locale(:en) do
          expect(described_class.friendly.exists?("catalog/jackets")).to be(true)
          expect(described_class.friendly.exists?("catalog/missing")).to be(false)
        end

        I18n.with_locale(:es) do
          expect(described_class.friendly.exists?("catalogo/chaquetas")).to be(true)
          expect(described_class.friendly.exists?("catalog/jackets")).to be(true)
          expect(described_class.friendly.exists?("catalogo/inexistente")).to be(false)
        end
      end

      it "disambiguates colliding active and historic taxon permalinks on update in non-default locales on AR 8.1" do
        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Categories") }
        root = taxonomy.root
        I18n.with_locale(:es) { root.update!(name: "Categorías") }
        I18n.with_locale(:de) { root.update!(name: "Kategorien") }

        first = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Shirts") }
        I18n.with_locale(:es) { first.update!(name: "Camisas") }
        I18n.with_locale(:de) { first.update!(name: "Hemden") }

        second = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Pants") }
        I18n.with_locale(:es) { second.update!(name: "Pantalones") }
        I18n.with_locale(:de) { second.update!(name: "Hosen") }

        # Verify AR 8.1 scope_for_slug_generator SQL joins friendly_id_slugs and filters by locale
        scope_sql = I18n.with_locale(:es) { second.send(:scope_for_slug_generator).to_sql }
        expect(scope_sql).to include("friendly_id_slugs")
        expect(scope_sql).to include("locale")

        # Updating existing taxon in :es to collide with first's active permalink disambiguates cleanly
        I18n.with_locale(:es) { second.update!(permalink: "categorias/camisas") }
        second.reload

        es_permalink = I18n.with_locale(:es) { second.permalink }
        expect(es_permalink).to start_with("categorias/camisas-")
        expect(es_permalink).not_to eq("categorias/camisas")
        I18n.with_locale(:es) do
          expect(described_class.friendly.find("categorias/camisas")).to eq(first)
          expect(described_class.friendly.find(es_permalink)).to eq(second)
        end

        # Rename first in :de so "kategorien/hemden" becomes historic; updating second to "Hemden" must disambiguate
        I18n.with_locale(:de) { first.update!(name: "Oberteile") }
        I18n.with_locale(:de) { second.update!(name: "Hemden") }
        second.reload

        de_permalink = I18n.with_locale(:de) { second.permalink }
        expect(de_permalink).to start_with("kategorien/hemden-")
        expect(de_permalink).not_to eq("kategorien/hemden")
        I18n.with_locale(:de) do
          expect(described_class.friendly.find("kategorien/hemden")).to eq(first)
          expect(described_class.friendly.find(de_permalink)).to eq(second)
        end

        # Reverting first back to its own historic :de permalink succeeds without appending a UUID
        I18n.with_locale(:de) { first.update!(permalink: "kategorien/hemden") }
        first.reload
        expect(I18n.with_locale(:de) { first.permalink }).to eq("kategorien/hemden")
      end

      it "cascades UUID-disambiguated parent permalink to translated children on root collision" do
        taxonomy_one = I18n.with_locale(:en) { create(:taxonomy, name: "Store One") }
        I18n.with_locale(:es) { taxonomy_one.root.update!(name: "Tienda") }

        taxonomy_two = I18n.with_locale(:en) { create(:taxonomy, name: "Store Two") }
        I18n.with_locale(:es) { taxonomy_two.root.update!(name: "Catalogo") }
        child = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy_two, parent: taxonomy_two.root, name: "Bags") }
        I18n.with_locale(:es) { child.update!(name: "Bolsas") }

        # Colliding taxonomy_two.root in :es with taxonomy_one.root disambiguates and cascades to child
        I18n.with_locale(:es) { taxonomy_two.root.update!(name: "Tienda!") }
        taxonomy_two.root.reload
        child.reload

        root_es = I18n.with_locale(:es) { taxonomy_two.root.permalink }
        expect(root_es).to start_with("tienda-")
        expect(root_es).not_to eq("tienda")
        expect(I18n.with_locale(:es) { child.permalink }).to eq("#{root_es}/bolsas")
        expect(I18n.with_locale(:en) { child.permalink }).to eq("store-two/bags")
      end

      it "cascades into existing child translations that have a raw name but nil permalink when parent is translated" do
        taxonomy = I18n.with_locale(:en) { create(:taxonomy, name: "Books") }
        root = taxonomy.root
        child = I18n.with_locale(:en) { create(:taxon, taxonomy: taxonomy, parent: root, name: "Kids") }

        child.translations.create!(locale: "es", name: "Niños", permalink: nil)
        expect(child.translations.find_by!(locale: "es").permalink).to be_nil

        I18n.with_locale(:es) { root.update!(name: "Libros") }
        child.reload

        expect(child.translations.find_by!(locale: "es").permalink).to eq("libros/ninos")
        expect(I18n.with_locale(:es) { described_class.friendly.find("libros/ninos") }).to eq(child)
        expect(I18n.with_locale(:en) { child.permalink }).to eq("books/kids")
      end
    end
  end
end
