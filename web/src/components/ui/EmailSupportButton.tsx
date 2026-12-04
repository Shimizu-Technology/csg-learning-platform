import { Mail } from 'lucide-react'
import { AnchorButton, type ButtonShape } from './Button'

export function EmailSupportButton({ href, supportEmail, shape }: { href: string; supportEmail: string; shape?: ButtonShape }) {
  return (
    <div className="flex min-w-0 max-w-full flex-col items-center gap-1">
      <AnchorButton variant="secondary" shape={shape} href={href} className="max-w-full text-center" aria-label="Email support">
        <Mail className="h-4 w-4 shrink-0" aria-hidden="true" />
        <span className="min-w-0 [overflow-wrap:anywhere]">Email support</span>
      </AnchorButton>
      <p className="max-w-full select-text text-center text-sm text-ink-secondary [overflow-wrap:anywhere]">{supportEmail}</p>
    </div>
  )
}
