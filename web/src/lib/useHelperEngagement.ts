import { useEffect, useState, type RefObject } from 'react'
import { isEditableElement } from './visualViewport'

export const HELPER_FORM_SELECTOR = '[data-study-helper-form]'
export const LESSON_BAR_SELECTOR = '.lesson-action-bar'
export const PHONE_LAYOUT_QUERY = '(max-width: 1023.98px)'
/** How long the lesson bar stays aside after the learner stops writing or lets go of the form. */
export const HELPER_RELEASE_MS = 300
/** How often an engaged helper re-checks focus, for focus lost without a focusout. */
const FOCUS_CHECK_MS = 1000

/**
 * True while a learner on a phone layout is writing to the hint helper inside
 * `root`, so the sticky lesson bar can step aside without covering the boxes or Send.
 *
 * - Engages when an editable control inside the helper form gets focus, or on
 *   a pointer press anywhere in the form. Mobile Safari blurs the textarea on a
 *   button press without focusing the button, so the press itself has to count.
 * - Releases `HELPER_RELEASE_MS` after the later of focus leaving the helper's
 *   fields and the pointer lifting. A pointer that is still down keeps it engaged.
 * - Focus inside the lesson bar releases at once, so keyboard users never tab
 *   onto a control they can't see.
 * - Disabling a focused field (while a message sends) can drop focus without a
 *   focusout, so an engaged helper re-checks focus every second.
 *
 * The release delay is a timer that keeps a press from landing on the bar as it
 * returns, not motion, so reduced-motion settings don't change it.
 */
export function useHelperEngagement(root: RefObject<HTMLElement | null>): boolean {
  const [engaged, setEngaged] = useState(false)

  useEffect(() => {
    if (typeof window === 'undefined' || !window.matchMedia) return
    const phone = window.matchMedia(PHONE_LAYOUT_QUERY)
    let pointerDown = false
    let release = 0
    let check = 0

    const inHelper = (target: EventTarget | null): target is Element =>
      target instanceof Element && Boolean(root.current?.contains(target)) && target.closest(HELPER_FORM_SELECTOR) !== null
    const writing = () => inHelper(document.activeElement) && isEditableElement(document.activeElement)

    const stopTimers = () => {
      window.clearTimeout(release)
      window.clearInterval(check)
      release = 0
      check = 0
    }
    const end = () => {
      stopTimers()
      pointerDown = false
      setEngaged(false)
    }
    const scheduleRelease = () => {
      if (pointerDown) return
      window.clearTimeout(release)
      release = window.setTimeout(() => {
        release = 0
        if (!pointerDown && !writing()) end()
      }, HELPER_RELEASE_MS)
    }
    const engage = () => {
      if (!phone.matches) return
      window.clearTimeout(release)
      release = 0
      if (!check) check = window.setInterval(() => {
        if (!pointerDown && !release && !writing()) scheduleRelease()
      }, FOCUS_CHECK_MS)
      setEngaged(true)
    }

    const onFocusIn = (event: FocusEvent) => {
      const target = event.target
      if (target instanceof Element && root.current?.contains(target) && target.closest(LESSON_BAR_SELECTOR)) end()
      else if (inHelper(target) && isEditableElement(target)) engage()
    }
    const onFocusOut = (event: FocusEvent) => {
      if (check && inHelper(event.target)) scheduleRelease()
    }
    const onPointerDown = (event: Event) => {
      if (!inHelper(event.target)) return
      pointerDown = true
      engage()
    }
    const onPointerUp = () => {
      if (!pointerDown) return
      pointerDown = false
      if (check) scheduleRelease()
    }
    const onLayoutChange = () => {
      if (!phone.matches) end()
    }

    document.addEventListener('focusin', onFocusIn)
    document.addEventListener('focusout', onFocusOut)
    document.addEventListener('pointerdown', onPointerDown, true)
    window.addEventListener('pointerup', onPointerUp, true)
    window.addEventListener('pointercancel', onPointerUp, true)
    phone.addEventListener?.('change', onLayoutChange)
    return () => {
      stopTimers()
      document.removeEventListener('focusin', onFocusIn)
      document.removeEventListener('focusout', onFocusOut)
      document.removeEventListener('pointerdown', onPointerDown, true)
      window.removeEventListener('pointerup', onPointerUp, true)
      window.removeEventListener('pointercancel', onPointerUp, true)
      phone.removeEventListener?.('change', onLayoutChange)
    }
  }, [root])

  return engaged
}
