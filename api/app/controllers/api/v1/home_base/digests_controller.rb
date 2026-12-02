module Api
  module V1
    module HomeBase
      # Deliberately isolated from Clerk's user/session authentication.
      class DigestsController < ApplicationController
        self.school_access = :required

        def show
          response.headers["Cache-Control"] = "no-store"
          response.headers["Vary"] = SchoolContext.enabled? ? "Authorization, #{SchoolContext::SELECTOR_HEADER}" : "Authorization"
          bearer = request.headers["Authorization"].to_s.match(/\ABearer ([^\s]+)\z/)
          token = HomeBaseToken.authenticate(bearer&.captures&.first)
          unless token
            render json: { error: "Unauthorized" }, status: :unauthorized
            return
          end

          digest = if SchoolContext.enabled?
            activated_digest_for(token.user)
          else
            HomeBaseDigest.new(token.user).call
          end

          if MaintenanceMode.enabled?
            response.set_header("X-Maintenance-Mode", "true")
          else
            response.set_header("X-Maintenance-Mode", "false")
            token.update_column(:last_used_at, Time.current)
          end
          render json: digest
        end

        private

        def activated_digest_for(user)
          now = Time.current
          unless school_selector.nil?
            context = SchoolContext.resolve(user: user, selector: school_selector)
            raise SchoolContext::Denied unless context&.admin?

            return digest_for_context(user, context, now: now)
          end

          memberships = user.school_memberships.active.admin
            .joins(:school)
            .where(schools: { slug: SchoolContext.active_slugs })
            .includes(:school)
            .order("schools.id ASC")
            .to_a
          raise SchoolContext::Denied if memberships.empty?

          entries = memberships.map do |membership|
            context = SchoolContext.resolve(user: user, selector: membership.school.slug)
            raise SchoolContext::Denied unless context&.admin? && context.school_id == membership.school_id

            [ membership.school, digest_for_context(user, context, now: now) ]
          end

          primary = entries.first.last
          return primary if entries.one?

          primary.merge(
            schools: entries.map do |school, payload|
              brand = SchoolBranding.for_school(school)
              {
                school: {
                  id: school.id,
                  slug: school.slug,
                  name: brand.name
                },
                **payload.except(:generated_at)
              }
            end
          )
        end

        def digest_for_context(user, context, now:)
          SchoolContext::Request.set(context: context, resolved: true) do
            HomeBaseDigest.new(user, now: now, context: context).call
          end
        end
      end
    end
  end
end
