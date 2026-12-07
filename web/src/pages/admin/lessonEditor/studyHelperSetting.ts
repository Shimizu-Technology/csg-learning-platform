export type StudyHelperSetting = 'not_set' | 'hints_on' | 'no_ai_help'

export const STUDY_HELPER_SETTING_OPTIONS: ReadonlyArray<{
  value: StudyHelperSetting
  label: string
  hint: string
}> = [
  {
    value: 'not_set',
    label: 'Not set',
    hint: 'The hint helper stays off until you choose Hints on or No AI help.',
  },
  {
    value: 'hints_on',
    label: 'Hints on',
    hint: 'Students can use the hint helper when the course and cohort are ready.',
  },
  {
    value: 'no_ai_help',
    label: 'No AI help',
    hint: 'The hint helper stays off here, and this block\'s answer is protected across the course.',
  },
]

export function normalizeStudyHelperSetting(value: string | null | undefined): StudyHelperSetting {
  if (value === 'hints_on' || value === 'no_ai_help') return value
  return 'not_set'
}

export function studyHelperSettingLabel(value: string | null | undefined): string {
  const normalized = normalizeStudyHelperSetting(value)
  return STUDY_HELPER_SETTING_OPTIONS.find((option) => option.value === normalized)?.label ?? 'Not set'
}

export function studyHelperSettingHint(value: StudyHelperSetting): string {
  return STUDY_HELPER_SETTING_OPTIONS.find((option) => option.value === value)?.hint ?? STUDY_HELPER_SETTING_OPTIONS[0].hint
}

/** Where a saved Hints on block stands against its block checks (server `study_helper_check`). */
export type StudyHelperCheck = 'passed' | 'not_yet_checked' | 'answer_changed'

/** The editor's line when the helper is paused on a Hints on block, or null when it isn't. */
export function studyHelperPausedMessage(check: StudyHelperCheck | null | undefined): string | null {
  if (check === 'answer_changed') return 'Helper paused: answer changed. Rerun needed.'
  if (check === 'not_yet_checked') return 'Helper paused: not yet checked.'
  return null
}
