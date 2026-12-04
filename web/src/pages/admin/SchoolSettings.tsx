import { Building2, CalendarOff, ClipboardList, History, KeyRound, Send, SlidersHorizontal } from 'lucide-react'
import { useSearchParams } from 'react-router-dom'
import { AgentPostingTokens } from '../../components/admin/AgentPostingTokens'
import { EmailTemplateLibrary } from '../../components/admin/cohortEmails/EmailTemplateLibrary'
import { SchoolEmailSettingsPanel } from '../../components/admin/cohortEmails/SchoolEmailSettingsPanel'
import { FeatureSettings } from '../../components/admin/FeatureSettings'
import { FeatureSwitchChanges } from '../../components/admin/FeatureSwitchChanges'
import { LearningSkipDatesManager } from '../../components/admin/LearningSkipDatesManager'
import { SchoolIdentityPreview } from '../../components/admin/SchoolIdentityPreview'
import { SchoolSending } from '../../components/admin/SchoolSending'
import { SegmentButton, SegmentedControl } from '../../components/ui/Choice'
import { PageHeader } from '../../components/ui/PageHeader'
import { useAuthContext } from '../../contexts/AuthContext'
import { urlParsers, useUrlParam } from '../../lib/useUrlState'
import { ClassTemplateLibrary } from './classTemplates/ClassTemplateLibrary'

const SETTINGS_TAB = urlParsers.oneOf(['features', 'holidays', 'identity', 'changes', 'tokens', 'sending', 'class-templates'] as const, 'features')

export function SchoolSettings() {
  const { schoolFeatures, schoolSlug, user } = useAuthContext()
  const [requestedTab, setTab] = useUrlParam('tab', SETTINGS_TAB)
  const templatesEnabled = schoolFeatures?.class_templates === true
  const tabUnavailable = (requestedTab === 'class-templates' && !templatesEnabled) ||
    (requestedTab === 'holidays' && !schoolSlug)
  const tab = tabUnavailable ? 'features' : requestedTab
  const [searchParams, setSearchParams] = useSearchParams()
  const rawCohortId = Number(searchParams.get('cohort_id'))
  const cohortId = Number.isInteger(rawCohortId) && rawCohortId > 0 ? rawCohortId : undefined

  const cohortEmail = schoolSlug && (
    <SchoolEmailSettingsPanel key={schoolSlug}>
      <EmailTemplateLibrary />
    </SchoolEmailSettingsPanel>
  )

  if (user?.is_platform_owner && !user.is_admin) {
    return (
      <div className="app-page-wide space-y-6">
        <PageHeader eyebrow="Administration" title="School settings" />
        {cohortEmail}
      </div>
    )
  }

  const clearCohortFilter = () => {
    const next = new URLSearchParams(searchParams)
    next.delete('cohort_id')
    setSearchParams(next, { replace: true })
  }

  return (
    <div className="app-page-wide space-y-6">
      <PageHeader
        eyebrow="Administration"
        title="School settings"
        description="Manage school-wide feature defaults, verify white-label identity, review switch changes, manage assistant posting tokens, and check sending limits."
      />

      <SegmentedControl label="School settings section" className="max-sm:flex max-sm:flex-wrap">
        <SegmentButton dense selected={tab === 'features'} onClick={() => setTab('features')}>
          <SlidersHorizontal className="h-4 w-4" aria-hidden="true" />
          Feature switches
        </SegmentButton>
        {schoolSlug && (
          <SegmentButton dense selected={tab === 'holidays'} onClick={() => setTab('holidays')}>
            <CalendarOff className="h-4 w-4" aria-hidden="true" />
            Holidays
          </SegmentButton>
        )}
        <SegmentButton dense selected={tab === 'identity'} onClick={() => setTab('identity')}>
          <Building2 className="h-4 w-4" aria-hidden="true" />
          School identity
        </SegmentButton>
        <SegmentButton dense selected={tab === 'changes'} onClick={() => setTab('changes')}>
          <History className="h-4 w-4" aria-hidden="true" />
          Change history
        </SegmentButton>
        <SegmentButton dense selected={tab === 'tokens'} onClick={() => setTab('tokens')}>
          <KeyRound className="h-4 w-4" aria-hidden="true" />
          Assistant tokens
        </SegmentButton>
        <SegmentButton dense selected={tab === 'sending'} onClick={() => setTab('sending')}>
          <Send className="h-4 w-4" aria-hidden="true" />
          Sending
        </SegmentButton>
        {templatesEnabled && <SegmentButton dense selected={tab === 'class-templates'} onClick={() => setTab('class-templates')}>
          <ClipboardList className="h-4 w-4" aria-hidden="true" />
          Class templates
        </SegmentButton>}
      </SegmentedControl>

      {tab === 'features' && <FeatureSettings />}
      {tab === 'holidays' && schoolSlug && <LearningSkipDatesManager key={schoolSlug} />}
      {tab === 'identity' && <SchoolIdentityPreview />}
      {tab === 'changes' && (
        <div className="space-y-4">
          {cohortId && (
            <div className="flex flex-wrap items-center justify-between gap-2 rounded-2xl border border-line bg-surface-sunken px-4 py-3 text-sm text-ink-secondary">
              <span>Showing feature switch changes for cohort #{cohortId}.</span>
              <button
                type="button"
                onClick={clearCohortFilter}
                className="app-link min-h-11 font-semibold sm:min-h-0"
              >
                Show all school changes
              </button>
            </div>
          )}
          <FeatureSwitchChanges cohortId={cohortId} />
        </div>
      )}
      {tab === 'tokens' && <AgentPostingTokens />}
      {tab === 'sending' && (
        <div className="space-y-4">
          {cohortEmail}
          <SchoolSending />
        </div>
      )}
      {tab === 'class-templates' && <ClassTemplateLibrary />}
    </div>
  )
}
