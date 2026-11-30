import { useEffect, useId, useLayoutEffect, useRef, useState } from 'react'
import { Building2, Check, ChevronRight } from 'lucide-react'
import { useAuthContext } from '../../contexts/AuthContext'
import { useToast } from '../../contexts/ToastContext'
import { useUploadActivity } from '../../contexts/UploadContext'
import { useNavigateAfterLeave } from '../../lib/useLeaveGuard'
import { api } from '../../lib/api'
import { safeLogoUrl } from '../../lib/schoolBrand'
import { schoolPalette } from '../../lib/schoolPalette'
import { useTheme } from '../../lib/theme'
import type { SelectableSchool } from '../../types/api'
import { Button } from '../ui/Button'

function SchoolBadge({ school }: { school: SelectableSchool }) {
  const { theme } = useTheme()
  const [failedLogo, setFailedLogo] = useState('')
  const logo = safeLogoUrl(school.logo_url)
  const accent = school.accent_color
  const palette = accent && /^#[0-9a-f]{6}$/.test(accent) ? schoolPalette(accent)[theme] : null
  return (
    <span
      aria-hidden="true"
      className="grid size-10 shrink-0 place-items-center overflow-hidden rounded-lg bg-primary-soft font-bold text-primary-soft-ink"
      style={palette ? { backgroundColor: palette.soft, color: palette.softInk } : undefined}
    >
      {logo && logo !== failedLogo
        ? <img alt="" src={logo} onError={() => setFailedLogo(logo)} className="size-full bg-surface-raised object-contain p-1" />
        : (school.short_name || school.name).trim().charAt(0).toUpperCase()}
    </span>
  )
}

export const UPLOAD_SWITCH_MESSAGE = 'Finish or cancel your upload before switching schools'

function SchoolPicker({ titleId, onCancel, onChoose, uploadActive = false }: {
  titleId: string
  onCancel?: () => void
  onChoose?: (slug: string) => Promise<boolean | undefined>
  uploadActive?: boolean
}) {
  const { schools, schoolSlug, selectSchool, signOut } = useAuthContext()
  const [pending, setPending] = useState<string | null>(null)
  const [error, setError] = useState('')
  const busy = useRef(false)
  const [counts, setCounts] = useState<SelectableSchool[]>([])
  const schoolCount = schools?.length ?? 0
  useEffect(() => {
    if (schoolCount < 2) return
    let active = true
    void api.getMySchools().then((result) => {
      if (active && result.data) setCounts(result.data.schools)
    }).catch(() => undefined)
    return () => { active = false }
  }, [schoolCount, schoolSlug])

  const choose = async (slug: string) => {
    const select = onChoose ?? selectSchool
    if (busy.current || uploadActive || !select) return
    busy.current = true
    setPending(slug)
    setError('')
    try {
      if (await select(slug) === false) setError('The session changed. Choose a school again.')
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Could not open this school. Try again.')
    } finally {
      busy.current = false
      setPending(null)
    }
  }

  const leave = async () => {
    if (busy.current) return
    if (onCancel) {
      onCancel()
      return
    }
    busy.current = true
    setPending('sign-out')
    setError('')
    try {
      await signOut?.()
    } catch {
      setError('Could not sign out. Try again.')
    } finally {
      busy.current = false
      setPending(null)
    }
  }

  return (
    <div className="space-y-4 p-5 sm:p-6">
      <div className="flex items-center gap-3">
        <span className="grid size-10 shrink-0 place-items-center rounded-xl bg-primary-soft text-primary-soft-ink">
          <Building2 className="size-5" aria-hidden="true" />
        </span>
        {onCancel
          ? <h2 id={titleId} className="text-xl font-bold text-ink">Switch school</h2>
          : <h1 id={titleId} className="text-xl font-bold text-ink">Choose a school</h1>}
      </div>
      <ul className="space-y-2" aria-label="Your schools">
        {schools?.map((school) => {
          const pendingCounts = counts.find((entry) => entry.slug === school.slug)
          const count = (pendingCounts?.unread_notification_count ?? 0) + (pendingCounts?.unread_dm_count ?? 0)
          return (
            <li key={school.slug}>
              <Button fullWidth variant="secondary" className="justify-start gap-3 px-3 text-left" aria-current={school.slug === schoolSlug ? 'true' : undefined}
                aria-disabled={uploadActive || pending !== null || school.slug === schoolSlug} onClick={() => {
                  if (school.slug !== schoolSlug) void choose(school.slug)
                }}
              >
                <SchoolBadge school={school} />
                <span className="min-w-0 flex-1 [overflow-wrap:anywhere]">
                  <span className="block">{school.name}</span>
                  {school.slug === schoolSlug && <span className="block text-xs font-medium text-ink-muted">Current school</span>}
                </span>
                {count > 0 && <span className="shrink-0 rounded-full bg-primary-soft px-2 py-0.5 text-xs font-bold text-primary-soft-ink">
                  <span className="sr-only">{count} unread</span><span aria-hidden="true">{count > 99 ? '99+' : count}</span>
                </span>}
                {school.slug === schoolSlug ? <Check className="size-4 shrink-0 text-primary-ink" aria-hidden="true" /> : <ChevronRight className="size-4 shrink-0 text-ink-muted" aria-hidden="true" />}
              </Button>
            </li>
          )
        })}
      </ul>
      {uploadActive && <p className="text-sm text-ink-secondary">{UPLOAD_SWITCH_MESSAGE}</p>}
      {error && <p role="alert" className="rounded-xl border border-danger-line bg-danger-soft px-3 py-2 text-sm text-danger-ink">{error}</p>}
      {pending && <p role="status" className="text-sm text-ink-secondary">{pending === 'sign-out' ? 'Signing out…' : 'Opening school…'}</p>}
      <Button variant="quiet" onClick={() => void leave()} aria-disabled={pending !== null}>{onCancel ? 'Cancel' : 'Sign out'}</Button>
    </div>
  )
}

