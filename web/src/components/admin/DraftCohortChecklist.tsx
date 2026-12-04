import { CheckCircle2, Circle, Clock3 } from 'lucide-react'
import type { ReactNode } from 'react'
import { PreviewLink as Link } from '../../contexts/PreviewNavigationContext'
import { TERMS } from '../../lib/glossary'
import { cohortPath, cohortSettingsPath } from '../../lib/routes'
import type { CohortDetail } from '../../types/api'
import { LoadError } from '../shared/LoadError'
import { RecordLink } from '../shared/RecordLink'
import { Badge } from '../ui/Badge'
import { useCohortSetupChecklist, type SetupChecklist } from './useCohortSetupChecklist'

type Status = 'ready' | 'needed' | 'waiting'

const statuses = {
  ready: { label: 'Ready', tone: 'success', icon: CheckCircle2 },
  needed: { label: 'Needs setup', tone: 'warning', icon: Circle },
  waiting: { label: 'Awaiting acceptance', tone: 'pending', icon: Clock3 },
} as const

const sessionLabels = { live_class: 'Live classes', office_hours: 'Office hours' } as const
const deliveryLabels = { program: TERMS.liveProgram, guided: TERMS.smallClass, self_paced: TERMS.selfPaced } as const

type Task = {
  label: string
  status: Status
  details?: ReactNode[]
  action?: { label: string; to: string }
}

function checklistTasks(setup: SetupChecklist, cohort: CohortDetail, isAdmin: boolean): Task[] {
  const { id } = cohort
  const missingDates = setup.dates.filter(date => !date.date)
  const { invitations } = setup
  const inviteStatus = !invitations.total || invitations.not_invited || invitations.expired
    ? 'needed' : invitations.pending ? 'waiting' : 'ready'
  const dateSection = missingDates.some(date => date.editable) ? 'cohort-template-dates' : 'cohort-dates'
  const schedule = cohortPath(id, 'schedule')
  const settings = cohortSettingsPath(id)
  const chatSettings = cohort.features?.class_channels === false
    || (setup.chat_issues.length > 0 && setup.chat_issues.every(issue => issue.code === 'self_paced_peer_space_disabled'))

  const tasks: Task[] = [
    {
      label: 'Cohort dates',
      status: missingDates.length ? 'needed' : 'ready',
      details: missingDates.map(date => date.label),
      action: isAdmin ? { label: 'Review dates', to: `${settings}#${dateSection}` } : undefined,
    },
    {
      label: 'Curriculum and module assignments',
      status: setup.curriculum.ready ? 'ready' : 'needed',
      details: setup.curriculum.missing.length
        ? setup.curriculum.missing.map(module => (
          <>
            <RecordLink record={{ type: 'module', id: module.id, cohortId: id }} variant="plain" touchTarget>{module.name}</RecordLink>
            {cohort.course_delivery === 'self_paced' ? ' needs to be assigned.' : ' needs a release schedule.'}
          </>
        ))
        : setup.curriculum.ready ? [] : ['Assign modules with published content.'],
      action: isAdmin ? { label: 'Configure learning', to: cohortSettingsPath(id, 'curriculum') }
        : { label: 'View curriculum', to: cohortPath(id, 'learning') },
    },
    {
      label: 'Teaching team',
      status: setup.staff_confirmed ? 'ready' : 'needed',
      details: setup.staff_confirmed ? [] : ['Confirm staff by assigning instructors to this cohort.'],
      action: isAdmin ? { label: 'Manage teaching team', to: cohortPath(id, 'team') } : undefined,
    },
    {
      label: 'Class chat',
      status: setup.chat_issues.length ? 'needed' : 'ready',
      details: setup.chat_issues.map(issue => issue.reason),
      action: chatSettings
        ? (isAdmin ? { label: 'Review chat settings', to: settings } : undefined)
        : { label: 'Review class chat', to: cohortPath(id, 'communication') },
    },
  ]

  for (const kind of ['live_class', 'office_hours'] as const) {
    const pending = setup.sessions[kind]
    if (pending === undefined) continue
    tasks.push({
      label: sessionLabels[kind],
      status: pending ? 'needed' : 'ready',
      details: pending ? [`${pending} awaiting activation.`] : [],
      action: { label: `Review ${sessionLabels[kind].toLowerCase()}`, to: schedule },
    })
  }

  if (setup.meetings) {
    tasks.push({
      label: 'Meetings',
      status: setup.meetings,
      details: setup.meetings === 'needed' ? ['Choose a host to activate the saved defaults.'] : [],
      action: isAdmin || setup.meetings === 'ready'
        ? { label: setup.meetings === 'needed' ? 'Choose Meetings host' : 'View Meetings', to: schedule } : undefined,
    })
  }

  const alreadyMembers = invitations.total - invitations.invited - invitations.not_invited
  const inviteCounts = [`${invitations.invited} invited`, `${invitations.accepted} accepted`]
  if (alreadyMembers > 0) inviteCounts.push(alreadyMembers === 1 ? '1 already a member' : `${alreadyMembers} already members`)
  const inviteDetails = [inviteCounts.join(' · ')]
  if (!invitations.total) inviteDetails.push('Add students to start sending invitations.')
  if (invitations.not_invited) inviteDetails.push(`${invitations.not_invited} still need an invitation.`)
  if (invitations.expired) inviteDetails.push(`${invitations.expired} expired.`)
  tasks.push({
    label: 'Student invitations',
    status: inviteStatus,
    details: inviteDetails,
    action: { label: isAdmin ? 'Manage invitations' : 'View students', to: cohortPath(id, 'students') },
  })
  return tasks
}

