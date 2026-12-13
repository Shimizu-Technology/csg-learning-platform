import { useEffect, useState } from 'react'
import { useLocation } from 'react-router-dom'
import { ArrowRight, MessageSquareText } from 'lucide-react'
import { CohortEmailAttention } from '../../../components/admin/cohortEmails/CohortEmailAttention'
import { CohortEmailOneOff } from '../../../components/admin/cohortEmails/CohortEmailOneOff'
import { CohortEmailSendLog } from '../../../components/admin/cohortEmails/CohortEmailSendLog'
import { CohortEmailTimeline } from '../../../components/admin/cohortEmails/CohortEmailTimeline'
import { CohortEmailSetupPanel } from '../../../components/admin/cohortEmails/CohortEmailSetupPanel'
import { CohortChannels } from '../../../components/admin/CohortChannels'
import { ReleaseCommunicationsPanel } from '../../../components/admin/ReleaseCommunicationsPanel'
import { RecordLink } from '../../../components/shared/RecordLink'
import { Button, LinkButton } from '../../../components/ui/Button'
import { PreviewLink as Link } from '../../../contexts/PreviewNavigationContext'
import type { CohortDetail, CohortHome } from '../../../types/api'

export function Communication({
  cohort,
  home,
  loading,
  error,
  onRetry,
  messages,
  announcements,
  cohortEmailEnabled,
  showCohortEmailHistory = false,
  retryCohortEmailHistory,
  canConfigureEmail,
  canManageEmailSigners,
}: {
  cohort: CohortDetail
  home: CohortHome | null
  loading: boolean
  error: string | null
  onRetry: () => void
  messages: boolean
  announcements: boolean
  cohortEmailEnabled: boolean
  showCohortEmailHistory?: boolean
  retryCohortEmailHistory?: () => void
  canConfigureEmail: boolean
  canManageEmailSigners?: boolean
}) {
  const [timelineVersion, setTimelineVersion] = useState(0)
  const [attentionVersion, setAttentionVersion] = useState(0)
  const [historyVersion, setHistoryVersion] = useState(0)
  const [setupVersion, setSetupVersion] = useState(0)
  const { hash } = useLocation()

  useEffect(() => {
    if (hash === '#email-attention' ? !showCohortEmailHistory :
      !cohortEmailEnabled || (hash !== '#email-timeline' && hash !== '#cohort-email-setup' && hash !== '#cohort-email-one-off')) return

    const target = document.getElementById(hash.slice(1))
    target?.scrollIntoView?.()
    target?.focus({ preventScroll: true })
  }, [cohortEmailEnabled, hash, showCohortEmailHistory])

  return (
    <div className="grid gap-4 lg:grid-cols-2">
      {messages && (
        <section className="app-surface p-5 sm:p-6">
          <p className="text-xs font-semibold text-ink-muted">Conversation</p>
          <h2 className="mt-2 text-lg font-bold text-ink">Class messages</h2>
          <p className="mt-2 text-sm leading-6 text-ink-secondary">Open this cohort’s class chat and conversations.</p>
          <CohortChannels cohortId={cohort.id} cohortName={cohort.name} />
          <LinkButton
            to={`/messages?workspace_id=${home?.cohort.workspace_id || ''}&cohort_id=${cohort.id}`}
            className="mt-5"
          >
            <MessageSquareText className="h-4 w-4" />
            Open messages
          </LinkButton>
        </section>
      )}
      {announcements && (
        <section className="app-surface p-5 sm:p-6">
          <p className="text-xs font-semibold text-ink-muted">Updates</p>
          <h2 className="mt-2 text-lg font-bold text-ink">Updates for this cohort</h2>
          <div className="mt-4 space-y-2">
            {loading ? (
              <p role="status" className="text-sm text-ink-muted">
                Loading cohort updates…
              </p>
            ) : error || !home ? (
              <div role="alert" className="space-y-2 text-sm text-ink-secondary">
                <p>{error || 'Could not load cohort updates.'}</p>
                <Button variant="secondary" onClick={onRetry}>
                  Retry updates
                </Button>
              </div>
            ) : home.recent_announcements.length ? (
              home.recent_announcements.map((announcement) => (
                <RecordLink
                  key={announcement.id}
                  record={{ type: 'announcement', id: announcement.id, cohortId: cohort.id }}
                  returnLabel={cohort.name}
                  variant="unstyled"
                  className={
                    'pressable block min-h-11 truncate rounded-xl border border-line p-3 text-sm ' +
                    'font-semibold text-ink hover:border-line-strong hover:bg-surface-sunken'
                  }
                  title={announcement.title}
                >
                  {announcement.title}
                </RecordLink>
              ))
            ) : (
              <p className="text-sm text-ink-muted">No updates for this cohort yet.</p>
            )}
          </div>
          <Link
            to={`/announcements?scope=manage&audience=cohort&cohort_id=${cohort.id}`}
            className="app-link mt-4 inline-flex min-h-11 items-center gap-2 text-sm"
          >
            Manage updates <ArrowRight className="h-4 w-4" />
          </Link>
        </section>
      )}
      {cohortEmailEnabled && (
        <div className="min-w-0 space-y-4 lg:col-span-2">
          <CohortEmailTimeline key={`timeline-${cohort.id}`} cohortId={cohort.id} canEdit={canConfigureEmail} refreshKey={timelineVersion}
            onApproved={() => setAttentionVersion((version) => version + 1)}
            onTemplateAdopted={() => setSetupVersion((version) => version + 1)} />
          {canConfigureEmail && <CohortEmailOneOff key={`one-off-${cohort.id}`} cohortId={cohort.id} onChanged={() => {
            setAttentionVersion((version) => version + 1)
            setHistoryVersion((version) => version + 1)
          }} />}
          <CohortEmailSetupPanel key={`setup-${cohort.id}`} cohortId={cohort.id} canEdit={canConfigureEmail} canManageSigners={canManageEmailSigners}
            refreshKey={setupVersion} onDraftSaved={() => setTimelineVersion((version) => version + 1)} />
        </div>
      )}
      {retryCohortEmailHistory && (
        <section className="app-surface space-y-2 p-5 lg:col-span-2" aria-labelledby="cohort-email-history-load-error">
          <h2 id="cohort-email-history-load-error" className="text-lg font-bold text-ink">Cohort email history</h2>
          <p role="alert" className="text-sm text-ink-secondary">Could not load cohort email history.</p>
          <Button variant="secondary" onClick={retryCohortEmailHistory}>Retry email history</Button>
        </section>
      )}
      {showCohortEmailHistory && (
        <div className="min-w-0 space-y-4 lg:col-span-2">
          <CohortEmailAttention key={`attention-${cohort.id}`} cohortId={cohort.id} refreshKey={attentionVersion}
            onDeliveryChanged={() => {
              setHistoryVersion((version) => version + 1)
              setTimelineVersion((version) => version + 1)
            }} />
          <CohortEmailSendLog key={cohort.id} cohortId={cohort.id} emailEnabled={cohortEmailEnabled} refreshKey={historyVersion} />
        </div>
      )}
      <div className="min-w-0 lg:col-span-2">
        <ReleaseCommunicationsPanel cohortId={cohort.id} />
      </div>
    </div>
  )
}
