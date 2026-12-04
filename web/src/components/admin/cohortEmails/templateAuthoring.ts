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
