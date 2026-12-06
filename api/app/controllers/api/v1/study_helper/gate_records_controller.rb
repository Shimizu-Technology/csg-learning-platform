module Api
  module V1
    module StudyHelper
      # Owner-only: a course's study helper gate records. Recording stores the
      # version set that passed, the gate report and the approval time, with
      # the fixture exercises' fingerprints; it is refused, naming the blocks,
      # while the course's protection is incomplete. Each record and removal is
      # audited in the school audit ledger.
      class GateRecordsController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_ai_platform_owner!
        before_action :set_curriculum

        # GET /api/v1/study_helper/curricula/:curriculum_id/gate_records
        def index
          readiness = ::StudyHelper::CourseReadiness.check(@curriculum)
          final_project = @curriculum.study_helper_final_project_block
          records = StudyHelperGateRecord.where(school_id: @curriculum.school_id, curriculum_id: @curriculum.id)
            .includes(:fixtures).order(created_at: :desc, id: :desc).to_a
          render json: {
            curriculum_id: @curriculum.id,
            running_version_set: ::StudyHelper::VersionSet.current,
            running_version_set_digest: ::StudyHelper::VersionSet.current_digest,
            fingerprint_version: ::StudyHelper::BlockFingerprint::VERSION,
            readiness: { ok: readiness.ok?, reasons: readiness.reasons, blocks: readiness.blocks },
            final_project_block: final_project && { id: final_project.id, title: final_project.title, lesson_id: final_project.lesson_id,
              study_helper_setting: final_project.study_helper_setting },
            gate_records: records.map { |record| gate_record_json(record) }
          }
        end

        # POST /api/v1/study_helper/curricula/:curriculum_id/gate_records
        # { version_set: {...}, report: { measures: [{ key, count, denominator }] },
        #   approved_at: ISO 8601, fixtures: [{ content_block_id, fingerprint, fingerprint_version }] }
        def create
          record = StudyHelperGateRecording.new(curriculum: @curriculum, user: current_user).record!(
            version_set: params[:version_set], report: params[:report], approved_at: params[:approved_at], fixtures: params[:fixtures]
          )
          render json: { gate_record: gate_record_json(record) }, status: :created
        rescue StudyHelperGateRecording::Refused => error
          render_refused(error)
        rescue ActiveRecord::RecordNotUnique
          render json: { error: "This course already has a gate record for this version set.", code: "already_recorded" }, status: :conflict
        end

        # DELETE /api/v1/study_helper/curricula/:curriculum_id/gate_records/:id
        def destroy
          StudyHelperGateRecording.new(curriculum: @curriculum, user: current_user).remove!(params[:id])
          head :no_content
        rescue StudyHelperGateRecording::Refused => error
          render_refused(error)
        end

        private

        def set_curriculum
          @curriculum = current_school_context.scope(Curriculum).find(params[:curriculum_id])
        end

        def render_refused(error)
          render json: { error: error.message, code: error.code, reasons: error.reasons, blocks: error.blocks }, status: error.status
        end

        def gate_record_json(record)
          {
            id: record.id,
            curriculum_id: record.curriculum_id,
            version_set: record.version_set,
            version_set_digest: record.version_set_digest,
            current: record.current?,
            report: record.report,
            approved_at: record.approved_at.iso8601,
            recorded_by_user_id: record.recorded_by_user_id,
            created_at: record.created_at.iso8601,
            fixtures: record.fixtures.map do |fixture|
              { content_block_id: fixture.content_block_id, fingerprint: fixture.fingerprint, fingerprint_version: fixture.fingerprint_version }
            end
          }
        end
      end
    end
  end
end
