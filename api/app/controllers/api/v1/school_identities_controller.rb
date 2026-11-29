module Api
  module V1
    class SchoolIdentitiesController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!

      # Admins may preview the brand resolved from their own session. This
      # endpoint takes no school selector and shows only brand fields and the
      # recipient-visible From line. The platform owner API handles school edits.
      def show
        brand = current_school_brand
        frontend_origin = FrontendUrlResolver.resolve
        render json: {
          school_identity: {
            name: brand.name,
            product_name: brand.product_name,
            abbreviation: brand.abbreviation,
            short_name: brand.short_name,
            support_email: brand.support_email,
            email_sender: brand.email_sender,
            sender_display_name: brand.sender_display_name,
            time_zone: brand.time_zone,
            time_zone_label: brand.time_zone_label,
            site_url: brand.site_url,
            app_url: (frontend_origin if current_school_context) || SchoolBrand.current.app_url,
            frontend_origin: frontend_origin,
            source: brand.source,
            school_id: brand.school_id,
            slug: brand.slug,
            logo_url: brand.logo_url,
            accent_color: brand.accent_color,
            platform_name: brand.platform_name
          }
        }
      end

      private

      def school_selector = nil
    end
  end
end
