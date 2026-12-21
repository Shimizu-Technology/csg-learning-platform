import { mailtoHref } from '../lib/mailto'
import { courseReviewLine } from '../lib/reviewCopy'
import { usePublicCatalogAvailability } from '../lib/usePublicCatalogAvailability'
import { pageTitle } from '../lib/glossary'
import { hafaClassBrand, publicBrand as brand } from '../lib/brand'
import { useEffect, useRef, useState } from 'react'
import { Link, useLocation, useNavigate, useParams, useSearchParams } from 'react-router-dom'
import { ArrowRight, BookOpenText, CalendarDays, Clock3, MessageCircle, Users } from 'lucide-react'
import { PublicFooter, PublicHeader } from '../components/brand/PublicChrome'
import { Button, LinkButton } from '../components/ui/Button'
import { api } from '../lib/api'
import { useAuthContext } from '../contexts/AuthContext'
import { CourseCheckoutStatus } from '../components/courses/CourseCheckoutStatus'
import { classifyCourseCheckoutResponse, PurchaseTermsGate, type PurchaseTermsAcceptanceInput, type CourseReview } from '../components/courses/PurchaseTermsAcceptance'
import { CommunityStandardsGate } from '../components/auth/CommunityStandardsGate'
import { courseAuthPath, offeringIdFrom, validOfferingSlug } from '../lib/courseIntent'
import { SCHOOL_COURSES_URL } from '../lib/brand'
import { hasCourseAccess } from '../lib/courseAccess'
import { formatShortDate } from '../lib/format'

type CheckoutList = NonNullable<Awaited<ReturnType<typeof api.getPendingCoursePurchases>>['data']>
type Offering = NonNullable<Awaited<ReturnType<typeof api.getCourseOfferings>>['data']>['offerings'][number]

function CourseUnavailable() {
  const catalogAvailable = usePublicCatalogAvailability()
  const { isSignedIn } = useAuthContext()
  return <div className="flex min-h-svh flex-col bg-brand-cream text-ink"><PublicHeader /><main className="safe-px mx-auto w-full max-w-[1200px] flex-1 py-16"><h1 className="font-display text-4xl">This course isn’t available</h1><p className="mt-5 max-w-xl text-ink-secondary">It may no longer be open for enrollment. {isSignedIn ? 'Courses you already have are still in My learning.' : 'Your existing learning is still available when you sign in.'}</p><div className="mt-6 flex flex-wrap gap-3">{isSignedIn && <LinkButton to="/dashboard">My learning</LinkButton>}{catalogAvailable ? <LinkButton to="/courses" variant={isSignedIn ? 'secondary' : 'primary'}>Browse courses</LinkButton> : !isSignedIn && <LinkButton to="/sign-in">Sign in</LinkButton>}</div></main><PublicFooter /></div>
}

// The catalog page on screen, kept when a school change remounts it; null once the buyer leaves it.
let shownCatalogEntry: string | null = null

