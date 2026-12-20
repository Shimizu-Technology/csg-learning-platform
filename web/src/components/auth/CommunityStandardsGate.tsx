import { EmailSupportButton } from '../ui/EmailSupportButton'
import { mailtoHref } from '../../lib/mailto'
import { useEffect, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import { Check, Loader2, LogOut, ShieldCheck } from 'lucide-react'
import { api } from '../../lib/api'
import { PublicHeader } from '../brand/PublicChrome'
import { Button } from '../ui/Button'
import { hostPublicBrand } from '../../lib/brand'
import { useSchoolBrand } from '../../lib/schoolBrand'
import { SchoolMark } from '../brand/SchoolMark'
import { useAuthContext } from '../../contexts/AuthContext'
import { useUploadActivity } from '../../contexts/UploadContext'
import { SchoolSwitchDialog, UPLOAD_SWITCH_MESSAGE } from './SchoolPicker'

interface CommunityStandardsGateProps {
  checkout?: boolean
  version: string
  onAccepted: () => Promise<unknown>
  accountEmail?: string | null
  onSignOut?: () => Promise<unknown> | void
}

const policyLink = 'app-link inline-flex min-h-11 items-center underline decoration-2'

/** A school's own header on its learners' first sign-in; CSG keeps the public header. */
function GateHeader({ checkout }: { checkout?: boolean }) {
  const brand = useSchoolBrand()
  if (checkout || brand.source !== 'school') return <PublicHeader displayBrand={hostPublicBrand} />
  return (
    <header className="border-b border-brand-line bg-brand-cream" style={{ paddingTop: 'env(safe-area-inset-top)' }}>
      <div className="safe-px mx-auto flex min-h-[72px] max-w-[1200px] items-center gap-3 py-2 sm:py-0">
        <SchoolMark size={32} />
        <span className="truncate text-base font-bold tracking-tight text-ink">{brand.schoolName}</span>
      </div>
    </header>
  )
}

export function CommunityStandardsGate({ checkout, version, onAccepted, accountEmail, onSignOut }: CommunityStandardsGateProps) {
  const schoolBrand = useSchoolBrand()
  const brand = checkout ? hostPublicBrand : schoolBrand
  const { schools } = useAuthContext()
  const { active: uploadActive, isActive } = useUploadActivity()
  const canSwitchSchools = Boolean(!checkout && schools && schools.length > 1)
  const [switchingSchool, setSwitchingSchool] = useState(false)
  const [agree, setAgree] = useState(false)
  const [saving, setSaving] = useState(false)
  const [signingOut, setSigningOut] = useState(false)
  const [error, setError] = useState('')
  const topRef = useRef<HTMLDivElement>(null)
  const headingRef = useRef<HTMLHeadingElement>(null)

  // Checkout swaps this in on the same page, so start at the top.
  useEffect(() => {
    if (!checkout) return
    headingRef.current?.focus({ preventScroll: true })
    topRef.current?.scrollIntoView?.({ block: 'start', behavior: 'auto' })
  }, [checkout, version])

  const accept = async () => {
    if (!agree || saving || signingOut) return
    setSaving(true)
    setError('')
    try {
      const result = await (checkout ? api.acceptCheckoutGuidelines(version) : api.acceptCommunityPolicy(version))
      if (!result.data) {
        setError(result.error || 'Could not save your acceptance. Try again.')
        return
      }
      await onAccepted()
    } catch (acceptError) {
      setError(acceptError instanceof Error ? acceptError.message : 'Could not save your acceptance. Try again.')
    } finally {
      setSaving(false)
    }
  }

  const handleSignOut = async () => {
    if (!onSignOut || saving || signingOut) return
    setSigningOut(true)
    try {
      await onSignOut()
    } finally {
      setSigningOut(false)
    }
  }

  return (
    <div ref={topRef} className="flex min-h-svh flex-col bg-brand-cream text-ink">
      <GateHeader checkout={checkout} />
      <main className="safe-px flex flex-1 items-center justify-center py-4 sm:py-6">
        <div className="w-full max-w-2xl">
          <section aria-labelledby="community-gate-title" className="w-full overflow-hidden rounded-2xl border border-brand-line bg-surface-raised shadow-raised">
            <div className="border-b border-brand-line bg-brand-cream px-5 py-4 sm:px-8 sm:py-5">
              <div className="flex items-center gap-2">
                <ShieldCheck className="hidden size-5 shrink-0 text-primary-ink sm:block" aria-hidden="true" />
                <p className="brand-eyebrow">Welcome to {brand.productName}</p>
              </div>
              <h1 ref={headingRef} id="community-gate-title" tabIndex={canSwitchSchools || checkout ? -1 : undefined} className="mt-2 font-display text-[1.75rem] font-medium leading-tight tracking-[-0.02em] text-ink sm:text-4xl">Before class: our community guidelines</h1>
              <p className="mt-2 text-base leading-6 text-ink-secondary">These apply when you send messages, upload work, ask for help, or share files. You only need to agree once.</p>
            </div>
            <div className="space-y-3 px-5 py-4 sm:px-8 sm:py-5">
              {accountEmail && (
                <div className="rounded-xl border border-brand-line bg-brand-cream px-4 py-2 sm:flex sm:items-baseline sm:gap-2">
                  <p className="shrink-0 text-xs font-semibold text-ink-secondary">Signed in as</p>
                  <p className="mt-0.5 min-w-0 text-sm font-semibold text-ink [overflow-wrap:anywhere] sm:mt-0">{accountEmail}</p>
                </div>
              )}
              <ul className="space-y-2 text-sm leading-5 text-ink-secondary sm:leading-6">
                <li className="flex gap-3"><Check className="mt-1 h-4 w-4 shrink-0 text-success-ink" aria-hidden="true" />Be respectful. Harassment, threats, hate, sexual content, scams, and sharing private information are prohibited.</li>
                <li className="flex gap-3"><Check className="mt-1 h-4 w-4 shrink-0 text-success-ink" aria-hidden="true" />Use report and block tools when something feels unsafe or inappropriate. Authorized staff review reports.</li>
                <li className="flex gap-3"><Check className="mt-1 h-4 w-4 shrink-0 text-success-ink" aria-hidden="true" />Your learning records and content are handled as described in our privacy policy.</li>
              </ul>
              <div className="flex flex-wrap gap-x-5 text-sm">
                <Link className={policyLink} to="/terms" target="_blank">Read the terms and community guidelines</Link>
                <Link className={policyLink} to="/privacy" target="_blank">Read the privacy policy</Link>
              </div>
              <label className="flex min-h-11 cursor-pointer items-start gap-3 rounded-xl border border-brand-line bg-brand-cream px-4 py-3">
                <input className="mt-1 h-5 w-5 shrink-0 accent-action-primary" type="checkbox" checked={agree} onChange={(event) => setAgree(event.target.checked)} />
                <span className="text-sm font-semibold leading-6 text-ink">I agree to the terms and community guidelines and acknowledge the privacy policy.</span>
              </label>
              {error && <p role="alert" className="rounded-xl border border-danger-line bg-danger-soft px-4 py-3 text-sm font-semibold text-danger-ink">{error}</p>}
              <Button size="lg" shape="brand" fullWidth disabled={!agree || saving || signingOut} onClick={() => void accept()}>{saving ? 'Saving…' : 'Agree and continue'}</Button>
              {(canSwitchSchools || onSignOut) && (
                <div className="flex flex-col gap-2 sm:flex-row">
                  {canSwitchSchools && (
                    <Button shape="brand" variant="secondary" fullWidth disabled={saving || signingOut || uploadActive}
                      aria-describedby={uploadActive ? 'community-upload-active' : undefined} onClick={(event) => {
                        if (isActive?.()) return
                        event.currentTarget.focus()
                        setSwitchingSchool(true)
                      }}>
                      Switch school
                    </Button>
                  )}
                  {onSignOut && (
                    <Button shape="brand" variant="secondary" fullWidth disabled={saving || signingOut} onClick={() => void handleSignOut()}>
                      {signingOut ? <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" /> : <LogOut className="h-4 w-4" aria-hidden="true" />}
                      {signingOut ? 'Signing out…' : 'Use a different account'}
                    </Button>
                  )}
                </div>
              )}
              {canSwitchSchools && uploadActive && <p id="community-upload-active" className="text-sm text-ink-secondary">{UPLOAD_SWITCH_MESSAGE}</p>}
              {switchingSchool && <SchoolSwitchDialog onClose={() => setSwitchingSchool(false)} />}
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
