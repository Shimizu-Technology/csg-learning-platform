import { Plus } from 'lucide-react'
import { Button } from '../../ui/Button'
import { configControl, configLabel, configSection, type EmailConfiguration } from './configurationFields'

type Resource = EmailConfiguration['approved_resource_links'][number]
type Audience = Resource['allowed_audiences'][number]
type Window = EmailConfiguration['send_window_override']
type Weekday = NonNullable<Window['weekdays']>[number]

const audiences: Record<Audience, string> = { students: 'Students', pending_students: 'Pending students', staff: 'Staff' }
const weekdays: Record<Weekday, string> = {
  monday: 'Monday', tuesday: 'Tuesday', wednesday: 'Wednesday', thursday: 'Thursday',
  friday: 'Friday', saturday: 'Saturday', sunday: 'Sunday',
}

function formatTime(minutes: number | undefined) {
  if (minutes === undefined || minutes === 1440) return ''
  const hour = Math.floor(minutes / 60)
  return [hour, minutes % 60].map((segment) => String(segment).padStart(2, '0')).join(':')
}

function parseTime(value: string) {
  if (!value) return undefined
  const [hour, minute] = value.split(':').map(Number)
  const minutes = hour * 60 + minute
  return Number.isFinite(minutes) ? minutes : undefined
}

export function CohortEmailOptionsEditor({
  draft, onChange,
}: {
  draft: EmailConfiguration
  onChange: (fields: Partial<EmailConfiguration>) => void
}) {
  const links = draft.approved_resource_links
  const window = draft.send_window_override
  const inherited = draft.inherited_send_window
  const hasOverride = Boolean(window.weekdays)
  const windowDays = window.weekdays ?? []

  function addResource() {
    const key = crypto.randomUUID()
    onChange({ approved_resource_links: [...links, { key, label: '', url: '', allowed_audiences: [] }] })
  }

  function changeResource(key: string, fields: Partial<Resource>) {
    onChange({ approved_resource_links: links.map((link) => link.key === key ? { ...link, ...fields } : link) })
  }

  function changeWindow(fields: Partial<Window>) {
    onChange({ send_window_override: { ...window, ...fields } })
  }

  return (
    <>
      <section className={configSection} aria-labelledby="email-resources-heading">
        <div>
          <h3 id="email-resources-heading" className="font-bold text-ink">Approved resource links</h3>
          <p className="mt-1 text-sm text-ink-secondary">Enter a public HTTPS link and choose who may receive it.</p>
        </div>
        {links.map((link, index) => (
          <fieldset key={link.key} className="min-w-0 space-y-3 rounded-xl border border-line p-3 sm:p-4">
            <legend className="max-w-full break-words px-1 text-sm font-bold text-ink">{link.label || `Resource ${index + 1}`}</legend>
            <div className="grid min-w-0 gap-3 sm:grid-cols-2">
              <label className={configLabel}>
                <span>Resource name</span>
                <input className={configControl} required maxLength={120} value={link.label} onChange={(event) => {
                  changeResource(link.key, { label: event.target.value })
                }} />
              </label>
              <label className={configLabel}>
                <span>Resource URL</span>
                <input className={configControl} type="url" required maxLength={2048} value={link.url} onChange={(event) => {
                  changeResource(link.key, { url: event.target.value })
                }} />
              </label>
            </div>
            <fieldset>
              <legend className="text-sm font-semibold text-ink">Allowed audience</legend>
              <div className="flex flex-wrap gap-x-4">
                {(Object.keys(audiences) as Audience[]).map((audience) => (
                  <label key={audience} className="flex min-h-11 items-center gap-2 text-sm text-ink">
                    <input type="checkbox" checked={link.allowed_audiences.includes(audience)} onChange={(event) => {
                      const allowed_audiences = event.target.checked
                        ? [...link.allowed_audiences, audience]
                        : link.allowed_audiences.filter((value) => value !== audience)
                      changeResource(link.key, { allowed_audiences })
                    }} />
                    {audiences[audience]}
                  </label>
                ))}
              </div>
            </fieldset>
            <Button variant="quiet" onClick={() => {
              onChange({ approved_resource_links: links.filter((item) => item.key !== link.key) })
            }}>Remove resource</Button>
          </fieldset>
        ))}
        <Button variant="secondary" className="w-full sm:w-auto" onClick={addResource}>
          <Plus className="size-4" aria-hidden="true" />Add resource
        </Button>
      </section>
      <section className={configSection} aria-labelledby="email-overrides-heading">
        <h3 id="email-overrides-heading" className="font-bold text-ink">Schedule and send window</h3>
        <label className={configLabel}>
          <span>Class schedule summary</span>
          <textarea className={configControl} rows={3} maxLength={2000} value={draft.class_schedule_override ?? ''} onChange={(event) => {
            onChange({ class_schedule_override: event.target.value })
          }} />
          <span className="block text-sm font-normal text-ink-secondary">Leave blank to use the scheduled live classes.</span>
        </label>
        <label className="flex min-h-11 items-center gap-2 text-sm font-semibold text-ink">
          <input type="checkbox" checked={hasOverride} onChange={(event) => {
            onChange({ send_window_override: event.target.checked ? {
              weekdays: inherited.weekdays ?? [], start_minute: inherited.start_minute, end_minute: inherited.end_minute,
            } : {} })
          }} />
          Set a send window for this cohort
        </label>
        {hasOverride && (
          <fieldset className="min-w-0 space-y-3 rounded-xl border border-line p-3 sm:p-4">
            <legend className="px-1 text-sm font-bold text-ink">Cohort send window</legend>
            <p className="text-sm text-ink-secondary">Times use each email’s selected time zone.</p>
            <div className="flex flex-wrap gap-x-4">
              {(Object.keys(weekdays) as Weekday[]).map((day) => (
                <label key={day} className="flex min-h-11 items-center gap-2 text-sm text-ink">
                  <input type="checkbox" checked={windowDays.includes(day)} onChange={(event) => {
                    changeWindow({ weekdays: event.target.checked ? [...windowDays, day] : windowDays.filter((value) => value !== day) })
                  }} />
                  {weekdays[day]}
                </label>
              ))}
            </div>
            <div className="grid min-w-0 gap-3 sm:grid-cols-2">
              <label className={configLabel}>
                <span>From</span>
                <input className={configControl} type="time" required value={formatTime(window.start_minute)} onChange={(event) => {
                  changeWindow({ start_minute: parseTime(event.target.value) })
                }} />
              </label>
              <label className={configLabel}>
                <span>Until</span>
                <input className={configControl} type="time" required={window.end_minute !== 1440} disabled={window.end_minute === 1440}
                  value={formatTime(window.end_minute)} onChange={(event) => {
                    changeWindow({ end_minute: parseTime(event.target.value) })
                  }} />
              </label>
            </div>
            <label className="flex min-h-11 items-center gap-2 text-sm text-ink">
              <input type="checkbox" checked={window.end_minute === 1440} onChange={(event) => {
                changeWindow({ end_minute: event.target.checked ? 1440 : undefined })
              }} />
              End at midnight
            </label>
          </fieldset>
        )}
      </section>
    </>
  )
}
