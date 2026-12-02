class HealthController < ActionController::API
  def show
    response.set_header("X-App-Revision", AppRevision.current) if request.get?
    response.set_header("Cache-Control", "no-store")
    render json: { status: "ok" }
  end
end
