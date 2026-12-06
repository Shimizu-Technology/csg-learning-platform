# Shared fail-closed school boundary and authorization helpers for
# /api/v1/ai_foundation/* controllers.
module AiFoundationBoundary
  extend ActiveSupport::Concern

  included do
    rescue_from ActiveRecord::RecordNotFound do
      render json: { error: "Not found" }, status: :not_found
    end

    rescue_from Ai::UnknownFeatureError do |error|
      render json: { error: error.message }, status: :unprocessable_entity
    end
  end

  private

  def require_active_school_context!
    response.headers["Cache-Control"] = "private, no-store"
    context = current_school_context
    if context && !context.observer? && SchoolContext.active_slugs.include?(context.school_slug)
      return
    end

    raise SchoolContext::Denied.new("Active school context is required", code: "school_access_required")
  end

  def require_school_admin_or_platform_owner!
    return if PlatformOwner.granted_to?(current_user)
    return if current_school_context.admin? && current_school_context.for_user?(current_user)

    render_forbidden("Admin access required")
  end

  def require_ai_platform_owner!
    return if PlatformOwner.granted_to?(current_user)

    render_forbidden("Platform owner access required", code: "platform_owner_required")
  end

  def current_school
    @current_school ||= School.find(current_school_context.school_id)
  end

  def parse_feature_key!(value)
    Ai::Features.normalize!(value)
  end

  def parse_non_negative_integer(value)
    return value if value.is_a?(Integer) && value >= 0
    return value.to_i if value.is_a?(String) && value.match?(/\A\d+\z/)

    nil
  end

  def parse_positive_integer(value)
    parsed = parse_non_negative_integer(value)
    parsed if parsed&.positive?
  end

  def scalar_param(key)
    value = params[key]
    value.to_s.presence if value.is_a?(String) || value.is_a?(Numeric)
  end
end