export function CourseCatalog() {
  const { isSignedIn, isLoading: authLoading, user: sessionUser, schoolSlug, schoolSelectionRequired, schools, enrollments, sessionError, sessionErrorCode, sessionSignupClosed, syncSession, signOut } = useAuthContext()
  const [buyer, setBuyer] = useState<CheckoutList['buyer']>()
  const [refusal, setRefusal] = useState<string | null>(null)
  const [checkoutRefused, setCheckoutRefused] = useState(false)
  const otherSchool = Boolean(schoolSlug && schoolSlug !== 'csg')
  const needsBuyer = !sessionUser && (sessionErrorCode === 'school_access_required' || schoolSelectionRequired)
  const canCheck = isSignedIn && !authLoading && (needsBuyer || (sessionUser && (!sessionUser.is_staff || otherSchool)))
  const user = buyer && canCheck ? { ...buyer, is_staff: false } : otherSchool ? null : sessionUser
  // The server says when an email is refused only because sign-up is closed.
  const signupClosed = sessionErrorCode === 'account_not_authorized' && sessionSignupClosed === true
  const accountHelp = !isSignedIn ? null : refusal || (signupClosed
    ? 'Course sign-up is closed. If you already have an account, sign in with that email. If not, contact support for help.'
    : sessionErrorCode && ['account_not_authorized', 'account_archived', 'identity_unverified', 'identity_conflict'].includes(sessionErrorCode) ? sessionError : null)
  const accountHelpActions = <div className="mt-4 flex flex-wrap items-center gap-4">
    <Button variant="secondary" onClick={() => void signOut?.()}>Use a different account</Button>
    <a className="app-link inline-flex min-h-11 items-center underline" href={mailtoHref(brand.supportEmail)}>Contact support</a>
  </div>
  const location = useLocation()
  const navigate = useNavigate()
  useEffect(() => {
    shownCatalogEntry = location.key
    return () => { if (shownCatalogEntry === location.key) shownCatalogEntry = null }
  }, [location.key])
  const [searchParams] = useSearchParams()
  const { slug } = useParams()
  const [access, setAccess] = useState<{ userId: number; ids: number[] } | null>(null)
  const [publicOfferings, setOfferings] = useState<Offering[]>([])
  const offerings = publicOfferings.map(course => isSignedIn && user && access?.userId === user.id && access.ids.includes(course.id)
    ? { ...course, checkout_available: true } : course)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [checkingOut, setCheckingOut] = useState<number | null>(null)
  const [pendingCommunityCheckout, setPendingCommunityCheckout] = useState<{ cohortId: number; version: string; resumeAfterAccept?: boolean; resumedFrom?: string } | null>(null)
  const [refreshedTerms, setRefreshedTerms] = useState<{ cohortId: number; version: string; text: string; review?: CourseReview } | null>(null)
  const [termsError, setTermsError] = useState<string | null>(null)
  const [retryingSession, setRetryingSession] = useState(false)
  const [openCheckoutNotice, setOpenCheckoutNotice] = useState<{ cohortId: number; message: string } | null>(null)
  const [notFound, setNotFound] = useState(false)
  const [reloadKey, setReloadKey] = useState(0)
  const [pending, setPending] = useState<CheckoutList['purchases'] | null>(null)
  const [ownedIds, setOwnedIds] = useState<number[]>([])
  const isEnrolled = (id: number) => ownedIds.includes(id) || enrollments.some((entry) => entry.cohort.id === id && hasCourseAccess(entry))
  const [purchaseError, setPurchaseError] = useState(false)
  const [purchaseReloadKey, setPurchaseReloadKey] = useState(0)
  const checkoutMode = searchParams.get('checkout')
  const returning = checkoutMode === 'return'
  const isTermsStep = checkoutMode === 'terms'
  const selectedId = offeringIdFrom(searchParams.toString())

  // A checkout belongs to the page it was started or resumed on. If the buyer
  // has gone elsewhere by the time it answers, that answer is dropped.
  const returnedPurchase = returning ? searchParams.get('purchase_id') : null
  const resumePage = returnedPurchase ? `purchase:${returnedPurchase}` : `${location.pathname}${location.search}`
  const currentPage = useRef<string | null>(resumePage)
  useEffect(() => {
    currentPage.current = resumePage
    return () => { currentPage.current = null }
  }, [resumePage])

  useEffect(() => {
    let active = true
    setLoading(true); setOfferings([]); setError(null); setNotFound(false)
    const request = slug
      ? api.getCourseOffering(slug).then(result => ({ ...result, data: result.data ? { offerings: [result.data.offering] } : null }))
      : api.getCourseOfferings()
    request.then((result) => {
      if (!active) return
      setOfferings(result.data?.offerings || [])
      setNotFound(result.status === 404)
      setError(result.error ? (result.status === 404 ? 'This course is not currently listed.' : 'Course listings could not load right now.') : null)
    }).catch(() => { if (active) setError('Course listings could not load right now.') }).finally(() => { if (active) setLoading(false) })
    return () => { active = false }
  }, [reloadKey, slug])

  useEffect(() => {
    setBuyer(undefined)
    setRefusal(null)
    setCheckoutRefused(false)
    setPending(null)
    setOwnedIds([])
    setAccess(null)
    setPurchaseError(false)
    if (!canCheck) return
    let active = true
    api.getPendingCoursePurchases().then((result) => {
      if (!active) return
      if (result.data && !result.error && (!needsBuyer || result.data.buyer)) {
        setPending(result.data.purchases)
        setOwnedIds(result.data.enrolled_cohort_ids ?? [])
        setBuyer(result.data.buyer)
        const id = result.data.buyer?.id ?? sessionUser?.id
        if (id) setAccess({ userId: id, ids: result.data.available_cohort_ids ?? [] })
      }
      else if (result.status === 403) setRefusal(result.error || 'This account can’t buy a course.')
      else setPurchaseError(true)
    }).catch(() => { if (active) setPurchaseError(true) })
    return () => { active = false }
  }, [canCheck, needsBuyer, sessionUser?.id, purchaseReloadKey, slug, reloadKey])

  const isUnlistedOffering = Boolean(slug && offerings[0]?.unlisted)

  useEffect(() => {
    if (slug && !loading) {
      document.title = pageTitle(returning && notFound ? 'Enrollment confirmation' : notFound ? 'Course unavailable' : offerings[0]?.name || 'Course', hafaClassBrand)
    }
  }, [slug, loading, notFound, returning, offerings])

  // Static SPA hosting on Netlify (no Edge Functions): unlisted offerings stay
  // excluded from the public catalog/sitemap, emit X-Robots-Tag on the offering
  // API, and inject a noindex, nofollow meta tag in <head> while mounted.
  useEffect(() => {
    if (!isUnlistedOffering) return
    const existing = document.head.querySelector('meta[name="robots"]') as HTMLMetaElement | null
    const previousContent = existing?.getAttribute('content') ?? null
    const meta = existing || document.createElement('meta')
    meta.setAttribute('name', 'robots')
    meta.setAttribute('content', 'noindex, nofollow')
    if (!existing) document.head.appendChild(meta)
    return () => {
      if (existing) {
        if (previousContent === null) existing.removeAttribute('content')
        else existing.setAttribute('content', previousContent)
      } else {
        meta.remove()
      }
    }
  }, [isUnlistedOffering])

  useEffect(() => {
    setOpenCheckoutNotice(null)
  }, [slug, selectedId])

  useEffect(() => {
    if (!isTermsStep) {
      setTermsError(null)
      setRefreshedTerms(null)
    }
  }, [isTermsStep, slug, selectedId])

  useEffect(() => {
    let active = true
    const handlePageShow = (event: PageTransitionEvent) => {
      if (!event.persisted) return
      if (isSignedIn && user && !user.is_staff) setPurchaseReloadKey((key) => key + 1)
      // Sales may have opened or closed meanwhile: refresh what's on sale too, without a loading screen.
      const request = slug
        ? api.getCourseOffering(slug).then(result => result.data ? [result.data.offering] : null)
        : api.getCourseOfferings().then(result => result.data ? result.data.offerings : null)
      request.then((fresh) => { if (active && fresh) setOfferings(fresh) }).catch(() => {})
    }
    window.addEventListener('pageshow', handlePageShow)
    return () => {
      active = false
      window.removeEventListener('pageshow', handlePageShow)
    }
  }, [isSignedIn, user, slug])

  const requireCommunityStandardsForCheckout = (cohortId: number, version: string, resumeAfterAccept = true) => {
    setPendingCommunityCheckout({ cohortId, version, resumeAfterAccept, resumedFrom: resumePage })
  }

  const exitTermsStep = () => {
    setTermsError(null)
    setRefreshedTerms(null)
    const next = new URLSearchParams(searchParams)
    next.delete('checkout')
    const query = next.toString()
    navigate(query ? `${location.pathname}?${query}` : location.pathname)
  }

  const runCheckout = async (cohortId: number, acceptance?: PurchaseTermsAcceptanceInput, startedFrom = resumePage) => {
    const leftPage = () => currentPage.current !== startedFrom
    if (leftPage()) return
    const checkPending = async (refreshEnrollment = false) => {
      const latest = await api.getPendingCoursePurchases().catch(() => null)
      if (leftPage()) return
      const purchase = latest?.data?.purchases.find((row) => row.cohort_id === cohortId)
      if (purchase) navigate(`${location.pathname}?checkout=return&purchase_id=${purchase.id}&offering_id=${cohortId}`)
      else if (refreshEnrollment && latest?.data) await syncSession()
    }
    setCheckingOut(cohortId)
    setError(null)
    setTermsError(null)
    try {
      const result = acceptance
        ? await api.startCourseCheckout(cohortId, acceptance)
        : await api.startCourseCheckout(cohortId)
      if (leftPage()) return
      const outcome = classifyCourseCheckoutResponse(result, {
        communityPolicyVersion: user?.community_policy?.version,
        defaultTermsMessage: 'The course terms changed. Review the updated terms and confirm both boxes to continue.',
        defaultErrorMessage: 'Checkout could not start. Please try again.',
      })
      if (outcome.kind === 'redirect') {
        window.location.assign(outcome.url)
        return
      }
      if (outcome.kind === 'community_terms') {
        setPendingCommunityCheckout({
          cohortId,
          version: outcome.version,
          resumeAfterAccept: !acceptance,
          resumedFrom: startedFrom,
        })
        return
      }
      if (outcome.kind === 'purchase_terms') {
        if (outcome.terms) {
          setRefreshedTerms({ cohortId, version: outcome.terms.version, text: outcome.terms.text, review: outcome.terms.review })
        }
        setTermsError(outcome.message)
        if (!isTermsStep) {
          const next = new URLSearchParams(searchParams)
          next.set('checkout', 'terms')
          if (!slug) next.set('offering_id', String(cohortId))
          navigate(`${location.pathname}?${next}`)
        }
        return
      }
      if (outcome.kind === 'already_open') {
        setOpenCheckoutNotice({ cohortId, message: outcome.message })
        setPending(null)
        setPurchaseReloadKey((key) => key + 1)
        if (isTermsStep) exitTermsStep()
        return
      }
      if (result.status === 403) {
        setRefusal(outcome.message)
        setCheckoutRefused(true)
        return
      }
      if (isTermsStep) setTermsError(outcome.message)
      else setError(outcome.message)
      if (outcome.status === 409) setReloadKey((key) => key + 1)
      else if (!outcome.status || outcome.status >= 500 || outcome.status === 422) await checkPending(outcome.status === 422)
    } catch {
      if (leftPage()) return
      const message = 'We lost the connection. Check your enrollment before paying again.'
      if (isTermsStep) setTermsError(message)
      else setError(message)
      await checkPending()
    } finally {
      setCheckingOut(null)
    }
  }

  const startCheckout = async (offering: Offering) => {
    if (offering.purchase_terms_required) {
      const next = new URLSearchParams(searchParams)
      next.set('checkout', 'terms')
      if (!slug) next.set('offering_id', String(offering.id))
      else next.delete('offering_id')
      navigate(`${location.pathname}?${next}`)
      return
    }
    if (user?.community_policy && !user.community_policy.accepted) {
      setPendingCommunityCheckout({ cohortId: offering.id, version: user.community_policy.version, resumeAfterAccept: true, resumedFrom: resumePage })
      return
    }
    await runCheckout(offering.id)
  }

  const guidelinesAccepted = async (version: string) => {
    if (!buyer) return needsBuyer || syncSession()
    // A CSG student's own session keeps this too, so they aren't asked again.
    if (sessionUser && !otherSchool && !(await syncSession())) return false
    setBuyer({ ...buyer, community_policy: { accepted: true, version } })
    return true
  }

  const sessionFailed = Boolean(isSignedIn && !authLoading && !sessionUser && !needsBuyer)
  const retrySession = () => {
    setRetryingSession(true)
    void Promise.resolve(syncSession()).finally(() => setRetryingSession(false))
  }
  // A course bought from another school's account opens in CSG.
  const openCourse = async (id: number) => {
    const entry = location.key
    if (schools && !schools.some((school) => school.slug === 'csg')) await syncSession()
    // The buyer may have moved on while the session refreshed.
    if (shownCatalogEntry !== entry) return
    navigate(`/dashboard?cohort_id=${id}&school_slug=csg`)
  }

  if (accountHelp && (isTermsStep || checkoutRefused)) {
    return <div className="flex min-h-svh flex-col bg-brand-cream text-ink">
      <PublicHeader actions={sessionUser ? <LinkButton to="/dashboard" variant="quiet" shape="brand" className="px-3 text-ink">My learning</LinkButton> : undefined} />
      <main className="safe-px mx-auto w-full max-w-2xl flex-1 py-16">
        <h1 className="font-display text-3xl">{signupClosed ? 'Course sign-up is closed' : 'We can’t start checkout with this account'}</h1>
        <p role="alert" className="mt-4">{accountHelp}</p>
        {accountHelpActions}
      </main>
      <PublicFooter />
    </div>
  }

  if (pendingCommunityCheckout && (user || needsBuyer)) {
    return (
      <CommunityStandardsGate
        checkout={Boolean(buyer || needsBuyer)}
        version={pendingCommunityCheckout.version}
        accountEmail={user?.email}
        onSignOut={signOut}
        onAccepted={async () => {
          const synced = await guidelinesAccepted(pendingCommunityCheckout.version)
          const { cohortId, resumeAfterAccept = true, resumedFrom } = pendingCommunityCheckout
          setPendingCommunityCheckout(null)
          if (synced && resumeAfterAccept) await runCheckout(cohortId, undefined, resumedFrom)
        }}
      />
    )
  }

  if (isTermsStep && isSignedIn) {
    const waitingForSession = Boolean((authLoading || retryingSession || (needsBuyer && !purchaseError)) && !user)
    const sessionLoadFailed = sessionFailed && !retryingSession
    const waitingForPurchases = Boolean(canCheck && pending === null && !purchaseError)
    if (loading || waitingForSession || waitingForPurchases) {
      return (
        <div className="flex min-h-svh flex-col bg-brand-cream text-ink">
          <PublicHeader />
          <main className="safe-px flex flex-1 items-center justify-center py-8">
            <div role="status" aria-live="polite" className="w-full max-w-2xl rounded-2xl border border-brand-line bg-surface-raised p-6 text-center shadow-raised">
              <p className="text-base font-semibold text-ink">Loading course terms…</p>
            </div>
          </main>
          <PublicFooter />
        </div>
      )
    }

    const targetTermsOffering = (slug ? offerings[0] : offerings.find((entry) => entry.id === selectedId)) ?? null
    if (sessionLoadFailed || purchaseError || (!targetTermsOffering && error && !notFound)) {
      const loadErrorMessage = sessionLoadFailed
        ? (sessionError || 'We couldn’t verify your account right now. Try again before starting checkout.')
        : purchaseError
          ? 'We couldn’t check your purchases right now. Try again before starting checkout.'
          : error
      return (
        <div className="flex min-h-svh flex-col bg-brand-cream text-ink">
          <PublicHeader />
          <main className="safe-px flex flex-1 items-center justify-center py-8">
            <section className="w-full max-w-2xl rounded-2xl border border-brand-line bg-surface-raised p-6 shadow-raised">
              <h1 className="font-display text-2xl font-medium">We couldn&apos;t load course terms</h1>
              <p role="alert" className="mt-3 text-sm leading-6 text-ink-secondary">
                {loadErrorMessage}
              </p>
              <div className="mt-5 flex flex-wrap gap-3">
                <Button
                  shape="brand"
                  onClick={() => {
                    if (sessionLoadFailed) retrySession()
                    if (!targetTermsOffering && error) setReloadKey((k) => k + 1)
                    if (purchaseError) setPurchaseReloadKey((k) => k + 1)
                  }}
                >
                  Try again
                </Button>
                <Button variant="secondary" shape="brand" onClick={exitTermsStep}>Back to course</Button>
              </div>
            </section>
          </main>
          <PublicFooter />
        </div>
      )
    }

    if (targetTermsOffering && user && !user.is_staff) {
      const enrolled = isEnrolled(targetTermsOffering.id)
      const pendingPurchase = pending?.find((purchase) => purchase.cohort_id === targetTermsOffering.id)
      const canEnterTerms = !enrolled && !pendingPurchase && targetTermsOffering.checkout_available && !targetTermsOffering.sold_out

      // Terms the server just asked for count even if this page loaded before the course needed them.
      const requestedTerms = refreshedTerms?.cohortId === targetTermsOffering.id ? refreshedTerms : null
      const needsTerms = targetTermsOffering.purchase_terms_required || requestedTerms !== null

      if (canEnterTerms) {
        if (user.community_policy && !user.community_policy.accepted) {
          const version = user.community_policy.version
          return (
            <CommunityStandardsGate
              checkout={Boolean(buyer)}
              version={version}
              accountEmail={user.email}
              onSignOut={signOut}
              onAccepted={async () => {
                const synced = await guidelinesAccepted(version)
                if (synced && !needsTerms) {
                  await runCheckout(targetTermsOffering.id)
                }
              }}
            />
          )
        }

        if (needsTerms) {
          const activeTerms = requestedTerms
            ?? (targetTermsOffering.purchase_terms_version && targetTermsOffering.purchase_terms_text
              ? { version: targetTermsOffering.purchase_terms_version, text: targetTermsOffering.purchase_terms_text }
              : null)

          if (activeTerms) {
            return (
              <PurchaseTermsGate
                courseName={targetTermsOffering.name}
                reviewLine={(requestedTerms?.review ?? targetTermsOffering).review_offer ? courseReviewLine(requestedTerms?.review ?? targetTermsOffering) : undefined}
                priceCents={targetTermsOffering.price_cents}
                accountEmail={user.email}
                termsVersion={activeTerms.version}
                termsText={activeTerms.text}
                submitting={checkingOut === targetTermsOffering.id}
                error={termsError}
                onBack={exitTermsStep}
                backLabel={slug ? 'Back to course' : 'Back to courses'}
                onSubmit={(acceptance) => runCheckout(targetTermsOffering.id, acceptance)}
              />
            )
          }
        }
      }
    }
  }

  if (slug && notFound && !returning) return <CourseUnavailable />

  const validatedSlug = validOfferingSlug(slug)
  const signInParams = new URLSearchParams(searchParams)
  if (validatedSlug) {
    signInParams.set('offering_slug', validatedSlug)
  }
  if (slug && offerings[0]) {
    signInParams.set('offering_id', String(offerings[0].id))
    const offeringSlug = validOfferingSlug(offerings[0].slug)
    if (offeringSlug) signInParams.set('offering_slug', offeringSlug)
  }
  const signInPath = validatedSlug || (slug && offerings[0])
    ? `/sign-in?${signInParams}`
    : courseAuthPath('/sign-in', searchParams.toString())
  const visibleOfferings = offerings.filter((offering) => !selectedId || !offerings.some((entry) => entry.id === selectedId) || offering.id === selectedId)
  const isCanceled = searchParams.get('checkout') === 'canceled'
  const hasInlineCanceledStatus = isCanceled && !returning && Boolean(
    isSignedIn && !user?.is_staff && pending && visibleOfferings.some((offering) => {
      const enrolled = isEnrolled(offering.id)
      return !enrolled && pending.some((purchase) => purchase.cohort_id === offering.id)
    }),
  )

  return (
    <div className="flex min-h-svh flex-col bg-brand-cream text-ink">
      <PublicHeader actions={isSignedIn && !sessionUser && sessionErrorCode === 'school_access_required' && !ownedIds.length
        ? <Button variant="quiet" shape="brand" onClick={() => void signOut?.()}>Sign out</Button>
        : <LinkButton to={isSignedIn ? '/dashboard' : signInPath} variant="quiet" shape="brand" className="px-3 text-ink">{isSignedIn ? 'My learning' : 'Sign in'}</LinkButton>} />
      <main className="safe-px mx-auto w-full max-w-[1200px] flex-1 py-12 lg:py-20">
        <p className="brand-eyebrow">Focused courses</p>
        <h1 className="mt-4 max-w-3xl font-display text-4xl font-medium leading-tight tracking-[-0.03em] sm:text-6xl">{slug ? (returning && notFound ? 'Enrollment confirmation' : offerings[0]?.name || 'Course') : 'Learn one useful skill at a time.'}</h1>
        <p className="mt-5 max-w-2xl text-lg leading-8 text-ink-secondary [overflow-wrap:anywhere]">
          {slug && offerings[0] && !offerings[0].review_offer
            ? 'Study on your schedule, practice what you learn, and get feedback from a real instructor.'
            : 'Study on your schedule and practice what you learn.'}
          {slug && offerings[0]?.review_offer ? ` ${courseReviewLine(offerings[0]).replace(/\.?$/, '.')}` : ''}
        </p>
        {((slug && offerings[0] && !offerings[0].unlisted) || (!slug && selectedId)) && <LinkButton to="/courses" variant="quiet" className="mt-4">Back to courses</LinkButton>}
        {returning && (
          <CourseCheckoutStatus
            key={searchParams.get('purchase_id') || ''}
            purchaseId={searchParams.get('purchase_id') || ''}
            slug={validatedSlug ?? undefined}
            offeringId={selectedId ?? offerings[0]?.id ?? null}
            checkoutPolicy={buyer?.community_policy}
            onRequireCommunityStandards={requireCommunityStandardsForCheckout}
          />
        )}
        {!returning && selectedId && !loading && !offerings.some((offering) => offering.id === selectedId) && (
          <p role="status" className="mt-8 rounded-2xl border border-line bg-surface-raised p-4 text-sm text-ink-secondary">
            This course is not currently listed.{' '}
            <a className="font-semibold text-primary-ink underline underline-offset-4 hover:text-primary-soft-ink" href={mailtoHref(brand.supportEmail, 'Course enrollment help')}>
              Contact {brand.schoolAbbreviation}
            </a>{' '}
            if you need help enrolling.
          </p>
        )}
        {isCanceled && !hasInlineCanceledStatus && <p role="status" className="mt-8 rounded-2xl border border-line bg-surface-raised p-4 text-sm text-ink-secondary">Checkout wasn’t completed. If you were charged, contact support before trying again. Otherwise, review your course below whenever you’re ready.</p>}
        {error && offerings.length > 0 && <p role="alert" className="mt-8 rounded-2xl border border-danger-line bg-danger-soft p-4 text-sm text-danger-ink">{error}</p>}
        <div className={`mt-12 grid gap-6 ${slug ? 'max-w-4xl' : 'md:grid-cols-2'}`}>
          {loading && offerings.length === 0 && (
            <div role="status" aria-live="polite" className={`grid gap-6 ${slug ? 'md:col-span-1' : 'md:col-span-2 md:grid-cols-2'}`}>
              <span className="sr-only">Loading courses…</span>
              {(slug ? [0] : [0, 1]).map((item) => (
                <div key={item} aria-hidden="true" className="flex flex-col gap-4 rounded-2xl border border-brand-line bg-surface-raised p-6 sm:p-7">
                  <div className="h-11 w-11 animate-pulse rounded-md bg-brand-cream-sunken motion-reduce:animate-none" />
                  <div className="h-3 w-28 animate-pulse rounded-full bg-brand-cream-sunken motion-reduce:animate-none" />
                  <div className="h-8 w-3/4 animate-pulse rounded-full bg-line motion-reduce:animate-none" />
                  <div className="space-y-2">
                    <div className="h-4 w-full animate-pulse rounded-full bg-surface-sunken motion-reduce:animate-none" />
                    <div className="h-4 w-5/6 animate-pulse rounded-full bg-surface-sunken motion-reduce:animate-none" />
                  </div>
                  <div className="mt-4 h-12 w-48 animate-pulse rounded-md bg-brand-cream-sunken motion-reduce:animate-none" />
                </div>
              ))}
            </div>
          )}
          {visibleOfferings.map((offering) => {
            const enrolled = isEnrolled(offering.id)
            const pendingPurchase = pending?.find((purchase) => purchase.cohort_id === offering.id)
            const notOpen = pendingPurchase?.checkout_closed || (!pendingPurchase && !offering.checkout_available && (!isSignedIn || (pending && !purchaseError)))
            const isGuided = offering.course_delivery === 'guided'
            const hasSeatCap = offering.seat_limit != null
            const soldOut = Boolean(offering.sold_out)
            const checkingSeat = !isGuided && soldOut && pendingPurchase && !pendingPurchase.checkout_closed
            const offeringSlug = validOfferingSlug(offering.slug)
            const offeringAuthParams = new URLSearchParams({ offering_id: String(offering.id) })
            if (offeringSlug) offeringAuthParams.set('offering_slug', offeringSlug)
            if (offering.purchase_terms_required || (isTermsStep && (Boolean(slug) || selectedId === offering.id))) {
              offeringAuthParams.set('checkout', 'terms')
            }
            const signUpPath = `/sign-up?${offeringAuthParams}`
            const cardSignInPath = `/sign-in?${offeringAuthParams}`
            const returnCoursePath = offeringSlug ? `/courses/${offeringSlug}` : '/courses'
            const accessLine = isGuided
              ? offering.guided_access_ends_on
                ? `Lesson access through ${formatShortDate(offering.guided_access_ends_on, offering.guided_access_ends_on)}`
                : offering.access_months != null
                  ? `${offering.access_months} months of lesson access from your start`
                  : 'Ongoing lesson access'
              : `${offering.access_months} months of lesson access from confirmed payment`
            const supportLine = isGuided
              ? offering.guided_support_ends_on
                ? `Ask an instructor for help through ${formatShortDate(offering.guided_support_ends_on, offering.guided_support_ends_on)}`
                : offering.instructor_message_weeks != null
                  ? `Ask an instructor for help for ${offering.instructor_message_weeks} weeks from your start`
                  : 'Ask an instructor for help during the course'
              : `Ask an instructor for help for ${offering.instructor_message_weeks} weeks from the day you first open the course.`
            return <article key={offering.id} className="flex flex-col rounded-2xl border border-brand-line bg-surface-raised p-6 sm:p-7">
              <span className="flex h-11 w-11 items-center justify-center rounded-md bg-primary-soft text-primary-ink"><BookOpenText className="h-5 w-5" aria-hidden="true" /></span>
              <p className="brand-eyebrow mt-6">{isGuided ? 'Small-class course' : 'Self-paced course'}</p>
              <h2 className="mt-2 font-display text-3xl font-medium leading-tight">{slug ? 'What’s included' : offering.name}</h2>
              {offering.image_url && <img src={offering.image_url} alt="" className="mt-4 aspect-video w-full rounded-xl object-cover" />}
              <p className="mt-2 text-sm text-ink-secondary">{offering.description}</p>
              {offering.checkout_available && offering.price_cents && <p className="mt-3 text-2xl font-extrabold">${(offering.price_cents / 100).toFixed(2)} <span className="text-sm font-semibold text-ink-muted">USD one-time</span></p>}
              {hasSeatCap && (
                <p className={`mt-3 inline-flex items-center gap-2 self-start rounded-md px-3 py-1.5 text-sm font-semibold ${soldOut && !checkingSeat ? 'border border-danger-line bg-danger-soft text-danger-ink' : 'border border-brand-line bg-brand-cream text-ink'}`}>
                  <Users className="h-4 w-4 shrink-0" aria-hidden="true" />
                  {checkingSeat
                    ? 'All seats are taken or held for checkout'
                    : soldOut
                    ? `Class full · 0 of ${offering.seat_limit} ${offering.seat_limit === 1 ? 'seat' : 'seats'} remaining`
                    : `${offering.seats_remaining ?? 0} of ${offering.seat_limit} ${offering.seat_limit === 1 ? 'seat' : 'seats'} remaining`}
                </p>
              )}
              <div className="mt-7 space-y-3 text-sm text-ink-secondary">
                {isGuided && offering.start_date && (
                  <p className="flex items-start gap-3">
                    <CalendarDays className="mt-0.5 h-4 w-4 shrink-0 text-primary-ink" aria-hidden="true" />
                    Starts {formatShortDate(offering.start_date, offering.start_date)}
                  </p>
                )}
                <p className="flex items-start gap-3"><Clock3 className="mt-0.5 h-4 w-4 shrink-0 text-primary-ink" aria-hidden="true" />{accessLine}</p>
                <p className="flex items-start gap-3"><MessageCircle className="mt-0.5 h-4 w-4 shrink-0 text-primary-ink" aria-hidden="true" />{supportLine}</p>
              </div>
              <p className="mt-6 text-sm text-ink-secondary [overflow-wrap:anywhere]">{courseReviewLine(offering)}</p>
              <p className="mt-3 text-sm text-ink-secondary">{offering.lesson_count} {offering.lesson_count === 1 ? 'lesson' : 'lessons'}{offering.duration ? ` · ${offering.duration}` : ''}</p>

              <div className="mt-auto pt-7">
                {!slug && offeringSlug && (
                  <div className="mb-3">
                    <LinkButton to={`/courses/${offeringSlug}`} variant="secondary" shape="brand" size="lg">View course</LinkButton>
                  </div>
                )}
                {user?.is_staff ? <p className="text-sm text-ink-secondary">Staff preview — students see the enrollment button here.</p>
                  : enrolled && (otherSchool || !sessionUser) ? <Button size="lg" shape="brand" onClick={() => void openCourse(offering.id)}>Open course <ArrowRight className="h-4 w-4" aria-hidden="true" /></Button>
                  : enrolled ? <LinkButton to={`/dashboard?cohort_id=${offering.id}`} size="lg" shape="brand">Open course <ArrowRight className="h-4 w-4" aria-hidden="true" /></LinkButton>
                  : returning ? null
                  : pendingPurchase?.payment_state ? (
                    <div className="space-y-3">
                      <p role="status" className="font-semibold">{pendingPurchase.payment_state === 'processing' ? 'Your payment is being confirmed' : 'We need to check your last payment'}</p>
                      <LinkButton to={`${returnCoursePath}?checkout=return&purchase_id=${pendingPurchase.id}&offering_id=${offering.id}`} variant="secondary">Check status and get help</LinkButton>
                    </div>
                  )
                  : !isSignedIn && offering.signup_open === false ? (
                    <div className="text-sm leading-6">
                      <p>Course sign-up is closed. If you’re already enrolled, sign in.</p>
                      <div className="mt-2 flex flex-wrap gap-x-5">
                        <Link className="app-link inline-flex min-h-11 items-center underline" to={cardSignInPath}>Sign in</Link>
                        <a className="app-link inline-flex min-h-11 items-center underline" href={mailtoHref(brand.supportEmail)}>Contact support</a>
                      </div>
                    </div>
                  )
                  : accountHelp ? <div role="status" className="text-sm leading-6"><p>{accountHelp}</p>{accountHelpActions}</div>
                  : notOpen ? (
                    <div className="flex flex-wrap items-center gap-x-4">
                      <span className="inline-flex min-h-12 items-center text-sm font-bold text-ink-muted">{isGuided ? 'Enrollment is not open yet' : 'Not open yet'}</span>
                      {pendingPurchase && <Link to={`${returnCoursePath}?checkout=return&purchase_id=${pendingPurchase.id}&offering_id=${offering.id}`} className="inline-flex min-h-11 items-center text-sm font-semibold text-primary-ink underline underline-offset-4 hover:text-primary-soft-ink">Already paid? Check your enrollment</Link>}
                    </div>
                  )
                  : pendingPurchase && (isCanceled || openCheckoutNotice?.cohortId === offering.id) ? (
                    <CourseCheckoutStatus
                      key={pendingPurchase.id}
                      purchaseId={String(pendingPurchase.id)}
                      canceled
                      notice={openCheckoutNotice?.cohortId === offering.id ? openCheckoutNotice.message : undefined}
                      slug={validatedSlug ?? offeringSlug ?? undefined}
                      offeringId={offering.id}
                      checkoutPolicy={buyer?.community_policy}
                      onRequireCommunityStandards={requireCommunityStandardsForCheckout}
                    />
                  )
                  : pendingPurchase ? <LinkButton to={`${returnCoursePath}?checkout=return&purchase_id=${pendingPurchase.id}&offering_id=${offering.id}`} variant="secondary">Check enrollment confirmation</LinkButton>
                  : sessionFailed ? (
                    <div role="status" className="space-y-3 text-sm text-ink-secondary">
                      <p>{retryingSession ? 'Loading your account…' : 'We couldn’t load your account. Try again before starting checkout.'}</p>
                      <Button variant="secondary" shape="brand" disabled={retryingSession} onClick={retrySession}>Try again</Button>
                    </div>
                  )
                  : isSignedIn && (!pending || purchaseError) ? (
                    <div role="status" className="space-y-3 text-sm text-ink-secondary">
                      <p>
                        {purchaseError ? (
                          <>
                            We couldn’t check your purchases. Try again or{' '}
                            <a className="font-semibold text-primary-ink underline underline-offset-4 hover:text-primary-soft-ink" href={mailtoHref(brand.supportEmail, 'Checkout status help')}>
                              contact {brand.schoolAbbreviation}
                            </a>{' '}
                            before trying checkout.
                          </>
                        ) : 'Checking your purchases…'}
                      </p>
                      {purchaseError && <Button variant="secondary" shape="brand" onClick={() => setPurchaseReloadKey((key) => key + 1)}>Try again</Button>}
                    </div>
                  )
                  : soldOut ? (
                    <div>
                      <Button size="lg" shape="brand" disabled>Class full</Button>
                      <p className="mt-3 text-sm leading-6 text-ink-secondary">
                        This class is full. Email{' '}
                        <a className="font-semibold text-primary-ink underline underline-offset-4 hover:text-primary-soft-ink" href={mailtoHref(brand.supportEmail)}>
                          {brand.supportEmail}
                        </a>{' '}
                        to join the waitlist or ask about the next session.
                      </p>
                    </div>
                  )
                  : !isSignedIn || !user ? (
                    <div className="space-y-2">
                      <LinkButton to={signUpPath} size="lg" shape="brand">Create an account to enroll <ArrowRight className="h-4 w-4" aria-hidden="true" /></LinkButton>
                      <p className="text-sm text-ink-secondary">
                        Already have an account?{' '}
                        <Link to={cardSignInPath} className="inline-flex min-h-11 items-center font-semibold text-primary-ink underline underline-offset-4 hover:text-primary-soft-ink">
                          Sign in
                        </Link>
                      </p>
                    </div>
                  )
                  : <Button size="lg" shape="brand" disabled={checkingOut !== null} onClick={() => void startCheckout(offering)}>{checkingOut === offering.id ? 'Opening checkout…' : offering.purchase_terms_required ? 'Continue to enrollment' : 'Continue to secure checkout'} <ArrowRight className="h-4 w-4" aria-hidden="true" /></Button>}
              </div>
              {slug && <div className="mt-7 space-y-7">
                {([['What you’ll learn', offering.outcomes], ['Before you start', offering.prerequisites], ['Course preview', offering.preview]] as const).map(([title, text]) => text && <section key={title}><h3 className="text-lg font-bold">{title}</h3><p className="mt-2 whitespace-pre-wrap text-sm leading-7 text-ink-secondary">{text}</p></section>)}
                <section><h3 className="text-lg font-bold">Syllabus</h3><p className="mt-1 text-sm text-ink-muted">Published lessons in this course.</p><ol className="mt-4 space-y-5">{offering.syllabus.map((section, index) => <li key={index}><h4 className="font-semibold">Section {index + 1}</h4><ul className="mt-2 list-inside list-disc space-y-2 text-sm text-ink-secondary">{section.lessons.map((title, i) => <li key={i}>{title}</li>)}</ul></li>)}</ol></section>
              </div>}
            </article>
          })}
          {!loading && offerings.length === 0 && !(returning && notFound) && <div className="rounded-md border border-brand-line bg-surface-raised p-8 md:col-span-2">
            <h2 className="font-display text-2xl font-medium">{error ? 'Course listings are unavailable' : 'Courses are being prepared'}</h2>
            <p className="mt-2 text-sm leading-6 text-ink-secondary">{error || 'We are recording and testing the first focused course. Enrollment will appear here when it opens.'}</p>
            <a href={SCHOOL_COURSES_URL} className="mt-4 inline-flex min-h-11 items-center font-bold text-primary-ink underline underline-offset-4 hover:text-primary-soft-ink">Explore courses at {new URL(SCHOOL_COURSES_URL).host}</a>
            {error && <Button variant="secondary" shape="brand" className="mt-5" onClick={() => { setLoading(true); setReloadKey((key) => key + 1) }}>Try again</Button>}
          </div>}
        </div>
      </main>
      <PublicFooter />
    </div>
  )
}
