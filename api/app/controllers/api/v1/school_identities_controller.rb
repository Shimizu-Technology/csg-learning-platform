module Api
  module V1
    class SchoolIdentitiesController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!

      def show
        if current_school_context
          context = current_school_context
          identity = current_school_brand
          frontend_origin = FrontendUrlResolver.resolve
          return render json: { school_identity: identity.slice(:name, :product_name, :abbreviation, :short_name, :support_email,
            :email_sender, :time_zone, :time_zone_label, :site_url).merge(
            school_id: context.school_id, slug: context.school_slug,
            sender_name_override: identity[:sender_name], app_url: frontend_origin || SchoolBrand.current.app_url,
            frontend_origin: frontend_origin
          ) }
        end

        brand = SchoolBrand.current
        render json: {
          school_identity: {
            name: brand.name,
            product_name: brand.product_name,
            abbreviation: brand.abbreviation,
            short_name: brand.short_name,
            support_email: brand.support_email,
            email_sender: SchoolBrand.email_sender,
            sender_name_override: brand.sender_name,
            time_zone: Rails.application.config.x.school.time_zone,
            time_zone_label: Rails.application.config.x.school.time_zone_label,
            site_url: brand.site_url,
            app_url: brand.app_url,
            frontend_origin: FrontendUrlResolver.resolve
          }
        }
      end
    end
  end
end
