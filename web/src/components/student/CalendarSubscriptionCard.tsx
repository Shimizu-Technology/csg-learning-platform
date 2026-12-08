import { useCallback, useEffect, useRef, useState } from 'react'
import { Calendar, Check, Copy, RefreshCw, Trash2 } from 'lucide-react'
import { api } from '../../lib/api'
import { useAuthContext } from '../../contexts/AuthContext'
import { useConfirm } from '../../contexts/ConfirmContext'
import { useSchoolBrand } from '../../lib/schoolBrand'
import type { CalendarSubscriptionStatus } from '../../types/api'
import { Badge } from '../ui/Badge'
import { Button } from '../ui/Button'

const CALENDAR_LINK_HELP =
  'Your calendar app controls how often events refresh and may keep events it already downloaded until you remove them. Treat this link like a password; replace it if you shared it by mistake.'

const DIALOG_PROVIDER_NOTE =
  'Your calendar provider may keep events it already downloaded until you remove them.'

type CohortCalendar = { id: number; name: string }

export function CalendarSubscriptionCard({ cohort }: { cohort?: CohortCalendar } = {}) {
  const { user, schoolSlug, schools, schoolFeatures } = useAuthContext()

  const { schoolName: fallbackSchoolName } = useSchoolBrand()
  const allowedRole = cohort ? user?.role === 'instructor' || user?.role === 'admin' : user?.role === 'student'
  if (!user || !schoolSlug || !allowedRole) return null

  // While the school has calendars switched off, the card appears only for a
  // paused link, so its holder can still revoke it.
  const pausedOnly = schoolFeatures?.calendar_subscriptions !== true
  const scopeKey = `${user.id}:${schoolSlug}:${cohort?.id ?? 'learner'}`
  const scopeName = cohort?.name ?? schools?.find((item) => item.slug === schoolSlug)?.name ?? fallbackSchoolName
  return (
    <CalendarSubscriptionControls
      key={`${scopeKey}:${pausedOnly ? 'paused' : 'on'}`}
      scopeKey={scopeKey}
      scopeName={scopeName}
      cohortId={cohort?.id}
      pausedOnly={pausedOnly}
    />
  )
}

