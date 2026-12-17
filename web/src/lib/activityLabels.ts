export const GRADE_EXPORT_ACTIVITY_LABELS = {
  grade_progress_exported: 'Exported grades (CSV)',
  grade_progress_exported_with_former_learners: 'Exported grades including former learners (CSV)',
}

/** What each activity event says happened, as staff read it (School activity, cohort Activity, the event page). */
export const ACTIVITY_EVENT_LABELS: Record<string, string> = {
  ...GRADE_EXPORT_ACTIVITY_LABELS,
  account_signed_in: 'Signed in', checkpoint_completed: 'Marked complete', checkpoint_reopened: 'Marked not complete',
  video_started: 'Started a lesson video', video_completed: 'Completed a lesson video', recording_started: 'Started a recording', recording_completed: 'Completed a recording',
  submission_created: 'Submitted work', submission_updated: 'Resubmitted or updated work', submission_graded: 'Reviewed work', help_request_replied: 'Replied to a help request',
  lesson_editing_granted: 'Gave lesson editing access', lesson_editing_revoked: 'Removed lesson editing access', curriculum_copied: "Made the cohort's own copy of its curriculum",
}
