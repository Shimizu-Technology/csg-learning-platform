module Api
  module V1
    # Staff view and edit of a school's brand (W3-A). Admins whose session
    # resolves to the deployment brand (CSG staff, who run the platform today)
    # see every school; an admin whose session resolves to one school sees only
    # that school. Memberships still grant no access: the gate is users.role.
    # CSG's brand stays on the deployment settings and is read-only here.
    class SchoolsController < ApplicationController
      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!

      def index
        render json: { schools: visible_schools.order(:id).map { |school| school_json(school) } }
      end

      def update
        school = visible_schools.find_by(id: params[:id])
        return render json: { error: "School not found" }, status: :not_found unless school
        if school.csg?
          return render json: { error: "#{school.name}'s brand comes from the deployment settings and can't be edited here." }, status: :unprocessable_entity
        end

        if school.update(brand_params)
          Rails.logger.info("[SchoolBrand] updated school_id=#{school.id} by user_id=#{current_user.id} fields=#{school.saved_changes.keys.excluding('updated_at').join(',')}")
          render json: { school: school_json(school) }
        else
          render json: { errors: school.errors.full_messages, field_errors: school.errors.to_hash(true) }, status: :unprocessable_entity
        end
      end

      private

      def visible_schools
        resolved = SchoolBranding.school_for(current_user)
        resolved && !resolved.csg? ? School.where(id: resolved.id) : School.all
      end

      def brand_params
        params.require(:school).permit(*School::BRAND_ATTRIBUTES)
      end

      def school_json(school)
        brand = SchoolBranding.for_school(school)
        {
          id: school.id,
          slug: school.slug,
          name: school.name,
          short_name: school.short_name,
          logo_url: school.logo_url,
          accent_color: school.accent_color,
          support_email: school.support_email,
          email_sender_name: school.email_sender_name,
          time_zone: school.time_zone,
          editable: !school.csg?,
          brand: brand.as_json,
          sender_display_name: brand.sender_display_name
        }
      end
    end
  end
end
