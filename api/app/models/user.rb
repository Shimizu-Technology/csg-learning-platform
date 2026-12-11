class User < ApplicationRecord
  INVITE_DELIVERY_STATUSES = %w[not_sent queued sent failed accepted].freeze
  # Invitation links are Clerk invitations created with this lifetime
  # (ClerkInvitationService passes it as expires_in_days).
  INVITE_LINK_LIFETIME = 30.days
  # An optional @handle people choose so others can tell same-name people apart
  # without seeing emails (M-13). Stored lowercase; 3-30 letters, digits or
  # underscores, starting with a letter or digit.
  HANDLE_FORMAT = /\A[a-z0-9][a-z0-9_]{2,29}\z/
  # Words that read as group mentions or staff roles when written as @word.
  RESERVED_HANDLES = %w[all admin admins channel everyone here instructor instructors me staff student students support system].freeze
  # Authenticated requests record last_seen_at at most this often. Staff
  # presence shows "online" for 2 minutes after last_seen_at, and the mobile
  # app sends no presence heartbeat, so this must stay well under 2 minutes.
  LAST_SEEN_WRITE_INTERVAL = 1.minute
  # The shared editor's two modes (U-6.8). A nil editor_mode or
  # editor_enter_sends means the person hasn't chosen yet: clients use their
  # default, or upload a choice they remembered locally.
  EDITOR_MODES = %w[rich markdown].freeze
  TIME_ZONE_SOURCES = %w[auto manual].freeze

  enum :role, { student: 0, instructor: 1, admin: 2 }

  # Shared legacy roster callers also exclude accounts outside CSG.
  scope :not_archived, -> {
    people = where(archived_at: nil)
    SchoolContext.enabled? ? people : LegacyCsgMembership.roster(people)
  }
  scope :archived, -> { where.not(archived_at: nil) }

  has_many :enrollments, dependent: :destroy
  has_many :course_purchases, dependent: :restrict_with_error
  has_many :cohorts, through: :enrollments
  has_many :cohort_instructor_assignments, dependent: :destroy
  has_many :assigned_cohorts, through: :cohort_instructor_assignments, source: :cohort
  has_many :progresses, dependent: :destroy
  has_many :submissions, dependent: :destroy
  has_many :graded_submissions, class_name: "Submission", foreign_key: :graded_by_id, dependent: :nullify
  has_many :created_exercise_check_policies, class_name: "ExerciseCheckPolicy", foreign_key: :created_by_id, dependent: :nullify
  has_many :decided_submission_grade_suggestions, class_name: "SubmissionGradeSuggestion", foreign_key: :decided_by_id, dependent: :nullify
  has_many :watch_progresses, dependent: :destroy
  has_many :uploaded_recordings, class_name: "Recording", foreign_key: :uploaded_by_id, dependent: :nullify
  has_many :uploaded_content_block_videos, class_name: "ContentBlock", foreign_key: :s3_video_uploaded_by_id, dependent: :nullify
  # Authored history keeps its author: author_id is NOT NULL, so nullifying
  # would fail. Users with authored history are archived instead.
  has_many :announcements, foreign_key: :author_id, dependent: :restrict_with_error
  has_many :notifications, dependent: :destroy
  has_many :acted_notifications, class_name: "Notification", foreign_key: :actor_id, dependent: :nullify
  has_many :push_subscriptions, dependent: :destroy
  has_many :mobile_push_tokens, dependent: :destroy
  has_many :clerk_identities, dependent: :destroy
  has_many :auth_sessions, dependent: :destroy
  has_many :home_base_tokens, dependent: :destroy
  has_many :cable_token_nonces, dependent: :delete_all
  has_many :agent_posting_tokens, dependent: :destroy
  has_many :activity_events, foreign_key: :subject_user_id, dependent: :destroy
  has_many :performed_activity_events, class_name: "ActivityEvent", foreign_key: :actor_id, dependent: :destroy
  has_many :messages, foreign_key: :author_id, dependent: :restrict_with_error
  has_many :channel_read_states, dependent: :destroy
  has_many :direct_conversation_members, dependent: :destroy
  has_many :direct_conversations, through: :direct_conversation_members
  has_many :workspace_memberships, dependent: :destroy
  has_many :workspaces, through: :workspace_memberships
  # A school membership blocks hard deletion of the platform account.
  has_many :school_memberships, dependent: :restrict_with_error
  has_many :observer_acknowledgements, dependent: :delete_all
  has_one :csg_membership, -> { where(school_id: School::CSG_ID) }, class_name: "SchoolMembership"
  has_many :message_attachments, foreign_key: :uploaded_by_id, dependent: :restrict_with_exception
  has_many :message_reactions, dependent: :destroy
  has_many :message_preferences, dependent: :destroy
  has_many :user_blocks, foreign_key: :blocker_id, dependent: :destroy, inverse_of: :blocker
  has_many :blocked_users, through: :user_blocks, source: :blocked_user
  has_many :blocks_received, class_name: "UserBlock", foreign_key: :blocked_user_id, dependent: :destroy, inverse_of: :blocked_user
  has_many :content_reports, foreign_key: :reporter_id, dependent: :restrict_with_exception, inverse_of: :reporter
  has_many :reports_received, class_name: "ContentReport", foreign_key: :reported_user_id, dependent: :restrict_with_exception, inverse_of: :reported_user
  has_many :data_deletion_requests, dependent: :restrict_with_exception
  has_many :calendar_subscriptions, dependent: :delete_all
  has_many :created_office_hours, class_name: "OfficeHour", foreign_key: :created_by_id, dependent: :nullify
  has_many :instructed_private_meeting_configs, class_name: "PrivateMeetingConfig", foreign_key: :instructor_id, dependent: :restrict_with_error
  has_many :student_private_meeting_bookings, class_name: "PrivateMeetingBooking", foreign_key: :student_id, dependent: :restrict_with_error
  has_many :instructor_private_meeting_bookings, class_name: "PrivateMeetingBooking", foreign_key: :instructor_id, dependent: :restrict_with_error
  has_many :created_submission_windows, class_name: "CohortModuleSubmissionWindow", foreign_key: :created_by_id, dependent: :nullify
  has_many :updated_submission_windows, class_name: "CohortModuleSubmissionWindow", foreign_key: :updated_by_id, dependent: :nullify
  has_many :help_requests, foreign_key: :student_id, dependent: :destroy
  has_many :owned_help_requests, class_name: "HelpRequest", foreign_key: :owner_id, dependent: :nullify
  has_many :help_request_replies, foreign_key: :author_id, dependent: :restrict_with_exception
  has_many :feedback_snippets, foreign_key: :created_by_id, inverse_of: :created_by, dependent: :destroy
  has_many :knowledge_check_attempts, dependent: :destroy
  has_many :owned_interventions, class_name: "Intervention", foreign_key: :owner_id, dependent: :restrict_with_exception
  has_many :created_interventions, class_name: "Intervention", foreign_key: :created_by_id, dependent: :restrict_with_exception
  has_many :intervention_notes, foreign_key: :author_id, dependent: :restrict_with_exception
  has_many :owned_recovery_plans, class_name: "RecoveryPlan", foreign_key: :owner_id, dependent: :restrict_with_exception
  has_many :created_recovery_plans, class_name: "RecoveryPlan", foreign_key: :created_by_id, dependent: :restrict_with_exception
  has_many :recovery_plan_check_ins, foreign_key: :author_id, dependent: :restrict_with_exception
  has_many :approved_ai_feature_approvals, class_name: "AiFeatureApproval", foreign_key: :approved_by_user_id, dependent: :nullify
  has_many :revoked_ai_feature_approvals, class_name: "AiFeatureApproval", foreign_key: :revoked_by_user_id, dependent: :nullify
  has_many :recorded_study_helper_gate_records, class_name: "StudyHelperGateRecord", foreign_key: :recorded_by_user_id, dependent: :nullify
  has_many :recorded_study_helper_block_checks, class_name: "StudyHelperBlockCheck", foreign_key: :recorded_by_user_id, dependent: :nullify
  has_many :updated_ai_feature_budgets, class_name: "AiFeatureBudget", foreign_key: :updated_by_user_id, dependent: :nullify
  has_many :requested_ai_dispatch_claims, class_name: "AiDispatchClaim", foreign_key: :requester_user_id, dependent: :nullify
  has_many :subject_ai_dispatch_claims, class_name: "AiDispatchClaim", foreign_key: :subject_user_id, dependent: :nullify
  has_many :reconciled_ai_dispatch_claims, class_name: "AiDispatchClaim", foreign_key: :reconciled_by_user_id, dependent: :nullify
  has_many :ai_learner_exclusions, dependent: :delete_all
  has_many :set_ai_learner_exclusions, class_name: "AiLearnerExclusion", foreign_key: :set_by_user_id, dependent: :nullify
  has_many :cleared_ai_learner_exclusions, class_name: "AiLearnerExclusion", foreign_key: :cleared_by_user_id, dependent: :nullify
  has_many :acted_ai_audit_events, class_name: "AiAuditEvent", foreign_key: :actor_user_id, dependent: :nullify
  has_many :subject_ai_audit_events, class_name: "AiAuditEvent", foreign_key: :subject_user_id, dependent: :nullify
  has_many :updated_ai_grading_exercise_configs, class_name: "AiGradingExerciseConfig", foreign_key: :updated_by_user_id, dependent: :nullify
  has_many :learner_ai_grading_suggestions, class_name: "AiGradingSuggestion", foreign_key: :learner_user_id, dependent: :nullify
  has_many :requested_ai_grading_suggestions, class_name: "AiGradingSuggestion", foreign_key: :requested_by_user_id, dependent: :nullify
  has_many :learner_ai_grading_decision_events, class_name: "AiGradingDecisionEvent", foreign_key: :learner_user_id, dependent: :nullify
  has_many :acted_ai_grading_decision_events, class_name: "AiGradingDecisionEvent", foreign_key: :actor_user_id, dependent: :nullify
  has_many :set_study_helper_test_cohorts, class_name: "StudyHelperTestCohort", foreign_key: :set_by_user_id, dependent: :nullify
  has_many :study_helper_readinesses, class_name: "StudyHelperReadiness", dependent: :delete_all
  has_many :set_study_helper_readinesses, class_name: "StudyHelperReadiness", foreign_key: :set_by_user_id, dependent: :nullify
  has_many :study_helper_threads, dependent: :delete_all
  has_many :study_helper_turns, dependent: :delete_all
  has_many :study_helper_disclosure_acks, dependent: :delete_all
  has_many :study_helper_exercise_counters, dependent: :delete_all
  has_many :study_helper_alert_windows, dependent: :delete_all
  has_many :study_helper_review_marks, foreign_key: :reviewer_user_id, dependent: :nullify

  validates :clerk_id, presence: true, uniqueness: true
  validates :email, presence: true, uniqueness: { case_sensitive: false }
  validates :role, presence: true
  validates :invite_delivery_status, inclusion: { in: INVITE_DELIVERY_STATUSES }
  validates :time_zone_source, inclusion: { in: TIME_ZONE_SOURCES }, allow_nil: true
  validates :time_zone, presence: true, if: -> { time_zone_source == "manual" }
  validate :validate_iana_time_zone

  validates :editor_mode, inclusion: { in: EDITOR_MODES }, allow_nil: true
  normalizes :handle, with: ->(value) { value.to_s.strip.delete_prefix("@").downcase.presence }
  validates :handle, allow_nil: true, uniqueness: true,
    format: { with: HANDLE_FORMAT, message: "must be 3-30 lowercase letters, numbers or underscores, starting with a letter or number" },
    exclusion: { in: RESERVED_HANDLES, message: "is reserved" }

  validates :github_user_id, allow_nil: true, format: { with: /\A[1-9]\d{0,18}\z/ }, uniqueness: { case_sensitive: false }
  before_validation :lock_current_github_identity_for_username_write
  before_validation :preserve_proven_github_username
  validate :protect_verified_github_identity
  attr_reader :github_username_warning

  def github_identity_verified?
    github_user_id.present? && github_verified_login.present? && github_verified_at.present?
  end

  # Called only after server-side OAuth /user proof, never with browser IDs.
  def record_verified_github_identity!(id:, login:, authorization_generation: nil)
    with_lock do
      if authorization_generation && github_authorization_generation != authorization_generation
        raise ActiveRecord::RecordNotFound
      end
      @recording_github_identity = true
      update!(github_user_id: id.to_s, github_verified_login: login, github_verified_at: Time.current, github_username: login)
      GithubRepositoryBinding.where(enrollment_id: enrollments.select(:id)).update_all(verification_state: "failed",
        failure_reason: "GitHub identity reconnected; verify the repository again", verified_at: nil, updated_at: Time.current)
    ensure
      @recording_github_identity = false
    end
  end

  # Imported/admin-entered names are not fresh provider proof. Preserve the
  # proven identity and warn, rather than silently unlinking a valid account.
  def github_username_change_warning(value)
    if github_user_id_in_database.present? && !value.to_s.casecmp?(github_username_in_database.to_s)
      "GitHub username is verified; skipped this change. Reconnect GitHub to change it."
    end
  end

  # save's transaction retains this row lock through validation and the write.
  # Reload current proof before applying the caller's intended changes; dirty
  # tracking on a previously loaded instance is not a database identity check.
  def lock_current_github_identity_for_username_write
    return if new_record? || @recording_github_identity || !will_save_change_to_github_username?

    intended = changes_to_save.transform_values(&:last)
    self.class.lock.find(id)
    reload
    assign_attributes(intended)
  end

  def preserve_proven_github_username
    @github_username_warning = nil
    return if @recording_github_identity || github_user_id_in_database.blank? || !will_save_change_to_github_username?

    @github_username_warning = github_username_change_warning(github_username)
    self.github_username = github_username_in_database
  end

  def protect_verified_github_identity
    return if @recording_github_identity

    if %w[github_user_id github_verified_login github_verified_at].any? { |key| will_save_change_to_attribute?(key) }
      errors.add(:base, "GitHub identity requires user authorization")
    end
  end

  # Serialize removals across different admin rows, not just changes to one user.
  # The transaction-scoped lock remains held until the update/destroy commits.
  before_update :preserve_accepted_admin
  after_create :create_legacy_csg_membership, unless: :skip_legacy_csg_membership_on_create
  after_update :sync_legacy_csg_membership, if: -> { saved_change_to_role? || saved_change_to_archived_at? || saved_change_to_clerk_id? }
  before_destroy :purge_ai_grading_for_deleted_user, prepend: true
  before_destroy :purge_study_helper_for_deleted_user, prepend: true
  before_destroy -> { preserve_accepted_admin(destroying: true) }, prepend: true
  # Open cable connections keep the user they authorized with; drop them so the
  # client reconnects under the new role or archive state.
  after_commit :reset_cable_connections, on: %i[update destroy], if: -> { destroyed? || saved_change_to_role? || saved_change_to_archived_at? }

  scope :accepted_active_admins, -> {
    accepted = not_archived.where("LEFT(clerk_id, 8) <> ?", "pending_")
    LegacyCsgMembership.staff_recipients(accepted, roles: :admin)
  }

  def archived?
    archived_at.present?
  end

  def invite_pending?
    clerk_id&.start_with?("pending_") || false
  end

  # When the emailed invitation link stops working; nil unless one was sent and is still pending.
  def invite_expires_at
    return nil unless invite_pending? && invite_delivery_status == "sent" && invite_sent_at

    invite_sent_at + INVITE_LINK_LIFETIME
  end

  # One staff-facing invitation state derived from stored delivery data, with no
  # external calls: accepted, expired, sent, failed, queued or not_sent.
  def invite_state(now: Time.current)
    return "accepted" unless invite_pending?
    return "expired" if invite_expires_at && invite_expires_at <= now
    return "not_sent" if invite_delivery_status == "accepted"

    invite_delivery_status
  end

  def archive!
    transaction do
      update!(archived_at: Time.current)
      CalendarSubscription.revoke_all_for_user!(id)
      mobile_push_tokens.destroy_all
      push_subscriptions.destroy_all
      archive_or_detach_direct_conversations!
    end
  end

  def unarchive!
    update!(archived_at: nil)
  end

  # Foreign keys into users whose rows are per-user sign-in, device, preference
  # or access state with no history worth keeping. Each has a User association
  # that destroys or deletes the rows, so they never block hard deletion.
  # Rows on every other foreign key into users are history (authored, acted,
  # owned, graded...) and make a pending invite archive instead of delete.
  HARD_DELETE_DISPOSABLE_REFERENCES = %w[
    agent_posting_tokens.user_id
    ai_audit_events.actor_user_id
    ai_audit_events.subject_user_id
    ai_dispatch_claims.reconciled_by_user_id
    ai_dispatch_claims.requester_user_id
    ai_dispatch_claims.subject_user_id
    ai_feature_approvals.approved_by_user_id
    ai_feature_approvals.revoked_by_user_id
    ai_feature_budgets.updated_by_user_id
    ai_grading_decision_events.actor_user_id
    ai_grading_decision_events.learner_user_id
    ai_grading_exercise_configs.updated_by_user_id
    ai_grading_suggestions.learner_user_id
    ai_grading_suggestions.requested_by_user_id
    ai_learner_exclusions.cleared_by_user_id
    ai_learner_exclusions.set_by_user_id
    ai_learner_exclusions.user_id
    auth_sessions.user_id
    cable_token_nonces.user_id
    channel_read_states.user_id
    clerk_identities.user_id
    cohort_instructor_assignments.user_id
    home_base_tokens.user_id
    message_preferences.user_id
    mobile_push_tokens.user_id
    notifications.user_id
    observer_acknowledgements.user_id
    push_subscriptions.user_id
    study_helper_alert_windows.user_id
    study_helper_block_checks.recorded_by_user_id
    study_helper_disclosure_acks.user_id
    study_helper_exercise_counters.user_id
    study_helper_gate_records.recorded_by_user_id
    study_helper_readiness.set_by_user_id
    study_helper_readiness.user_id
    study_helper_review_marks.reviewer_user_id
    study_helper_test_cohorts.set_by_user_id
    study_helper_threads.user_id
    study_helper_turns.user_id
    user_blocks.blocked_user_id
    user_blocks.blocker_id
    workspace_memberships.user_id
    calendar_subscriptions.user_id
  ].freeze

  # Every "table.column" with a foreign key into users, read from the database
  # so a new foreign key is covered without editing this model.
  def self.user_foreign_key_references
    @user_foreign_key_references ||= connection.tables.sort.flat_map do |table|
      connection.foreign_keys(table).select { |fk| fk.to_table == table_name }.map { |fk| "#{table}.#{fk.column}" }
    end.uniq.freeze
  end

  def self.hard_delete_blocking_references
    user_foreign_key_references - HARD_DELETE_DISPOSABLE_REFERENCES
  end

  # The "table.column" references that still point at this user and would be
  # lost or break if the user row were deleted. One query.
  def hard_delete_blockers
    references = self.class.hard_delete_blocking_references
    return [] if references.empty? || new_record?

    conn = self.class.connection
    probes = references.map do |reference|
      table, column = reference.split(".", 2)
      "SELECT #{conn.quote(reference)} AS reference WHERE EXISTS " \
        "(SELECT 1 FROM #{conn.quote_table_name(table)} WHERE #{conn.quote_column_name(column)} = #{conn.quote(id)})"
    end
    conn.select_values(probes.join(" UNION ALL "))
  end

  # Only never-accepted invites with no history are deleted; anything else is archived.
  def safe_to_hard_delete?
    invite_pending? && hard_delete_blockers.empty?
  end

  # What every client reads to open its editors (session and preference responses).
  def editor_preferences
    { mode: editor_mode, enter_sends: editor_enter_sends }
  end

  def full_name
    [ first_name, last_name ].compact.join(" ").presence || email.split("@").first
  end

  # Records activity for presence and "last active". Writes only when the
  # stored value is older than the interval, in one conditional UPDATE, so
  # concurrent requests never read-modify-write: the database re-checks the
  # condition on the row and at most one of them writes. Returns true when
  # this call wrote. Skips the query when the loaded value is already fresh.
  def record_seen!(now: Time.current, interval: LAST_SEEN_WRITE_INTERVAL)
    stale_before = now - interval
    return false if last_seen_at.present? && last_seen_at > stale_before

    written = self.class.where(id: id)
      .where("last_seen_at IS NULL OR last_seen_at <= ?", stale_before)
      .update_all(last_seen_at: now)
    return false unless written == 1

    self[:last_seen_at] = now
    clear_attribute_changes([ :last_seen_at ])
    true
  end

  def staff?
    admin? || instructor?
  end

  # Set on a verified legacy principal. Keep the stored role and its dirty
  # tracking intact when the principal saves profile or activity changes.
  attr_accessor :legacy_csg_role_ceiling
  attr_accessor :skip_legacy_csg_membership_on_create

  def role
    ceiling = legacy_csg_role_ceiling
    stored_role = super
    return stored_role unless ceiling && self.class.roles.fetch(ceiling) < self.class.roles.fetch(stored_role)

    ceiling
  end

  def admin? = role == "admin"
  def instructor? = role == "instructor"
  def student? = role == "student"

  # Flag-off, the legacy path reaches only CSG and unowned cohorts, never a
  # cohort another school provisioned.
  def accessible_cohorts(context: SchoolContext.current)
    if SchoolContext.enabled?
      context = SchoolContext.required(context, "User#accessible_cohorts")
      return context ? context.accessible_cohorts(self) : Cohort.none
    end

    return Cohort.none if archived?
    return Cohort.legacy_csg if admin?
    return assigned_cohorts.legacy_csg if instructor?

    Cohort.legacy_csg.where(id: enrollments.with_read_access.select(:cohort_id))
  end

  # Lists that check many records' owners (Support's follow-up and return
  # plans) load every instructor's assignments in one query instead of one
  # per row. Only those loaded instances use the result, for that request.
  def self.preload_assigned_cohort_ids(users)
    instructors = users.compact.select(&:instructor?)
    return if instructors.empty?

    assigned = CohortInstructorAssignment.where(user_id: instructors.map(&:id).uniq).pluck(:user_id, :cohort_id)
      .group_by(&:first).transform_values { |pairs| pairs.map(&:last).to_set }
    instructors.each { |user| user.instance_variable_set(:@preloaded_assigned_cohort_ids, assigned.fetch(user.id, Set.new)) }
  end

  def can_access_cohort?(cohort, context: SchoolContext.current)
    return SchoolContext.required(context, "User#can_access_cohort?")&.can_access_cohort?(self, cohort) == true if SchoolContext.enabled?

    return false if cohort.nil? || archived? || !cohort.legacy_csg?
    return true if admin?
    if instructor?
      return @preloaded_assigned_cohort_ids.include?(cohort.id) if @preloaded_assigned_cohort_ids

      return cohort_instructor_assignments.exists?(cohort_id: cohort.id)
    end

    enrollments.with_read_access.exists?(cohort_id: cohort.id)
  end

  def can_teach_cohort?(cohort, context: SchoolContext.current)
    if SchoolContext.enabled?
      context = SchoolContext.required(context, "User#can_teach_cohort?")
      return context&.staff? == true && can_access_cohort?(cohort, context: context)
    end

    staff? && can_access_cohort?(cohort)
  end

  def community_terms_accepted?
    CommunityPolicy.accepted?(self)
  end

  def blocked_relationship_with?(user)
    user.present? && blocked_relationship_user_ids.include?(user.id)
  end

  def blocked_relationship_user_ids
    @blocked_relationship_user_ids ||= user_blocks.pluck(:blocked_user_id) | blocks_received.pluck(:blocker_id)
  end

  private

  def validate_iana_time_zone
    TZInfo::Timezone.get(time_zone) if time_zone
  rescue TZInfo::InvalidTimezoneIdentifier
    errors.add(:time_zone, "must be an IANA time zone")
  end


  def create_legacy_csg_membership
    LegacyCsgMembership.create_after_backfill!(self)
  end

  def sync_legacy_csg_membership
    LegacyCsgMembership.sync!(self)
  end

  def reset_cable_connections
    CableConnectionReset.call(self)
  end

  def purge_ai_grading_for_deleted_user
    Ai::Grading::Purger.cleanup_for_deleted_user!(id)
  end

  def purge_study_helper_for_deleted_user
    StudyHelper::Purger.cleanup_for_deleted_user!(id)
  end

  def preserve_accepted_admin(destroying: false)
    continuity_attributes = %w[role archived_at clerk_id]
    return unless destroying || continuity_attributes.any? { |attribute| will_save_change_to_attribute?(attribute) }

    # Lock order: user row, then continuity advisory lock. Clerk acceptance and
    # other with_lock callers already hold the row. Never acquire it after the
    # advisory lock. Read fresh state without replacing this request's dirty edits.
    persisted = self.class.uncached { self.class.unscoped.lock.find_by(id: id) }
    return unless persisted&.admin? && !persisted.archived? && !persisted.invite_pending?
    return unless LegacyCsgMembership.authorize(persisted)&.admin?

    resulting = persisted.attributes.slice(*continuity_attributes)
    continuity_attributes.each do |attribute|
      resulting[attribute] = self[attribute] if will_save_change_to_attribute?(attribute)
    end
    removing_admin = destroying || resulting["role"] != "admin" || resulting["archived_at"].present? || resulting["clerk_id"].to_s.start_with?("pending_")
    return unless removing_admin

    # Acceptance, promotion and restoration cannot remove an accepted admin.
    # Only removals need serialization across different users; the count query
    # takes no user row locks while this transaction holds the advisory lock.
    self.class.connection.execute("SELECT pg_advisory_xact_lock(2026102201)")
    return if self.class.uncached { self.class.accepted_active_admins.where.not(id: id).exists? }

    errors.add(:base, "Cannot remove the last active admin who has accepted their invitation. Add another admin and have them sign in first.")
    throw :abort
  end

  def archive_or_detach_direct_conversations!
    direct_conversations.includes(:users, :workspace).find_each do |conversation|
      active_member_ids = conversation.users.reject { |user| user.archived_at.present? }.map(&:id)
      if active_member_ids.size <= 1
        conversation.update!(status: :archived)
      else
        active_member_key = DirectConversation.member_key_for(active_member_ids)
        existing_conversation = conversation.workspace.direct_conversations
          .where.not(id: conversation.id)
          .find_by(member_key: active_member_key)
        if existing_conversation
          conversation.update!(status: :archived)
          next
        end

        conversation.direct_conversation_members.where(user_id: id).destroy_all
        conversation.update!(member_key: active_member_key)
      end
    end
  end
end
