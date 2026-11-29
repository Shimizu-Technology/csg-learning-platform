import { useSchoolBrand } from '../../lib/schoolBrand'

const SIZES = { 28: 'h-7 w-7 text-sm', 32: 'h-8 w-8 text-base', 48: 'h-12 w-12 text-xl', 56: 'h-14 w-14 text-2xl' } as const

/**
 * The signed-in app's school mark: the school's logo, or, when a school has
 * none yet, its first letter on the accent tile. Decorative: the school name
 * is always shown beside it.
 */
export function SchoolMark({ size = 32, className = '' }: { size?: keyof typeof SIZES; className?: string }) {
  const brand = useSchoolBrand()
  const box = SIZES[size].split(' ').slice(0, 2).join(' ')
  if (brand.logoSrc && brand.source === 'school') {
    // Client marks are drawn for light backgrounds, so they sit on a light tile in both themes.
    return (
      <span className={`${box} inline-flex shrink-0 items-center justify-center rounded-md bg-logo-tile p-0.5 ring-1 ring-line ${className}`}>
        <img src={brand.logoSrc} alt="" width={size} height={size} className="h-full w-full object-contain" />
      </span>
    )
  }
  if (brand.logoSrc) {
    return <img src={brand.logoSrc} alt="" width={size} height={size} className={`${box} shrink-0 rounded-md object-contain ${className}`} />
  }
  const initial = (brand.schoolShortName || brand.schoolName).trim().charAt(0).toUpperCase()
  return (
    <span
      aria-hidden="true"
      data-testid="school-mark-tile"
      className={`${SIZES[size]} inline-flex shrink-0 select-none items-center justify-center rounded-md bg-action-primary font-bold leading-none text-on-action ${className}`}
    >
      {initial}
    </span>
  )
}
