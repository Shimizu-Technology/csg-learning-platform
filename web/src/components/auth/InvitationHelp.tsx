import { mailtoHref } from '../../lib/mailto'
import { hafaClassBrand, hostPublicBrand as brand, isHafaClassHost } from '../../lib/brand'
import { Mail, MailOpen } from 'lucide-react'
import { AnchorButton, LinkButton } from '../ui/Button'

const { supportEmail: INVITATION_HELP_EMAIL } = brand
const { productName: PRODUCT_NAME } = hafaClassBrand
const SCHOOL_NAME = isHafaClassHost ? 'your school' : brand.schoolName

/**
 * Shown on /sign-up when there is no invitation ticket and Clerk only allows
 * invited sign-ups: explains how to use the invitation link instead of a dead end.
 */
export function InvitationHelp() {
  const subject = `${PRODUCT_NAME} invitation`
  return (
    <section aria-labelledby="invitation-help-title" className="rounded-md border border-brand-line bg-surface-raised p-6 sm:p-8">
      <span className="flex h-11 w-11 items-center justify-center rounded-md bg-primary-soft text-primary-ink">
        <MailOpen className="h-5 w-5" aria-hidden="true" />
      </span>
      <h2 id="invitation-help-title" className="mt-5 font-display text-[1.75rem] font-medium leading-tight tracking-[-0.02em] text-ink">
        Use the link in your invitation email
      </h2>
      <p className="mt-3 text-base leading-7 text-ink-secondary">
        {PRODUCT_NAME} accounts start from the invitation {SCHOOL_NAME} emails you. Open it and choose <strong className="font-semibold text-ink">Accept invitation</strong>. It brings you back here with your invitation attached and your email filled in.
      </p>
      <p className="mt-3 text-sm leading-6 text-ink-secondary">
        Can’t find it? Check spam or promotions for an email from {SCHOOL_NAME}, or ask us to send a new one.
      </p>
      <div className="mt-6 flex flex-col gap-3">
        <AnchorButton href={mailtoHref(INVITATION_HELP_EMAIL, subject)} variant="primary" size="lg" shape="brand" fullWidth>
          <Mail className="h-4 w-4" aria-hidden="true" />
          Ask for a new invitation
        </AnchorButton>
        <LinkButton to="/sign-in" variant="secondary" size="lg" shape="brand" fullWidth>
          I already have an account
        </LinkButton>
      </div>
    </section>
  )
}
