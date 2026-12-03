module DeploymentGithubBoundary
  private

  # The deployment's GitHub credentials and settings belong to CSG.
  def require_deployment_github!
    return unless current_school_context
    return if current_school_context.csg?

    raise SchoolContext::Denied.new("School integration is unavailable", code: "school_integration_unavailable")
  end
end
