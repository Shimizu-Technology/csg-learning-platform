import { HAFA_CLASS_BYLINE, hafaClassBrand, hostPublicBrand, type Brand } from '../../lib/brand'
import type { ReactNode } from 'react'
import { ThemeChoice } from '../shared/ThemeChoice'
import { Link } from 'react-router-dom'
import { ArrowUpRight } from 'lucide-react'

/** The public or legal page’s logo and product name, linking home. */
export function BrandLink({ compact = false, displayBrand = hafaClassBrand, logoSrc = displayBrand.logoSrc }: { compact?: boolean; displayBrand?: Readonly<Brand>; logoSrc?: string }) {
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

export function PublicFooter({ displayBrand }: { displayBrand?: Readonly<Brand> }) {
  const footerBrand = displayBrand ?? hafaClassBrand
  const { operatorName, schoolName, productName } = footerBrand
  const { siteUrl, siteHost } = displayBrand ?? hostPublicBrand
  const neutral = footerBrand === hafaClassBrand
  const year = new Date().getFullYear()
  const linkClass =
    'inline-flex min-h-11 items-center justify-center rounded-md border border-brand-line bg-surface-raised px-3 hover:text-ink md:border-transparent md:bg-transparent md:px-2'
  // Equal thirds on phones; min-w-fit lets large text move to another row instead of spilling out.
  const pageLinkClass = `${linkClass} min-w-fit grow basis-0 sm:flex-none`
  return (
    <footer className="border-t border-brand-line bg-brand-cream" style={{ paddingBottom: 'env(safe-area-inset-bottom)' }}>
      <div className="safe-px mx-auto flex max-w-[1200px] flex-col gap-4 py-8 text-sm text-ink-secondary lg:flex-row lg:items-center lg:justify-between lg:gap-6">
        <p className="min-w-0 leading-relaxed">
          © {year} {neutral ? operatorName : schoolName}. {productName} is {neutral ? 'a learning platform for schools.' : "the school's learning app."}
        </p>
        <div className="flex min-w-0 flex-col gap-4 md:flex-row md:flex-wrap md:items-center md:justify-between lg:shrink-0 lg:gap-4">
          <nav
            aria-label="Footer"
            className="flex min-w-0 flex-wrap gap-2 sm:flex-nowrap sm:items-center md:gap-1"
          >
            <a href={siteUrl} className={`${linkClass} w-full min-w-0 gap-1 py-2 font-semibold text-ink hover:text-primary-soft-ink sm:w-auto`}>
              <span className="min-w-0 [overflow-wrap:anywhere]">{siteHost}</span> <ArrowUpRight className="h-4 w-4 shrink-0" aria-hidden="true" />
            </a>
            <Link to="/privacy" className={pageLinkClass}>Privacy</Link>
            <Link to="/terms" className={pageLinkClass}>Terms</Link>
            <Link to="/support" className={pageLinkClass}>Support</Link>
          </nav>
          <ThemeChoice dense className="self-start md:self-auto" />
        </div>
      </div>
    </footer>
  )
}
