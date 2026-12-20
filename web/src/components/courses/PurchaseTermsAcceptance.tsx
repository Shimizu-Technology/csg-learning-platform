import { useEffect, useState } from 'react'
import { ArrowLeft, ArrowRight, FileText } from 'lucide-react'
import { PublicHeader } from '../brand/PublicChrome'
import { Button } from '../ui/Button'
import { EmailSupportButton } from '../ui/EmailSupportButton'
import { publicBrand as brand } from '../../lib/brand'
import { mailtoHref } from '../../lib/mailto'

export interface PurchaseTermsAcceptanceInput {
  purchaseTermsVersion: string
  confirmedAdult: boolean
}

interface PurchaseTermsPanelProps {
  termsVersion: string
  termsText: string
  submitting: boolean
  error?: string | null
  onSubmit: (acceptance: PurchaseTermsAcceptanceInput) => Promise<unknown> | void
  onBack?: () => void
  backLabel?: string
  variant?: 'page' | 'inline'
}

export function PurchaseTermsPanel({
  termsVersion,
  termsText,
  submitting,
  error,
  onSubmit,
  onBack,
  backLabel = 'Back to course',
  variant = 'page',
}: PurchaseTermsPanelProps) {
  const [acceptedTerms, setAcceptedTerms] = useState(false)
  const [confirmedAdult, setConfirmedAdult] = useState(false)

  useEffect(() => {
    setAcceptedTerms(false)
    setConfirmedAdult(false)
  }, [termsVersion])

  useEffect(() => {
    const handlePageShow = (event: PageTransitionEvent) => {
      if (event.persisted) {
        setAcceptedTerms(false)
        setConfirmedAdult(false)
      }
    }
    window.addEventListener('pageshow', handlePageShow)
    return () => window.removeEventListener('pageshow', handlePageShow)
  }, [])

  const canContinue = acceptedTerms && confirmedAdult && !submitting

  const handleSubmit = () => {
    if (!canContinue) return
    void onSubmit({
      purchaseTermsVersion: termsVersion,
      confirmedAdult: true,
    })
  }

  return (
    <div className="space-y-4">
      <div
        className="rounded-xl border border-brand-line bg-brand-cream px-4 py-4 text-base leading-7 text-ink whitespace-pre-wrap [overflow-wrap:anywhere] sm:px-5"
        aria-label="Course purchase terms"
      >
        {termsText}
      </div>

      <div className="space-y-3">
        <label className="flex min-h-11 cursor-pointer items-start gap-3 rounded-xl border border-brand-line bg-brand-cream px-4 py-3">
          <input
            type="checkbox"
            className="mt-1 h-5 w-5 shrink-0 accent-action-primary"
            checked={acceptedTerms}
            disabled={submitting}
            onChange={(event) => setAcceptedTerms(event.target.checked)}
          />
          <span className="text-base font-semibold leading-6 text-ink">
            I&apos;ve read these terms and the refund rule, and I agree.
          </span>
        </label>

        <label className="flex min-h-11 cursor-pointer items-start gap-3 rounded-xl border border-brand-line bg-brand-cream px-4 py-3">
          <input
            type="checkbox"
            className="mt-1 h-5 w-5 shrink-0 accent-action-primary"
            checked={confirmedAdult}
            disabled={submitting}
            onChange={(event) => setConfirmedAdult(event.target.checked)}
          />
          <span className="text-base font-semibold leading-6 text-ink">
            I&apos;m 18 or older.
          </span>
        </label>
      </div>

      {error && (
        <p role="alert" className="rounded-xl border border-danger-line bg-danger-soft px-4 py-3 text-sm font-semibold text-danger-ink">
          {error}
        </p>
      )}

      <div className={variant === 'page' ? 'space-y-2 pt-1' : 'flex flex-wrap items-center gap-3 pt-1'}>
        <Button
          size="lg"
          shape="brand"
          fullWidth={variant === 'page'}
          disabled={!canContinue}
          onClick={handleSubmit}
        >
          {submitting ? 'Opening checkout…' : 'Continue to secure checkout'}
          <ArrowRight className="h-4 w-4" aria-hidden="true" />
        </Button>
        {onBack && (
          <Button
            variant="secondary"
            shape="brand"
            fullWidth={variant === 'page'}
            disabled={submitting}
            onClick={onBack}
          >
            <ArrowLeft className="h-4 w-4" aria-hidden="true" />
            {backLabel}
          </Button>
        )}
      </div>
    </div>
  )
}

interface PurchaseTermsGateProps {
  courseName: string
  priceCents?: number | null
  accountEmail?: string | null
  termsVersion: string
  termsText: string
  submitting: boolean
  error?: string | null
  onSubmit: (acceptance: PurchaseTermsAcceptanceInput) => Promise<unknown> | void
  onBack: () => void
  backLabel?: string
}

export function PurchaseTermsGate({
  courseName,
  priceCents,
  accountEmail,
  termsVersion,
  termsText,
  submitting,
  error,
  onSubmit,
  onBack,
  backLabel = 'Back to course',
}: PurchaseTermsGateProps) {
  return (
    <div className="flex min-h-svh flex-col bg-brand-cream text-ink">
      <PublicHeader />
      <main className="safe-px flex flex-1 items-center justify-center py-4 sm:py-6">
        <div className="w-full max-w-2xl">
          <section
            aria-labelledby="purchase-terms-title"
            className="w-full overflow-hidden rounded-2xl border border-brand-line bg-surface-raised shadow-raised"
          >
            <div className="border-b border-brand-line bg-brand-cream px-5 py-4 sm:px-8 sm:py-5">
              <div className="flex items-center gap-2">
                <FileText className="hidden size-5 shrink-0 text-primary-ink sm:block" aria-hidden="true" />
                <p className="brand-eyebrow">Before you pay</p>
              </div>
              <h1
                id="purchase-terms-title"
                className="mt-2 font-display text-[1.75rem] font-medium leading-tight tracking-[-0.02em] text-ink sm:text-4xl"
              >
                Review course terms
              </h1>
              <p className="mt-2 text-base leading-6 text-ink-secondary">
                {courseName}
                {typeof priceCents === 'number' && priceCents > 0 ? ` · $${(priceCents / 100).toFixed(2)} USD one-time` : ''}
              </p>
            </div>
            <div className="space-y-4 px-5 py-4 sm:px-8 sm:py-5">
              {accountEmail && (
                <div className="rounded-xl border border-brand-line bg-brand-cream px-4 py-2 sm:flex sm:items-baseline sm:gap-2">
                  <p className="shrink-0 text-xs font-semibold text-ink-secondary">Signed in as</p>
                  <p className="mt-0.5 min-w-0 text-sm font-semibold text-ink [overflow-wrap:anywhere] sm:mt-0">{accountEmail}</p>
                </div>
              )}
              <PurchaseTermsPanel
                termsVersion={termsVersion}
                termsText={termsText}
                submitting={submitting}
                error={error}
                onSubmit={onSubmit}
                onBack={onBack}
                backLabel={backLabel}
                variant="page"
              />
            </div>
          </section>
          <div className="mt-5 flex justify-center">
            <EmailSupportButton supportEmail={brand.supportEmail} shape="brand" href={mailtoHref(brand.supportEmail)} />
          </div>
        </div>
      </main>
    </div>
  )
}
