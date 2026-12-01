import { useCallback, useEffect, useId, useState } from 'react'
import { AlertTriangle, Building2, CheckCircle2, Globe, Mail, RefreshCw, Clock, Palette } from 'lucide-react'
import { api, type SchoolBrandRecord, type SchoolBrandUpdate, type SchoolIdentityResponse } from '../../lib/api'
import { publicBrand } from '../../lib/brand'
import { safeLogoUrl, useSchoolBrand } from '../../lib/schoolBrand'
import { schoolPalette } from '../../lib/schoolPalette'
import { schoolTimeDescription, schoolTimeZone } from '../../lib/schoolTime'
import { useAuthContext } from '../../contexts/AuthContext'
import { SchoolMark } from '../brand/SchoolMark'
import { Badge } from '../ui/Badge'
import { Button } from '../ui/Button'

type Identity = SchoolIdentityResponse['school_identity']

export function SchoolIdentityPreview() {
  const brand = useSchoolBrand()
  const [identity, setIdentity] = useState<Identity | null>(null)
  const [schools, setSchools] = useState<SchoolBrandRecord[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [schoolListError, setSchoolListError] = useState(false)

  const load = useCallback(async () => {
    setLoading(true)
    setError(null)
    setSchoolListError(false)
    const [identityResult, schoolsResult] = await Promise.allSettled([api.getSchoolIdentity(), api.getSchools()])
    const response = identityResult.status === 'fulfilled' ? identityResult.value : null
    if (response?.data && !response.error && !response.fromCache) {
      setIdentity(response.data.school_identity)
    } else {
      setError(response?.error || 'Could not load server branding settings.')
    }

    const list = schoolsResult.status === 'fulfilled' ? schoolsResult.value : null
    if (list?.data && !list.error && !list.fromCache) {
      setSchools(list.data.schools)
    } else {
      setSchools([])
      setSchoolListError(list?.status !== 403 && list?.status !== 401)
    }
    setLoading(false)
  }, [])

  useEffect(() => {
    void load()
  }, [load])

  // The build and the API must agree only for the deployment brand; a school's brand lives on its record.
  const mismatches: string[] = []
  if (identity?.source === 'deployment') {
    if (identity.name !== publicBrand.schoolName) mismatches.push(`School name (API "${identity.name}" vs Web "${publicBrand.schoolName}")`)
    if (identity.product_name !== publicBrand.productName) mismatches.push(`Product name (API "${identity.product_name}" vs Web "${publicBrand.productName}")`)
    if (identity.support_email !== publicBrand.supportEmail) mismatches.push(`Support email (API "${identity.support_email}" vs Web "${publicBrand.supportEmail}")`)
    if (identity.site_url?.replace(/\/$/, '') !== publicBrand.siteUrl.replace(/\/$/, '')) mismatches.push('Public school website URL')
    if (identity.app_url.replace(/\/$/, '') !== publicBrand.appUrl.replace(/\/$/, '')) mismatches.push('Public app URL')
  }
  const ownSchool = identity?.source === 'school'

  return (
    <div className="space-y-5">
      <section className="app-surface space-y-5 p-5 sm:p-6" aria-labelledby="school-identity-heading">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <h2 id="school-identity-heading" className="flex items-center gap-2 text-lg font-bold text-ink">
              <Building2 className="h-5 w-5 text-ink-muted" aria-hidden="true" />
              School identity
            </h2>
            <p className="mt-1 text-sm text-ink-secondary">
              {ownSchool
                ? 'The name, logo, time zone and email sender your school’s learners and staff see.'
                : 'Read-only preview of the branding learners see in the app, public pages, and outgoing emails.'}
            </p>
          </div>
          <Button variant="secondary" size="sm" disabled={loading} onClick={() => void load()}>
            <RefreshCw className="h-4 w-4" aria-hidden="true" />
            {loading ? 'Checking…' : 'Refresh'}
          </Button>
        </div>

        {/* Visual brand header preview */}
        <div className="flex flex-wrap items-center gap-4 rounded-2xl border border-line bg-surface-sunken p-4 sm:p-5">
          {brand.source === 'school' ? <SchoolMark size={56} /> : (
            <div className="flex h-14 w-14 shrink-0 items-center justify-center overflow-hidden rounded-2xl border border-line bg-surface-raised p-2">
              <SchoolMark size={48} />
            </div>
          )}
          <div className="min-w-0 flex-1">
            <div className="flex flex-wrap items-center gap-2">
              <p className="text-base font-bold text-ink [overflow-wrap:anywhere]">{brand.schoolName}</p>
              <Badge tone="neutral">{brand.schoolAbbreviation}</Badge>
            </div>
            <p className="text-sm text-ink-secondary [overflow-wrap:anywhere]">
              Product name: <strong className="text-ink">{brand.productName}</strong> · Short name: {brand.schoolShortName}
            </p>
            <p className="mt-1 text-xs text-ink-muted [overflow-wrap:anywhere]">
              Support contact: {brand.supportEmail}
            </p>
          </div>
          {identity && !ownSchool && (
            <Badge tone={mismatches.length ? 'warning' : 'success'}>
              {mismatches.length ? (
                <span className="inline-flex items-center gap-1">
                  <AlertTriangle className="h-3.5 w-3.5" aria-hidden="true" />
                  Needs alignment
                </span>
              ) : (
                <span className="inline-flex items-center gap-1">
                  <CheckCircle2 className="h-3.5 w-3.5" aria-hidden="true" />
                  Web and API match
                </span>
              )}
            </Badge>
          )}
        </div>

        {error && (
          <div role="alert" className="rounded-xl border border-warning-line bg-warning-soft px-4 py-3 text-sm text-warning-ink">
            {error} Showing built web branding below.
          </div>
        )}

        {mismatches.length > 0 && (
          <div role="alert" className="rounded-xl border border-warning-line bg-warning-soft px-4 py-3 text-sm text-warning-ink">
            <p className="font-semibold">Web and API branding differ before launch:</p>
            <ul className="mt-1 list-disc pl-5 text-xs leading-5">
              {mismatches.map((item) => (
                <li key={item}>{item}</li>
              ))}
            </ul>
          </div>
        )}

        <div className="grid gap-4 lg:grid-cols-2">
          <div className="rounded-2xl border border-line p-4">
            <h3 className="flex items-center gap-2 text-sm font-bold text-ink">
              <Mail className="h-4 w-4 text-ink-muted" aria-hidden="true" />
              Email and support
            </h3>
            <dl className="mt-3 space-y-3 text-sm">
              <IdentityRow label="Support email" value={identity?.support_email || brand.supportEmail} />
              <IdentityRow label="Email sender name" value={identity ? identity.sender_display_name : 'Loading…'} />
              {!ownSchool && (
                <>
                  <IdentityRow
                    label="Outgoing email sender"
                    value={identity ? identity.email_sender || 'Not configured on API (using provider default)' : 'Loading…'}
                  />
                  <IdentityRow label="Privacy contact" value={publicBrand.privacyEmail} />
                  <IdentityRow label="Legal operator" value={publicBrand.operatorName} />
                </>
              )}
            </dl>
          </div>

          <div className="rounded-2xl border border-line p-4">
            <h3 className="flex items-center gap-2 text-sm font-bold text-ink">
              <Clock className="h-4 w-4 text-ink-muted" aria-hidden="true" />
              {ownSchool ? 'Time zone' : 'Time zone and URLs'}
            </h3>
            <dl className="mt-3 space-y-3 text-sm">
              <IdentityRow
                label="School time zone"
                value={identity ? `${identity.time_zone} (${identity.time_zone_label})` : `${schoolTimeZone} (${schoolTimeDescription()})`}
              />
              {!ownSchool && (
                <>
                  <IdentityRow label="Public school website" value={identity?.site_url || publicBrand.siteUrl} />
                  <IdentityRow label="App URL" value={identity?.app_url || publicBrand.appUrl} />
                  <IdentityRow
                    label="Email deep-link origin"
                    value={identity ? identity.frontend_origin || 'Not set' : 'Loading…'}
                  />
                </>
              )}
            </dl>
          </div>
        </div>

        {!ownSchool && <div className="rounded-2xl border border-line bg-surface-sunken p-4 text-xs leading-5 text-ink-secondary">
          <p className="flex items-center gap-1.5 font-semibold text-ink">
            <Globe className="h-4 w-4 text-ink-muted" aria-hidden="true" />
            How to update school branding
          </p>
          <p className="mt-1">
            {publicBrand.schoolName}’s branding is configured per deployment so public pages, emails, and mobile builds stay
            consistent without storing secrets in the database. Update API boot environment variables (<code>SCHOOL_NAME</code>,{' '}
            <code>SUPPORT_EMAIL</code>, <code>SCHOOL_TIME_ZONE</code>, <code>EMAIL_SENDER_NAME</code>,{' '}
            <code>SCHOOL_SITE_URL</code>, <code>SCHOOL_APP_URL</code>) and rebuild the web client with matching{' '}
            <code>VITE_*</code> variables. Other schools’ branding is edited below.
          </p>
        </div>}
      </section>

      {schoolListError && (
        <p role="alert" className="rounded-xl border border-warning-line bg-warning-soft p-4 text-sm text-warning-ink">
          Could not load suppressed email counts. Select Refresh to try again.
        </p>
      )}

      {schools.some((school) => school.suppressed_email_count !== undefined) && (
        <section className="app-surface space-y-3 p-5 sm:p-6" aria-labelledby="mail-delivery-heading">
          <h2 id="mail-delivery-heading" className="text-lg font-bold text-ink">Suppressed email addresses</h2>
          <dl className="space-y-2 text-sm">
            {schools.map((school) => school.suppressed_email_count !== undefined && (
              <div key={school.id} className="flex justify-between gap-4">
                <dt className="min-w-0 break-words text-ink-secondary">{school.name}</dt>
                <dd className="font-semibold tabular-nums text-ink">{school.suppressed_email_count}</dd>
              </div>
            ))}
          </dl>
        </section>
      )}

      {schools.some((school) => school.editable) && (
        <section className="app-surface space-y-4 p-5 sm:p-6" aria-labelledby="school-brands-heading">
          <div>
            <h2 id="school-brands-heading" className="flex items-center gap-2 text-lg font-bold text-ink">
              <Palette className="h-5 w-5 text-ink-muted" aria-hidden="true" />
              {schools.filter((school) => school.editable).length > 1 ? 'Schools' : 'School branding'}
            </h2>
            <p className="mt-1 text-sm text-ink-secondary">
              Changes show for that school’s learners and staff the next time their app loads, and in new emails.
            </p>
          </div>
          {schools.filter((school) => school.editable).map((school) => (
            <SchoolBrandForm key={school.id} school={school} onSaved={(saved) => {
              setSchools((current) => current.map((row) => (row.id === saved.id ? saved : row)))
              void load()
            }} />
          ))}
        </section>
      )}
    </div>
  )
}

const FIELDS: Array<{ key: keyof SchoolBrandUpdate; label: string; hint?: string; type?: string; placeholder?: string }> = [
  { key: 'name', label: 'School name' },
  { key: 'short_name', label: 'Short name', hint: 'Used in “Contact …” links and the letter tile. Defaults to the school name.' },
  { key: 'logo_url', label: 'Logo', hint: 'An https:// image URL or an app path. Leave empty for a letter tile.', placeholder: 'https://…' },
  { key: 'accent_color', label: 'Accent color', hint: 'Highlights and the letter tile. Buttons use a darker shade when white text needs it.', placeholder: '#rrggbb' },
  { key: 'support_email', label: 'Support email', type: 'email' },
  { key: 'email_sender_name', label: 'Email sender name', hint: 'The name beside our sending address, for example “Your School via Hafa Class”.' },
  { key: 'time_zone', label: 'Time zone', hint: 'An IANA zone such as America/Chicago. Deadlines and meeting times show in it.' },
]

function draftFor(school: SchoolBrandRecord): Record<keyof SchoolBrandUpdate, string> {
  return {
    name: school.name, short_name: school.short_name ?? '', logo_url: school.logo_url ?? '', accent_color: school.accent_color ?? '',
    support_email: school.support_email ?? '', email_sender_name: school.email_sender_name ?? '', time_zone: school.time_zone,
  }
}

function SchoolBrandForm({ school, onSaved }: { school: SchoolBrandRecord; onSaved: (school: SchoolBrandRecord) => void }) {
  const { syncSession } = useAuthContext()
  const [baseline, setBaseline] = useState(() => draftFor(school))
  const [draft, setDraft] = useState(baseline)
  const [saving, setSaving] = useState(false)
  const [message, setMessage] = useState<{ tone: 'error' | 'success'; text: string } | null>(null)
  const formId = useId()
  const changed = JSON.stringify(draft) !== JSON.stringify(baseline)
  const accent = /^#[0-9a-fA-F]{6}$/.test(draft.accent_color.trim()) ? draft.accent_color.trim().toLowerCase() : null
  const action = accent ? schoolPalette(accent).light.action : null
  const senderName = draft.email_sender_name.trim() || `${(draft.short_name || draft.name).trim()} via ${school.brand.platform_name}`
  const logo = safeLogoUrl(draft.logo_url.trim())

  // Refresh brings newer saved values in, unless someone is mid-edit.
  const incoming = JSON.stringify(draftFor(school))
  const [synced, setSynced] = useState(incoming)
  if (incoming !== synced) {
    setSynced(incoming)
    setBaseline(draftFor(school))
    if (!changed) setDraft(draftFor(school))
  }

  const save = async (event: React.FormEvent) => {
    event.preventDefault()
    setSaving(true)
    setMessage(null)
    const update = Object.fromEntries(Object.entries(draft).map(([key, value]) => [key, value.trim() || null])) as SchoolBrandUpdate
    const response = await api.updateSchoolBrand(school.id, update)
    setSaving(false)
    if (response.data && !response.error) {
      onSaved(response.data.school)
      setBaseline(draftFor(response.data.school))
      setDraft(draftFor(response.data.school))
      setMessage({ tone: 'success', text: 'Saved.' })
      // Staff of this school see their own shell update now.
      void syncSession()
    } else {
      setMessage({ tone: 'error', text: response.error || 'Could not save this school’s branding.' })
    }
  }

  return (
    <form onSubmit={(event) => void save(event)} className="space-y-4 rounded-2xl border border-line p-4" aria-labelledby={`${formId}-title`}>
      <div className="flex flex-wrap items-center gap-3">
        <SchoolBrandSwatch actionColor={action} name={draft.short_name || draft.name} logo={logo || null} />
        <div className="min-w-0 flex-1">
          <h3 id={`${formId}-title`} className="font-bold text-ink [overflow-wrap:anywhere]">{school.name}</h3>
          <p className="text-xs text-ink-muted">Sender: {school.sender_display_name} · {school.brand.time_zone_label}</p>
        </div>
      </div>
      <dl className="grid gap-2 rounded-xl border border-line bg-surface-sunken p-3 text-xs sm:grid-cols-[7rem_minmax(0,1fr)]" aria-live="polite">
        <dt className="font-semibold text-ink-muted">Email from</dt>
        <dd className="font-mono text-ink [overflow-wrap:anywhere]" data-testid="sender-preview">"{senderName}" &lt;{school.sender_mailbox ?? 'not configured'}&gt;</dd>
        <dt className="font-semibold text-ink-muted">Colors</dt>
        <dd className="flex flex-wrap items-center gap-3 text-ink">
          {accent && action ? (
            <>
              <ColorChip color={accent} label="Accent" />
              <ColorChip color={action} label={action === accent ? 'Buttons (same)' : 'Buttons and links'} />
            </>
          ) : <span className="text-ink-muted">Build palette</span>}
        </dd>
      </dl>
      <div className="grid gap-3 sm:grid-cols-2">
        {FIELDS.map((field) => (
          <label key={field.key} className="text-sm font-semibold text-ink-secondary">
            {field.label}
            <input
              value={draft[field.key]}
              type={field.type || 'text'}
              required={field.key === 'name' || field.key === 'time_zone'}
              placeholder={field.placeholder}
              onChange={(event) => setDraft({ ...draft, [field.key]: event.target.value })}
              className="app-control mt-1 w-full font-normal"
            />
            {field.hint && <span className="mt-1 block text-xs font-normal text-ink-muted">{field.hint}</span>}
          </label>
        ))}
      </div>
      <div className="flex flex-wrap items-center gap-3">
        <Button type="submit" disabled={saving || !changed}>{saving ? 'Saving…' : 'Save branding'}</Button>
        {changed && !saving && <Button variant="quiet" onClick={() => { setDraft(draftFor(school)); setMessage(null) }}>Discard changes</Button>}
        {message && (
          <p role={message.tone === 'error' ? 'alert' : 'status'} className={`text-sm ${message.tone === 'error' ? 'text-danger-ink' : 'text-success-ink'}`}>{message.text}</p>
        )}
      </div>
    </form>
  )
}

function ColorChip({ color, label }: { color: string; label: string }) {
  return (
    <span className="inline-flex items-center gap-1.5">
      <span aria-hidden="true" style={{ backgroundColor: color }} className="h-4 w-4 rounded ring-1 ring-line" />
      <span>{label} <span className="font-mono">{color}</span></span>
    </span>
  )
}

function SchoolBrandSwatch({ actionColor, name, logo }: { actionColor: string | null; name: string; logo: string | null }) {
  if (logo) {
    return (
      <span aria-hidden="true" className="inline-flex h-10 w-10 shrink-0 items-center justify-center rounded-md bg-logo-tile p-1 ring-1 ring-line">
        <img src={logo} alt="" className="h-full w-full object-contain" />
      </span>
    )
  }
  return (
    <span aria-hidden="true" style={actionColor ? { backgroundColor: actionColor } : undefined} className="inline-flex h-10 w-10 shrink-0 items-center justify-center rounded-md bg-action-primary text-lg font-bold text-on-action">
      {name.trim().charAt(0).toUpperCase()}
    </span>
  )
}

function IdentityRow({ label, value }: { label: string; value: string }) {
  return (
    <div className="grid gap-0.5 sm:grid-cols-[10rem_minmax(0,1fr)] sm:gap-3">
      <dt className="text-ink-muted">{label}</dt>
      <dd className="font-semibold text-ink [overflow-wrap:anywhere]">{value}</dd>
    </div>
  )
}
