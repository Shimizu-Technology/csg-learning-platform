class AppReviewSandbox
  class Refused < StandardError; end

  REMOVE_HISTORY_MESSAGE = "Cohort history prevents removal. Leave the sandbox in place and revoke reviewer access separately.".freeze
  private_constant :REMOVE_HISTORY_MESSAGE

  KEY = AppReviewIsolation::KEY
  DEFAULT_EMAIL = "appreview@shimizu-technology.com".freeze
  NAME = "App Review Sandbox".freeze
  CLERK_CLAIM = "app_review_clerk_claim".freeze
  CLERK_CLAIM_DURATION = 2.minutes
  ACCESS_MONTHS = 24
  SUPPORT_WEEKS = 105
  OFF_FEATURES = %w[
    announcements certificates class_channels github_app github_sync github_webhooks
    github_reconciliation github_issue_delivery_v2 github_grade_suggestions help_requests
    interventions learner_nudges learning_plans office_hours private_meetings recordings
    self_paced_peer_space
  ].freeze
  FEATURES = OFF_FEATURES.index_with(false).freeze
  GENERATED_VALUES = {
    access_expires_at: "@apply_time + 24 months", support_expires_at: "@apply_time + 24 months",
    first_opened_at: "@apply_time", enrolled_at: "@apply_time", invited_at: "@apply_time",
    availability_changed_at: "@insert_time"
  }.freeze
  CONTENT = [
    [ "observing", "Observe a pattern", [
      [ "Find a repeating pattern", :reading, :text,
        "Goal: describe what repeats in a short sequence. Look at circle, square, circle, square. Read the shapes in pairs and say which pair repeats." ],
      [ "Write your own pattern", :exercise, :exercise,
        "Warm up: What is a sequence? How can you tell whether it repeats? Write a sequence of six shapes that repeats. In one sentence, explain which part repeats. Use invented examples." ]
    ] ],
    [ "explaining", "Explain a pattern", [
      [ "A rule someone can follow", :reading, :text,
        "Goal: explain a pattern in one sentence. Start with the part that repeats. Then say how often it repeats. Read your rule aloud and check whether it describes every item." ],
      [ "Quick quiz", :reading, :text,
        "Try these questions on your own. This quiz is ungraded.\n\n1. What repeats in triangle, star, star, triangle, star, star?\n2. Write a one-sentence rule that someone could use to extend the sequence." ]
    ] ]
  ].freeze

  def initialize(email: ENV.fetch("REVIEWER_EMAIL", DEFAULT_EMAIL), now: Time.current)
    @email = email.strip.downcase
    @now = now.change(usec: 0)
  end

  def plan
    read_only { inventory }
  end

  def apply
    write do
      report = inventory
      reject_drift!
      build(apply: true)
      inventory
      raise Refused, "Sandbox failed isolation checks" unless checks.values.all?

      report
    end
  end

  def verify
    read_only do
      inventory
      checks
    end
  end

  def remove
    write do
      inventory(allow_archived: true)
      reject_drift!
      [ @curriculum, @cohort, @workspace, @reviewer, @enrollment ].select(&:persisted?).each(&:lock!)
      raise Refused, "Clerk provisioning is in progress" if clerk_claim_active?
      assert_ownership!
      raise Refused, REMOVE_HISTORY_MESSAGE if @cohort.deletion_history?

      remove_reviewer_work!
      remove_cohort_records! if @cohort.persisted?
      clerk_identities = @reviewer.persisted? ? @reviewer.clerk_identities.pluck(:issuer, :clerk_user_id) : []
      @cohort.destroy! if @cohort.persisted?
      @curriculum.destroy! if @curriculum.persisted?
      if @reviewer.persisted?
        @reviewer.archive! unless @reviewer.archived?
        @reviewer.csg_membership&.destroy!
      end
      {
        status: "removed", reviewer_id: @reviewer.id, reviewer_email: @email,
        clerk_identities: clerk_identities.map { |issuer, subject| { issuer: issuer, subject: subject } },
        clerk_step: "In the matching Clerk instance, verify the email and Rails external ID, then delete only the reviewer identity."
      }
    end
  rescue ActiveRecord::RecordNotDestroyed => error
    raise unless error.record.equal?(@cohort) && @cohort.errors.of_kind?(:base, :retained_history)

    raise Refused, REMOVE_HISTORY_MESSAGE
  end

  def provision_clerk(password:)
    raise Refused, "Set REVIEWER_PASSWORD in the environment" if password.blank?

    environment = ClerkEnvironment.all.find(&:production?)
    raise Refused, "Configure the production Clerk issuer and secret" unless environment&.secret_key.present?

    claim = SecureRandom.uuid
    reviewer = write do
      inventory
      raise Refused, "Apply and verify the local sandbox first" unless checks.values.all?
      return "already attached (password unchanged)" if @reviewer.clerk_identities.exists?(issuer: environment.issuer)
      raise Refused, "Clerk provisioning is in progress" if clerk_claim_active?

      @cohort.update!(settings: @cohort.settings.merge(CLERK_CLAIM => {
        "token" => claim, "expires_at" => (Time.current + CLERK_CLAIM_DURATION).utc.iso8601
      }))
      @reviewer
    end

    provisioner = ClerkProductionProvisioner.new(environment: environment, apply: true)
    begin
      subject = provisioner.find_or_create_app_reviewer(reviewer, password: password)
      write do
        inventory
        unless clerk_claim_owned?(claim) && checks.values.all? && @reviewer.id == reviewer.id
          raise Refused, "Sandbox changed during Clerk provisioning; verify before retrying"
        end

        provisioner.attach_app_reviewer(@reviewer, subject)
        @cohort.update!(settings: @cohort.settings.except(CLERK_CLAIM))
      end
      "attached"
    rescue StandardError
      write do
        cohort = Cohort.find_by(public_slug: KEY)
        if AppReviewIsolation.cohort?(cohort) && cohort.settings.dig(CLERK_CLAIM, "token") == claim
          cohort.update!(settings: cohort.settings.except(CLERK_CLAIM))
        end
      end
      raise
    end
  end

  private

  def clerk_claim_active?
    @cohort.settings.dig(CLERK_CLAIM, "expires_at").to_s > Time.current.utc.iso8601
  end

  def clerk_claim_owned?(token)
    clerk_claim_active? && @cohort.settings.dig(CLERK_CLAIM, "token") == token
  end

  def read_only
    ActiveRecord::Base.while_preventing_writes do
      preflight!
      yield
    end
  end

  def write
    ApplicationRecord.transaction(requires_new: true) do
      preflight!
      # Serialize this operator workflow without locking the whole users table.
      ApplicationRecord.connection.execute("SELECT pg_advisory_xact_lock(hashtext('app-review-sandbox'))")
      yield
    end
  end

  def preflight!
    raise Refused, "Requires the flag-off CSG deployment (ACTIVE_SCHOOL_SLUGS empty)" if SchoolContext.enabled?
    raise Refused, "Requires the bootstrapped CSG school at ID 1" unless School.csg&.slug == School::CSG_SLUG
    raise Refused, "REVIEWER_EMAIL must be an email address" unless URI::MailTo::EMAIL_REGEXP.match?(@email)
  end

  def inventory(allow_archived: false)
    build(apply: false)
    @conflicts << "users##{@reviewer.id}.archived_at" if @reviewer.archived? && !allow_archived
    { writes: @writes, existing: @existing, conflicts: @conflicts }
  end

  def build(apply:)
    @apply = apply
    @writes, @existing, @conflicts = [], [], []
    sid = School::CSG_ID
    @curriculum = row(Curriculum, { school_id: sid, course_package_key: KEY },
      name: "#{NAME} — Synthetic", status: "draft", total_weeks: 2)
    modules = CONTENT.each_with_index.map do |(key, name, lessons), position|
      mod = row(CurriculumModule, { curriculum: @curriculum, course_package_key: key },
        school_id: sid, name: name, position: position, module_type: "workshop", total_days: 1)
      lessons.each_with_index do |(title, lesson_type, block_type, body), index|
        lesson = row(Lesson, { curriculum_module: mod, position: index },
          school_id: sid, curriculum_id: reference(@curriculum), title: title, lesson_type: lesson_type.to_s,
          release_day: 0, published: true, archived_at: nil, requires_submission: block_type == :exercise)
        row(ContentBlock, { lesson: lesson, position: 0 }, school_id: sid, curriculum_id: reference(@curriculum),
          block_type: block_type.to_s, body: body, solution: nil, metadata: {}, submission_config: {}, rubric_id: nil,
          submission_type: block_type == :exercise ? "text_submission" : nil)
      end
      mod
    end

    defaults = modules.to_h { |mod| [ reference(mod).to_s, { "assigned" => true, "unlocked" => true, "unlock_date_override" => nil } ] }
    @cohort = row(Cohort, { public_slug: KEY }, school_id: sid, curriculum: @curriculum, name: NAME,
      cohort_type: "workshop", status: "active", start_date: Date.new(2026, 1, 1), course_delivery: "self_paced",
      unlisted: true, public_checkout_enabled: false, requires_github: false, self_paced_access_months: ACCESS_MONTHS,
      self_paced_support_weeks: SUPPORT_WEEKS, settings: { KEY => true, "features" => FEATURES }, content_defaults: defaults)
    @workspace = row(Workspace, { slug: KEY }, school_id: sid, cohort: @cohort, name: NAME,
      workspace_type: "cohort", status: "active")

    @reviewer = reviewer
    @membership = row(SchoolMembership, { user: @reviewer, school_id: sid }, role: "student", state: "active")
    @enrollment = row(Enrollment, { user: @reviewer, cohort: @cohort }, school_id: sid,
      curriculum_id: reference(@curriculum), status: "active", self_paced_support_weeks: SUPPORT_WEEKS,
      **enrollment_dates)
    modules.each do |mod|
      row(ModuleAssignment, { enrollment: @enrollment, curriculum_module: mod }, school_id: sid,
        curriculum_id: reference(@curriculum), unlocked: true, availability_changed_at: "assigned automatically at insert")
    end
  end

  def reviewer
    existing = User.find_by(clerk_id: AppReviewIsolation::REVIEWER_LOCAL_ID)
    if User.where("LOWER(email) = ?", @email).where.not(id: existing ? [ existing.id ] : []).exists?
      raise Refused, "REVIEWER_EMAIL belongs to a different local account"
    end

    row(User, { clerk_id: AppReviewIsolation::REVIEWER_LOCAL_ID },
      email: @email, first_name: "App", last_name: "Reviewer", role: "student")
  end

  def enrollment_dates
    expires = @now + ACCESS_MONTHS.months
    { access_expires_at: expires, support_expires_at: expires, first_opened_at: @now,
      enrolled_at: @now, invited_at: @now }
  end

  def row(model, key, **attrs)
    available_key = key.values.none? { |value| value.is_a?(ApplicationRecord) && value.new_record? }
    matches = available_key ? model.where(key).limit(2).to_a : []
    raise Refused, "Ambiguous stable key in #{model.table_name}" if matches.many?

    record = matches.first
    if record
      @existing << { table: model.table_name, id: record.id, key: display(key) }
      attrs.except(*GENERATED_VALUES.keys).each do |name, expected|
        actual = record.public_send(name)
        actual = actual.except(CLERK_CLAIM) if model == Cohort && name == :settings
        @conflicts << "#{model.table_name}##{record.id}.#{name}" unless actual == expected
      end
      return record
    end

    attributes = key.merge(attrs)
    @writes << { table: model.table_name, operation: "insert", count: 1, attributes: display(attributes, model: model) }
    record = model.new(attributes.except(:availability_changed_at))
    label = display(key).values.join("/")
    record.define_singleton_method(:sandbox_reference) { "@#{model.table_name}[#{label}]" }
    record.save! if @apply
    record
  end

  def reference(record)
    record.id || record.sandbox_reference
  end

  def display(attributes, model: nil)
    attributes.to_h do |name, value|
      column = model&.reflect_on_association(name)&.foreign_key || name.to_s
      [ column, GENERATED_VALUES.fetch(name) { value.is_a?(ApplicationRecord) ? reference(value) : value } ]
    end
  end

  def reject_drift!
    raise Refused, "Stable keys matched conflicting attributes: #{@conflicts.join(', ')}" if @conflicts.any?
  end

  def remove_reviewer_work!
    return unless @enrollment.persisted?

    blocks = ContentBlock.where(lesson_id: @cohort.teaching_lessons(context: nil).select(:id))
    scope = { user_id: @reviewer.id, enrollment_id: @enrollment.id, content_block_id: blocks.select(:id) }
    submissions = Submission.where(scope)
    Notification.where(notifiable_type: "Submission", notifiable_id: submissions.select(:id)).delete_all
    submissions.find_each(&:destroy!)
    Progress.where(scope).find_each(&:destroy!)
  end

  def remove_cohort_records!
    conversations = DirectConversation.where(cohort_id: @cohort.id)
    channels = Channel.where(cohort_id: @cohort.id)
    conversations.lock.pluck(:id)
    channels.lock.pluck(:id)
    message_ids = Message.where(direct_conversation_id: conversations.select(:id))
      .or(Message.where(channel_id: channels.select(:id))).lock.pluck(:id)
    ContentReport.where(message_id: message_ids).find_each(&:destroy!)
    ActivityEvent.where(cohort_id: @cohort.id).delete_all
    EnrollmentRestart.where(cohort_id: @cohort.id, student_id: @reviewer.id).delete_all
  end

  def assert_ownership!
    return unless @reviewer.persisted? || @cohort.persisted? || @curriculum.persisted?

    unless ownership_intact?
      raise Refused, "Sandbox keys have outside memberships, enrollments, curriculum use or workspace members"
    end
  end

  def ownership_intact?
    !Enrollment.where(user_id: @reviewer.id).where.not(cohort_id: @cohort.id).exists? &&
      !Enrollment.where(cohort_id: @cohort.id).where.not(user_id: @reviewer.id).exists? &&
      !@reviewer.school_memberships.where.not(school_id: School::CSG_ID).exists? &&
      !@reviewer.workspace_memberships.exists? && !@workspace.workspace_memberships.exists? &&
      !DirectConversation.where(id: DirectConversationMember.where(user_id: @reviewer.id).select(:direct_conversation_id))
        .where.not(workspace_id: @workspace.id).exists? &&
      !DirectConversationMember.where(direct_conversation_id: @workspace.direct_conversations.select(:id))
        .where.not(user_id: AppReviewIsolation.staff.ids + [ @reviewer.id ]).exists? &&
      !Cohort.where(curriculum_id: @curriculum.id).where.not(id: @cohort.id).exists?
  end

  def checks
    return { "All expected sandbox rows and attributes" => false } unless @writes.empty? && @conflicts.empty?

    staff_ids = AppReviewIsolation.staff.ids.sort
    school_features = FeatureSwitches.school(read_only: true)
    features = FeatureSwitches.for(cohort: @cohort, school: school_features)
    lessons = @cohort.teaching_lessons(context: nil)
    blocks = ContentBlock.where(lesson_id: lessons.select(:id))
    other_cohorts = Cohort.where.not(id: @cohort.id)
    conversations = @workspace.direct_conversations
    {
      "All expected sandbox rows and attributes" => true,
      "Draft curriculum, unlisted cohort, checkout and GitHub disabled" =>
        @curriculum.draft? && @cohort.unlisted? && !@cohort.public_checkout_enabled? && !@cohort.requires_github?,
      "Reviewer only in the sandbox roster; no shared curriculum or community memberships" => ownership_intact?,
      "Reviewer active with only the sandbox cohort and workspace" =>
        !@reviewer.archived? && @reviewer.student? && @membership.student? && @membership.active? &&
        @enrollment.instructor_support_active? && @reviewer.accessible_cohorts.ids == [ @cohort.id ] &&
        Workspace.visible_for(@reviewer).ids == [ @workspace.id ],
      "Real learners cannot reach the cohort, workspace, channels or DM directory" =>
        ownership_intact? && @workspace.cohort? && !@workspace.channels.exists?,
      "DM directory limited to active CSG admins; conversations limited to the reviewer and those admins" =>
        staff_ids.any? && @workspace.messageable_users_for(@reviewer).ids.sort == staff_ids &&
        conversations.all? { |dm|
          members = dm.users.ids
          members.include?(@reviewer.id) && members.many? &&
            (members - staff_ids - [ @reviewer.id ]).empty? &&
            (dm.recipients.ids - members).empty?
        },
      "School-wide and other-cohort announcements exclude the reviewer" =>
        !SchoolRecipients.school_wide.exists?(id: @reviewer.id) &&
        !Announcement.new(audience: :global).recipients.exists?(id: @reviewer.id) &&
        other_cohorts.where(id: @reviewer.enrollments.select(:cohort_id)).none? { |cohort|
          Announcement.new(audience: :cohort, cohort: cohort).recipients.exists?(id: @reviewer.id)
        } &&
        !Announcement.visible_for(@reviewer).exists?,
      "Other cohort rosters exclude the reviewer" =>
        !Enrollment.where(cohort_id: other_cohorts.select(:id), user_id: @reviewer.id).exists?,
      "Four available synthetic lessons and zero answer keys" =>
        @curriculum.modules.count == 2 && lessons.count == 4 && blocks.count == 4 &&
        !blocks.where.not(solution: [ nil, "" ]).exists? && !KnowledgeCheck.where(content_block_id: blocks.select(:id)).exists? &&
        !ExerciseCheckPolicy.where(content_block_id: blocks.select(:id)).exists? &&
        lessons.all? { |lesson| lesson.available?(@cohort, @enrollment.module_assignments.find_by(module_id: lesson.module_id)) },
      "Peer features and nudges off; self-paced excluded from unlock digests" =>
        OFF_FEATURES.none? { |key| features[key] } && @cohort.self_paced?
    }
  end
end
