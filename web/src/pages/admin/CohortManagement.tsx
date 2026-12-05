import { AuthoringCloneDialog } from './AuthoringCloneDialog'
import { useId, useMemo, useRef, useState } from 'react'
import { urlParsers, useUrlParam } from '../../lib/useUrlState'
import { listLinkState, useListScrollMemory } from '../../lib/navigationContext'

const COHORT_STATUS = urlParsers.oneOf(['current', 'inactive', 'all'] as const, 'current')
import { PageHeader } from '../../components/ui/PageHeader'
import { Link, useLocation, useNavigate } from 'react-router-dom'
import { Layers3, Plus, Users, Calendar, ChevronRight, RefreshCw } from 'lucide-react'
import { api } from '../../lib/api'
import { useStaffResource } from '../../lib/useStaffResource'
import { LoadError } from '../../components/shared/LoadError'
import { useAuthContext } from '../../contexts/AuthContext'
import { useCohortContext } from '../../contexts/CohortContext'
import { LoadingSpinner } from '../../components/shared/LoadingSpinner'
import { EmptyState } from '../../components/shared/EmptyState'
import { useToast } from '../../contexts/ToastContext'
import { CohortStatusBadge } from '../../components/shared/CohortStatusBadge'
import { Button } from '../../components/ui/Button'
import { FilterChip } from '../../components/ui/Choice'
import { formatShortDate } from '../../lib/format'
import type { CohortSummary, CurriculumSummary } from '../../types/api'
import type { components } from '../../types/api.generated'
import { cohortPath } from '../../lib/routes'
import { ReviewTargetField } from '../../components/admin/ReviewTargetField'
import { DeliveryChoice, type CohortDelivery } from './cohortSettings/DeliveryChoice'
import { GuidedTermsFields } from './cohortSettings/GuidedTermsFields'
import { emptyGuidedTerms, guidedTermParams } from './cohortSettings/settingsForm'

interface CreateCohortForm {
  name: string
  cohort_type: string
  curriculum_id: number | ''
  start_date: string
  end_date: string
  course_delivery: CohortDelivery
}

const COHORT_TYPES = [
  { value: 'bootcamp', label: 'Bootcamp' },
  { value: 'workshop', label: 'Workshop' },
  { value: 'alumni', label: 'Alumni' },
  { value: 'custom', label: 'Custom' },
]

function focusHeading(heading: HTMLHeadingElement | null) {
  heading?.focus({ preventScroll: true })
}

