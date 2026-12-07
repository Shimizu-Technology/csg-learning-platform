module Api
  module V1
    module StudyHelper
      # Owner-only: a course's study helper block checks. The listing shows
      # each Hints on exercise's current fingerprint and where it stands
      # (passed, not yet checked, answer changed) under the running version
      # set, with the recorded checks. Recording stores one block check's
      # result and report, compared with the block's current fingerprint under
      # its row lock, audited in the school audit ledger.
      class BlockChecksController < ApplicationController
        self.school_access = :required
        LISTED_CHECKS = 200

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_ai_platform_owner!
        before_action :set_curriculum

        # GET /api/v1/study_helper/curricula/:curriculum_id/block_checks
        def index
          blocks = ContentBlock.joins(lesson: :curriculum_module).includes(:lesson)
            .where(school_id: @curriculum.school_id, curriculum_id: @curriculum.id, modules: { curriculum_id: @curriculum.id })
            .where(lessons: { archived_at: nil }).study_helper_setting_hints_on
            .where(block_type: %w[exercise code_challenge])
            .order("modules.position", "lessons.release_day", "lessons.position", :position, :id).to_a
          statuses = ::StudyHelper::BlockCheckStatus.for_blocks(blocks)
          checks = StudyHelperBlockCheck.where(school_id: @curriculum.school_id, curriculum_id: @curriculum.id)
            .order(recorded_at: :desc, id: :desc).limit(LISTED_CHECKS).to_a
          render json: {
            curriculum_id: @curriculum.id,
            running_version_set: ::StudyHelper::VersionSet.current,
            running_version_set_digest: ::StudyHelper::VersionSet.current_digest,
            fingerprint_version: ::StudyHelper::BlockFingerprint::VERSION,
            blocks: blocks.map do |block|
              { id: block.id, title: block.title, lesson_id: block.lesson_id, lesson_title: block.lesson&.title,
                fingerprint: ::StudyHelper::BlockFingerprint.for(block), status: statuses.fetch(block.id) }
            end,
            block_checks: checks.map { |check| block_check_json(check) }
          }
        end

        # POST /api/v1/study_helper/curricula/:curriculum_id/block_checks
        # { content_block_id, version_set: {...}, fingerprint, fingerprint_version, passed,
        #   report: { measures: [{ key, count, denominator }], ... } }
        def create
          check = StudyHelperBlockCheckRecording.new(curriculum: @curriculum, user: current_user).record!(
            content_block_id: params[:content_block_id], version_set: params[:version_set], fingerprint: params[:fingerprint],
            fingerprint_version: params[:fingerprint_version], passed: params[:passed], report: params[:report]
          )
          render json: { block_check: block_check_json(check) }, status: :created
        rescue StudyHelperBlockCheckRecording::Refused => error
          render json: { error: error.message, code: error.code, blocks: error.blocks }, status: error.status
        rescue ActiveRecord::RecordNotUnique
          render json: { error: "This block already has a passing check for this version set and answer.", code: "already_recorded", blocks: [] }, status: :conflict
        end

        private

        def set_curriculum
          @curriculum = current_school_context.scope(Curriculum).find(params[:curriculum_id])
        end

        def block_check_json(check)
          {
            id: check.id,
            curriculum_id: check.curriculum_id,
            content_block_id: check.content_block_id,
            kind: check.kind,
            version_set_digest: check.version_set_digest,
            fingerprint: check.fingerprint,
            fingerprint_version: check.fingerprint_version,
            current: check.version_set_digest == ::StudyHelper::VersionSet.current_digest &&
              check.fingerprint_version == ::StudyHelper::BlockFingerprint::VERSION,
            passed: check.passed,
            report: check.report,
            recorded_by_user_id: check.recorded_by_user_id,
            recorded_at: check.recorded_at.iso8601
          }
        end
      end
    end
  end
end
