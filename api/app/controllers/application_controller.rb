class ApplicationController < ActionController::API
  include ClerkAuthenticatable
  include CodeWorkspaceRefusalHandling

  # Controllers opt in once their boundary is reviewed. During activation an
  # authenticated action without a reviewed policy fails closed.
  class_attribute :school_access, instance_writer: false, default: :unmigrated
  # Webhook controllers handle maintenance explicitly based on provider retry semantics.
  class_attribute :maintenance_webhook, instance_writer: false, default: false

  # Before authentication: bound bootstrap and public catalog abuse. All other
  # authenticated traffic shares allowances by user, never by campus/NAT IP.
  ApiRateLimits::PUBLIC.each do |name, policy|
    rate_limit(**policy, name: name.to_s, scope: "public-api",
      store: ApiRateLimits::STORE, by: -> { request.remote_ip },
      if: -> { ENV.fetch("RATE_LIMIT_PUBLIC_BUCKETS", "on") != "off" && ApiRateLimits.applies?(name, controller_path, action_name) },
      with: -> { render_rate_limit(policy[:within]) })
  end

  around_action :cache_school_settings
  before_action :enforce_maintenance_mode!
  # Ledger rows (SchoolAuditLedger) carry the request id; ClerkAuthenticatable
  # sets the actor once the account is resolved.
  before_action { SchoolAuditLedger::Current.request_id = request.request_id }
  before_action :capture_learning_request_started_at

  rescue_from Enrollment::StaleLearningWrite do |error|
    body = { error: error.message }
    # Older clients read only `error`; content_moved lets newer ones reload.
    body[:code] = error.code if error.code == "content_moved"
    render json: body, status: :conflict
  end

  # Permissive but strict-enough video MIME validator: matches `video/<subtype>`
  # for any valid subtype token, rejects everything else (image/, application/,
  # text/, blank, etc.). Used by every presign action so a forged content_type
  # can't be slipped into our S3 bucket as something the player won't render.
  VIDEO_MIME_PATTERN = /\Avideo\/[a-z0-9][a-z0-9.\-+]*\z/i

  rescue_from SchoolContext::Denied do |error|
    render_forbidden(error.message, code: error.code, schools: error.schools)
  end

  rescue_from StorageGrant::Denied do |error|
    render json: { error: error.message, code: error.code }, status: error.status
  end

  rescue_from CommunityPolicy::NotConfigured do |error|
    render json: { error: error.message, code: "community_policy_not_configured" }, status: :forbidden
  end

  private

  def authorize_school_request!
    return if controller_path == "api/v1/my_schools"
    account_action = school_access == :account || account_only_action?
    scoped_action = %i[required optional].include?(school_access)
    if (account_action || !scoped_action) && (observer_context = resolve_observer_context)
      SchoolContext::Request.context = observer_context
      return authorize_observer_request!
    end
    return if account_action
    unless scoped_action
      raise SchoolContext::Denied.new("School access is unavailable for this action", code: "school_action_unavailable")
    end

    SchoolContext::Request.context = resolve_school_context
    # Only now has this request chosen its school (an optional action may
    # choose none). Webhooks, public and account actions never get here.
    SchoolContext::Request.resolved = true
    authorize_observer_request! if current_school_observer?
  rescue SchoolContext::Denied => error
    if school_selector && error.code == "school_access_required" && observer_read_action? &&
        current_user.school_memberships.observer.exists?
      return render json: { error: "Not found" }, status: :not_found
    end

    if current_user && is_a?(AuthenticatedRateLimits)
      retry_after = ApiRateLimits.exceeded_authenticated_window(
        user_id: current_user.id, controller: controller_path, action: action_name
      )
      return render_rate_limit(retry_after) if retry_after
    end
    raise
  end

  def resolve_school_context
    SchoolContext.resolve(user: current_user, selector: school_selector,
      optional: school_access == :optional, invitation: school_invitation_token)
  end

  # Account-only and legacy actions normally skip the selected school. An
  # observer needs a confirmed non-observer school to use those entry points.
  def resolve_observer_context
    memberships = current_user.school_memberships
    return unless memberships.observer.exists?

    if school_selector && SchoolContext.active_slugs.include?(school_selector) &&
        memberships.active.where.not(role: :observer).joins(:school).exists?(schools: { slug: school_selector })
      return
    end

    context = SchoolContext.resolve(user: current_user, selector: school_selector)
    context if context.observer?
  rescue SchoolContext::Denied => error
    raise unless school_selector.nil? && error.code == "school_selection_required" &&
      memberships.active.where.not(role: :observer).joins(:school).exists?(schools: { slug: SchoolContext.active_slugs })

    nil
  end

  OBSERVER_BOUNDARY = YAML.safe_load_file(
    Rails.root.join("config/school_boundary_manifest.yml"), aliases: true
  ).select { |_, entry| entry["observer"] == "read" }.keys.to_set.freeze

  OBSERVER_ACCOUNT_WRITES = YAML.safe_load_file(
    Rails.root.join("config/school_boundary_manifest.yml"), aliases: true
  ).select { |_, entry| entry["observer"] == "own_account" }.keys.to_set.freeze

  OBSERVER_ACKNOWLEDGEMENT_ACTIONS = YAML.safe_load_file(
    Rails.root.join("config/school_boundary_manifest.yml"), aliases: true
  ).select { |_, entry| entry["observer"] == "acknowledgement" }.keys.to_set.freeze

  def authorize_observer_request!
    response.headers["Cache-Control"] = "private, no-store"
    # Session bootstrap establishes the role for clients and redeems a bound
    # invitation. It is separate from school data writes.
    return if controller_path == "api/v1/sessions" && %w[create show].include?(action_name)
    return if OBSERVER_ACKNOWLEDGEMENT_ACTIONS.include?("#{controller_path}##{action_name}")

    acknowledgement = ObserverAcknowledgement.status_for(current_school_context)
    unless acknowledgement[:accepted]
      return render json: {
        error: "Accept the student records acknowledgement to continue",
        code: "observer_acknowledgement_required",
        observer_acknowledgement: acknowledgement
      }, status: :forbidden
    end

    return if observer_read_action?
    return if request.patch? && school_access == :account && OBSERVER_ACCOUNT_WRITES.include?("#{controller_path}##{action_name}")

    render_forbidden("This page isn't available with observer access", code: "observer_read_only")
  end

  def observer_read_action?
    request.get? && OBSERVER_BOUNDARY.include?("#{controller_path}##{action_name}")
  end

  def current_school_observer? = current_school_context&.observer? == true

  def require_staff_or_observer_read!
    return if current_school_observer? && request.get?

    require_staff!
  end

  def require_admin_or_observer_read!
    return if current_school_observer? && request.get?

    require_admin!
  end

  def can_observe_cohort?(cohort)
    request.get? && current_school_observer? && current_school_context.can_access_cohort?(current_user, cohort)
  end

  def observer_grade_csv_enabled?(cohort)
    FeatureSwitches.enabled?(:grade_progress_csv, cohort: cohort, school: FeatureSwitches.for_setting(current_school_setting))
  end

  def record_observer_access!(cohort, kind:, row_count:)
    return unless current_school_observer?

    if maintenance_read_only_request?
      Rails.logger.warn(
        "[MaintenanceMode] observer_access_audit_skipped actor_id=#{current_user&.id} " \
        "school_id=#{current_school_context&.school_id} cohort_id=#{cohort&.id} " \
        "kind=#{kind} row_count=#{row_count} request_id=#{request.request_id}"
      )
      return
    end

    SchoolAccessAudit.create!(actor: current_user, school_id: current_school_context.school_id,
      cohort: cohort, export_kind: kind, row_count: row_count, request_id: request.request_id)
  end

  def account_only_action? = false
  def school_selector = @agent_posting_token&.school&.slug || request.headers[SchoolContext::SELECTOR_HEADER]
  def school_invitation_token = nil
  def current_school_context = SchoolContext.current

  def current_school_role = SchoolContext.role_for(current_user)

  def current_school_admin? = current_school_role == "admin"
  def current_school_staff? = %w[admin instructor].include?(current_school_role)

  def require_platform_owner!
    authenticate_user! unless current_user
    return if performed?
    return render_forbidden("Platform owner access required") unless PlatformOwner.granted_to?(current_user)

    Rails.logger.info("[PlatformOwner] authorized user_id=#{current_user.id} action=#{controller_path}##{action_name}")
  end

  def current_school_setting
    SchoolSetting.for_context(current_school_context)
  end

  def scoped_school_features
    @scoped_school_features ||= if current_school_context
      FeatureSwitches.for_setting(current_school_setting)
    else
      FeatureSwitches.school(read_only: true)
    end
  end

  def current_school_brand
    return SchoolBranding.for(current_user) unless SchoolContext.enabled?

    context = current_school_context
    raise SchoolContext::Denied unless context

    school = School.find_by(id: context.school_id)
    raise SchoolContext::Denied unless school

    SchoolBranding.for_school(school)
  end

  def render_rate_limit(window)
    # A full window is conservative even if the counter is about to expire.
    response.set_header("Retry-After", window.to_i.to_s)
    response.set_header("Cache-Control", "no-store")
    render json: { error: "Too many requests", retry_after: window.to_i }, status: :too_many_requests
  end

  def enforce_maintenance_mode!
    state = MaintenanceMode.current
    # Always state the mode. iOS and browsers merge a 304's headers into the
    # cached response, so a copy cached during maintenance keeps "true" unless
    # the revalidation says otherwise.
    unless state.enabled?
      response.set_header("X-Maintenance-Mode", "false")
      return
    end

    response.set_header("X-Maintenance-Mode", "true")
    response.set_header("Cache-Control", "no-store")
    if request.get? || request.head?
      MaintenanceMode::Request.read_only = true
      return
    end
    return if self.class.maintenance_webhook

    if maintenance_bypass_request?
      Rails.logger.info("[MaintenanceMode] bypass user_id=#{@maintenance_bypass_user.id} method=#{request.request_method} path=#{request.path}")
      return
    end

    render_maintenance_mode(state)
  end

  def maintenance_read_only_request?
    maintenance_read_only_auth?(current_user)
  end

  def maintenance_bypass_request?
    user = MaintenanceMode.bypass_user_for_authorization(request.headers["Authorization"])
    return false unless user

    @maintenance_bypass_user = user
    true
  end

  def render_maintenance_mode(state = MaintenanceMode.current)
    payload = state.response_payload
    response.set_header("Retry-After", payload[:retry_after].to_s)
    response.set_header("Cache-Control", "no-store")
    render json: payload, status: :service_unavailable
  end

  def cache_school_settings(&block)
    MaintenanceMode::Request.set(read_only: false) do
      SchoolContext::Request.set(context: nil, legacy_csg_cache: {}, resolved: false) do
        SchoolSetting::RequestCache.set(enabled: true, school_setting: nil, scoped_settings: {}, &block)
      end
    end
  end

  def require_feature!(key, cohort = nil)
    if SchoolContext.enabled?
      context = current_school_context
      raise SchoolContext::Denied unless context && (cohort.nil? || context.owns?(cohort))

      defaults = FeatureSwitches.for_setting(current_school_setting)
      return if context.staff? || FeatureSwitches.for(cohort: cohort, school: defaults)[key]
    elsif current_user.staff? || FeatureSwitches.for(cohort: cohort)[key]
      return
    end

    render json: { error: "This feature is disabled for this course", code: "feature_disabled", feature: key }, status: :forbidden
  end

  def require_cohort_access!(cohort, teacher: false)
    allowed = if current_school_observer?
      can_observe_cohort?(cohort)
    elsif teacher
      current_user.can_teach_cohort?(cohort)
    else
      current_user.can_access_cohort?(cohort)
    end
    return true if allowed

    render_forbidden("Cannot access this cohort")
    false
  end

  def video_stream_expiry_for(enrollment)
    expiry = S3Service::VIDEO_STREAM_EXPIRY
    expiry = [ expiry, (enrollment.access_expires_at - Time.current).floor ].min if enrollment&.access_expires_at
    return expiry if expiry.positive?

    render_forbidden("Course access has expired")
    nil
  end

  def capture_learning_request_started_at
    @learning_request_started_at = Time.current
  end

  def require_current_resource_version!(record, parameter: :base_updated_at)
    requested = params[parameter].presence
    raise ActiveRecord::StaleObjectError.new(record, "update") if requested.blank?
    raise ActiveRecord::StaleObjectError.new(record, "update") unless Time.iso8601(requested) == record.updated_at
  rescue ArgumentError
    raise ActiveRecord::StaleObjectError.new(record, "update")
  end

  def render_stale_resource(label, action: "saving")
    render json: {
      error: "#{label} changed after this screen was opened. Refresh the latest version before #{action}.",
      code: "stale_resource"
    }, status: :conflict
  end

  def require_community_terms!
    return if CommunityPolicy.accepted?(current_user, context: current_school_context)

    render json: {
      error: "Accept the current Community Guidelines and Terms before sharing content",
      code: "community_terms_required",
      community_policy: CommunityPolicy.as_json(current_user, context: current_school_context)
    }, status: :forbidden
  end

  def with_learning_write_guard(enrollment, **, &)
    return yield unless enrollment

    enrollment.with_learning_write_guard(request_started_at: @learning_request_started_at, **, &)
  end

  # Returns the validated, lowercased MIME if it matches `video/<subtype>`,
  # otherwise renders 422 and returns nil so the caller can `return if nil`.
  def validated_video_content_type(content_type)
    ct = content_type.to_s.strip
    if ct.match?(VIDEO_MIME_PATTERN)
      ct.downcase
    else
      render json: { error: "content_type must be a video/* MIME type" }, status: :unprocessable_entity
      nil
    end
  end

  def authorize_content_block_write!(content_block)
    return if current_user.staff?

    lesson = content_block.lesson
    enrollment = active_enrollment_for_lesson(lesson)

    unless enrollment
      # The learner's cohort moved to its own copy (CurriculumCopyForCohort)
      # after the request resolved the block: refuse as stale, so the client
      # reloads and saves on the copy, rather than as a lost permission.
      raise_if_content_moved!("ContentBlock", content_block.id)
      render_forbidden("Not enrolled in this curriculum")
      return
    end

    @learning_write_enrollment = enrollment
    assignment = enrollment.module_assignments.find { |ma| ma.module_id == lesson.module_id }
    lesson_assignment = enrollment.lesson_assignments.find { |la| la.lesson_id == lesson.id }
    denial = content_block_write_denial(enrollment, lesson, assignment, lesson_assignment)
    render_forbidden(denial) if denial
  end

  # The check above runs before the write takes its block lock. A lesson move
  # (LessonMove) or a day change (LessonBlockEditor) holds the lesson's blocks
  # FOR UPDATE while it counts learner work, so a learner write that arrives
  # meanwhile waits on that lock and would then save work on a lesson the
  # learner may no longer open. Call this first inside the learning write
  # guard: it takes the block lock (held to commit), then decides again from
  # fresh rows. Renders 403 and returns false when access is gone.
  def recheck_content_block_write!(content_block, enrollment, block_locked: false)
    return true if current_user.staff? || enrollment.nil?

    denial = ActiveRecord::Base.uncached do
      ContentBlock.lock_for_learner_write!(content_block.id) unless block_locked
      lesson_id = block_locked ? content_block.lesson_id : ContentBlock.where(id: content_block.id).pick(:lesson_id)
      lesson = Lesson.includes(:curriculum_module).find(lesson_id)
      assignment = ModuleAssignment.find_by(enrollment_id: enrollment.id, module_id: lesson.module_id)
      lesson_assignment = LessonAssignment.find_by(enrollment_id: enrollment.id, lesson_id: lesson.id)
      content_block_write_denial(enrollment, lesson, assignment, lesson_assignment)
    end
    return true unless denial
    # The block moved to this cohort's own copy (CurriculumCopyForCohort)
    # while the write waited: refuse it as stale, so the client reloads and
    # saves against the copy, rather than as a lost permission.
    if ContentRedirect.exists?(cohort_id: enrollment.cohort_id, record_type: "ContentBlock", old_id: content_block.id)
      raise Enrollment::StaleLearningWrite.new(Enrollment::CONTENT_MOVED_MESSAGE, code: "content_moved")
    end

    render_forbidden(denial)
    false
  end

  # Staff writes that name a cohort and one of its modules (submission
  # windows, module access). The module was resolved from the cohort's
  # curriculum before the transaction, and "Make a copy for this cohort"
  # (CurriculumCopyForCohort) may have moved the cohort to its copy since.
  # Inside the caller's transaction: take the cohort FOR NO KEY UPDATE (lock
  # order step 3: it waits for a copy in progress, and doesn't conflict with
  # learner inserts' foreign key checks), reload it, and refuse with
  # content_moved (409) when the module is no longer on its curriculum. A
  # write that takes the lock first finishes on the shared ids, and the copy,
  # waiting on the same lock, then moves its rows.
  def lock_cohort_for_module_write!(cohort, curriculum_module)
    cohort.lock!("FOR NO KEY UPDATE")
    return if cohort.curriculum_id == curriculum_module.curriculum_id

    raise Enrollment::StaleLearningWrite.new(Cohort::CONTENT_MOVED_MESSAGE, code: "content_moved")
  end

  # Raises content_moved (409) when one of the learner's active cohorts (the
  # request's, when it names one) has a redirect for this record.
  def raise_if_content_moved!(record_type, id)
    cohorts = current_user.enrollments.active.select(:cohort_id)
    cohorts = cohorts.where(cohort_id: params[:cohort_id]) if params[:cohort_id].present?
    return unless ContentRedirect.where(cohort_id: cohorts, record_type: record_type, old_id: id).exists?

    raise Enrollment::StaleLearningWrite.new(Enrollment::CONTENT_MOVED_MESSAGE, code: "content_moved")
  end

  # A content id from a learner request, after "Make a copy for this cohort"
  # moved it (MovedContent). Unchanged unless the learner (or the cohort the
  # request names) can no longer reach the original.
  def moved_content_id(record_type, id, cohort_id: params[:cohort_id])
    MovedContent.id_for(current_user, record_type, id, cohort_id: cohort_id)
  end

  def content_block_write_denial(enrollment, lesson, assignment, lesson_assignment)
    cohort = enrollment.cohort
    today = LearningCalendar.today(school_id: cohort[:school_id])
    release_dates = CohortLearningDateLookup.releases_for_cohort(cohort)
    unless LessonReadAccess.reachable?(enrollment, lesson, assignment, lesson_assignment, on: today, release_dates: release_dates)
      return "Module is not accessible"
    end

    "Lesson is not unlocked yet" unless lesson.available?(cohort, assignment, lesson_assignment, on: today, release_dates: release_dates)
  end

  def authorize_submission_window_open!(content_block, enrollment: nil, fresh: false)
    return if current_user.staff?

    lesson = content_block.lesson
    enrollment ||= active_enrollment_for_lesson(lesson)
    return unless enrollment

    if fresh
      enrollment.association(:learner_extensions).reset
      enrollment.association(:learning_plan).reset
      enrollment.association(:cohort).reset
      lesson = Lesson.includes(:curriculum_module).find(ContentBlock.where(id: content_block.id).pick(:lesson_id))
      enrollment.cohort.cohort_module_submission_windows.reload
    end
    status = SubmissionWindowStatus.for_lesson(cohort: enrollment.cohort, lesson: lesson, enrollment: enrollment)
    return unless status[:submissions_closed]

    render_forbidden("Submissions for Week #{status[:week_number]} are closed")
  end

  def active_enrollment_for_lesson(lesson)
    curriculum_id = lesson.curriculum_module.curriculum_id
    cache_key = [ current_user.id, curriculum_id, params[:cohort_id] ]
    @active_enrollment_for_lesson_cache ||= {}
    return @active_enrollment_for_lesson_cache[cache_key] if @active_enrollment_for_lesson_cache.key?(cache_key)

    scope = current_user.enrollments
      .active
      .joins(:cohort)
      .includes(:module_assignments, :lesson_assignments, cohort: [ :cohort_module_schedules, :cohort_module_submission_windows ])
      .where(cohorts: { curriculum_id: curriculum_id })
    scope = scope.where(cohort_id: params[:cohort_id]) if params[:cohort_id].present?
    @active_enrollment_for_lesson_cache[cache_key] = scope.order(enrolled_at: :desc, id: :desc).first
  end
end
