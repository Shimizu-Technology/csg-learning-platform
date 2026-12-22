import { formatShortDateTime } from '../../lib/format'
import { csgTimeZone } from '../../lib/schoolTime'
import { courseReviewLine } from '../../lib/reviewCopy'
import { mailtoHref } from '../../lib/mailto'
import { publicBrand as brand } from '../../lib/brand'
import { useEffect, useRef, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { api } from '../../lib/api'
import { useAuthContext } from '../../contexts/AuthContext'
import { validOfferingSlug } from '../../lib/courseIntent'
import { CommunityStandardsGate } from '../auth/CommunityStandardsGate'
import { classifyCourseCheckoutResponse, PurchaseTermsPanel, type PurchaseTermsAcceptanceInput, type CourseReview } from './PurchaseTermsAcceptance'
import { Button, LinkButton } from '../ui/Button'

type Status = NonNullable<Awaited<ReturnType<typeof api.getCourseCheckoutStatus>>['data']>

interface CourseCheckoutStatusProps {
  checkoutPolicy?: { accepted: boolean; version: string }
  purchaseId: string
  canceled?: boolean
  notice?: string | null
  slug?: string
  offeringId?: number | null
  onRequireCommunityStandards?: (cohortId: number, version: string, resumeAfterAccept?: boolean) => void
}

export function CourseCheckoutStatus({
  purchaseId,
  checkoutPolicy,
  canceled = false,
  notice = null,
  slug,
  offeringId = null,
  onRequireCommunityStandards,
}: CourseCheckoutStatusProps) {
  const { isSignedIn, isLoading, user, syncSession, signOut, schoolSlug, schoolSelectionRequired, selectSchool } = useAuthContext()
  const navigate = useNavigate()
  const [result, setResult] = useState<Status | null>(null)
  const [checking, setChecking] = useState(false)
  // Keep what is on screen during a check that cannot lead to a second payment.
  const keepResult = useRef(false)
  const [stopped, setStopped] = useState(false)
  const [attempt, setAttempt] = useState(0)
  const [resuming, setResuming] = useState(false)
  const [resumeError, setResumeError] = useState('')
  const [alreadyOpenNotice, setAlreadyOpenNotice] = useState<string | null>(null)
  const [communityGateVersion, setCommunityGateVersion] = useState<string | null>(null)
  const [communityResumeAfterAccept, setCommunityResumeAfterAccept] = useState(true)
  const [requiredTerms, setRequiredTerms] = useState<{ version: string; text: string; review?: CourseReview } | null>(null)

  // A resume answer that arrives after the buyer has left must not redirect them.
  const mounted = useRef(true)
  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])

  useEffect(() => {
    setAlreadyOpenNotice(null)
    setResumeError('')
    keepResult.current = false
  }, [purchaseId])
  useEffect(() => {
    if (isLoading || !isSignedIn || !purchaseId) return
    let active = true
    let timer: ReturnType<typeof setTimeout>
    const deadline = Date.now() + 60_000
    setStopped(false)
    setChecking(true)
    if (!keepResult.current) {
      setResult(null)
      setRequiredTerms(null)
    }
    keepResult.current = false
    const poll = async () => {
      try {
        const response = await api.getCourseCheckoutStatus(purchaseId)
        if (!active) return
        if (response.data && !response.error) {
          if (response.data.status === 'fulfilled') {
            // Load the new course first, so "Open" works on the first tap.
            try { await syncSession() } catch { /* The payment is confirmed either way. */ }
            if (!active) return
            setAlreadyOpenNotice(null)
          }
          setResult(response.data)
          if (response.data.purchase_terms) setRequiredTerms(null)
          setChecking(false)
          if (canceled || !['pending', 'processing'].includes(response.data.status)) {
            clearTimeout(timeout)
            return
          }
        }
      } catch { /* Uncertain payments keep the safe confirmation state. */ }
      if (!active) return
      setChecking(false)
      if (canceled) { clearTimeout(timeout); setStopped(true); return }
      if (Date.now() >= deadline) setStopped(true)
      else timer = setTimeout(() => void poll(), 2000)
    }
    // Also bound a stalled request. A late result may still resolve the purchase.
    const timeout = setTimeout(() => { if (active) setStopped(true) }, 60_000)
    void poll()
    return () => { active = false; clearTimeout(timer); clearTimeout(timeout) }
  }, [isLoading, isSignedIn, purchaseId, canceled, attempt, syncSession])

  const retryAt = result?.retry_at && Date.parse(result.retry_at)
  useEffect(() => {
    if (!retryAt) return
    const refresh = () => { keepResult.current = true; setAttempt(value => value + 1) }
    const wake = () => { if (document.visibilityState === 'visible') refresh() }
    // The server decides when to retry. Bound the wait in case this clock is wrong.
    const timer = setTimeout(refresh, Math.min(Math.max(retryAt - Date.now(), 30_000), 35 * 60_000))
    document.addEventListener('visibilitychange', wake)
    return () => { clearTimeout(timer); document.removeEventListener('visibilitychange', wake) }
  }, [retryAt, attempt])

  const activeTerms = requiredTerms ?? result?.purchase_terms ?? null
  const policy = checkoutPolicy ?? user?.community_policy
  const needsCommunityPolicy = Boolean(policy && !policy.accepted)

  async function runResumeCheckout(cohortId: number, acceptance?: PurchaseTermsAcceptanceInput) {
    setResuming(true); setResumeError('')
    try {
      const response = acceptance
        ? await api.startCourseCheckout(cohortId, acceptance)
        : await api.startCourseCheckout(cohortId)
      if (!mounted.current) return
      const outcome = classifyCourseCheckoutResponse(response, {
        communityPolicyVersion: policy?.version,
        defaultTermsMessage: 'Review and accept the current course terms before continuing.',
        defaultErrorMessage: 'We couldn’t reopen checkout yet. Contact support before trying another payment.',
      })
      if (outcome.kind === 'redirect') {
        window.location.assign(outcome.url)
        return
      }
      if (outcome.kind === 'community_terms') {
        const resumeDirect = !acceptance && !activeTerms
        if (onRequireCommunityStandards) {
          onRequireCommunityStandards(cohortId, outcome.version, resumeDirect)
        } else {
          setCommunityResumeAfterAccept(resumeDirect)
          setCommunityGateVersion(outcome.version)
        }
        return
      }
      if (outcome.kind === 'purchase_terms') {
        if (outcome.terms) setRequiredTerms(outcome.terms)
        if (activeTerms || !outcome.terms) {
          setResumeError(outcome.message)
        } else {
          // The terms are new to this buyer, so they are the next step, not an error.
          keepResult.current = true
          setAttempt(value => value + 1)
        }
        return
      }
      if (outcome.kind === 'already_open') {
        setRequiredTerms(null)
        setAlreadyOpenNotice(outcome.message)
        setAttempt((value) => value + 1)
        return
      }
      setResumeError(outcome.message)
      if (outcome.status === 422 || outcome.status === 409 || (result?.status === 'starting' && (!outcome.status || outcome.status >= 500))) setAttempt((value) => value + 1)
    } catch {
      setResumeError('We lost the connection. Check your status before paying again.')
      setAttempt(value => value + 1)
    }
    finally { setResuming(false) }
  }

  async function resumeCheckout() {
    if (!result || resuming) return
    if (needsCommunityPolicy && policy) {
      const resumeDirect = !activeTerms
      if (onRequireCommunityStandards) {
        onRequireCommunityStandards(result.cohort.id, policy.version, resumeDirect)
      } else {
        setCommunityResumeAfterAccept(resumeDirect)
        setCommunityGateVersion(policy.version)
      }
      return
    }
    await runResumeCheckout(result.cohort.id)
  }

  if (communityGateVersion && result) {
    return (
      <CommunityStandardsGate
        version={communityGateVersion}
        accountEmail={user?.email}
        onSignOut={signOut}
        onAccepted={async () => {
          const synced = await syncSession()
          const resumeDirect = communityResumeAfterAccept
          setCommunityGateVersion(null)
          if (synced && resumeDirect) await runResumeCheckout(result.cohort.id)
        }}
      />
    )
  }

  const processing = result?.status === 'processing'
  const needsHelp = result?.status === 'needs_help'
  const canContinue = !processing && !needsHelp && result?.can_continue === true
  const setupFailed = result?.status === 'setup_failed'
  const starting = result?.status === 'starting'
  const soldOut = result?.sold_out === true
  const fulfilled = result?.status === 'fulfilled'
  const problem = result?.status === 'failed' || result?.status === 'refunded'
  const validatedSlug = validOfferingSlug(slug)
  const validOfferingId = typeof offeringId === 'number' && Number.isSafeInteger(offeringId) && offeringId > 0 ? offeringId : null
  const signInParams = new URLSearchParams({ checkout: 'return', purchase_id: purchaseId })
  if (validOfferingId) signInParams.set('offering_id', String(validOfferingId))
  if (validatedSlug) signInParams.set('offering_slug', validatedSlug)
  const retrySlug = validOfferingSlug(result?.cohort.slug)
  const supportSubject = purchaseId ? `Enrollment help (reference #${purchaseId})` : 'Enrollment help'
  const supportHref = mailtoHref(brand.supportEmail, supportSubject)

  // Someone back from paying, or whose order needs checking, still hears about their payment.
  const bankFailed = result?.bank_failed
  const closed = !bankFailed && !processing && !needsHelp && result?.checkout_closed && (setupFailed || starting || (canceled && !fulfilled && result.status !== 'refunded'))
  const heading = closed ? 'Not open yet' : !isSignedIn
    ? 'Sign in to confirm your enrollment'
    : processing ? 'Your payment is being confirmed'
    : needsHelp ? 'We need to check your last payment'
    : soldOut ? 'This class is full'
    : result?.checkout_expired ? 'Your checkout ended'
    : bankFailed ? 'Your bank payment didn’t go through'
    : canContinue && canceled
      ? 'Checkout wasn’t finished'
      : setupFailed
        ? 'We couldn’t start checkout'
        : starting
          ? 'Checking your checkout'
          : fulfilled
            ? 'You’re in'
            : problem
              ? result.status === 'refunded'
                ? 'Your purchase was refunded'
                : 'We couldn’t confirm your course access'
              : stopped || !purchaseId
                ? 'Still confirming — this can take a minute'
                : 'Confirming your enrollment…'

  const description = closed ? 'Checkout is unavailable. If you already paid, check back here for confirmation or contact support.' : !isSignedIn
    ? 'Sign in with the account you used at checkout so we can confirm your seat. Please check here before making another payment.'
    : processing ? 'Please don’t pay again. You can come back here to check your enrollment.'
    : needsHelp ? 'Please don’t pay again yet. Contact support with the reference below.'
    : soldOut ? 'Your last checkout ended and nothing was charged. Contact support to join the waitlist or ask about the next session.'
    : retryAt ? `Your last try is still being checked. You can try again after ${formatShortDateTime(new Date(Math.ceil(retryAt / 60_000) * 60_000), '', csgTimeZone)}.`
    : starting && canContinue ? 'Continue below to check your last try before you pay.'
    : result?.checkout_expired ? (activeTerms && !needsCommunityPolicy ? 'Review the course terms below to start again.' : 'Continue below to start again.')
    : bankFailed ? (canContinue ? 'Nothing was charged. Try again below.' : 'Nothing was charged. Contact support to try again.')
    : canContinue && !canceled && result?.status === 'pending'
      ? 'If you haven’t paid, continue below. If you already paid, wait here for confirmation or contact support.'
    : canContinue
      ? 'Checkout wasn’t confirmed yet — if you already completed payment, give it a moment or contact support before trying again.'
      : setupFailed
        ? 'No checkout session was started. Return to your course to try again.'
        : starting
          ? result.can_resume
            ? 'Your checkout didn’t finish opening. You can resume it now or contact support.'
            : `Contact ${brand.schoolName} support so we can check your order before you make another payment.`
          : problem
            ? result.status === 'refunded'
              ? `Contact ${brand.schoolName} support if you have questions about your refund or course access.`
              : `Contact ${brand.schoolName} support so we can check your order and course access.`
            : stopped || !purchaseId
              ? 'Your payment may still be finishing. Try again in a moment or contact support before making another payment.'
              : 'Please wait for confirmation before making another payment.'

  const openCheckoutMessage = alreadyOpenNotice || notice || null
  // A buyer signed in to another school switches to CSG to open the course.
  const switchToCsg = !!selectSchool && (!!schoolSelectionRequired || (!!schoolSlug && schoolSlug !== 'csg'))

  return <section className="mt-8 rounded-2xl border border-line bg-surface-raised p-6" aria-live="polite">
    <h2 className="text-xl font-bold">{heading}</h2>
    {fulfilled ? <>
      <LinkButton className="mt-4" to={`/dashboard?cohort_id=${result.cohort.id}${switchToCsg ? '&school_slug=csg' : ''}`} onClick={async event => {
        if (!switchToCsg) return
        // A new tab or window follows the link, and the course page selects CSG there.
        if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
        event.preventDefault()
        try {
          if (await selectSchool('csg')) {
            navigate(`/dashboard?cohort_id=${result.cohort.id}`)
            return
          }
        } catch { /* Let the buyer retry after refreshing their schools. */ }
        setResumeError('Reload this page and open your course again, or contact support.')
      }}>Open {result.cohort.name || 'Self-paced course'}</LinkButton>
      {resumeError && <p role="alert" className="mt-3 text-sm text-danger-ink">{resumeError} <a className="app-link underline" href={supportHref}>Contact support</a></p>}
    </>
      : <>
        {openCheckoutMessage && (
          <p className="mt-2 rounded-xl border border-brand-line bg-brand-cream px-4 py-3 text-sm font-medium text-ink">
            {openCheckoutMessage}
          </p>
        )}
        <p className="mt-2 text-sm text-ink-secondary">{description}</p>
        {purchaseId && <p className="mt-2 text-xs text-ink-muted">Reference #{purchaseId}{result && ` · ${result.cohort.name}`}</p>}
        {isSignedIn && result && (canContinue || (starting && result.can_resume)) && activeTerms && !needsCommunityPolicy ? (
          <div className="mt-5 space-y-4 border-t border-line pt-4">
            {(requiredTerms?.review ?? result.cohort).review_offer && <p className="text-sm [overflow-wrap:anywhere]">{courseReviewLine(requiredTerms?.review ?? result.cohort)}</p>}
            <PurchaseTermsPanel
              heading="Before you continue: course terms"
              focusOnOpen={Boolean(requiredTerms)}
              termsVersion={activeTerms.version}
              termsText={activeTerms.text}
              submitting={resuming}
              error={resumeError || null}
              variant="inline"
              onSubmit={(acceptance) => runResumeCheckout(result.cohort.id, acceptance)}
            />
            <div className="flex flex-wrap items-center gap-3">
              <a className="inline-flex min-h-11 items-center text-sm font-semibold text-primary-ink underline underline-offset-4 hover:text-primary-soft-ink" href={supportHref}>Contact support</a>
            </div>
          </div>
        ) : (
          <>
            <div className="mt-4 flex flex-wrap items-center gap-3">
              {!isSignedIn && <LinkButton to={`/sign-in?${signInParams}`}>Sign in to check enrollment</LinkButton>}
              {setupFailed && !closed && <LinkButton to={retrySlug ? `/courses/${retrySlug}` : `/courses?offering_id=${result.cohort.id}`}>Try checkout again</LinkButton>}
              {canContinue && <Button disabled={resuming} onClick={() => void resumeCheckout()}>{resuming ? 'Opening checkout…' : 'Continue checkout'}</Button>}
              {starting && result.can_resume && <Button disabled={resuming} onClick={() => void resumeCheckout()}>{resuming ? 'Resuming…' : 'Resume checkout'}</Button>}
              {(retryAt || needsHelp || processing || ((stopped || problem) && !canContinue && isSignedIn && purchaseId)) &&
                <Button variant="secondary" onClick={() => { keepResult.current = !canContinue; setResumeError(''); setAttempt(value => value + 1) }}>{checking ? 'Checking…' : 'Check status'}</Button>}

              <a className="inline-flex min-h-11 items-center text-sm font-semibold text-primary-ink underline underline-offset-4 hover:text-primary-soft-ink" href={supportHref}>Contact support</a>
            </div>
            {resumeError && !soldOut && !needsHelp && <p role="alert" className="mt-3 text-sm text-danger-ink">{resumeError}</p>}
          </>
        )}
      </>}
  </section>
}
