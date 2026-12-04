module CohortDeletionHistoryFixtures
  def create_email_history(cohort)
    CohortEmailScheduleRevision.create!(school_id: cohort.school_id, cohort: cohort,
      revision: 1, draft_fingerprint: "a" * 64, activation_version: 1, approved_at: Time.current,
      approval_seq: 1, epoch_first_approval_seq: 1)
  end

  def create_skip_date(cohort)
    LearningSkipDate.create!(school_id: cohort.school_id, cohort: cohort, skip_on: cohort.start_date + 1.day)
  end
end