export function DraftCohortChecklist({ cohort, isAdmin, fallback }: {
  cohort: CohortDetail
  isAdmin: boolean
  fallback: ReactNode
}) {
  const { setup, error, unavailable, retry } = useCohortSetupChecklist(cohort.id, true)
  if (unavailable) return fallback
  if (error) return <LoadError error={error} retry={retry} />

  const tasks = setup ? checklistTasks(setup, cohort, isAdmin) : []
  const ready = tasks.filter(task => task.status === 'ready').length

  return (
    <section className="app-surface space-y-4 p-4 sm:p-5" aria-labelledby="cohort-setup-checklist-heading">
      <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
        <div className="flex flex-wrap items-center gap-2">
          <h2 id="cohort-setup-checklist-heading" className="text-lg font-bold text-ink">Setup checklist</h2>
          <Badge>{deliveryLabels[cohort.course_delivery ?? 'program']}</Badge>
        </div>
        {setup && <span className="text-sm font-semibold tabular-nums text-ink-muted">{ready} of {tasks.length} ready</span>}
      </div>
      {setup ? (
        <ul className="divide-y divide-line rounded-xl border border-line">
          {tasks.map(task => {
            const { label, tone, icon: Icon } = statuses[task.status]
            return (
              <li key={task.label} className="flex flex-col gap-x-5 px-4 py-3 sm:flex-row sm:items-center sm:justify-between">
                <div className="min-w-0 space-y-1">
                  <div className="flex flex-wrap items-center gap-2">
                    <h3 className="text-sm font-semibold text-ink">{task.label}</h3>
                    <Badge tone={tone} icon={<Icon className="size-3.5" aria-hidden="true" />}>{label}</Badge>
                  </div>
                  {task.details?.map((detail, index) => (
                    <p key={index} className="break-words text-sm text-ink-secondary">{detail}</p>
                  ))}
                </div>
                {task.action && (
                  <Link to={task.action.to} className="app-link flex min-h-11 shrink-0 items-center self-start text-sm font-semibold sm:self-center">
                    {task.action.label}
                  </Link>
                )}
              </li>
            )
          })}
        </ul>
      ) : <p role="status" className="text-sm text-ink-muted">Loading setup checklist…</p>}
    </section>
  )
}