export function CohortManagement() {
  const [cloneSource, setCloneSource] = useState<CohortSummary | null>(null)
  const [startFromTemplate, setStartFromTemplate] = useState(false)
  const { user, schoolFeatures, schoolSlug } = useAuthContext()
  const templatesEnabled = user?.is_admin && schoolFeatures?.class_templates === true
  const { refreshCohorts } = useCohortContext()
  const navigate = useNavigate()
  const location = useLocation()
  const toast = useToast()
  const formId = useId()
  const newCohortButton = useRef<HTMLButtonElement>(null)
  const { data: templateLibrary, loading: loadingTemplates, error: templateLoadError, reload: reloadTemplates } = useStaffResource<components['schemas']['ClassTemplateLibrary']>(
    templatesEnabled ? `cohort-template-choices:${schoolSlug ?? ''}` : 'cohort-template-choices:disabled',
    async () => templatesEnabled ? api.getClassTemplates() : {},
  )
  const { data: lists, loading, error: loadError, reload } = useStaffResource<{ cohorts: CohortSummary[]; curricula: CurriculumSummary[] }>('cohort-list', async () => {
    const [cohortsRes, curriculaRes] = await Promise.all([api.getCohorts(), api.getCurricula()])
    return cohortsRes.data && curriculaRes.data ? { data: { cohorts: cohortsRes.data.cohorts, curricula: curriculaRes.data.curricula }, error: cohortsRes.error || curriculaRes.error, fromCache: cohortsRes.fromCache || curriculaRes.fromCache } : { error: cohortsRes.error || curriculaRes.error }
  })
  const cohorts = lists?.cohorts || []
  const curricula = lists?.curricula || []
  const [createParam, setCreateParam] = useUrlParam('create', urlParsers.oneOf(['false', 'true', 'blank'] as const, 'false'))
  const showCreate = createParam !== 'false'
  const checkTemplates = templatesEnabled && createParam === 'true'
  const showCreateChoices = checkTemplates && Boolean(templateLibrary?.templates.length)
  const showTemplateLoading = checkTemplates && !templateLibrary && loadingTemplates
  const runningCohorts = templatesEnabled ? cohorts.filter(cohort => cohort.status === 'active') : []
  const [guidedTerms, setGuidedTerms] = useState(emptyGuidedTerms)
  const [reviewTarget, setReviewTarget] = useState('')
  const [reviewResponse, setReviewResponse] = useState('')
  const [creating, setCreating] = useState(false)
  const [error, setError] = useState<string | null>(null)
  // The status filter lives in the URL (L-0.6), so Back from a cohort returns to the same list.
  const [statusFilter, setStatusFilter] = useUrlParam('status', COHORT_STATUS)
  useListScrollMemory(Boolean(lists))
  const [form, setForm] = useState<CreateCohortForm>({
    name: '',
    cohort_type: 'bootcamp',
    curriculum_id: '',
    start_date: '',
    end_date: '',
    course_delivery: 'program',
  })

  const cohortCounts = useMemo(() => ({
    current: cohorts.filter((cohort) => cohort.status === 'active' || cohort.status === 'upcoming').length,
    inactive: cohorts.filter((cohort) => cohort.status === 'completed' || cohort.status === 'archived').length,
    all: cohorts.length,
  }), [cohorts])

  const visibleCohorts = useMemo(() => {
    const filtered = cohorts.filter((cohort) => {
      if (statusFilter === 'all') return true
      if (statusFilter === 'current') return cohort.status === 'active' || cohort.status === 'upcoming'
      return cohort.status === 'completed' || cohort.status === 'archived'
    })

    return [...filtered].sort((a, b) => {
      const statusOrder: Record<string, number> = { active: 0, upcoming: 1, completed: 2, archived: 3 }
      const statusDelta = (statusOrder[a.status] ?? 99) - (statusOrder[b.status] ?? 99)
      if (statusDelta !== 0) return statusDelta
      return new Date(b.start_date).getTime() - new Date(a.start_date).getTime()
    })
  }, [cohorts, statusFilter])

  // A cohort opened from here goes back to this filtered list ("Back to Cohorts · Past").
  const cohortLinkState = listLinkState(location, statusFilter === 'current' ? 'Cohorts' : `Cohorts · ${statusFilter === 'inactive' ? 'Past' : 'All'}`)

  const handleCreate = async (e: React.FormEvent) => {
    e.preventDefault()
    if (!form.name || !form.curriculum_id || !form.start_date) return

    setCreating(true)
    setError(null)

    const res = await api.createCohort({
      name: form.name,
      cohort_type: form.cohort_type,
      curriculum_id: form.curriculum_id as number,
      start_date: form.start_date,
      end_date: form.end_date || undefined,
      course_delivery: form.course_delivery,
      public_checkout_enabled: false,
      ...(form.course_delivery === 'guided' ? guidedTermParams(guidedTerms) : {}),
      review_sla_business_days: reviewTarget ? Number(reviewTarget) : undefined,
      review_response_time: reviewResponse.trim() || undefined,
    })

    if (res.data) {
      toast.success(`Created cohort "${form.name}"`)
      await refreshCohorts()
      navigate(cohortPath(res.data.cohort.id))
    } else {
      const message = res.error || 'Failed to create cohort'
      setError(message)
      toast.error(message)
      setCreating(false)
    }
  }

  // WebKit does not focus buttons on click. Give Modal the actual opener to restore.
  const openCopy = (event: React.MouseEvent<HTMLButtonElement>, cohort: CohortSummary) => {
    event.currentTarget.focus({ preventScroll: true })
    setCloneSource(cohort)
  }

  const closeTemplateCohort = async (created: boolean) => {
    setStartFromTemplate(false)
    if (created) await Promise.all([reload(), refreshCohorts()])
  }

  const cancelCreate = () => {
    setCreateParam('false')
    setError(null)
    newCohortButton.current?.focus()
  }

  if (loading && !lists) return <LoadingSpinner message="Loading cohorts..." />

  if (!lists) return <div className="app-page-wide"><LoadError error={loadError || 'Cohorts unavailable.'} retry={() => void reload()} /></div>

  return (
    <div className="app-page-wide">
      <PageHeader
        title="Cohorts"
        description={<>{cohorts.length === 1 ? '1 cohort' : `${cohorts.length} cohorts`} · {user?.is_admin ? 'Create, organize, and reopen every cohort.' : 'Open the cohorts you teach and see what needs attention.'}</>}
        actions={user?.is_admin ? <Button ref={newCohortButton} variant={showCreate ? 'secondary' : 'primary'} aria-expanded={showCreate} onClick={() => { if (!showCreate) setCreateParam('true') }}><Plus className="h-4 w-4" />New cohort</Button> : null}
        menu={[
          { key: 'refresh', label: loading ? 'Refreshing…' : 'Refresh', icon: <RefreshCw aria-hidden="true" />, onSelect: () => {
            void reload()
            if (templatesEnabled) void reloadTemplates()
          } },
        ]}
      />

      {showTemplateLoading && (
        <div className="app-surface p-4 sm:p-6">
          <LoadingSpinner message="Checking for class templates…" />
          <Button variant="quiet" onClick={cancelCreate}>Cancel</Button>
        </div>
      )}

      {showCreateChoices && (
        <section aria-labelledby={`${formId}-choices`} className="app-surface space-y-4 p-4 sm:p-6">
          <h2 id={`${formId}-choices`} ref={focusHeading} tabIndex={-1} className="text-lg font-bold text-ink outline-none">Create new cohort</h2>
          <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
            <Button onClick={(event) => {
              event.currentTarget.focus({ preventScroll: true })
              setStartFromTemplate(true)
            }}>Start from a class template</Button>
            <Button variant="secondary" onClick={() => setCreateParam('blank')}>Start blank</Button>
            <Button variant="quiet" onClick={cancelCreate}>Cancel</Button>
          </div>
          {runningCohorts.length > 0 && (
            <details className="border-t border-line pt-1">
              <summary className="min-h-11 cursor-pointer py-3 text-sm font-semibold text-ink">Copy a running cohort</summary>
              <ul className="max-h-48 space-y-2 overflow-y-auto p-1">
                {runningCohorts.map(cohort => (
                  <li key={cohort.id}>
                    <Button variant="secondary" className="max-w-full whitespace-normal text-left wrap-break-word" onClick={(event) => openCopy(event, cohort)}>
                      {cohort.name}
                    </Button>
                  </li>
                ))}
              </ul>
            </details>
          )}
        </section>
      )}

      {showCreate && user?.is_admin && !showCreateChoices && !showTemplateLoading && (
        <form onSubmit={handleCreate} className="app-surface p-6 space-y-4">
          <h2 ref={createParam === 'blank' ? focusHeading : undefined} tabIndex={createParam === 'blank' ? -1 : undefined} className="text-lg font-bold text-ink outline-none">Create new cohort</h2>

          {checkTemplates && !templateLibrary && templateLoadError && (
            <LoadError error="Could not check for class templates." retry={() => void reloadTemplates()} />
          )}

          {error && (
            <div role="alert" className="rounded-xl border border-danger-line bg-danger-soft px-4 py-3 text-sm text-danger-ink">{error}</div>
          )}

          <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
            <div>
              <label htmlFor={`${formId}-name`} className="block text-sm font-semibold text-ink-secondary mb-1">Cohort name *</label>
              <input
                id={`${formId}-name`}
                type="text"
                required
                value={form.name}
                onChange={(e) => setForm({ ...form, name: e.target.value })}
                placeholder="e.g., Cohort 4"
                className="app-control w-full"
              />
            </div>
            <div>
              <label htmlFor={`${formId}-type`} className="block text-sm font-semibold text-ink-secondary mb-1">Type</label>
              <select
                id={`${formId}-type`}
                value={form.cohort_type}
                onChange={(e) => setForm({ ...form, cohort_type: e.target.value })}
                className="app-control w-full"
              >
                {COHORT_TYPES.map((t) => (
                  <option key={t.value} value={t.value}>{t.label}</option>
                ))}
              </select>
            </div>
            <div>
              <label htmlFor={`${formId}-curriculum`} className="block text-sm font-semibold text-ink-secondary mb-1">Curriculum *</label>
              <select
                id={`${formId}-curriculum`}
                required
                value={form.curriculum_id}
                onChange={(e) => setForm({ ...form, curriculum_id: e.target.value ? Number(e.target.value) : '' })}
                className="app-control w-full"
              >
                <option value="">Select a curriculum...</option>
                {(['active', 'draft'] as const).map(status => <optgroup key={status} label={status === 'active' ? 'Active' : 'Draft — publish before selling'}>{curricula.filter(c => c.status === status || (!c.status && status === 'active')).map(c => <option key={c.id} value={c.id}>{c.name} · {status === 'active' ? 'Active' : 'Draft'}</option>)}</optgroup>)}
              </select>
            </div>
            <div>
              <label htmlFor={`${formId}-start`} className="block text-sm font-semibold text-ink-secondary mb-1">Start date *</label>
              <input
                id={`${formId}-start`}
                type="date"
                required
                value={form.start_date}
                onChange={(e) => setForm({ ...form, start_date: e.target.value })}
                className="app-control w-full"
              />
            </div>
            <div>
              <label htmlFor={`${formId}-end`} className="block text-sm font-semibold text-ink-secondary mb-1">End date</label>
              <input
                id={`${formId}-end`}
                type="date"
                value={form.end_date}
                onChange={(e) => setForm({ ...form, end_date: e.target.value })}
                className="app-control w-full"
              />
            </div>
          </div>

          <DeliveryChoice
            value={form.course_delivery}
            onChange={course_delivery => setForm({ ...form, course_delivery })}
            selfPacedLabel="Self-paced course"
          />
          {form.course_delivery === 'self_paced' && <p className="mt-2 text-sm text-ink-secondary">Learners study the selected modules on their own schedule and can ask for help during the help period instead of joining live classes. Checkout stays off. Next, assign a support instructor and set the price, access, help period, and readiness in cohort settings. Existing cohorts and enrollments are unchanged.</p>}
          {form.course_delivery === 'guided' && <GuidedTermsFields terms={guidedTerms} onChange={setGuidedTerms} />}
          <details className="rounded-xl border border-line px-3 pb-2">
            <summary className="min-h-11 cursor-pointer py-3 text-sm font-semibold text-ink">
              Review settings
            </summary>
            <div className="space-y-3 pb-2">
              <label className="block text-sm font-semibold">
                Typical response time
                <input
                  className="app-control mt-1 min-h-11 w-full"
                  maxLength={200}
                  value={reviewResponse}
                  onChange={event => setReviewResponse(event.target.value)}
                  placeholder="Use the school default"
                />
              </label>
              <ReviewTargetField value={reviewTarget} onChange={setReviewTarget} />
            </div>
          </details>

          <div className="flex flex-wrap items-center gap-3 pt-2">
            <Button type="submit" disabled={creating}>
              {creating ? 'Creating...' : 'Create cohort'}
            </Button>
            <Button variant="quiet" onClick={cancelCreate}>Cancel</Button>
          </div>
        </form>
      )}

      {loadError && <LoadError error={loadError} stale retry={() => void reload()} />}
      {cohorts.length === 0 && !showCreate ? (
        <EmptyState
          icon={Layers3}
          title="No cohorts yet"
          description="Create your first cohort to start enrolling students."
        />
      ) : (
        <div className="space-y-4">
          <div className="flex flex-wrap items-center gap-2" role="group" aria-label="Filter cohorts by status">
            {([
              { key: 'current', label: 'Current', count: cohortCounts.current },
              { key: 'inactive', label: 'Past', count: cohortCounts.inactive },
              { key: 'all', label: 'All', count: cohortCounts.all },
            ] as const).map((filter) => (
              <FilterChip
                key={filter.key}
                selected={statusFilter === filter.key}
                count={filter.count}
                onClick={() => setStatusFilter(filter.key)}
              >
                {filter.label}
              </FilterChip>
            ))}
          </div>

          {visibleCohorts.length === 0 ? (
            <div className="rounded-2xl border border-dashed border-line bg-surface-raised px-5 py-8 text-center text-sm text-ink-muted">
              {statusFilter === 'current'
                ? 'No active or upcoming cohorts right now. Completed and archived cohorts are under Past.'
                : statusFilter === 'inactive'
                  ? 'No completed or archived cohorts yet.'
                  : 'No cohorts match this filter.'}
            </div>
          ) : (
            <div className="space-y-3">
              {visibleCohorts.map((cohort) => (
            <div key={cohort.id} className="space-y-2">
            <Link
              to={cohortPath(cohort.id)}
              state={cohortLinkState}
              className="pressable flex min-h-11 items-center justify-between gap-3 rounded-2xl border border-line bg-surface-raised p-5 shadow-raised hover:border-line-strong hover:bg-surface-sunken"
            >
              <div className="flex-1 min-w-0">
                <div className="flex min-w-0 items-center gap-3 mb-1">
                  <h3 className="min-w-0 truncate text-base font-semibold text-ink" title={cohort.name}>{cohort.name}</h3>
                  <CohortStatusBadge status={cohort.status} />
                </div>
                <p className="truncate text-sm text-ink-muted" title={cohort.curriculum_name}>{cohort.curriculum_name}</p>
                <p className="mt-1 text-xs font-semibold text-ink-secondary">Open for access and invitation status</p>
                <div className="flex flex-wrap items-center gap-x-4 gap-y-1 mt-2 text-xs text-ink-muted">
                  <span className="inline-flex items-center gap-1 tabular-nums">
                    <Calendar className="h-3.5 w-3.5" />
                    {formatShortDate(cohort.start_date)}
                    {cohort.end_date && ` – ${formatShortDate(cohort.end_date)}`}
                  </span>
                  <span className="inline-flex items-center gap-1 tabular-nums">
                    <Users className="h-3.5 w-3.5" />
                    {cohort.enrolled_count} enrolled
                  </span>
                </div>
              </div>
              <ChevronRight className="h-5 w-5 text-ink-muted shrink-0" />
            </Link>
            {user?.is_admin && (!templatesEnabled || cohort.status === 'active') && (
              <Button variant="secondary" size="sm" aria-label={`${templatesEnabled ? 'Copy setup for' : 'Clone'} ${cohort.name}`} onClick={(event) => openCopy(event, cohort)}>
                {templatesEnabled ? 'Copy cohort setup' : 'Clone cohort'}
              </Button>
            )}
            </div>
              ))}
            </div>
          )}
        </div>
      )}
      {templatesEnabled && startFromTemplate && <AuthoringCloneDialog kind="class_templates" onClose={draft => void closeTemplateCohort(Boolean(draft))} onCloned={async (draft) => {
        await closeTemplateCohort(true)
        navigate(cohortPath(draft.id))
      }} />}
      {cloneSource && <AuthoringCloneDialog kind="cohorts" source={cloneSource} copySetup={templatesEnabled} onClose={draft => {
        setCloneSource(null)
        if (draft) void Promise.all([refreshCohorts(), reload()])
      }} onCloned={async (copy) => {
        await refreshCohorts()
        setCloneSource(null)
        navigate(cohortPath(copy.id))
      }} />}
    </div>
  )
}
