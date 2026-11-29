module Api
  module V1
    class SchoolIdentitiesController < ApplicationController
      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!

      # The brand this admin's session resolves to (SchoolBranding), so a
      # school's staff preview their own school and CSG staff see deployment values.
      def show
        brand = SchoolBranding.for(current_user)
        render json: {
          school_identity: {
            name: brand.name,
            product_name: brand.product_name,
            abbreviation: brand.abbreviation,
            short_name: brand.short_name,
            support_email: brand.support_email,
            email_sender: brand.email_sender,
            sender_name_override: brand.sender_name,
            sender_display_name: brand.sender_display_name,
            time_zone: brand.time_zone,
            time_zone_label: brand.time_zone_label,
            site_url: brand.site_url,
            app_url: SchoolBrand.current.app_url,
            frontend_origin: FrontendUrlResolver.resolve,
            source: brand.source,
            school_id: brand.school_id,
            slug: brand.slug,
            logo_url: brand.logo_url,
            accent_color: brand.accent_color,
            platform_name: brand.platform_name
          }
        }
      end
    end
  end
end
