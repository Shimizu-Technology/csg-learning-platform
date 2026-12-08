// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { REVEAL_GAP_PX, revealDelta, visibleArea } from './revealAboveKeyboard'

describe('revealDelta', () => {
  const area = { top: 56, bottom: 380 }

  it('leaves a field that is already fully visible, Send included, where it is', () => {
    expect(revealDelta({ top: 100, bottom: 200 }, area, 300)).toBe(0)
  })

  it('scrolls a field under the keyboard line up until its bottom clears it', () => {
    expect(revealDelta({ top: 300, bottom: 420 }, area)).toBe(420 - (380 - REVEAL_GAP_PX))
  })

  it('brings Send along when the field and Send fit together', () => {
    expect(revealDelta({ top: 300, bottom: 420 }, area, 500)).toBe(500 - (380 - REVEAL_GAP_PX))
  })

  it('lets the field win when the field and Send do not fit together', () => {
    // 220px of field plus Send 140px below it: 360px, more than the 308px of room.
    expect(revealDelta({ top: 300, bottom: 520 }, area, 660)).toBe(520 - (380 - REVEAL_GAP_PX))
  })

  it('scrolls a field hidden under the header down into view', () => {
    expect(revealDelta({ top: 20, bottom: 140 }, area)).toBe(20 - (56 + REVEAL_GAP_PX))
  })

  it('keeps the top of a field taller than the visible area in view', () => {
    expect(revealDelta({ top: 300, bottom: 800 }, area)).toBe(300 - (56 + REVEAL_GAP_PX))
  })
})

describe('visibleArea', () => {
  const original = window.visualViewport
  afterEach(() => {
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: original })
    document.documentElement.style.removeProperty('--keyboard-inset')
    document.body.innerHTML = ''
  })

  function chrome(position: 'fixed' | 'sticky', top: number, bottom: number) {
    const element = document.createElement('div')
    element.className = 'hide-with-keyboard'
    element.style.position = position
    vi.spyOn(element, 'getBoundingClientRect').mockReturnValue({ top, bottom, height: bottom - top } as DOMRect)
    document.body.append(element)
    return element
  }

  it('uses the visual viewport and takes off the header and tab bar while they show', () => {
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: { offsetTop: 0, height: 508 } })
    chrome('sticky', 0, 56)
    chrome('fixed', 439, 508)
    expect(visibleArea()).toEqual({ top: 56, bottom: 439 })
  })

  it('ignores chrome the keyboard has hidden', () => {
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: { offsetTop: 120, height: 380 } })
    chrome('sticky', 0, 56).style.display = 'none'
    expect(visibleArea()).toEqual({ top: 120, bottom: 500 })
  })

  it('falls back to the window less the published keyboard inset', () => {
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: undefined })
    document.documentElement.style.setProperty('--keyboard-inset', '336px')
    expect(visibleArea()).toEqual({ top: 0, bottom: window.innerHeight - 336 })
  })
})
