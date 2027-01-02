module CodeWorkspaceRefusalHandling
  extend ActiveSupport::Concern

  included do
    rescue_from CodeWorkspace::Refused, with: :render_code_workspace_refusal
  end

  private

  def render_code_workspace_refusal(error)
    render json: error.refusal.to_response_body, status: :unprocessable_entity
  end
end
