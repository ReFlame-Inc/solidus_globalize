# frozen_string_literal: true

module SolidusGlobalize
  module Spree
    module Admin
      module PromotionsControllerDecorator
        private

        def permitted_resource_params
          if params.dig(:promotion, :translations_attributes).present?
            fields = ::SolidusGlobalize::Config.translatable_fields["Spree::Promotion"]
            promotion_params = params.require(:promotion)
            translations_only = promotion_params.permit(translations_attributes: [:id, :locale, *fields])
            return translations_only if (promotion_params.keys - ["translations_attributes"]).empty?

            super.merge(translations_only)
          else
            super
          end
        end

        ::Spree::Admin::PromotionsController.prepend self if defined?(::Spree::Admin::PromotionsController)
      end
    end
  end
end
