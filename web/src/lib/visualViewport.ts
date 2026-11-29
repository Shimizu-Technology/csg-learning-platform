import { useEffect } from 'react'

/** A visual viewport shorter than the layout viewport by more than this is treated as an on-screen keyboard. */
export const KEYBOARD_THRESHOLD_PX = 120

/** Scale must stay within this distance of 1 so pinch-zoom is never mistaken for an on-screen keyboard. */
export const VIEWPORT_SCALE_TOLERANCE = 0.01

const NON_TEXT_INPUT_TYPES = new Set(['button', 'submit', 'reset', 'image', 'checkbox', 'radio', 'hidden', 'file'])

export interface ViewportMetrics {
  /** Visible height in CSS px. */
  height: number
  /** How far the visible area is panned down inside the layout viewport. */
  top: number
  /** Space taken by the on-screen keyboard (0 when closed). */
  keyboardInset: number
  keyboardOpen: boolean
}

interface VisualViewportLike {
  height: number
  offsetTop: number
  scale?: number
}

export interface MeasureViewportOptions {
  /** Whether an editable control currently holds focus. Defaults to true when omitted for direct geometry checks. */
  editableFocused?: boolean
}

/** True when `element` is a text-entry control or editor that can summon an on-screen keyboard. */
export function isEditableElement(element: Element | null): boolean {
  if (!element || !(element instanceof HTMLElement)) return false
  if (element.hasAttribute('disabled') || element.getAttribute('aria-disabled') === 'true') return false
  const tag = element.tagName
  if (tag === 'TEXTAREA' || tag === 'SELECT') return true
  if (tag === 'INPUT') {
    const type = (element.getAttribute('type') || 'text').toLowerCase()
    return !NON_TEXT_INPUT_TYPES.has(type)
  }
  if (tag === 'BUTTON' || tag === 'A') return false
  const editableAncestor = element.closest('[contenteditable]')
  if (editableAncestor) {
    const value = editableAncestor.getAttribute('contenteditable')?.toLowerCase()
    return value === '' || value === 'true' || value === 'plaintext-only'
  }
  if (element.isContentEditable) return true
  if (element.getAttribute('role') === 'textbox') return true
  return Boolean(element.closest('.monaco-editor, .md-editor-surface'))
}

/**
 * Reads the keyboard inset when the layout viewport keeps its height and the
 * visual viewport shrinks (iOS Safari and modern Android Chrome). Pinch-zoom
 * shrinks the visual viewport too, so the keyboard only counts as open when an
 * editable element has focus, `scale` is ~1, and the height gap exceeds the threshold.
 */
export function measureViewport(
  layoutHeight: number,
  viewport: VisualViewportLike,
  options: MeasureViewportOptions = {},
): ViewportMetrics {
  const height = Math.max(0, Math.round(viewport.height))
  const top = Math.max(0, Math.round(viewport.offsetTop))
  const inset = Math.max(0, Math.round(layoutHeight - viewport.height - viewport.offsetTop))
  const scale = typeof viewport.scale === 'number' && Number.isFinite(viewport.scale) ? viewport.scale : 1
  const unzoomed = Math.abs(scale - 1) <= VIEWPORT_SCALE_TOLERANCE
  const editableFocused = options.editableFocused ?? true
  const keyboardOpen = editableFocused && unzoomed && inset > KEYBOARD_THRESHOLD_PX
  return { height, top, keyboardInset: keyboardOpen ? inset : 0, keyboardOpen }
}

const PROPERTIES = ['--visual-viewport-height', '--visual-viewport-top', '--keyboard-inset'] as const

/**
 * Keeps composers and sticky action bars above the on-screen keyboard. Both iOS
 * Safari and modern Android Chrome (default `interactive-widget=resizes-visual`)
 * shrink the visual viewport rather than the layout viewport when the keyboard
 * opens. While an editable control is focused at ~1× scale and the height gap
 * exceeds `KEYBOARD_THRESHOLD_PX`, this publishes the visible height and offset
 * as CSS variables and sets `data-keyboard="open"` on <html>, so CSS can pin
 * the shell or sticky bar to the visible area and hide the bottom navigation.
 */
export function useKeyboardAwareViewport(enabled: boolean) {
  useEffect(() => {
    if (!enabled || typeof window === 'undefined') return
    const viewport = window.visualViewport
    if (!viewport) return
    const root = document.documentElement
    let frame = 0

    const apply = () => {
      const metrics = measureViewport(window.innerHeight, viewport, {
        editableFocused: isEditableElement(document.activeElement),
      })
      if (metrics.keyboardOpen) {
        root.style.setProperty('--visual-viewport-height', `${metrics.height}px`)
        root.style.setProperty('--visual-viewport-top', `${metrics.top}px`)
        root.style.setProperty('--keyboard-inset', `${metrics.keyboardInset}px`)
        root.dataset.keyboard = 'open'
      } else {
        PROPERTIES.forEach((property) => root.style.removeProperty(property))
        delete root.dataset.keyboard
      }
    }
    const schedule = () => {
      cancelAnimationFrame(frame)
      frame = requestAnimationFrame(apply)
    }

    apply()
    viewport.addEventListener('resize', schedule)
    viewport.addEventListener('scroll', schedule)
    document.addEventListener('focusin', schedule)
    document.addEventListener('focusout', schedule)
    return () => {
      cancelAnimationFrame(frame)
      viewport.removeEventListener('resize', schedule)
      viewport.removeEventListener('scroll', schedule)
      document.removeEventListener('focusin', schedule)
      document.removeEventListener('focusout', schedule)
      PROPERTIES.forEach((property) => root.style.removeProperty(property))
      delete root.dataset.keyboard
    }
  }, [enabled])
}
