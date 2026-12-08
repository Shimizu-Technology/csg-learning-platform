import type { components } from '../../../types/api.generated'

export type TemplateLibrary = components['schemas']['CohortEmailTemplateLibrary']
export type TemplateVersion = components['schemas']['CohortEmailTemplateVersion']
export type TemplateInput = components['schemas']['CohortEmailTemplateInput']
export type TemplateIssue = components['schemas']['CohortEmailTemplateIssue']
export type TemplateRules = components['schemas']['CohortEmailTemplateRules']
export type MergeFields = TemplateLibrary['merge_field_catalog']
export type SchoolDefaults = components['schemas']['CohortEmailSchoolDefaults']
export type DefaultsInput = NonNullable<components['schemas']['CohortEmailSettingsUpdate']['defaults']>

export const CONTROL = 'app-control min-h-11 w-full min-w-0'
export const LABEL = 'block min-w-0 space-y-1 text-sm font-semibold text-ink'
export const CHECKBOX = 'flex min-h-11 items-center gap-2 text-sm font-medium text-ink'

export const CATEGORY_LABELS = {
  required_logistics: 'Required logistics',
  optional: 'Optional',
} satisfies Record<TemplateRules['category'], string>

export function initialTemplate(version?: TemplateVersion) {
  return version ? {
    name: version.name, subject: version.subject, body: version.body, rules: version.rules,
  } : {
    name: '', subject: '', body: '',
    rules: {
      trigger: { kind: 'manual' }, signer_role_key: 'school', category: 'required_logistics',
      audience: { students: true, staff: false, include_pending_students: false }, variants: [],
      progress_scope: { kind: 'cohort' }, recipient_local_send_window: true,
      late_joiner_policy: 'skip', validity: { kind: 'first_eligible_day' }, fields: {},
    } satisfies TemplateRules,
  }
}

export const FOLLOW_UP_OFFSET_DAYS = 3

/**
 * A starting point for the progress follow-up a few days after the class opens. The main message is
 * required access help for learners with no recorded work. The optional "Great start" variant goes to
 * learners who have begun, and turning it off skips them rather than sending them the access help.
 */
export function progressFollowUpTemplate(): ReturnType<typeof initialTemplate> {
  const blank = initialTemplate()
  return {
    ...blank,
    name: 'Progress follow-up',
    subject: 'Need help getting started in {cohort_name}?',
    body: 'Hi {first_name},\n\n{cohort_name} is open and we haven’t seen any lesson work from you yet. '
      + 'Sign in to begin: {sign_in_link}\n\nIf you can’t get in or aren’t sure where to start, reply to this email and we’ll help.',
    rules: {
      ...blank.rules,
      trigger: { kind: 'date_offset', anchor: 'cohort_start', offset_days: FOLLOW_UP_OFFSET_DAYS },
      variants: [{
        key: 'great_start', progress_filter: 'started', enabled: true, category: 'optional',
        subject: 'Great start in {cohort_name}',
        body: 'Hi {first_name},\n\nYou’ve made a great start in {cohort_name}. Keep going from your class page: {sign_in_link}',
      }],
    },
  }
}
