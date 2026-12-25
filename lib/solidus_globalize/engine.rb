# frozen_string_literal: true

require "spree/core"
require "globalize"
require "friendly_id/globalize"

module SolidusGlobalize
  class Engine < Rails::Engine
    include SolidusSupport::EngineExtensions

    isolate_namespace ::Spree

    engine_name "solidus_globalize"

    initializer "solidus_globalize.environment", before: :load_config_initializers do
      SolidusGlobalize::Config = SolidusGlobalize::Configuration.new
    end

    initializer "solidus_globalize.permitted_attributes", before: :load_config_initializers do
      product_attributes = {
        translations_attributes: [
          :id,
          :locale,
          :name,
          :description,
          :meta_description,
          :meta_keywords,
          :meta_title,
          :slug
        ]
      }
      Spree::PermittedAttributes.product_attributes << product_attributes

      product_property_attributes = {
        translations_attributes: [
          :id,
          :locale,
          :value
        ]
      }
      Spree::PermittedAttributes.product_properties_attributes << product_property_attributes

      option_type_attributes = {
        translations_attributes: [
          :id,
          :locale,
          :name,
          :presentation
        ]
      }
      Spree::PermittedAttributes.option_type_attributes << option_type_attributes

      property_attributes = {
        translations_attributes: [
          :id,
          :locale,
          :name,
          :presentation
        ]
      }
      Spree::PermittedAttributes.property_attributes << property_attributes

      taxonomy_attributes = {
        translations_attributes: [
          :id,
          :locale,
          :name
        ]
      }
      Spree::PermittedAttributes.taxonomy_attributes << taxonomy_attributes

      taxon_attributes = {
        translations_attributes: [
          :id,
          :locale,
          :name,
          :description,
          :permalink,
          :meta_description,
          :meta_keywords,
          :meta_title
        ]
      }
      Spree::PermittedAttributes.taxon_attributes << taxon_attributes

      option_value_attributes = {
        translations_attributes: [
          :id,
          :locale,
          :name,
          :presentation
        ]
      }
      Spree::PermittedAttributes.option_value_attributes << option_value_attributes

      store_attributes = {
        translations_attributes: [
          :id,
          :locale,
          :name,
          :meta_description,
          :meta_keywords,
          :seo_title
        ]
      }
      Spree::PermittedAttributes.store_attributes << store_attributes
    end

    initializer "solidus_globalize.sync_taxon_permitted_attributes", after: :load_config_initializers do
      taxon_fields = Array(SolidusGlobalize::Config.translatable_fields["Spree::Taxon"]).map(&:to_sym)
      next unless taxon_fields.include?(:slug)

      unless ::Spree::PermittedAttributes.taxon_attributes.include?(:slug)
        ::Spree::PermittedAttributes.taxon_attributes << :slug
      end

      taxon_translations_entry = ::Spree::PermittedAttributes.taxon_attributes.find do |attr|
        attr.is_a?(Hash) && attr.key?(:translations_attributes)
      end
      if taxon_translations_entry && !taxon_translations_entry[:translations_attributes].include?(:slug)
        taxon_translations_entry[:translations_attributes] << :slug
      end
    end

    # use rspec for tests
    config.generators do |g|
      g.test_framework :rspec
    end
  end
end
