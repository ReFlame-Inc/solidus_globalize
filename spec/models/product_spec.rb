# frozen_string_literal: true

module Spree
  RSpec.describe Product, type: :model do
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

    let(:product) { create(:product) }
    let(:taxon) { create(:taxon) }

    # Regression test for #309
    it "duplicates translations" do
      original_count = product.translations.count
      new_product = product.duplicate
      expect(new_product.translations).not_to be_blank
      expect(product.translations.count).to eq original_count
    end

    # Regression test for #433
    it "allow saving a product with taxons" do
      product.taxons << taxon
      expect(product.taxons).to include(taxon)
    end

    it "handle translation in ransack" do
      result = described_class.ransack(name_cont: product.name[0..2]).result
      expect(result.first).to eq product

      result = described_class.search(name_cont: product.name[0..2]).result
      expect(result.first).to eq product
    end

    # Regression tests for #466
    describe ".like_any" do
      context "allow searching products through their translations" do
        before do
          I18n.locale = :"zh-CN"
        end

        it "with name" do
          product.translations.create locale: "zh-CN",
            name: "创意马克杯",
            description: "<p>一流工程师设计制造手工艺品</p>",
            meta_description: "顶尖工艺设计",
            meta_keywords: "工艺品"

          expect(described_class.like_any([:name], ["创意"])).to include(product)
        end

        it "with name or description" do
          product.translations.create locale: "zh-CN",
            name: "创意马克杯",
            description: "<p>一流工程师设计制造手工艺品</p>",
            meta_description: "顶尖工艺设计",
            meta_keywords: "工艺品"

          expect(described_class.like_any([:name, :description], ["手工艺品"])).to include(product)
        end
      end

      context "when falling back to the default locale" do
        it "returns products that only have a default-locale translation" do
          fallback_product = I18n.with_locale(:en) { create(:product, name: "Fallback Ceramic Mug") }

          I18n.with_locale(:de) do
            expect(described_class.like_any([:name], ["Fallback"])).to include(fallback_product)
          end
        end

        it "does not return duplicate products when both current and default locales match" do
          bilingual_product = I18n.with_locale(:en) { create(:product, name: "Alpine Mug") }
          bilingual_product.translations.create!(locale: "de", name: "Alpine Tasse")

          I18n.with_locale(:de) do
            results = described_class.like_any([:name], ["Alpine"])
            expect(results.to_a).to eq([bilingual_product])
            expect(results.count).to eq(1)
          end
        end

        it "does not return duplicate products when chained with ascend_by_name or descend_by_name under configured fallbacks" do
          SolidusGlobalize::Config.supported_locales = [:en, :de]
          SolidusGlobalize::Fallbacks.config!

          bilingual_product = I18n.with_locale(:en) { create(:product, name: "Classic Mug") }
          bilingual_product.translations.create!(locale: "de", name: "Classic Tasse")
          fallback_product = I18n.with_locale(:en) { create(:product, name: "Classic Alpha") }

          I18n.with_locale(:de) do
            asc_results = described_class.like_any([:name], ["Classic"]).ascend_by_name
            desc_results = described_class.like_any([:name], ["Classic"]).descend_by_name

            expect(asc_results.map(&:id)).to eq([fallback_product.id, bilingual_product.id])
            expect(desc_results.map(&:id)).to eq([bilingual_product.id, fallback_product.id])
            expect(asc_results.count).to eq(2)
            expect(desc_results.count).to eq(2)
          end
        end

        it "includes the localized sort expression in SELECT projection when DISTINCT is applied (Solidus Search::Base PostgreSQL compatibility)" do
          SolidusGlobalize::Config.supported_locales = [:en, :de]
          SolidusGlobalize::Fallbacks.config!

          bilingual_product = I18n.with_locale(:en) { create(:product, name: "Classic Mug", available_on: 1.day.ago) }
          bilingual_product.translations.create!(locale: "de", name: "Classic Tasse")
          fallback_product = I18n.with_locale(:en) { create(:product, name: "Classic Alpha", available_on: 1.day.ago) }

          I18n.with_locale(:de) do
            search_rel = Spree::Core::Search::Base.new(keywords: "Classic").retrieve_products
            asc_rel = search_rel.ascend_by_name
            desc_rel = search_rel.descend_by_name
            post_distinct_rel = described_class.like_any([:name], ["Classic"]).ascend_by_name.distinct

            quoted_products_table = Regexp.escape(described_class.connection.quote_table_name(described_class.table_name))
            [asc_rel, desc_rel, post_distinct_rel].each do |rel|
              sql = rel.to_sql
              expect(sql).to include("SELECT DISTINCT")
              select_clause = sql[/SELECT DISTINCT (.*?) FROM #{quoted_products_table}/m, 1]
              order_expr = sql[/ORDER BY (.*?) (?:ASC|DESC)/m, 1]
              expect(order_expr).to be_present
              expect(select_clause).to include(order_expr)
            end

            expect(asc_rel.map(&:id)).to eq([fallback_product.id, bilingual_product.id])
            expect(desc_rel.map(&:id)).to eq([bilingual_product.id, fallback_product.id])
            expect(post_distinct_rel.map(&:id)).to eq([fallback_product.id, bilingual_product.id])
            expect(asc_rel.count).to eq(2)
            expect(desc_rel.count).to eq(2)
            expect(asc_rel.total_count).to eq(2)
          end
        end

        it "does not return duplicate products when chained with non-translated ordering under configured fallbacks" do
          SolidusGlobalize::Config.supported_locales = [:en, :de]
          SolidusGlobalize::Fallbacks.config!

          bilingual_product = I18n.with_locale(:en) { create(:product, name: "Classic Mug") }
          bilingual_product.translations.create!(locale: "de", name: "Classic Tasse")

          I18n.with_locale(:de) do
            results = described_class.like_any([:name], ["Classic"]).ascend_by_updated_at
            expect(results.map(&:id)).to eq([bilingual_product.id])
            expect(results.count).to eq(1)
          end
        end

        it "does not match translations in unrelated locales" do
          french_product = I18n.with_locale(:en) { create(:product, name: "Standard Mug") }
          french_product.translations.create!(locale: "fr", name: "Tasse Parisienne")

          I18n.with_locale(:de) do
            expect(described_class.like_any([:name], ["Parisienne"])).not_to include(french_product)
          end
        end

        it "restricts translation search strictly to I18n.locale and I18n.default_locale" do
          localized_product = I18n.with_locale(:en) { create(:product, name: "Plain Mug") }
          localized_product.translations.create!(locale: "de", name: "Keramikbecher")

          I18n.with_locale(:es) do
            Globalize.with_locale(:de) do
              expect(described_class.like_any([:name], ["Keramikbecher"])).not_to include(localized_product)
              expect(described_class.like_any([:name], ["Plain"])).to include(localized_product)
            end
          end
        end
      end
    end

    context "when soft-deleting" do
      subject(:soft_deleting) do
        product.discard
        product.reload
      end

      it "keeps the core discard callbacks" do
        expect(product.variants_including_master.kept.size).to eq 1
        expect(product.variants_including_master.with_discarded.size).to eq 1

        soft_deleting

        expect(product.variants_including_master.kept.size).to eq 0
        expect(product.variants_including_master.with_discarded.size).to eq 1
      end

      it "keeps the translation on deletion" do
        soft_deleting
        expect(product.translations).not_to be_empty
      end

      it "changes the slug on the translation to allow reuse of original slug" do
        expect do
          soft_deleting
        end.to change(product, :slug)
      end
    end
  end
end
