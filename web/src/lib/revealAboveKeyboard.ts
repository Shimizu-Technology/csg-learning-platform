import { LESSON_BAR_SELECTOR } from './useHelperEngagement'

/** Space kept between a revealed field and the edge of what's visible. */
export const REVEAL_GAP_PX = 8
/** Wait for the on-screen keyboard to finish opening before the first reveal. */
export const REVEAL_DELAY_MS = 300

export interface Span { top: number; bottom: number }

/**
 * How far to scroll (positive is down) so `field` sits fully inside `area`
 * with `gap` to spare. `extraBottom` (the bottom of a control under the field,
 * such as Send) is brought into view too when field and control fit together;
 * when they don't, the field wins. A field taller than the area keeps its top
 * in view.
 */
export function revealDelta(field: Span, area: Span, extraBottom?: number | null, gap = REVEAL_GAP_PX): number {
  const top = area.top + gap
  const bottom = area.bottom - gap
  const room = bottom - top
  const wanted = extraBottom != null && extraBottom > field.bottom && extraBottom - field.top <= room ? extraBottom : field.bottom
  if (wanted - field.top > room || field.top < top) return Math.round(field.top - top)
  if (wanted > bottom) return Math.round(wanted - bottom)
  return 0
}

/**
 * What a learner can see, in viewport coordinates. Uses the visual viewport
 * when the browser has one (it shrinks above an on-screen keyboard), else the
 * window less the `--keyboard-inset` the keyboard-aware viewport publishes.
 * Sticky or fixed chrome that steps aside with the keyboard (`.hide-with-keyboard`:
 * the app header and the bottom tab bar) narrows it while it's showing.
 */
export function visibleArea(): Span {
  const root = document.documentElement
  const viewport = window.visualViewport
  const inset = Number.parseFloat(getComputedStyle(root).getPropertyValue('--keyboard-inset')) || 0
  let top = viewport ? viewport.offsetTop : 0
  let bottom = viewport ? viewport.offsetTop + viewport.height : window.innerHeight - inset
  for (const chrome of document.querySelectorAll<HTMLElement>('.hide-with-keyboard')) {
    const style = getComputedStyle(chrome)
    if (style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') continue
    if (style.position !== 'fixed' && style.position !== 'sticky') continue
    const rect = chrome.getBoundingClientRect()
    if (!rect.height) continue
    if (rect.top <= top + 1 && rect.bottom > top) top = rect.bottom
    else if (rect.bottom >= bottom - 1 && rect.top < bottom) bottom = rect.top
  }
  return { top, bottom }
}

/**
 * What a learner can read without the sticky lesson bar covering it. Unlike
 * `visibleArea()` (which skips opacity-0 chrome while typing), this reserves
 * space for `.lesson-action-bar` even while it is temporarily stepped aside,
 * because the bar returns 300ms after the learner lets go of Send.
 */
export function visibleReadingArea(): Span {
  const area = visibleArea()
  const bar = document.querySelector<HTMLElement>(LESSON_BAR_SELECTOR)
  if (!bar) return area
  const style = getComputedStyle(bar)
  if (style.display === 'none' || style.visibility === 'hidden') return area
  if (style.position !== 'fixed' && style.position !== 'sticky') return area
  const rect = bar.getBoundingClientRect()
  if (rect.height > 0 && rect.top > area.top && rect.top < area.bottom) {
    return { top: area.top, bottom: rect.top }
  }
  return area
}

type ExtraTarget = HTMLElement | null | undefined
export type ExtraTargets = ExtraTarget | ReadonlyArray<ExtraTarget>

function pickExtraBottom(anchorTop: number, anchorBottom: number, room: number, extra?: ExtraTargets): number | null {
  const candidates = Array.isArray(extra) ? extra : extra ? [extra] : []
  for (const candidate of candidates) {
    if (!candidate?.isConnected) continue
    const candidateRect = candidate.getBoundingClientRect()
    if (candidateRect.height > 0 && candidateRect.bottom > anchorBottom && candidateRect.bottom - anchorTop <= room) {
      return candidateRect.bottom
    }
  }
  return null
}

/**
 * Scrolls `element` into the readable area above any sticky lesson bar so a
 * newly arrived helper reply isn't obscured when the bar returns. When `extra`
 * elements are given (in preference order, furthest first), also brings the
 * first one that fits together with `element` inside the reading area — such
 * as the reminder or composer action row, falling back to the box or label on
 * a long reply — while always letting `element` win when they don't fit
 * together. Never moves focus.
 */
export function revealElement(
  element: HTMLElement,
  behavior: ScrollBehavior,
  extra?: ExtraTargets,
) {
  const rect = element.getBoundingClientRect()
  if (!rect.height) return
  const area = visibleReadingArea()
  const room = area.bottom - area.top - REVEAL_GAP_PX * 2
  const extraBottom = pickExtraBottom(rect.top, rect.bottom, room, extra)
  const delta = revealDelta({ top: rect.top, bottom: rect.bottom }, area, extraBottom)
  if (delta) window.scrollBy({ top: delta, behavior })
}

/**
 * While `field` keeps focus, keeps `group` (the field with its counter and
 * notes) fully above the on-screen keyboard, and the furthest `extra` target
 * that fits with it (for example the reminder under Send, falling back to Send).
 * Runs once the keyboard has had time to open, again whenever the visual
 * viewport resizes, and again when the group grows (a cut-off note appearing
 * under the counter). The learner's own scrolling never triggers it. Stops on
 * blur; the caller also runs the returned stop when the field goes away
 * without a blur (unmount, disabled while sending).
 */
export function keepFieldAboveKeyboard(field: HTMLElement, group: HTMLElement, extra: ExtraTargets, behavior: ScrollBehavior) {
  const viewport = window.visualViewport
  let frame = 0
  let height = group.getBoundingClientRect().height
  const reveal = () => {
    if (document.activeElement !== field || !group.isConnected) return stop()
    const rect = group.getBoundingClientRect()
    const area = visibleArea()
    const room = area.bottom - area.top - REVEAL_GAP_PX * 2
    const extraBottom = pickExtraBottom(rect.top, rect.bottom, room, extra)
    const delta = revealDelta({ top: rect.top, bottom: rect.bottom }, area, extraBottom)
    if (delta) window.scrollBy({ top: delta, behavior })
  }
  const onResize = () => {
    cancelAnimationFrame(frame)
    frame = requestAnimationFrame(reveal)
  }
  // Only growth counts: the observer also reports the first size and shrinking.
  const growth = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(() => {
    const next = group.getBoundingClientRect().height
    const grew = next > height
    height = next
    if (grew) onResize()
  })
  const timer = window.setTimeout(reveal, REVEAL_DELAY_MS)
  function stop() {
    window.clearTimeout(timer)
    cancelAnimationFrame(frame)
    growth?.disconnect()
    viewport?.removeEventListener('resize', onResize)
    field.removeEventListener('blur', stop)
  }
  viewport?.addEventListener('resize', onResize)
  growth?.observe(group)
  field.addEventListener('blur', stop)
  return stop
}
