module Api
  module V1
    class SessionsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      # GET /api/v1/session — read-only session bootstrap (used during maintenance so learners can keep reading)
      def show
        render_session_payload
      end

      # POST /api/v1/sessions — Clerk auth sync
      def create
        record_new_session! unless current_school_observer?
        render_session_payload
      end

      private

      def render_session_payload
        return render_scoped_session if SchoolContext.enabled?

        brand = current_school_brand

        render json: {
          school: { features: FeatureSwitches.for_client(FeatureSwitches.for), public_catalog_mode: current_school_setting.public_catalog_mode, name: brand.name, product_name: brand.product_name, support_email: brand.support_email, site_url: brand.site_url, time_zone: brand.time_zone, time_zone_label: brand.time_zone_label, brand: brand.as_json },
          user: user_json(current_user),
          enrollments: session_enrollments(current_user.enrollments)
        }
      end

      def school_invitation_token
        return nil unless action_name == "create"

        request.headers[SchoolInvitation::HEADER]
      end

      def render_scoped_session
        context = current_school_context
        raise SchoolContext::Denied unless context

        setting = current_school_setting
        features = FeatureSwitches.for_setting(setting)
        brand = current_school_brand
        render json: {
          school: brand.to_h.slice(:name, :product_name, :support_email, :site_url, :time_zone, :time_zone_label).merge(
            brand: brand.as_json,
            id: context.school_id, slug: context.school_slug, features: FeatureSwitches.for_client(features, scoped_session: true),
            public_catalog_mode: setting&.public_catalog_mode || "hidden"
          ),
          schools: SchoolContext.selectable_schools_for(current_user),
          user: user_json(current_user).merge(is_platform_owner: PlatformOwner.granted_to?(current_user)),
          enrollments: context.observer? ? [] : session_enrollments(context.enrollments_for(current_user), features: features, setting: setting)
        }
      end

      def session_cohort_features(enrollment, school_features)
        cohort = enrollment.cohort
        client = FeatureSwitches.for_client(FeatureSwitches.for(cohort: cohort, school: school_features))
        readable = %w[active paused completed].include?(enrollment.status) &&
          (enrollment.access_expires_at.nil? || enrollment.access_expires_at.future?)
        if school_features && readable && cohort.settings.to_h.dig("features", "voice_dictation") == false
          client["voice_dictation"] = false
        end
        client
      end

      def session_enrollments(scope, features: nil, setting: nil)
        scope.includes(cohort: { curriculum: :modules }).map do |e|
          cohort = e.cohort
          {
            id: e.id,
            cohort: {
              id: cohort.id,
              name: cohort.name,
              cohort_type: cohort.cohort_type,
              start_date: cohort.start_date,
              status: cohort.effective_status,
              features: session_cohort_features(e, features),
              review_response_time: features ? cohort.effective_review_response_time(setting: setting) : cohort.effective_review_response_time,
              course_delivery: cohort.course_delivery
            },
            status: e.status,
            enrolled_at: e.enrolled_at,
            access_expires_at: e.access_expires_at,
            first_opened_at: e.first_opened_at,
            support_expires_at: e.support_expires_at
          }
        end
      end

      def record_new_session!
        # A refresh calls this endpoint too. A Clerk sid identifies a real auth
        # session across refreshed JWTs and across web/native requests. Without
        # sid we cannot distinguish a login from a refresh, so record neither.
        return if @current_clerk_session_id.blank?

        digest = OpenSSL::HMAC.hexdigest(
          "SHA256", Rails.application.secret_key_base,
          "#{@current_clerk_issuer}\0#{@current_clerk_session_id}"
        )
        current_user.with_lock do
          next if current_user.auth_sessions.exists?(session_digest: digest)

          current_user.auth_sessions.create!(session_digest: digest)
          ActivityEvent.record!(event_type: "account_signed_in", actor: current_user)
          current_user.update!(last_sign_in_at: Time.current)
        end
      end

      def session_community_policy(user)
        return if current_school_observer?

        CommunityPolicy.as_json(user, context: current_school_context)
      end

      def user_json(user)
        payload = {
          id: user.id,
          clerk_id: user.clerk_id,
          email: user.email,
          first_name: user.first_name,
          last_name: user.last_name,
          full_name: user.full_name,
          role: current_school_role,
          github_username: user.github_username,
          avatar_url: user.avatar_url,
          handle: user.handle,
          last_seen_at: user.last_seen_at,
          is_admin: current_school_admin?,
          is_staff: current_school_staff?,
          maintenance_exempt: PlatformOwner.maintenance_exempt?(user),
          community_policy: session_community_policy(user),
          editor_preferences: user.editor_preferences,
          time_zone: user.time_zone,
          time_zone_source: user.time_zone_source
        }
        if current_school_observer?
          payload[:observer_acknowledgement] = ObserverAcknowledgement.status_for(current_school_context)
        end
        payload
      end
    end
  end
end
