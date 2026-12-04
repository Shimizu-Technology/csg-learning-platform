import { Mail } from 'lucide-react'
import { AnchorButton } from './Button'

export function EmailSupportButton({ href }: { href: string }) {
  return (
    <AnchorButton variant="secondary" href={href} className="max-w-full text-center" aria-label="Email support">
      <Mail className="h-4 w-4 shrink-0" aria-hidden="true" />
      <span className="min-w-0 [overflow-wrap:anywhere]">Email support</span>
    </AnchorButton>
  )
}
