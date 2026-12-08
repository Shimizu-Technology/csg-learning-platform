module CohortEmails
  class PreviewProgress
    def initialize(phase_bindings, phase_options, rules, school_features:, now:, approved_modules: nil)
      @rules = rules
      @school_features = school_features
      @now = now
      @module_ids = phase_module_ids(phase_bindings, phase_options, approved_modules) if rules.dig("progress_scope", "kind") == "phase"
    end

    def lessons(projection)
      return projection.lessons unless @module_ids

      projection.lessons.select { |lesson| @module_ids.include?(lesson.module_id) }
    end

    def released_lessons(projection)
      lessons(projection).select { |lesson| projection.available?(lesson) }
    end

    def released_lesson_counts(projection)
      counted = released_lessons(projection).select { |lesson| projection.counted?(lesson) }
      LearnerProgress.lesson_counts(counted.map { |lesson| projection.lesson_progress(lesson) })
    end

    # Whether the scope has a released, counted lesson (one that
    # {released_lessons_count} counts) on the projection's school date, or
    # on the later date `on`.
    def released_lesson?(projection, on: nil)
      date = [ projection.today, on ].compact.max
      lessons(projection).any? do |lesson|
        projection.counted?(lesson) && lesson.completion_blocks.any? && projection.readable?(lesson, on: date)
      end
    end

    def projection(enrollment, now: @now)
      LearnerProgress.new(enrollment, now:, school_features: @school_features)
    end

    def projections(recipients)
      LearnerProgress.for_all(recipients.reject(&:pending).map(&:enrollment), now: @now, school_features: @school_features)
    end

    def matches?(filter, projection)
      return true unless filter
      return false unless projection

      case filter
      when "started", "not_started"
        started = lessons(projection).any? do |lesson|
          projection.counted?(lesson) && lesson.completion_blocks.any? { |block| projection.block_state(block) != LearnerProgress::BlockState::NOT_STARTED }
        end
        filter == "started" ? started : !started
      when "below_threshold"
        counts = released_lesson_counts(projection)
        completed, total = counts.values_at(:completed_lessons, :total_lessons)
        total.positive? && completed * 100 < total * @rules.dig("audience", "threshold_percent")
      end
    end

    private

    def phase_module_ids(bindings, options, approved_modules)
      key = @rules.dig("progress_scope", "phase_key")
      ids = approved_modules || bindings.dig(key, "progress_module_ids")
      if ids.blank? || (ids - options.modules.keys).any?
        raise Preview::Unavailable.new("Choose assigned modules for this template’s progress phase.", field: "progress_scope")
      end

      ids.to_set
    end
  end
end
