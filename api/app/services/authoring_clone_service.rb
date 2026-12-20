require "digest"

# Each request and its durable receipt commit together. The request lock is
# scoped to the actor, so simultaneous retries cannot insert duplicate trees.
class AuthoringCloneService
  class Invalid < StandardError; end
  class Conflict < StandardError; end
  Result = Data.define(:record, :replayed, :chat_issues) do
    def initialize(record:, replayed:, chat_issues: nil)
      super
    end
  end
  RUNNING_COPY_ONLY_FIELDS = %w[end_date staff_ids staff_confirmed].freeze
  COHORT_COPY_FIELDS = (%w[name client_request_id start_date] + RUNNING_COPY_ONLY_FIELDS).freeze

  def initialize(user:, kind:, source_id:, attributes:, context: SchoolContext.current)
    @user, @kind, @source_id = user, kind, source_id.to_i
    @attributes = attributes.to_h.stringify_keys
    @scoped = SchoolContext.enabled?
    @context = context if @scoped && context&.for_user?(user)
  end

  def call
    raise SchoolContext::Denied if @scoped && !@context&.admin?

    request_id = @attributes["client_request_id"].to_s
    raise Invalid, "client_request_id must be 8–64 letters, digits, hyphens or underscores" unless request_id.match?(/\A[a-zA-Z0-9_-]{8,64}\z/)

    fingerprint = fingerprint_for(legacy_options)
    ApplicationRecord.transaction do
      connection = ApplicationRecord.connection
      connection.execute("SET LOCAL lock_timeout = '5s'")
      connection.execute("SET LOCAL statement_timeout = '30s'")
      if @kind == "cohort" && @context
        if FeatureSwitches.for_school_id(@context.school_id)["class_templates"]
          lock_template_school!
          next copy_running_cohort(request_id, fingerprint)
        end
        # A completed copy remains replayable after the school turns the switch off.
        receipt = find_receipt(request_id)
        if receipt&.definition_map&.key?("chat_issues")
          next replay(receipt, copy_fingerprint)
        end
      end

      lock_template_school! if @kind == "class_template"
      lock_key = @scoped ? "authoring-clone:#{@context.school_id}:#{@user.id}:#{request_id}" : "authoring-clone:#{@user.id}:#{request_id}"
      connection.execute("SELECT pg_advisory_xact_lock(hashtextextended(#{connection.quote(lock_key)}, 0))")
      if (receipt = find_receipt(request_id))
        next replay(receipt, receipt.definition_map.key?("chat_issues") ? copy_fingerprint : fingerprint)
      end
      if @kind == "cohort" && @attributes.keys.intersect?(RUNNING_COPY_ONLY_FIELDS)
        raise Invalid, "Cohort setup copying is unavailable for the selected school"
      end
      raise Invalid, "Name is required" if @attributes["name"].to_s.strip.blank?
      if @kind == "class_template" && !@attributes["name"].is_a?(String)
        raise Invalid, "Choose a cohort name"
      end

      if @kind == "class_template"
        next create_from_template(request_id, fingerprint)
      end

      source = scoped_source_model(@kind).find(@source_id)
      curriculum_id = @kind == "curriculum" ? source.id : source.curriculum_id
      destination_id = @kind == "module" ? integer!("curriculum_id") : curriculum_id
      # Verify same-school destination before taking any storage or curriculum locks.
      curriculum_scope.find(destination_id) if @kind == "module"
      # Storage locks precede row locks, as in LessonDuplicate. One SQL call
      # locks all distinct keys; object checks are storage requests, not SQL.
      copying_content = @kind != "cohort" || @attributes["clone_curriculum"] == true
      keys = copying_content ? video_keys(curriculum_id, source) : []
      @verified_video_keys = keys
      if keys.any? && S3Service.configured?
        sql = ApplicationRecord.sanitize_sql_array([
          "SELECT pg_advisory_xact_lock(hashtextextended(key, 0)) FROM unnest(ARRAY[?]::text[]) AS keys(key) ORDER BY key", keys
        ])
        connection.execute(sql)
        keys.each do |key|
          raise Invalid, "A hosted video could not be verified in storage" unless S3ObjectCleanup.managed_key?(key) && S3Service.object_exists?(key)
        end
      end
      [ curriculum_id, destination_id ].uniq.sort.each { |id| lock_curriculum!(id) }
      raise Conflict, "Content changed during the clone. Try again." if copying_content && (video_keys(curriculum_id, source) - keys).any?

      source.reload
      raise Conflict, "The source moved to another curriculum. Reload and try again." if @kind != "curriculum" && source.curriculum_id != curriculum_id

      tree = nil
      record = case @kind
      when "curriculum"
        AuthoringContentClone.new(source: source, name: @attributes["name"].strip, context: @context, verified_video_keys: @verified_video_keys).call
      when "module"
        destination = curriculum_scope.find(destination_id)
        position = integer!("position")
        position_modules!(destination, position)
        tree = AuthoringContentClone.new(source: source.curriculum, name: @attributes["name"].strip, module_id: source.id, destination: destination, position: position, context: @context, verified_video_keys: @verified_video_keys)
        tree.call
      when "cohort"
        # Also blocks child-config FK inserts while its shape is copied.
        source.lock!("FOR UPDATE")
        ensure_cohort_dates_can_rebase!(source)
        clone_cohort(source)
      end
      AuthoringClone.create!(
        user: @user,
        school_id: @context&.school_id || source.school_id,
        client_request_id: request_id,
        fingerprint: fingerprint,
        record_type: record.class.name,
        record_id: record.id,
        definition_map: tree&.definition_map || {}
      )
      Result.new(record: record, replayed: false)
    end
  rescue ActiveRecord::RecordNotUnique
    raise Conflict, "This request ID was already used. Try again."
  rescue ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked
    raise Conflict, "Someone is saving changes. Nothing was cloned. Try again."
  end

  private

  def legacy_options
    case @kind
    when "class_template" then canonical_options(@attributes)
    when "cohort" then @attributes.except(*RUNNING_COPY_ONLY_FIELDS).sort
    else @attributes.sort
    end
  end

  def fingerprint_for(options)
    Digest::SHA256.hexdigest([ @kind, @source_id, options ].to_json)
  end

  def copy_fingerprint
    options = @attributes.slice(*COHORT_COPY_FIELDS, "clone_curriculum")
    if options["staff_ids"].is_a?(Array) && options["staff_ids"].all?(Integer)
      options["staff_ids"] = options["staff_ids"].uniq.sort
    end
    fingerprint_for(canonical_options(options))
  end

  def replay(receipt, fingerprint)
    raise Conflict, "This request ID was already used with different clone options" unless receipt.fingerprint == fingerprint

    record = scoped_model(receipt.record_type).find_by(id: receipt.record_id)
    issues = receipt.definition_map["chat_issues"]
    if !record && (@kind == "class_template" || issues)
      raise Conflict, "The draft created by this request has been deleted. Start a new submission."
    end
    raise ActiveRecord::RecordNotFound unless record

    Result.new(record: record, replayed: true, chat_issues: issues)
  end

  def copy_running_cohort(request_id, legacy_fingerprint)
    fingerprint = copy_fingerprint
    if (receipt = find_receipt(request_id))
      if !receipt.definition_map.key?("chat_issues") && !@attributes.keys.intersect?(RUNNING_COPY_ONLY_FIELDS)
        fingerprint = legacy_fingerprint
      end
      return replay(receipt, fingerprint)
    end

    unless @attributes["name"].is_a?(String) && @attributes["name"].strip.present?
      raise Invalid, "Choose a cohort name"
    end
    raise Invalid, "Use the existing curriculum when copying cohort setup" if @attributes["clone_curriculum"] == true

    source = cohort_scope.find(@source_id)
    curriculum_id = source.curriculum_id
    lock_curriculum!(curriculum_id)
    source = cohort_scope.lock("FOR NO KEY UPDATE").find(@source_id)
    if source.curriculum_id != curriculum_id
      raise Conflict, "The source moved to another curriculum. Reload and try again."
    end

    ensure_cohort_dates_can_rebase!(source)
    record, issues = RunningCohortCopy.new(source: source, actor: @user, attributes: @attributes, context: @context).call
    AuthoringClone.create!(
      user: @user, school_id: @context.school_id, client_request_id: request_id, fingerprint: fingerprint,
      record_type: "Cohort", record_id: record.id, definition_map: { chat_issues: issues }
    )
    Result.new(record: record, replayed: false, chat_issues: issues)
  end

  def ensure_cohort_dates_can_rebase!(source)
    # A new cohort has a new calendar. Published dates and their skip-date
    # causes describe the source cohort, including any frozen history.
    if source.cohort_learning_date_adjustments.exists?
      raise Invalid, "This cohort has published learning date adjustments. Its schedule cannot be copied to new dates."
    end
  end

  def canonical_options(value)
    if value.is_a?(Hash)
      value.keys.sort.to_h { |key| [ key, canonical_options(value.fetch(key)) ] }
    elsif value.is_a?(Array)
      value.map { |item| canonical_options(item) }
    else
      value
    end
  end

  def lock_template_school!
    ClassTemplateCohortSetup.require_enabled!(@context)
    School.where(id: @context.school_id).lock("FOR NO KEY UPDATE").pick(:id)
    ClassTemplateCohortSetup.require_enabled!(@context)
    unless ClassTemplateCohortSetup.eligible_staff(@context).admin.exists?(id: @context.membership_id, user_id: @user.id)
      raise SchoolContext::Denied
    end
  end

  def create_from_template(request_id, fingerprint)
    template = @context.scope(ClassTemplate).find(@source_id)
    raise Invalid, "This class template has been archived" if template.head.archived_at?

    curriculum = curriculum_scope.where.not(status: :archived).lock.find(template.curriculum_id)
    record = ClassTemplateCohortSetup.new(template: template, curriculum: curriculum, actor: @user,
      attributes: @attributes, context: @context).call
    AuthoringClone.create!(
      user: @user, school_id: @context.school_id, client_request_id: request_id,
      fingerprint: fingerprint, record_type: "Cohort", record_id: record.id, definition_map: {}
    )
    Result.new(record: record, replayed: false)
  end

  def find_receipt(request_id)
    if @scoped
      @context.scope(AuthoringClone).find_by(user: @user, client_request_id: request_id)
    else
      AuthoringClone.find_by(user: @user, client_request_id: request_id)
    end
  end

  def curriculum_scope
    @scoped ? @context.scope(Curriculum) : Curriculum.all
  end

  def module_scope
    @scoped ? @context.scope(CurriculumModule).where(curriculum_id: curriculum_scope.select(:id)) : CurriculumModule.all
  end

  def cohort_scope
    @scoped ? @context.cohorts : Cohort.all
  end

  def scoped_source_model(kind)
    { "curriculum" => curriculum_scope, "module" => module_scope, "cohort" => cohort_scope }.fetch(kind)
  end

  def scoped_model(record_type)
    { "Curriculum" => curriculum_scope, "CurriculumModule" => module_scope, "Cohort" => cohort_scope }.fetch(record_type)
  end

  def lock_curriculum!(id)
    locked = curriculum_scope.where(id: id).lock("FOR UPDATE").pick(:id)
    return if locked

    raise ActiveRecord::RecordNotFound.new("Couldn't find Curriculum with 'id'=#{id}", "Curriculum", "id", id)
  end

  # Existing positions can have gaps or ties. Treat the requested position as
  # an outline index and normalize the remaining modules in one UPDATE.
  def position_modules!(destination, position)
    ids = (@scoped ? @context.scope(destination.modules) : destination.modules).reorder(:position, :id).pluck(:id)
    raise Invalid, "Position must be between 0 and the number of modules" unless position.between?(0, ids.size)
    return if ids.empty?

    positions = ids.each_index.map { |index| index >= position ? index + 1 : index }
    connection = ApplicationRecord.connection
    connection.update("UPDATE modules SET position = ordering.position, updated_at = #{connection.quote(Time.current)} " \
      "FROM unnest(ARRAY[#{ids.join(',')}]::bigint[], ARRAY[#{positions.join(',')}]::integer[]) AS ordering(id, position) WHERE modules.id = ordering.id")
  end

  def integer!(key)
    value = Integer(@attributes[key].to_s, 10, exception: false)
    raise Invalid, "#{key.humanize} must be an integer" unless value

    value
  end

  def video_keys(curriculum_id, source)
    blocks = (@scoped ? @context.scope(ContentBlock) : ContentBlock.all)
      .joins(lesson: :curriculum_module).where(modules: { curriculum_id: curriculum_id }).merge(module_scope)
    if @scoped
      blocks = blocks.where(modules: { id: source.id }) if source.is_a?(CurriculumModule)
      records = blocks.to_a
      S3ObjectCleanup.authorize_video_copy!(records, context: @context)
      return records.flat_map { |block| S3ObjectCleanup.video_keys(block) }.uniq.sort
    end

    blocks.where.not(s3_video_key: [ nil, "" ]).distinct.order(:s3_video_key).pluck(:s3_video_key)
  end

  def clone_cohort(source)
    start_date = Date.iso8601(@attributes["start_date"].to_s)
    raise Invalid, "Choose a future start date" unless start_date > LearningCalendar.today(school_id: source[:school_id])
    raise Invalid, "clone_curriculum must be true or false" unless [ true, false ].include?(@attributes["clone_curriculum"])

    if !@attributes["clone_curriculum"] && source.curriculum.archived?
      raise Invalid, "This curriculum is archived. Choose Clone the curriculum too to create a draft."
    end
    if @scoped
      incomplete_cohort =
        CohortModuleSchedule.where(cohort_id: source.id)
          .where("school_id IS DISTINCT FROM ? OR curriculum_id IS DISTINCT FROM ?", source.school_id, source.curriculum_id).exists? ||
        CohortModuleSubmissionWindow.where(cohort_id: source.id)
          .where("school_id IS DISTINCT FROM ? OR curriculum_id IS DISTINCT FROM ?", source.school_id, source.curriculum_id).exists?
      raise Invalid, "Source cohort ownership is incomplete and cannot be cloned until backfill finishes" if incomplete_cohort
    end
    # Preserve the source's week structure, including breaks, independently
    # of the kickoff weekday. All dated events keep their weekday/wall time.
    days = (start_date.beginning_of_week(:monday) - source.start_date.beginning_of_week(:monday)).to_i
    tree = if @attributes["clone_curriculum"]
      AuthoringContentClone.new(source: source.curriculum, name: "#{@attributes['name'].strip} curriculum", context: @context, verified_video_keys: @verified_video_keys)
    end
    curriculum = tree ? tree.call : source.curriculum
    map = tree&.module_map || {}
    settings = source.settings.deep_dup
    # Class recordings and class-resource history belong to the old cohort.
    settings.except!("recordings", "class_resources", "announcements")
    # AI feature opt-ins aren't copied: the new cohort opts in through the
    # audited feature settings gate, against its own course.
    settings["features"] = settings["features"].except(*Ai::Features::SWITCH_KEYS.values) if settings["features"].is_a?(Hash)
    settings["module_github_config"] = remap_keys(settings["module_github_config"], map) if settings["module_github_config"].is_a?(Hash)
    defaults = remap_keys(source.content_defaults, map)
    defaults&.each_value do |value|
      value["unlock_date_override"] = (Date.iso8601(value["unlock_date_override"]) + days).iso8601 if value["unlock_date_override"].present?
    end
    attributes = source.attributes.except("id", "created_at", "updated_at", "public_slug", "class_template_id", "class_setup_snapshot", "checkout_test_student_id")
      .merge("name" => @attributes["name"].strip, "start_date" => start_date, "status" => "upcoming",
        "curriculum_id" => curriculum.id, "settings" => settings, "content_defaults" => defaults, "public_checkout_enabled" => false)
    %w[end_date guided_access_ends_on guided_support_ends_on].each { |key| attributes[key] = source[key] && source[key] + days }
    support_id = attributes.delete("support_instructor_id")
    cohort = Cohort.create!(attributes)
    if support_id && eligible_support_instructor?(support_id)
      # Membership must exist before Cohort validates its support instructor.
      # Deliberately use default (no authoring grant) assignment attributes.
      cohort.cohort_instructor_assignments.create!(user_id: support_id)
      cohort.update!(support_instructor_id: support_id)
    end
    copy_module_schedules!(source, cohort, map, days)
    [ CohortModuleSubmissionWindow, OfficeHour, PrivateMeetingConfig ].each do |model|
      scope = (@scoped && model == CohortModuleSubmissionWindow) ? @context.scope(model) : model
      rows = scope.where(cohort_id: source.id).order(:id).map do |record|
        row = record.attributes.except("id").merge("cohort_id" => cohort.id, "created_at" => Time.current, "updated_at" => Time.current)
        row["module_id"] = map.fetch(row["module_id"], row["module_id"]) if row.key?("module_id")
        row["school_id"] = cohort.school_id if row.key?("school_id")
        row["curriculum_id"] = cohort.school_id ? cohort.curriculum_id : nil if row.key?("curriculum_id")
        %w[starts_at ends_at submissions_close_at].each { |key| row[key] = shift_time(row[key], days, row["timezone"]) if row[key] }
        row
      end
      rows.each_slice(500) { |batch| model.insert_all!(batch) }
    end
    cohort
  rescue Date::Error
    raise Invalid, "Choose a valid start date"
  end

  def eligible_support_instructor?(support_id)
    return true unless @scoped

    @context.memberships.active.instructor.joins(:user).merge(User.not_archived).exists?(user_id: support_id)
  end

  def copy_module_schedules!(source, cohort, map, days)
    schedule_scope = @scoped ? @context.scope(source.cohort_module_schedules) : source.cohort_module_schedules
    overrides = schedule_scope.index_by(&:module_id)
    rows = source.teaching_modules(context: @context).reorder(:id).filter_map do |mod|
      next if source.content_defaults && !source.content_defaults.dig(mod.id.to_s, "assigned") && !overrides.key?(mod.id)

      override = overrides[mod.id]
      unless override
        inherited = mod.legacy_start_date_for(cohort)
        # Legacy inheritance adds offsets to kickoff without weekday snapping.
        # Preserve it when valid, so later kickoff edits still move the module.
        next if (inherited.wday + 6) % 7 == mod.first_scheduled_day_index
      end

      # A wrong-weekday inherited date needs a pinned, valid schedule until
      # inheritance itself supports weekday alignment. Explicit overrides stay
      # explicit even when their date happens to equal the inherited date.
      anchor = override&.start_date || mod.legacy_start_date_for(source)
      row = {
        cohort_id: cohort.id, module_id: map.fetch(mod.id, mod.id),
        start_date: mod.next_start_date_on_or_after(anchor + days),
        created_at: Time.current, updated_at: Time.current
      }
      if cohort.school_id
        row[:school_id] = cohort.school_id
        row[:curriculum_id] = cohort.curriculum_id
      end
      row
    end
    rows.each_slice(500) { |batch| CohortModuleSchedule.insert_all!(batch) }
  end

  def remap_keys(value, map)
    value&.deep_dup&.to_h { |key, item| [ map.fetch(key.to_i, key).to_s, item ] }
  end

  # Preserve local wall time across a daylight-saving boundary.
  def shift_time(value, days, timezone)
    fallback_zone = @scoped ? (@school_time_zone ||= School.where(id: @context.school_id).pick(:time_zone)) : nil
    value.in_time_zone(timezone.presence || fallback_zone || Rails.application.config.x.school.time_zone).advance(days: days)
  end
end
