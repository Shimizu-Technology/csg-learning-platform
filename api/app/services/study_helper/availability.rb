module StudyHelper
  # Whether a learner may use the study helper on one exercise block of one
  # cohort right now. The one check behind the panel: the lesson page reads it
  # per block (panel state), and a helper turn runs it on the request, again
  # just before each provider call (ProviderCall, which won't dispatch
  # without it) and again before a reply is served. Every check reloads the
  # learner, membership, cohort, switches, enrollment and block from the
  # database, past the query cache and SchoolSetting::RequestCache
  # (Switches.fresh_read), so a change made between two points closes the
  # later one, even within one request.
  #
  # All of these must hold (spec "Where the panel appears"):
  # - the learner is signed in at the cohort's school as a learner (not staff,
  #   not an observer) with an active membership, and the block belongs to
  #   the cohort's course;
  # - the school switch, its own approval and the cohort opt-in (Switches);
  # - the worrying-message text has no placeholder left to fill in
  #   (WorryingText.pending?), so the placeholder never reaches a learner;
  # - a gate record for the running version set (StudyHelperGateRecord);
  # - an active enrollment in this cohort (paused, completed, dropped and
  #   access-expired enrollments are closed) that may read the lesson now
  #   (LessonReadAccess). Instructor support ending doesn't close it;
  # - a readiness record and no study_helper exclusion (a grading exclusion
  #   doesn't count);
  # - the block is an exercise or code challenge set to Hints on, with a
  #   staff solution;
  # - a passing block check for the block's current fingerprint under the
  #   running fingerprint version and version set (a gate fixture or a block
  #   check, including ones a cohort copy carried over);
  # - the course's protection is complete (CourseProtection);
  # - the payload screen can send the block's authored content and the
  #   course's (AuthoredScreen): a block on authored content closes the
  #   panel on the block, since the learner can't fix it.
  #
  # Returns a Result: available, or the first reason code that closes it.
  # Reason codes are for the server, staff tools and logs. The lesson page
  # gets only the panel state, never the reason.
  class Availability
    NO_SCHOOL_CONTEXT = "no_school_context".freeze
    OTHER_SCHOOL = "other_school".freeze
    OBSERVER = "observer".freeze
    NOT_LEARNER = "not_learner".freeze
    BLOCK_NOT_IN_COURSE = "block_not_in_course".freeze
    NOT_ENROLLED = "not_enrolled".freeze
    ENROLLMENT_CLOSED = "enrollment_closed".freeze
    LESSON_NOT_READABLE = "lesson_not_readable".freeze
    NOT_READY = "not_ready".freeze
    EXCLUDED = "excluded".freeze
    NOT_EXERCISE = "not_exercise".freeze
    NOT_HINTS_ON = "not_hints_on".freeze
    MISSING_SOLUTION = "missing_solution".freeze
    BLOCK_CHANGED = "block_changed".freeze
    NO_BLOCK_CHECK = "no_block_check".freeze
    AUTHORED_CONTENT_BLOCKED = "authored_content_blocked".freeze
    WORRYING_TEXT_PENDING = CourseReadiness::WORRYING_TEXT_PENDING

    # Every code, in the order the check reaches them.
    REASONS = [
      NO_SCHOOL_CONTEXT, OTHER_SCHOOL, OBSERVER, NOT_LEARNER,
      Switches::SCHOOL_NOT_APPROVED, Switches::SCHOOL_NOT_ENABLED, Switches::COHORT_NOT_OPTED_IN, WORRYING_TEXT_PENDING,
      BLOCK_NOT_IN_COURSE, CourseReadiness::NO_GATE_RECORD, NOT_ENROLLED, ENROLLMENT_CLOSED,
      NOT_READY, EXCLUDED, LESSON_NOT_READABLE, NOT_EXERCISE, NOT_HINTS_ON, MISSING_SOLUTION, BLOCK_CHANGED,
      NO_BLOCK_CHECK, *CourseProtection::REASONS, AUTHORED_CONTENT_BLOCKED
    ].freeze

    # Where a check runs. Recorded on Unavailable so a turn can tell where it
    # closed.
    POINTS = %i[page request dispatch serve].freeze

    Result = Data.define(:reason) do
      def self.available = new(reason: nil)

      def available? = reason.nil?
      def unavailable? = !available?
    end

    class Unavailable < StandardError
      attr_reader :reason, :point

      def initialize(reason, point:)
        @reason = reason
        @point = point
        super("The study helper isn't available (#{reason}) at #{point}")
      end
    end

    # What one helper turn is about: the learner, their school context, the
    # cohort and the block. A turn builds it once and passes it to every
    # point, so the request, dispatch and serve checks can't drift apart.
    Subject = Data.define(:user, :context, :cohort, :block) do
      def check = Availability.check(user: user, context: context, cohort: cohort, block: block)

      def require!(point:) = Availability.require!(user: user, context: context, cohort: cohort, block: block, point: point)
    end

    def self.check(user:, context:, cohort:, block:)
      new(user: user, context: context, cohort: cohort).check_blocks([ block ]).values.first || Result.new(reason: BLOCK_NOT_IN_COURSE)
    end

    # check for every block of one lesson the learner is reading, keyed by
    # block id, with the learner and course parts read once.
    def self.check_lesson(user:, context:, cohort:, blocks:)
      new(user: user, context: context, cohort: cohort).check_blocks(blocks)
    end

    # Raises Unavailable with the reason when the check fails.
    def self.require!(user:, context:, cohort:, block:, point:)
      raise ArgumentError, "Unknown availability point: #{point.inspect}" unless POINTS.include?(point)

      result = check(user: user, context: context, cohort: cohort, block: block)
      raise Unavailable.new(result.reason, point: point) if result.unavailable?

      result
    end

    def initialize(user:, context:, cohort:)
      @user_id = user&.id
      @context = context
      @cohort_id = cohort&.id
    end

    def check_blocks(blocks)
      ids = Array(blocks).filter_map { |block| block.respond_to?(:id) ? block.id : block }.uniq
      return {} if ids.empty?

      Switches.fresh_read { check_loaded_blocks(ids) }
    end

    private

    def check_loaded_blocks(ids)
      closed = learner_reason
      return ids.index_with { Result.new(reason: closed) } if closed

      loaded = ContentBlock.includes(lesson: :curriculum_module)
        .where(id: ids, school_id: @cohort.school_id, curriculum_id: @cohort.curriculum_id).index_by(&:id)
      ids.index_with do |id|
        block = loaded[id]
        next Result.new(reason: BLOCK_NOT_IN_COURSE) unless block && block.lesson&.curriculum_module&.curriculum_id == @cohort.curriculum_id

        Result.new(reason: course_reason || lesson_reason(block.lesson) || block_reason(block) || protection_reason || authored_reason(block))
      end
    end

    # Who is asking, at which school, and the cohort's switches.
    def learner_reason
      return NO_SCHOOL_CONTEXT unless @context && @user_id && @cohort_id

      @user = User.find_by(id: @user_id)
      return NO_SCHOOL_CONTEXT unless @context.for_user?(@user)

      @cohort = Cohort.find_by(id: @cohort_id)
      return OTHER_SCHOOL unless @cohort && @cohort.school_id == @context.school_id

      membership = SchoolMembership.active.find_by(id: @context.membership_id, school_id: @context.school_id, user_id: @user_id)
      return OTHER_SCHOOL unless membership
      return OBSERVER if membership.observer?
      return NOT_LEARNER unless membership.student?

      Switches.closed_reason(@cohort) || (WORRYING_TEXT_PENDING if WorryingText.pending?)
    end

    # The course parts: its gate record, and the learner's enrollment,
    # readiness and exclusion. Once per check.
    def course_reason
      return @course_reason if defined?(@course_reason)

      @course_reason = read_course_reason
    end

    def read_course_reason
      return CourseReadiness::NO_GATE_RECORD unless StudyHelperGateRecord.current?(@cohort.curriculum)

      @enrollment = Enrollment.for_school(context: @context).find_by(user_id: @user_id, cohort_id: @cohort.id)
      return NOT_ENROLLED unless @enrollment
      return ENROLLMENT_CLOSED unless @enrollment.active?
      return NOT_READY unless StudyHelperReadiness.exists?(school_id: @cohort.school_id, user_id: @user_id)

      excluded = AiLearnerExclusion.for_school_feature(@cohort.school_id, Switches::FEATURE_KEY).active.exists?(user_id: @user_id)
      EXCLUDED if excluded
    end

    # The lesson read rule for this cohort, once per lesson. It allows a
    # paused or completed enrollment to read; course_reason already closed
    # those, and the enrollment it found must be the one checked there.
    def lesson_reason(lesson)
      @lesson_reasons ||= {}
      @lesson_reasons.fetch(lesson.id) do
        access = LessonReadAccess.check(@user, lesson, cohort_id: @cohort.id, context: @context)
        @lesson_reasons[lesson.id] = access.allowed? && access.enrollment&.id == @enrollment.id ? nil : LESSON_NOT_READABLE
      end
    end

    def block_reason(block)
      return NOT_EXERCISE unless block.exercise_like?
      return NOT_HINTS_ON unless block.study_helper_setting_hints_on?
      return MISSING_SOLUTION if block.solution.to_s.strip.empty?

      fingerprints = StudyHelperBlockCheck.where(
        school_id: block.school_id, curriculum_id: block.curriculum_id, content_block_id: block.id, passed: true,
        version_set_digest: VersionSet.current_digest, fingerprint_version: BlockFingerprint::VERSION
      ).distinct.pluck(:fingerprint)
      return NO_BLOCK_CHECK if fingerprints.empty?

      BLOCK_CHANGED unless fingerprints.include?(BlockFingerprint.for(block))
    end

    # The course part once per check, then the block's own.
    def authored_reason(block)
      @course_authored_blocked = AuthoredScreen.course_reasons(@cohort.curriculum).any? unless defined?(@course_authored_blocked)
      AUTHORED_CONTENT_BLOCKED if @course_authored_blocked || AuthoredScreen.block_reasons(block).any?
    end

    def protection_reason
      return @protection_reason if defined?(@protection_reason)

      problems = CourseProtection.problems(@cohort.curriculum)
      @protection_reason = CourseProtection::REASONS.find { |reason| problems.any? { |problem| problem.reason == reason } }
    end
  end
end
