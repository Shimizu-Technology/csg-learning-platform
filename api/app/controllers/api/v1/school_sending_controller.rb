module Api
  module V1
    # A school's sending state (W5-SIGNALS #37, W5-SEND-BUDGET #38): the
    # active spam hold and its reason, today's budget use, this hour's
    # delivery failures, and recent holds and alerts. Staff can read it; only
    # a school admin can release a hold.
    class SchoolSendingController < ApplicationController
      self.school_access = :required

      before_action :require_staff!, only: :show
      before_action :require_admin!, only: :release
      include AuthenticatedRateLimits
      before_action :disable_caching

      RECENT_HOLDS = 5
      RECENT_ALERTS = 10

      # GET /api/v1/school_sending
      def show
        render json: { school_sending: sending_json }
      end

      # POST /api/v1/school_sending/release { hold_id, note }
      #
      # Releases only the hold the admin was looking at: if it was already
      # released, or another hold has replaced it, the response is 409 with
      # the current state so a stale tab never resumes a newer pause.
      def release
        note = params[:note].to_s
        if note.length > 500
          render json: { errors: [ "Keep the release note to 500 characters or fewer" ] }, status: :unprocessable_entity
          return
        end
        unless params[:hold_id].to_s.match?(/\A[1-9]\d{0,18}\z/)
          render json: { errors: [ "Choose the pause to release" ] }, status: :unprocessable_entity
          return
        end

        hold = SchoolSendHold.active_for(school_id)
        unless hold&.id == params[:hold_id].to_i && hold.release!(user: current_user, note: note)
          render json: { error: "This pause has changed since you opened it. Review the current status before resuming.",
            school_sending: sending_json }, status: :conflict
          return
        end

        render json: { school_sending: sending_json }
      end

      private

      def school_id
        @school_id ||= SchoolContext.enabled? ? current_school_context.school_id : School::CSG_ID
      end

      def disable_caching
        response.headers["Cache-Control"] = "no-store"
      end

      def sending_json
        school = School.find_by(id: school_id)
        holds = SchoolSendHold.where(school_id: school_id).recent.includes(:released_by).limit(RECENT_HOLDS).to_a
        active = holds.find(&:active?) || SchoolSendHold.active_for(school_id)
        usage = SendBudget.usage(school_id)
        failures = DeliverySignals.current(school_id)
        alerts = SchoolDeliveryAlert.where(school_id: school_id).recent.limit(RECENT_ALERTS).to_a
        {
          enforced: school.present? && SendBudget.enforced_slug?(school.slug),
          hold: active && hold_json(active),
          budgets: SendBudget::CHANNELS.map do |channel|
            { channel: channel, used: usage.fetch(channel), limit: SendBudget.limit_for(school&.slug, channel) }
          end,
          failures: DeliverySignals::CHANNELS.map do |channel|
            { channel: channel, count: failures.fetch(channel), threshold: DeliverySignals::THRESHOLDS.fetch(channel) }
          end,
          recent_holds: holds.map { |hold| hold_json(hold) },
          recent_alerts: alerts.map do |alert|
            { id: alert.id, kind: alert.kind, title: DeliveryAlerts.title(alert), count: alert.count,
              threshold: alert.threshold, created_at: alert.created_at.iso8601 }
          end
        }
      end

      def hold_json(hold)
        {
          id: hold.id,
          reason: hold.reason,
          reason_label: hold.reason_label,
          message: hold.staff_message,
          created_at: hold.created_at.iso8601,
          released_at: hold.released_at&.iso8601,
          released_by_name: hold.released_by&.full_name,
          release_note: hold.release_note
        }
      end
    end
  end
end
