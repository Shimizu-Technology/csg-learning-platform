/** The platform credit shown for schools with their own brand. */
export function PlatformByline({ byline, url, touch = false }: { byline: string; url: string; touch?: boolean }) {
  const size = touch ? 'inline-flex min-h-11 items-center px-2' : 'inline-block py-2'
  return url ? (
    <a href={url} target="_blank" rel="noopener noreferrer" className={`${size} text-xs text-ink-muted transition-colors hover:text-ink`}>{byline}</a>
  ) : (
    <span className={`${size} text-xs text-ink-muted`}>{byline}</span>
  )
}
