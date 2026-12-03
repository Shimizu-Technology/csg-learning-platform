import type { MouseEvent, ReactNode } from 'react'
import { useLocation } from 'react-router-dom'
import { PreviewLink } from '../../contexts/PreviewNavigationContext'
import { listLinkState } from '../../lib/navigationContext'
import { recordPath, type RecordRef, type RecordViewer } from '../../lib/routes'
import { useRecordViewer } from '../../lib/useRecordPath'
import { usePeekTrigger } from './PeekCard'

/**
 * `inline` underlines the name (body text, headers); `plain` underlines on
 * hover only (dense rows, context lines); `app` is the ruby action-link style;
 * `unstyled` leaves styling to `className`.
 */
export type RecordLinkVariant = 'inline' | 'plain' | 'app' | 'unstyled'

/**
 * A flex box doesn't take its parent's ellipsis, so a truncated touch target
 * truncates an inner span instead. `align-bottom` keeps an overflow-hidden
 * inline-block on the text line.
 */
function layoutClasses(touchTarget: boolean, truncate: boolean) {
  if (touchTarget) return 'inline-flex max-w-full min-h-11 items-center sm:min-h-0'
  return truncate ? 'inline-block max-w-full truncate align-bottom' : ''
}

const cls = (...names: string[]) => names.join(' ').replace(/\s+/g, ' ').trim()

const VARIANTS: Record<RecordLinkVariant, string> = {
  inline: 'record-link',
  plain: 'record-link-plain',
  app: 'app-link',
  unstyled: '',
}

export interface RecordLinkProps {
  /** The record to open. (Named `record` because `ref` is reserved by React.) */
  record: RecordRef
  children: ReactNode
  variant?: RecordLinkVariant
  /** Applied to the link and to the plain-text fallback (layout, truncation). */
  className?: string
  /** Applied to the link only. */
  linkClassName?: string
  /**
   * A 44px-tall target on phones (compact from `sm` up) for links that stand on
   * their own: a row or card title, a heading, a context line. Links inside a
   * sentence stay inline.
   */
  touchTarget?: boolean
  /** Cut a long name to one line with an ellipsis (works with `touchTarget`). */
  truncate?: boolean
  /** Label for the destination's "Back to …" link, sent as router state with this page's URL. */
  returnLabel?: string
  title?: string
  'aria-label'?: string
  /** Override the viewer (tests, or a page that renders another role's view). */
  viewer?: RecordViewer
  /**
   * Runs before the router navigates, with the destination. A page with its own
   * unsaved-changes check can `preventDefault()` a plain click and navigate after
   * confirming; ⌘/Ctrl-clicks should be left alone (see `isPlainLeftClick`).
   */
  onClick?: (event: MouseEvent<HTMLAnchorElement>, path: string) => void
  /**
   * Peek card on desktop hover/focus (L-0.5). On by default for learners,
   * lessons and cohorts the viewer can peek at; pass `false` where a card
   * would cover the thing the person is working on.
   */
  peek?: boolean
}

/**
 * Every mention of a record (L-0.2): a real link, so ⌘/Ctrl-click and
 * "open in new tab" work, that tells the destination where it was opened
 * from. When the viewer has no page for the record it renders the same text
 * without a link, never a dead link.
 */
export function RecordLink({ record, children, variant = 'inline', className = '', linkClassName = '', touchTarget = false, truncate = false, returnLabel, title, viewer, onClick, peek = true, 'aria-label': ariaLabel }: RecordLinkProps) {
  const location = useLocation()
  // Inside a staff preview of the learner view, links open learner pages.
  const contextViewer = useRecordViewer()
  const path = recordPath(record, { viewer: viewer !== undefined ? viewer : contextViewer, returnTo: `${location.pathname}${location.search}` })
  const content = touchTarget && truncate ? <span className="truncate">{children}</span> : children
  const learnerTouchWidth = touchTarget && record.type === 'student' ? 'min-w-11 sm:min-w-0' : ''
  // An explicit viewer (tests, another role's view) isn't the signed-in person: no peek.
  const peekCard = usePeekTrigger(record, peek && Boolean(path) && viewer === undefined)
  if (!path) return <span className={cls(layoutClasses(touchTarget, truncate), className) || undefined} title={title} data-record-link="unavailable">{content}</span>

  return (
    <>
      <PreviewLink {...peekCard.props} to={path} className={cls(VARIANTS[variant], layoutClasses(touchTarget, truncate), learnerTouchWidth, className, linkClassName) || undefined} title={title} aria-label={ariaLabel} state={returnLabel ? listLinkState(location, returnLabel) : undefined} onClick={onClick || peekCard.props ? (event) => { onClick?.(event, path); peekCard.close() } : undefined} data-record-link={record.type}>
        {content}
      </PreviewLink>
      {peekCard.card}
    </>
  )
}
