import { HAFA_CLASS_BYLINE, hafaClassBrand, hostPublicBrand, type Brand } from '../../lib/brand'
import type { ReactNode } from 'react'
import { ThemeChoice } from '../shared/ThemeChoice'
import { Link } from 'react-router-dom'
import { ArrowUpRight } from 'lucide-react'

/** The public or legal page’s logo and product name, linking home. */
export function BrandLink({ compact = false, displayBrand = hostPublicBrand, logoSrc = displayBrand.logoSrc }: { compact?: boolean; displayBrand?: Readonly<Brand>; logoSrc?: string }) {
  const { productName, schoolName } = displayBrand
  return (
    <Link
      to="/"
      aria-label={`${productName} home`}
      className="inline-flex min-h-11 min-w-0 items-center gap-3 rounded-md pr-1 transition-opacity duration-150 hover:opacity-80"
    >
      {logoSrc
        ? <img src={logoSrc} alt="" width={36} height={36} className="h-9 w-9 shrink-0 rounded-md object-contain" />
        : <span aria-hidden="true" className="grid h-9 w-9 shrink-0 place-items-center rounded-md bg-action-primary font-bold text-on-action">{schoolName.charAt(0)}</span>}
      <span className="min-w-0 leading-tight">
        <span className="block truncate text-base font-bold tracking-tight text-ink">{productName}</span>
        {!compact && <span className="block truncate text-xs font-semibold text-ink-secondary">{displayBrand === hafaClassBrand ? HAFA_CLASS_BYLINE : schoolName}</span>}
      </span>
    </Link>
  )
}

/** Header shared by the landing, catalog, and legal pages. */
export function PublicHeader({ actions, displayBrand, logoSrc }: { actions?: ReactNode; displayBrand?: Readonly<Brand>; logoSrc?: string }) {
  return (
    <header className="border-b border-brand-line bg-brand-cream" style={{ paddingTop: 'env(safe-area-inset-top)' }}>
      <div className="safe-px mx-auto flex min-h-[72px] max-w-[1200px] flex-wrap py-2 sm:py-0 items-center justify-between gap-3">
        <BrandLink displayBrand={displayBrand} logoSrc={logoSrc} />
        {actions && <div className="flex min-w-0 flex-wrap items-center gap-1 sm:gap-2">{actions}</div>}
      </div>
    </header>
  )
}

export function PublicFooter({ displayBrand = hostPublicBrand }: { displayBrand?: Readonly<Brand> }) {
  const { operatorName, schoolName, productName, siteUrl, siteHost } = displayBrand
  const neutral = displayBrand === hafaClassBrand
  const year = new Date().getFullYear()
  return (
    <footer className="border-t border-brand-line bg-brand-cream" style={{ paddingBottom: 'env(safe-area-inset-bottom)' }}>
      <div className="safe-px mx-auto flex max-w-[1200px] flex-col gap-4 py-8 text-sm text-ink-secondary sm:flex-row sm:items-center sm:justify-between">
        <p>
          © {year} {neutral ? operatorName : schoolName}. {productName} is {neutral ? 'a learning platform for schools.' : "the school's learning app."}
        </p>
        <nav aria-label="Footer" className="-mx-2 flex flex-wrap items-center">
          <a href={siteUrl} className="inline-flex min-h-11 items-center gap-1 rounded-md px-2 font-semibold text-ink hover:text-primary-soft-ink">
            {siteHost} <ArrowUpRight className="h-4 w-4" aria-hidden="true" />
          </a>
          <Link to="/privacy" className="inline-flex min-h-11 items-center rounded-md px-2 hover:text-ink">Privacy</Link>
          <Link to="/terms" className="inline-flex min-h-11 items-center rounded-md px-2 hover:text-ink">Terms</Link>
          <Link to="/support" className="inline-flex min-h-11 items-center rounded-md px-2 hover:text-ink">Support</Link>
        </nav>
        <ThemeChoice dense className="self-start sm:self-auto" />
      </div>
    </footer>
  )
}
