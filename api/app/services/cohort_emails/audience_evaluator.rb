module CohortEmails
  # One progress evaluation decides whether a learner receives a template and
  # which copy they get. Variants split learners by complementary progress
  # conditions. A matching variant replaces the main message, and a turned-off
  # variant skips its group instead of falling back to the main message.
  # Unknown progress never counts as "Hasn't started", and a learner with no
  # recorded work is not behind while the scope has no released lesson.
  class AudienceEvaluator
    SKIP = :skip
    UNKNOWN = :unknown

    # Progress conditions apply only to learners with a readable projection.
    # Pending invitees and staff-only recipients never qualify.
    def self.progress_rules?(rules)
      rules.dig("audience", "progress_filter").present? || Array(rules["variants"]).any?
    end

    # Whether this template sends copy chosen for learners with no recorded
    # work, as `choose` does: through a "Hasn't started" filter, or through
    # variants whose "Hasn't started" group is not turned off. That
    # access-help case overlaps the inactivity reminders.
    def self.reaches_not_started?(rules)
      filter = rules.dig("audience", "progress_filter")
      variants = Array(rules["variants"])
      return false if filter == "started"
      return filter == "not_started" if variants.empty?

      branch = variants.find { |variant| variant["progress_filter"] == "not_started" }
      branch.nil? || branch["enabled"] == true
    end

    def self.sends?(choice) = choice != SKIP && choice != UNKNOWN

    def initialize(rules, progress, enabled: ->(variant) { variant.fetch("enabled") })
      @rules, @progress, @enabled = rules, progress, enabled
    end

    # Returns nil for the main message, the chosen variant, SKIP or UNKNOWN.
    # `on` is a later school date whose releases decide whether a learner
    # without work can be behind, for estimating a future send. Dispatch
    # leaves it out and uses the projection's own date.
    def choose(projection, on: nil)
      filter = @rules.dig("audience", "progress_filter")
      variants = @rules.fetch("variants")
      progress = filter || variants.any?
      return UNKNOWN if projection.nil? && progress
      return SKIP unless @progress.matches?(filter, projection)
      return SKIP if progress && !@progress.matches?("started", projection) && !@progress.released_lesson?(projection, on:)

      variant = variants.find { |item| @progress.matches?(item.fetch("progress_filter"), projection) }
      return unless variant

      @enabled.call(variant) ? variant : SKIP
    end

    # Learner progress for a dispatch pass, read in a fixed number of queries
    # before authorization. A prefetched projection is reused only for the
    # enrollment authorization locks, with the same school switches and on
    # the same school date as the authorization instant.
    class Prefetch
      # Pairs are [cohort_id, recipient_user_id] for first attempts that need progress.
      def initialize(school_id, pairs, now:)
        @projections = {}
        return if pairs.empty?

        school = School.find(school_id)
        @features = FeatureSwitches.for_setting(SchoolSetting.find_by(school_id:), school_id:, school_slug: school.slug)
        wanted = pairs.to_set
        # Mirrors the active enrollment that authorization locks for each recipient.
        enrollments = Enrollment.joins(:cohort)
          .where(school_id:, status: :active, cohort_id: pairs.map(&:first).uniq, user_id: pairs.map(&:last).uniq)
          .where("enrollments.curriculum_id = cohorts.curriculum_id")
          .where("enrollments.access_expires_at IS NULL OR enrollments.access_expires_at > ?", now)
          .order(:id).to_a
          .select { |enrollment| wanted.include?([ enrollment.cohort_id, enrollment.user_id ]) }
          .uniq { |enrollment| [ enrollment.cohort_id, enrollment.user_id ] }
        @projections = read(enrollments, now)
        @enrollments = enrollments.select { |enrollment| @projections.key?(enrollment.id) }.index_by(&:id)
      end

      def enrollment(id) = @enrollments&.[](id)

      def projection(enrollment_id, now:, school_features:)
        projection = @projections[enrollment_id]
        return unless projection && school_features == @features
        return unless projection.today == now.in_time_zone(projection.school_zone).to_date

        projection
      end

      private

      # Runs before any authorization transaction. One unreadable learner must not
      # hold up the pass: read the batch one by one and leave a failure to that
      # learner's own read at authorization, which holds it for review. A
      # database error ends the pass instead, which releases its claims.
      def read(enrollments, now)
        LearnerProgress.for_all(enrollments, now:, school_features: @features)
      rescue ActiveRecord::StatementInvalid
        raise
      rescue StandardError => error
        Rails.logger.warn("[CohortEmails::AudienceEvaluator] prefetch_failed error_class=#{error.class.name}")
        enrollments.each_with_object({}) do |enrollment, projections|
          projections.merge!(LearnerProgress.for_all([ enrollment ], now:, school_features: @features))
        rescue ActiveRecord::StatementInvalid
          raise
        rescue StandardError
          next
        end
      end
    end
  end
end
