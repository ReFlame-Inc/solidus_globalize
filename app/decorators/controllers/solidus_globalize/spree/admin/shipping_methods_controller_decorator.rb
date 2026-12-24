# frozen_string_literal: true

module SolidusGlobalize
  module Spree
    module Admin
      module ShippingMethodsControllerDecorator
        private

        def permitted_resource_params
          if params.dig(:shipping_method, :translations_attributes).present?
            fields = ::SolidusGlobalize::Config.translatable_fields["Spree::ShippingMethod"]
            shipping_method_params = params.require(:shipping_method)
            translations_only = shipping_method_params.permit(translations_attributes: [:id, :locale, *fields])
            return translations_only if (shipping_method_params.keys - ["translations_attributes"]).empty?

            super.merge(translations_only)
          else
            super
          end
        end

        def set_shipping_category
          super unless params["shipping_method"][:translations_attributes]
        end

        def set_zones
          super unless params["shipping_method"][:translations_attributes]
        end

        ::Spree::Admin::ShippingMethodsController.prepend self
      end
    end
  end
end
