import { Mail } from 'lucide-react'
import { PublicFooter, PublicHeader } from '../components/brand/PublicChrome'
import { AnchorButton, LinkButton } from '../components/ui/Button'
import { HAFA_CLASS_SUPPORT_ICON, HAFA_CLASS_SUPPORT_TITLE, hafaClassBrand } from '../lib/brand'

const questions = [
  {
    question: 'How do I sign in?',
    answer: 'If your school invited you, accept the invitation on the web. Then sign in to the app the same way.',
  },
  {
    question: 'Why can’t I see my class?',
    answer: 'Check the email from your invitation and the school shown in Profile. If your class is missing, ask your school to confirm your enrollment.',
  },
  {
    question: 'How do I manage notifications?',
    answer: 'Find Device notifications under Preferences in Profile. You can also manage them in iOS Settings.',
  },
  {
    question: 'How do I delete my account?',
    answer: 'In Profile, choose Request account deletion, or use the link below.',
  },
]

export function SupportPage() {
  const { operatorName, supportEmail } = hafaClassBrand

  return (
    <div className="flex min-h-svh flex-col bg-brand-cream text-ink">
      <PublicHeader displayBrand={hafaClassBrand} logoSrc={HAFA_CLASS_SUPPORT_ICON} />
      <main className="safe-px mx-auto w-full max-w-3xl flex-1 py-6 sm:py-8">
        <h1 className="font-display text-4xl font-medium tracking-[-0.02em] sm:text-5xl">{HAFA_CLASS_SUPPORT_TITLE}</h1>
        <p className="mt-3 text-base leading-relaxed text-ink-secondary">
          For help with the app, email {operatorName}. After you sign in, you can find your school’s support contact under Help &amp; Support in Profile.
        </p>
        <AnchorButton href={`mailto:${supportEmail}`} variant="primary" shape="brand" className="mt-4 max-w-full">
          <Mail className="size-4 shrink-0" aria-hidden="true" />
          <span className="min-w-0 wrap-anywhere">{supportEmail}</span>
        </AnchorButton>

        <section aria-labelledby="common-questions" className="mt-6 border-t border-brand-line pt-4">
          <h2 id="common-questions" className="font-display text-3xl font-medium tracking-tight">Common questions</h2>
          <div className="mt-3 grid gap-x-8 gap-y-4 sm:grid-cols-2">
            {questions.map(({ question, answer }) => (
              <div key={question}>
                <h3 className="font-display text-xl font-medium">{question}</h3>
                <p className="mt-1 text-sm leading-relaxed text-ink-secondary">{answer}</p>
              </div>
            ))}
          </div>
          <LinkButton to="/account-deletion" variant="secondary" shape="brand" className="mt-5">
            Account deletion
          </LinkButton>
        </section>
      </main>
      <PublicFooter displayBrand={hafaClassBrand} />
    </div>
  )
}
