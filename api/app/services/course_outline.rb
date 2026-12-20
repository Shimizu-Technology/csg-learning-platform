# One course outline for every delivery mode (C-2, U-5.6, S-1, S-9): what the
# redesigned Learn page shows. Every status, count and "next" comes from
# LearnerProgress, the one complete/next definition (AS-10), and every lesson's
# kind from LessonKind, so the page never works out progress itself.
#
# Modes:
# - "program" (live and guided programs): modules, then weeks with dates. A
#   lesson's week is its curriculum week (module day offset plus release day),
#   the same numbering staff schedule by. A week opens on its first lesson's
#   unlock date for this learner.
# - "self_paced": modules as numbered sections, lessons numbered in course
#   order, and no dates or weekdays (self-paced ignores unlock dates).
# - "library" (CSG Alumni): modules to browse. No progress counts, no next
#   step and no filters (U-5.10).
# Outside programs, a module that spans several curriculum weeks is split into
# undated parts, so a long section still collapses.
#
# The current group is the one holding the next lesson; Learn opens it. A
# read-only enrollment (paused, ended) has no next step: past lessons stay
# open to read (§12, decision 7).
#
# Queries: LearnerProgress's fixed set plus none per lesson, so the outline
# costs the same for 6 lessons or 600.
class CourseOutline
  def initialize(enrollment, progress: nil, now: Time.current, include_unassigned: false, context: nil)
    @enrollment = enrollment
    @cohort = enrollment.cohort
    @now = now
    @progress = progress || LearnerProgress.new(enrollment, now: now)
    @content = @progress.content
    @today = @progress.today
    @include_unassigned = include_unassigned
    @context = context
  end

  def call
    @assigned_ids = @progress.lessons.map(&:id).to_set
    listed_modules = outline_modules
    listed_lessons = listed_modules.flat_map { |mod| lessons_for_module(mod) }
    numbers = listed_lessons.each_with_index.to_h { |lesson, index| [ lesson.id, index + 1 ] }
    redo_blocks = @progress.redo_submissions.reverse.to_h { |submission| [ submission.content_block.lesson_id, submission.content_block_id ] }
    read_only = !@enrollment.active?
    next_lesson = read_only || library? ? nil : @progress.next_lesson
    modules = listed_modules.each_with_index.map do |mod, index|
      module_json(mod, index + 1, numbers, redo_blocks, next_lesson)
    end
    groups = modules.flat_map { |mod| mod[:groups] }
    lessons = groups.flat_map { |group| group[:lessons] }
    assigned_lessons = @include_unassigned ? lessons.select { |lesson| lesson[:assigned] != false } : lessons
    current = groups.find { |group| group[:current] }
    # This week: the program week that opened most recently, across the course. Paused learners aren't on the schedule.
    if program? && !read_only
      latest = groups.select { |group| group[:opens_on] && group[:opens_on] <= @today }.max_by.with_index { |group, index| [ group[:opens_on], index ] }
      latest[:this_week] = true if latest
    end

    {
      **(@cohort[:review_offer] ? @cohort.course_review : {}),
      mode: mode,
      cohort: { id: @cohort.id, name: @cohort.name, cohort_type: @cohort.cohort_type, course_delivery: @cohort.course_delivery },
      course_title: @cohort.public_title.presence || CurriculumName.in_cohort(@cohort),
      enrollment_status: @enrollment.status,
      paused_since: @enrollment.pause_date,
      read_only: read_only,
      counts: library? ? nil : @progress.overall.slice(:completed_lessons, :total_lessons),
      course_week: course_week,
      lesson_count: assigned_lessons.size,
      next_lesson: next_lesson && assigned_lessons.find { |lesson| lesson[:id] == next_lesson.id }&.merge(module_id: next_lesson.module_id, group_key: current&.dig(:key)),
      current_group_key: current&.dig(:key),
      filters: { todo: assigned_lessons.count { |lesson| lesson[:todo] }, redo: library? ? 0 : assigned_lessons.count { |lesson| lesson[:status] == LearnerProgress::Status::REDO } },
      modules: modules
    }.tap do |json|
      # Personal pace (W9.1): the learner's own dates. Only those cohorts get the key.
      json[:personal_pace] = pace_summary if personal_pace?
    end
  end

  private

  # A personal-pace cohort reads as self-paced: lessons open together at the
  # learner's start, in numbered sections, with their plan's dates instead of
  # the cohort calendar.
  def mode
    return "library" if library?

    @cohort.self_paced? || personal_pace? ? "self_paced" : "program"
  end

  def personal_pace? = @cohort.personal_pace?

  # Each planned lesson's milestone date, by lesson id.
  def due_dates
    @due_dates ||= Array(@progress.plan&.milestones).each_with_object({}) do |item, dates|
      item["lesson_ids"].each { |id| dates[id] = item["due_on"] }
    end
  end

  def pace_summary
    plan = @progress.plan
    {
      starts_on: @enrollment.personal_start_on(@cohort),
      weeks: plan&.learner_pace? ? plan.pace_weeks : nil,
      ends_on: plan&.target_date,
      # "Final project due" only for a chosen pace with a final project; any other plan's date is when it ends.
      final_project: plan&.learner_pace? == true && plan.target_date.present? && LearnerPace.final_project_lesson(@progress).present?
    }
  end

  def library? = @cohort.alumni?

  def program? = mode == "program"

  def outline_modules
    return @content.modules unless @include_unassigned

    mods = @cohort.curriculum.modules.sort_by(&:position)
    mods = mods.select { |mod| @context.owns?(mod) } if @context
    mods.select { |mod| lessons_for_module(mod).any? }
  end

  def lessons_for_module(mod)
    return @content.lessons_for(mod) unless @include_unassigned

    lessons = mod.lessons.to_a
    lessons = lessons.select { |lesson| @context.owns?(lesson) } if @context
    lessons
  end

  def entry_for_lesson(lesson)
    return @progress.lesson_progress(lesson) if !@include_unassigned || @assigned_ids.include?(lesson.id)

    LearnerProgress::LessonProgress.new(
      lesson: lesson,
      status: LearnerProgress::Status::UPCOMING,
      review_status: nil,
      available: false,
      required: @progress.required?(lesson),
      completed: false,
      completed_blocks: 0,
      total_blocks: 0,
      submission_window: nil
    )
  end

  def module_json(mod, number, numbers, redo_blocks, next_lesson)
    entries = lessons_for_module(mod).map { |lesson| entry_for_lesson(lesson) }
    grouped = entries.group_by { |entry| CourseWeeks.number(mod, entry.lesson) }
    grouped = { 1 => entries } if !program? && grouped.size < 2
    groups = grouped.sort.each_with_index.map do |(week, items), index|
      assigned_items = @include_unassigned ? items.select { |entry| @assigned_ids.include?(entry.lesson.id) } : items
      lessons = items.map { |entry| lesson_json(entry, numbers, redo_blocks) }
      {
        key: "m#{mod.id}-#{index + 1}",
        label: group_label(week, index, grouped.size, lessons),
        week: program? ? week : nil,
        opens_on: program? || personal_pace? ? opens_on(assigned_items) : nil,
        available: assigned_items.any?(&:available),
        current: next_lesson.present? && assigned_items.any? { |entry| entry.lesson.id == next_lesson.id },
        this_week: false,
        counts: library? ? nil : counts(assigned_items),
        lessons: lessons
      }
    end
    assigned_entries = @include_unassigned ? entries.select { |entry| @assigned_ids.include?(entry.lesson.id) } : entries
    {
      id: mod.id,
      name: mod.name,
      number: number,
      available: assigned_entries.any?(&:available),
      counts: library? ? nil : counts(assigned_entries),
      groups: groups
    }
  end

  # "Week 3" in programs; "Part 2 · lessons 21–40" in a split self-paced or
  # library section; nothing when a section is one group.
  def group_label(week, index, group_count, lessons)
    return "Week #{week}" if program?
    return nil if group_count < 2

    first, last = lessons.map { |lesson| lesson[:number] }.minmax
    "Part #{index + 1} · lessons #{first}–#{last}"
  end

  def lesson_json(entry, numbers, redo_blocks)
    lesson = entry.lesson
    assigned = !@include_unassigned || @assigned_ids.include?(lesson.id)
    {
      id: lesson.id,
      title: lesson.title,
      kind: LessonKind.for(lesson),
      number: numbers.fetch(lesson.id),
      **@progress.student_fields(entry, key: :status),
      required: entry.required,
      available: entry.available,
      opens_on: !assigned || entry.available || (!program? && !personal_pace?) ? nil : @progress.scheduled_on(lesson),
      todo: !assigned || !@enrollment.active? || library? ? false : @progress.actionable?(entry),
      redo_block_id: assigned && entry.status == LearnerProgress::Status::REDO ? redo_blocks[lesson.id] : nil
    }.tap do |json|
      json[:assigned] = assigned if @include_unassigned
      next unless assigned

      json[:due_on] = due_dates[lesson.id] if personal_pace?
      effective = entry.submission_window
      close_at = effective[:submissions_close_at]
      personal_close = effective[:extended] || close_at != @progress.submission_windows.cohort_close_at(lesson)
      if close_at || personal_close
        json[:submission_window] = effective
        if personal_close && close_at
          json[:due_on] = close_at.in_time_zone(@progress.school_zone).to_date.iso8601
        end
      end
    end
  end

  # Counted lessons only (a personal plan's optional lessons are not counted),
  # by the same rule as the course total.
  def counts(entries)
    LearnerProgress.lesson_counts(entries.select { |entry| @progress.counted?(entry.lesson) })
  end

  def opens_on(entries)
    entries.filter_map { |entry| @progress.scheduled_on(entry.lesson) }.min
  end

  # "Week 11 of 16" for a dated program.
  def course_week
    return nil unless program? && @cohort.start_date && @cohort.end_date && @today >= @cohort.start_date

    total = ((@cohort.end_date - @cohort.start_date).to_i / 7) + 1
    { current: [ ((@today - @cohort.start_date).to_i / 7) + 1, total ].min, total: total }
  end
end
