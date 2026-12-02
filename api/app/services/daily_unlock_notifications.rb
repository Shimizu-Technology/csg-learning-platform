class DailyUnlockNotifications
  CATCH_UP_DAYS = 3
  DIGEST_KEY_PREFIX = "daily_unlock_digest".freeze
  LESSON_KEY_PREFIX = "daily_unlock".freeze
  class DeliveryFailed < StandardError; end

  def self.digest_key(enrollment_id, date)
    "#{DIGEST_KEY_PREFIX}/#{enrollment_id}/#{date.iso8601}"
  end

  def self.claim_key(enrollment_id, lesson_id)
    "#{LESSON_KEY_PREFIX}/#{enrollment_id}/#{lesson_id}"
  end

  def self.eligible_lessons_for_enrollment(enrollment, progress:, date_range:, on:, scheduled_at: nil)
    progress.lessons.select do |lesson|
      ma = progress.content.module_assignments[lesson.module_id]
      la = progress.content.lesson_assignments[lesson.id]
      date = lesson.assigned_unlock_date(enrollment.cohort, ma, la)
      next false unless date && date_range.cover?(date)
      next false if progress.plan && !progress.required?(lesson)
      next false if scheduled_at && enrollment.access_expires_at.present? && enrollment.access_expires_at <= scheduled_at

      on == progress.today ? progress.available?(lesson) : LessonReadAccess.readable?(enrollment, lesson, ma, la, on: on)
    end.uniq(&:id)
  end

  # Keep the oldest eligible release date while the cohort is quiet. The tick
  # persists this map alongside its existing per-school checkpoint.
  def self.quiet_plan(now:, school:, pending:, daily_due:)
    return [ {}, {} ] unless school

    cohorts = Cohort.where(school_id: school.id)
    today = now.in_time_zone(school.time_zone).to_date
    held = {}
    released = {}
    cohorts.where(id: pending.keys).find_each do |cohort|
      target = cohort.quiet_window&.quiet?(now) ? held : released
      target[cohort.id.to_s] = pending.fetch(cohort.id.to_s)
    end
    if daily_due
      cohorts.where("settings -> 'quiet_window' IS NOT NULL").find_each do |cohort|
        next unless cohort.quiet_window&.quiet?(now)

        held[cohort.id.to_s] ||= (today - (CATCH_UP_DAYS - 1)).iso8601
      end
    end
    [ held, released ]
  end

  def candidates_for_enrollments(enrollments, now: Time.current, school: nil, projections: nil, school_date: LearningCalendar.today(at: now), deferred_dates: {})
    today = school_date
    first_date = today - (CATCH_UP_DAYS - 1)
    enrollments = enrollments.to_a
    return [] if enrollments.empty?

    school ||= FeatureSwitches.school(read_only: true)
    projections ||= LearnerProgress.for_all(enrollments, now: now, school_features: school)
    deliveries = enrollments.filter_map do |enrollment|
      next if enrollment.user.nil? || enrollment.user.archived? || enrollment.user.email.blank? || enrollment.user.invite_pending?

      progress = projections.fetch(enrollment.id)
      deferred_date = deferred_dates[enrollment.cohort_id.to_s]
      date_range = (deferred_date ? [ first_date, Date.iso8601(deferred_date) ].min : first_date)..today
      lessons = self.class.eligible_lessons_for_enrollment(enrollment, progress: progress, date_range: date_range, on: today)
      next if lessons.empty?

      { enrollment: enrollment, lessons: lessons }
    end
    keys = deliveries.flat_map { |delivery| delivery[:lessons].map { |lesson| claim_key(delivery[:enrollment], lesson) } + [ digest_key(delivery[:enrollment], today) ] }
    claimed = keys.empty? ? Set.new : ScheduledNotificationAttempt.where(key: keys).pluck(:key).to_set
    deliveries.each do |delivery|
      if claimed.include?(digest_key(delivery[:enrollment], today))
        delivery[:lessons].clear
      else
        delivery[:lessons].reject! { |lesson| claimed.include?(claim_key(delivery[:enrollment], lesson)) }
      end
    end
    deliveries.reject { |delivery| delivery[:lessons].empty? }
  end

  def preview(now: Time.current, last_date: nil, school_id: nil, held: {}, released: {}, only_deferred: false)
    deliveries = candidates(now, school_id: school_id, held: held, released: released, only_deferred: only_deferred)
    { recipients: deliveries.size, lessons: deliveries.sum { |delivery| delivery[:lessons].size },
      would_claim: deliveries.sum { |delivery| delivery[:lessons].size }, catch_up_days: CATCH_UP_DAYS }
  end

  def call(now: Time.current, last_date: nil, metrics: {}, school_id: nil, held: {}, released: {}, only_deferred: false)
    metrics.merge!(claimed: 0, sent: 0, failed: 0, catch_up_days: CATCH_UP_DAYS)
    raise NotificationEmailService::ConfigurationError, "Daily unlock email is not configured" unless NotificationEmailService.configured?

    deliveries = candidates(now, school_id: school_id, held: held, released: released, only_deferred: only_deferred)
    return if deliveries.empty?

    # Resolve every recipient's brand before reserving anything. A failed
    # lookup leaves all recipients eligible for the next attempt.
    brands = SchoolBranding.for_users(deliveries.map { |delivery| delivery[:enrollment].user })
    # Reserve a recipient/day and its lesson identities in one short primary
    # transaction. A partial task retry must not send newly released content to
    # somebody who already received (or ambiguously attempted) today's digest.
    today = LearningCalendar.today(at: now, school_id: school_id)
    claims = ScheduledNotificationAttempt.transaction do
      days = ScheduledNotificationAttempt.insert_all(
        deliveries.map { |delivery| { key: digest_key(delivery[:enrollment], today), created_at: now } },
        unique_by: :index_scheduled_notification_attempts_on_key, returning: %w[key]
      ).rows.flatten.to_set
      deliveries.select! { |delivery| days.include?(digest_key(delivery[:enrollment], today)) }
      next Set.new if deliveries.empty?

      ScheduledNotificationAttempt.insert_all(
        deliveries.flat_map { |delivery| delivery[:lessons].map { |lesson| { key: claim_key(delivery[:enrollment], lesson), created_at: now } } },
        unique_by: :index_scheduled_notification_attempts_on_key, returning: %w[key]
      ).rows.flatten.to_set
    end
    metrics[:claimed] = claims.size
    released = []
    released_lessons = 0
    deliveries.each do |delivery|
      enrollment = delivery[:enrollment]
      lessons = delivery[:lessons].select { |lesson| claims.include?(claim_key(enrollment, lesson)) }
      next if lessons.empty?

      begin
        result = NotificationEmailService.send_daily_unlock_for_enrollment(enrollment: enrollment, lessons: lessons, on: today,
                                                                             school_brand: brands[enrollment.user_id])
        if result.nil?
          released.concat(lessons.map { |lesson| claim_key(enrollment, lesson) })
          released << digest_key(enrollment, today)
          released_lessons += lessons.size
        elsif result != :suppressed
          metrics[result ? :sent : :failed] += 1
        end
      rescue NotificationEmailService::DailyUnlockNotAttempted, NotificationEmailService::DailyUnlockRejected
        # Delivery could not have reached the learner. Release this invocation's
        # claims in one bulk statement after all recipients.
        released.concat(lessons.map { |lesson| claim_key(enrollment, lesson) })
        released << digest_key(enrollment, today)
        released_lessons += lessons.size
        metrics[:failed] += 1
      end
    end
    ScheduledNotificationAttempt.where(key: released).delete_all if released.any?
    metrics[:released] = released_lessons
    raise DeliveryFailed, "Daily unlock email attempt failed" if metrics[:failed].positive?
  end

  private

  # Personal-pace cohorts (W9.1) open everything at each learner's own start,
  # so there is no daily release to announce; their reminders come in W9.3.
  def candidates(now, school_id: nil, held: {}, released: {}, only_deferred: false)
    today = LearningCalendar.today(at: now, school_id: school_id)
    enrollments = Enrollment.active(at: now).joins(:cohort, :user)
      .merge(Cohort.active(on: today)).where(cohorts: { course_delivery: %w[program guided], learner_pace_weeks: nil })
      .where(users: { archived_at: nil }).includes(:user)
    if school_id
      members = SchoolRecipients.school_wide(school: school_id, all_members: true)
      enrollments = enrollments.where(school_id: school_id, user_id: members.select(:id))
    end
    enrollments = enrollments.where(cohort_id: released.keys) if only_deferred
    enrollments = enrollments.where.not(cohort_id: held.keys) if held.any?
    # Preview must not lazily create SchoolSetting through FeatureSwitches.school.
    school = school_id ? FeatureSwitches.for_school_id(school_id) : FeatureSwitches.school(read_only: true)
    candidates_for_enrollments(enrollments, now: now, school: school, school_date: today, deferred_dates: released)
  end

  def digest_key(enrollment, today) = self.class.digest_key(enrollment.id, today)

  def claim_key(enrollment, lesson) = self.class.claim_key(enrollment.id, lesson.id)
end