export function SchoolSelectionPage() {
  const titleId = useId()
  return (
    <main className="flex min-h-svh items-center justify-center bg-surface-page p-4">
      <section aria-labelledby={titleId} className="w-full max-w-md rounded-2xl border border-line bg-surface-raised shadow-raised">
        <SchoolPicker titleId={titleId} />
      </section>
    </main>
  )
}

export function SchoolSwitchDialog({ onClose }: { onClose: () => void }) {
  const titleId = useId()
  const dialogRef = useRef<HTMLDialogElement>(null)
  const openerRef = useRef<HTMLElement | null>(null)
  const navigateAfterLeave = useNavigateAfterLeave()
  const { selectSchool } = useAuthContext()
  const { active, isActive } = useUploadActivity()
  const toast = useToast()

  useLayoutEffect(() => {
    const dialog = dialogRef.current
    openerRef.current = document.activeElement instanceof HTMLElement ? document.activeElement : null
    dialog?.showModal()
    dialog?.querySelector<HTMLButtonElement>('button:not([aria-disabled="true"])')?.focus()
    return () => { dialog?.close() }
  }, [])

  const close = () => {
    dialogRef.current?.close()
    openerRef.current?.focus()
    onClose()
  }

  const choose = async (slug: string) => {
    if (!selectSchool || !navigateAfterLeave) return false
    if (isActive?.()) throw new Error(UPLOAD_SWITCH_MESSAGE)
    const dialog = dialogRef.current
    // The leave confirmation must be able to take focus outside this native modal.
    dialog?.close()
    dialog?.removeAttribute('data-app-modal')
    const arrived = await navigateAfterLeave('/dashboard')
    if (dialog?.isConnected) {
      dialog.setAttribute('data-app-modal', '')
      dialog.showModal()
    }
    if (!arrived) return
    try {
      if (isActive?.()) throw new Error(UPLOAD_SWITCH_MESSAGE)
      if (!await selectSchool(slug)) return false
      close()
      requestAnimationFrame(() => {
        document.querySelector<HTMLElement>('#main-content, #community-gate-title')?.focus()
      })
      return true
    } catch (error) {
      if (!dialog?.isConnected) {
        toast.error(error instanceof Error ? error.message : 'Could not open this school. Try again.')
        return
      }
      throw error
    }
  }

  return (
    <dialog
      ref={dialogRef}
      aria-labelledby={titleId}
      data-app-modal
      onCancel={(event) => {
        event.preventDefault()
        if (!dialogRef.current?.querySelector('[role="status"]')) close()
      }}
      onKeyDown={(event) => event.stopPropagation()}
      className="m-auto max-h-[calc(100dvh-2rem)] w-[calc(100%-2rem)] max-w-md overflow-y-auto rounded-2xl border border-line bg-surface-overlay text-ink shadow-overlay backdrop:bg-scrim"
    >
      <SchoolPicker titleId={titleId} onCancel={close} onChoose={choose} uploadActive={active} />
    </dialog>
  )
}
