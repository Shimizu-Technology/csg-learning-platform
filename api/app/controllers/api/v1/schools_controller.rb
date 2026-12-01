module Api
  module V1
    # Platform owners view and edit school brands. Activation uses the configured
    # account grant. CSG's brand stays on the deployment settings and is read-only here.
    class SchoolsController < ApplicationController
      rescue_from SchoolDirectory::ObserverRoleConflict do |error|
        render json: { error: error.message, code: "observer_role_conflict" }, status: :unprocessable_entity
      end

      self.school_access = :account

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_platform_owner!

      def index
        render json: { schools: School.order(:id).map { |school| school_json(school) } }
      end

      def show
        school = School.find_by(id: params[:id])
        return render json: { error: "School not found" }, status: :not_found unless school

        render json: { school: school_json(school) }
      end

      def observer_invitations
        raise SchoolContext::Denied unless SchoolContext.enabled?

        school = School.where(slug: SchoolContext.active_slugs).find(params[:id])
        email = params[:email].to_s.strip.downcase
        return render json: { errors: [ "Email is required" ] }, status: :unprocessable_entity if email.blank?

        membership = SchoolDirectory.new(nil, school: school, platform_owner: current_user).invite(email: email, role: :observer)
        SchoolInvitationDispatch.new(membership: membership, invited_by: current_user).call if membership.pending?
        render json: { message: "School invitation request received" }, status: :accepted
      rescue SchoolDirectory::RoleConflict => error
        render json: { error: error.message, code: "school_membership_role_conflict" }, status: :conflict
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      def update
        school = School.find_by(id: params[:id])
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

      def require_platform_owner!
        return super if SchoolContext.enabled?

        return if performed?

        render_forbidden("Platform owner access required") unless PlatformOwner.owner?(current_user)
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
          suppressed_email_count: SchoolMailDelivery.suppressed.where(school_id: school.id).distinct.count(:recipient_digest),
          brand: brand.as_json,
          sender_display_name: brand.sender_display_name,
          # For the editor's From preview; CSG shows its configured deployment mailbox.
          sender_mailbox: brand.deployment? ? SchoolBranding.mailbox(SchoolBrand.configured_sender) : SchoolBranding::SCHOOL_FROM_MAILBOX
        }
      end
    end
  end
end