function CalendarSubscriptionControls({ scopeKey, scopeName, cohortId, pausedOnly }: {
  scopeKey: string
  scopeName: string
  cohortId?: number
  pausedOnly: boolean
}) {
  const confirmAction = useConfirm()
  const isTeachingCalendar = cohortId !== undefined
  const heading = isTeachingCalendar ? 'Teaching calendar' : 'Private calendar'
  const summary = isTeachingCalendar ? 'shared due dates, teaching sessions, and meetings you can access' : 'your due dates and schedule'

  const [status, setStatus] = useState<CalendarSubscriptionStatus | null>(null)
  const [loading, setLoading] = useState(false)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [mutating, setMutating] = useState<'issue' | 'rotate' | 'revoke' | null>(null)
  const [actionError, setActionError] = useState<string | null>(null)
  const [feedback, setFeedback] = useState<string | null>(null)
  // Ephemeral memory-only bearer URL; cleared on scope change, sign-out, revoke, conflict, pagehide/pageshow, or unmount.
  const [revealedUrl, setRevealedUrl] = useState<string | null>(null)
  const [copied, setCopied] = useState(false)

  const scopeVersionRef = useRef(0)
  const scopeKeyRef = useRef<string | null>(scopeKey)
  const revealIdRef = useRef(0)
  const abortRef = useRef<AbortController | null>(null)
  const mutationPendingRef = useRef(false)
  const copiedTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const headingRef = useRef<HTMLHeadingElement | null>(null)
  const subscribeButtonRef = useRef<HTMLButtonElement | null>(null)
  const urlInputRef = useRef<HTMLInputElement | null>(null)
  const restoreFocusRef = useRef(false)

  const clearCopiedTimer = useCallback(() => {
    if (copiedTimerRef.current !== null) {
      clearTimeout(copiedTimerRef.current)
      copiedTimerRef.current = null
    }
  }, [])

  const clearRevealedUrl = useCallback(() => {
    revealIdRef.current += 1
    clearCopiedTimer()
    setRevealedUrl(null)
    setCopied(false)
  }, [clearCopiedTimer])

  const setNextRevealedUrl = useCallback((url: string) => {
    revealIdRef.current += 1
    clearCopiedTimer()
    setCopied(false)
    setRevealedUrl(url)
  }, [clearCopiedTimer])

  const resetEphemeralState = useCallback(() => {
    clearRevealedUrl()
    setFeedback(null)
    setActionError(null)
  }, [clearRevealedUrl])

  const loadStatus = useCallback(async (expectedScope: string, expectedVersion: number, notice?: string) => {
    abortRef.current?.abort()
    const controller = new AbortController()
    abortRef.current = controller
    setLoading(true)
    setLoadError(null)
    try {
      const response = await api.getCalendarSubscription(controller.signal, cohortId)
      if (
        controller.signal.aborted ||
        scopeVersionRef.current !== expectedVersion ||
        scopeKeyRef.current !== expectedScope
      ) {
        return
      }
      if (response.data) {
        setStatus(response.data)
        if (!response.data.available || !response.data.active) {
          clearRevealedUrl()
        }
        if (notice) setActionError(notice)
      } else {
        setStatus(null)
        setLoadError(response.error || 'Could not load calendar subscription status.')
      }
    } catch {
      if (
        !controller.signal.aborted &&
        scopeVersionRef.current === expectedVersion &&
        scopeKeyRef.current === expectedScope
      ) {
        setStatus(null)
        setLoadError('Could not load calendar subscription status.')
      }
    } finally {
      if (
        scopeVersionRef.current === expectedVersion &&
        scopeKeyRef.current === expectedScope
      ) {
        setLoading(false)
      }
    }
  }, [clearRevealedUrl, cohortId])

  useEffect(() => {
    scopeVersionRef.current += 1
    scopeKeyRef.current = scopeKey
    const version = scopeVersionRef.current
    abortRef.current?.abort()
    mutationPendingRef.current = false
    restoreFocusRef.current = false
    setMutating(null)
    setStatus(null)
    setLoadError(null)
    resetEphemeralState()

    const invalidateAndClearBearer = () => {
      scopeVersionRef.current += 1
      abortRef.current?.abort()
      mutationPendingRef.current = false
      restoreFocusRef.current = false
      setMutating(null)
      resetEphemeralState()
    }

    const handlePageHide = () => {
      invalidateAndClearBearer()
    }

    const handlePageShow = (event: PageTransitionEvent) => {
      if (!event.persisted) return
      invalidateAndClearBearer()
      if (scopeKeyRef.current) {
        void loadStatus(scopeKeyRef.current, scopeVersionRef.current)
      }
    }

    if (typeof window !== 'undefined') {
      window.addEventListener('pagehide', handlePageHide)
      window.addEventListener('pageshow', handlePageShow)
    }

    void loadStatus(scopeKey, version)

    return () => {
      if (typeof window !== 'undefined') {
        window.removeEventListener('pagehide', handlePageHide)
        window.removeEventListener('pageshow', handlePageShow)
      }
      scopeVersionRef.current += 1
      revealIdRef.current += 1
      abortRef.current?.abort()
      mutationPendingRef.current = false
      restoreFocusRef.current = false
      clearCopiedTimer()
      setRevealedUrl(null)
    }
  }, [clearCopiedTimer, loadStatus, resetEphemeralState, scopeKey])

  useEffect(() => {
    if (!restoreFocusRef.current || mutating !== null || loading) return
    restoreFocusRef.current = false
    const active = typeof document !== 'undefined' ? document.activeElement : null
    if (!active || active === document.body || !active.isConnected) {
      const target = subscribeButtonRef.current ?? headingRef.current
      target?.focus()
    }
  }, [loading, mutating, status])

  const runMutation = async (
    kind: 'issue' | 'rotate' | 'revoke',
    generation: string,
    expectedScope: string,
    expectedVersion: number,
  ) => {
    abortRef.current?.abort()
    const controller = new AbortController()
    abortRef.current = controller
    setMutating(kind)
    setActionError(null)
    setFeedback(null)
    clearCopiedTimer()
    setCopied(false)

    try {
      const response =
        kind === 'issue'
          ? await api.issueCalendarSubscription(generation, controller.signal, cohortId)
          : kind === 'rotate'
            ? await api.rotateCalendarSubscription(generation, controller.signal, cohortId)
            : await api.revokeCalendarSubscription(generation, controller.signal, cohortId)

      if (
        controller.signal.aborted ||
        scopeVersionRef.current !== expectedVersion ||
        scopeKeyRef.current !== expectedScope
      ) {
        return
      }

      if (response.status === 409) {
        clearRevealedUrl()
        if (kind === 'revoke' || kind === 'rotate') {
          restoreFocusRef.current = true
        }
        await loadStatus(
          expectedScope,
          expectedVersion,
          'Your calendar link changed in another session. Status has been refreshed—review it and try again.',
        )
        return
      }

      if (response.status === 404) {
        clearRevealedUrl()
        if (kind === 'revoke' || kind === 'rotate') {
          restoreFocusRef.current = true
        }
        setStatus({ available: false, active: false, generation: null })
        return
      }

      if (!response.data) {
        setActionError(response.error || 'Could not update your calendar link. Try again.')
        return
      }

      if (kind === 'revoke') {
        restoreFocusRef.current = true
        clearRevealedUrl()
        setStatus(response.data)
        setFeedback('Calendar link revoked. Your calendar app will stop receiving updates.')
      } else {
        const issued = response.data as { available: true; active: true; generation: string; url: string }
        setStatus({ available: issued.available, active: issued.active, generation: issued.generation })
        setNextRevealedUrl(issued.url)
        setFeedback(
          kind === 'rotate'
            ? 'New calendar link ready. Your previous link no longer works.'
            : 'Private calendar link ready. Copy it now—it is shown only once.',
        )
      }
    } catch {
      if (
        !controller.signal.aborted &&
        scopeVersionRef.current === expectedVersion &&
        scopeKeyRef.current === expectedScope
      ) {
        setActionError('Could not update your calendar link. Try again.')
      }
    } finally {
      if (
        scopeVersionRef.current === expectedVersion &&
        scopeKeyRef.current === expectedScope
      ) {
        mutationPendingRef.current = false
        setMutating(null)
      }
    }
  }

  const handleSubscribe = async () => {
    if (mutationPendingRef.current || !status?.available || status.active || !status.generation) return
    mutationPendingRef.current = true
    await runMutation('issue', status.generation, scopeKey, scopeVersionRef.current)
  }

  const handleRotate = async () => {
    if (mutationPendingRef.current || !status?.available || !status.active || !status.generation) return
    const expectedScope = scopeKey
    const expectedVersion = scopeVersionRef.current
    const generation = status.generation
    mutationPendingRef.current = true

    const confirmed = await confirmAction({
      title: 'Replace calendar link?',
      description: `Your current private calendar link for ${scopeName} will stop working right away. The new link is shown only once.`,
      note: DIALOG_PROVIDER_NOTE,
      confirmLabel: 'Replace link',
      icon: 'calendar',
    })

    if (
      !confirmed ||
      scopeVersionRef.current !== expectedVersion ||
      scopeKeyRef.current !== expectedScope
    ) {
      if (scopeVersionRef.current === expectedVersion) mutationPendingRef.current = false
      return
    }

    await runMutation('rotate', generation, expectedScope, expectedVersion)
  }

  const handleRevoke = async () => {
    if (mutationPendingRef.current || !status || !(status.available || status.paused) || !status.active || !status.generation) return
    const expectedScope = scopeKey
    const expectedVersion = scopeVersionRef.current
    const generation = status.generation
    mutationPendingRef.current = true

    const confirmed = await confirmAction({
      title: 'Revoke calendar link?',
      description: status.paused
        ? `Your paused calendar link for ${scopeName} will stop working for good, even if calendars are turned back on.`
        : `Your private calendar link for ${scopeName} will stop updating immediately.`,
      note: DIALOG_PROVIDER_NOTE,
      confirmLabel: 'Revoke link',
      tone: 'danger',
    })

    if (
      !confirmed ||
      scopeVersionRef.current !== expectedVersion ||
      scopeKeyRef.current !== expectedScope
    ) {
      if (scopeVersionRef.current === expectedVersion) mutationPendingRef.current = false
      return
    }

    await runMutation('revoke', generation, expectedScope, expectedVersion)
  }

  const handleCopy = async () => {
    if (!revealedUrl) return
    const targetUrl = revealedUrl
    const expectedScope = scopeKey
    const expectedVersion = scopeVersionRef.current
    const expectedRevealId = revealIdRef.current
    const isStillCurrentReveal = () =>
      scopeKeyRef.current === expectedScope &&
      scopeVersionRef.current === expectedVersion &&
      revealIdRef.current === expectedRevealId

    setActionError(null)
    clearCopiedTimer()

    try {
      if (typeof navigator !== 'undefined' && navigator.clipboard?.writeText) {
        await navigator.clipboard.writeText(targetUrl)
        if (!isStillCurrentReveal()) return
        setCopied(true)
        setFeedback('Calendar link copied.')
        copiedTimerRef.current = setTimeout(() => {
          if (!isStillCurrentReveal()) return
          setCopied(false)
          copiedTimerRef.current = null
        }, 3000)
        return
      }
    } catch {
      if (!isStillCurrentReveal()) return
      // Fall through to selectable-text fallback for restricted mobile browsers.
    }

    if (!isStillCurrentReveal()) return
    const input = urlInputRef.current
    if (input) {
      input.focus()
      input.select()
      try {
        input.setSelectionRange(0, targetUrl.length)
      } catch {
        // Selection range is optional on read-only inputs.
      }
    }
    setCopied(false)
    setFeedback('Automatic copy is unavailable here. Select and copy the link above.')
  }

  // The server's status wins over a stale session flag: a live link still shows.
  // Feedback and errors stay visible after a revoke or a refreshed conflict.
  if (pausedOnly && !status?.paused && !status?.available && !feedback && !actionError) return null

  return (
    <section
      id="calendar-subscription"
      className="app-surface overflow-hidden"
      aria-labelledby="calendar-subscription-title"
    >
      <div className="border-b border-line px-5 py-4 sm:px-6">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="flex items-center gap-2">
            <Calendar className="h-4 w-4 text-ink-muted" aria-hidden="true" />
            <h2
              ref={headingRef}
              id="calendar-subscription-title"
              tabIndex={-1}
              className="rounded-sm text-lg font-bold tracking-tight text-ink outline-none focus-visible:ring-2 focus-visible:ring-focus/40"
            >
              {heading}
            </h2>
          </div>
          {status?.paused ? (
            <Badge tone="warning">Paused</Badge>
          ) : status?.available && (
            <Badge tone={status.active ? 'success' : 'neutral'}>
              {status.active ? 'Active' : 'Not connected'}
            </Badge>
          )}
        </div>
        <p className="mt-1 text-sm leading-6 text-ink-secondary">
          For <span className="font-medium text-ink">{scopeName}</span>.{' '}
          {status?.paused
            ? 'This calendar link is paused. You can revoke it so it stays off.'
            : `Subscribe in an external calendar app to see ${summary}.`}
        </p>
      </div>

      <div className="space-y-4 px-5 py-5 sm:px-6">
        {loading && !status ? (
          <div role="status" className="flex min-h-11 items-center gap-2 text-sm text-ink-secondary">
            <span className="h-4 w-4 animate-spin rounded-full border-2 border-line-strong border-t-ink motion-reduce:animate-none" aria-hidden="true" />
            <span>Checking calendar status…</span>
          </div>
        ) : loadError ? (
          <div className="space-y-3">
            <p role="alert" className="text-sm leading-6 text-danger-ink">
              {loadError}
            </p>
            <Button
              variant="secondary"
              onClick={() => void loadStatus(scopeKey, scopeVersionRef.current)}
              disabled={loading}
            >
              Try again
            </Button>
          </div>
        ) : status?.paused ? (
          <div className="space-y-4">
            <p className="text-sm leading-6 text-ink-secondary">
              Private calendars are paused for {scopeName}, so your calendar app isn’t getting updates. If calendars are turned back on, this link may start working again. Revoke it if you don’t want that.
            </p>
            <div>
              <Button
                variant="danger"
                onClick={() => void handleRevoke()}
                disabled={mutating !== null}
                aria-busy={mutating === 'revoke'}
              >
                <Trash2 className="h-4 w-4" aria-hidden="true" />
                {mutating === 'revoke' ? 'Revoking link…' : 'Revoke link'}
              </Button>
            </div>
            <p className="text-xs leading-5 text-ink-muted">{DIALOG_PROVIDER_NOTE}</p>
          </div>
        ) : !status?.available ? (
          <p className="text-sm leading-6 text-ink-secondary">
            {pausedOnly
              ? `Private calendars are paused for ${scopeName}. You can subscribe again when they’re turned back on.`
              : `Private calendar subscriptions aren’t available for ${scopeName} right now.`}
          </p>
        ) : !status.active ? (
          <div className="space-y-4">
            <p className="text-sm leading-6 text-ink-secondary">
              Keep this link private. Anyone with it can view the events in this calendar.
            </p>
            <div>
              <Button
                ref={subscribeButtonRef}
                onClick={() => void handleSubscribe()}
                disabled={mutating !== null}
                aria-busy={mutating === 'issue'}
              >
                <Calendar className="h-4 w-4" aria-hidden="true" />
                {mutating === 'issue' ? 'Creating link…' : 'Subscribe'}
              </Button>
            </div>
            <p className="text-xs leading-5 text-ink-muted">{CALENDAR_LINK_HELP}</p>
          </div>
        ) : (
          <div className="space-y-4">
            {revealedUrl ? (
              <div className="space-y-3 rounded-xl border border-warning-line bg-warning-soft/50 p-4">
                <p className="text-sm font-semibold text-warning-ink">
                  Shown only once. Copy your private link now—leaving this page hides it.
                </p>
                <div className="flex flex-col gap-2 sm:flex-row">
                  <input
                    ref={urlInputRef}
                    type="text"
                    readOnly
                    value={revealedUrl}
                    aria-label="Private calendar link"
                    onFocus={(event) => event.currentTarget.select()}
                    onClick={(event) => event.currentTarget.select()}
                    className="min-h-11 min-w-0 flex-1 select-all rounded-xl border border-line-strong bg-surface-raised px-3 py-2 font-mono text-base text-ink outline-none focus:border-focus focus:ring-2 focus:ring-focus/25 sm:text-sm"
                  />
                  <Button
                    onClick={() => void handleCopy()}
                    disabled={mutating !== null}
                    className="shrink-0"
                  >
                    {copied ? <Check className="h-4 w-4" aria-hidden="true" /> : <Copy className="h-4 w-4" aria-hidden="true" />}
                    {copied ? 'Copied' : 'Copy link'}
                  </Button>
                </div>
                <p className="text-xs leading-5 text-ink-secondary">
                  Paste this link into your calendar app’s subscription setting (for example, Add Subscription Calendar in Apple Calendar, or From URL in Google Calendar). Keep it private.
                </p>
              </div>
            ) : (
              <p className="text-sm leading-6 text-ink-secondary">
                Your private calendar link for {scopeName} is active. For security, the link isn’t shown again. If you need a new copy, replace it to stop the old link and create a new one.
              </p>
            )}

            <div className="flex flex-wrap gap-2">
              <Button
                variant="secondary"
                onClick={() => void handleRotate()}
                disabled={mutating !== null}
                aria-busy={mutating === 'rotate'}
              >
                <RefreshCw className="h-4 w-4" aria-hidden="true" />
                {mutating === 'rotate' ? 'Replacing link…' : 'Replace link'}
              </Button>
              <Button
                variant="danger"
                onClick={() => void handleRevoke()}
                disabled={mutating !== null}
                aria-busy={mutating === 'revoke'}
              >
                <Trash2 className="h-4 w-4" aria-hidden="true" />
                {mutating === 'revoke' ? 'Revoking link…' : 'Revoke link'}
              </Button>
            </div>

            <p className="text-xs leading-5 text-ink-muted">{CALENDAR_LINK_HELP}</p>
          </div>
        )}

        {feedback && (
          <p role="status" className="text-sm leading-6 text-ink-secondary">
            {feedback}
          </p>
        )}
        {actionError && (
          <p role="alert" className="text-sm leading-6 text-danger-ink">
            {actionError}
          </p>
        )}
      </div>
    </section>
  )
}
