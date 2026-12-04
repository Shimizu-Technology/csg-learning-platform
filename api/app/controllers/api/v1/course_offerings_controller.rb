module Api
  module V1
    class CourseOfferingsController < ApplicationController
      def index
        render json: { public_catalog_mode: SchoolSetting.catalog_mode_for(School::CSG_ID),
          offerings: offerings.where(unlisted: false).select(&:published_selected_content?).map { |cohort| PublicCourseSerializer.call(cohort) } }
      end

      def show
        cohort = offerings.find_by!(public_slug: params[:slug])
        raise ActiveRecord::RecordNotFound unless cohort.published_selected_content?
        # Unlisted offerings are excluded from the public catalog and sitemap,
        # carry X-Robots-Tag on this JSON API, and inject <meta name="robots">
        # in the static Netlify SPA (which has no Edge Functions).
        response.headers["X-Robots-Tag"] = "noindex, nofollow" if cohort.unlisted?
        render json: { offering: PublicCourseSerializer.call(cohort) }
      end

      private

      def offerings
        scope = Cohort.active(school_id: School::CSG_ID).where(course_delivery: Cohort::CHECKOUT_DELIVERIES, public_checkout_enabled: true)
          .where.not(cohort_type: :alumni)
          .where.not(public_slug: nil)
          .joins(:curriculum).merge(Curriculum.active).includes(:curriculum, :support_instructor).order(:id)
        return scope unless SchoolContext.enabled?

        scope.where(school_id: School::CSG_ID, curricula: { school_id: School::CSG_ID })
      end
    end
  end
end
