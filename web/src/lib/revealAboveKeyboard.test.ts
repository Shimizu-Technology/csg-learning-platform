// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { REVEAL_GAP_PX, revealDelta, revealElement, visibleArea, visibleReadingArea } from './revealAboveKeyboard'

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

describe('visibleReadingArea and revealElement', () => {
  const originalViewport = window.visualViewport
  const originalScrollBy = window.scrollBy
  afterEach(() => {
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: originalViewport })
    window.scrollBy = originalScrollBy
    document.body.innerHTML = ''
  })

  function mountBar(position: string, top: number, bottom: number, opacity = '1', display = 'flex') {
    const nav = document.createElement('nav')
    nav.className = 'lesson-action-bar hide-with-keyboard'
    nav.style.position = position
    nav.style.opacity = opacity
    nav.style.display = display
    vi.spyOn(nav, 'getBoundingClientRect').mockReturnValue({ top, bottom, height: bottom - top } as DOMRect)
    document.body.append(nav)
    return nav
  }

  it('reserves space above a sticky lesson action bar, even while stepped aside at opacity 0', () => {
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: { offsetTop: 0, height: 844 } })
    const header = document.createElement('header')
    header.className = 'hide-with-keyboard'
    header.style.position = 'sticky'
    vi.spyOn(header, 'getBoundingClientRect').mockReturnValue({ top: 0, bottom: 56, height: 56 } as DOMRect)
    const tabs = document.createElement('nav')
    tabs.className = 'hide-with-keyboard'
    tabs.style.position = 'fixed'
    vi.spyOn(tabs, 'getBoundingClientRect').mockReturnValue({ top: 776, bottom: 844, height: 68 } as DOMRect)
    document.body.append(header, tabs)
    // Sticky lesson bar floats 8px above the bottom tab bar and is stepped aside right after Send.
    mountBar('sticky', 706, 768, '0')

    expect(visibleReadingArea()).toEqual({ top: 56, bottom: 706 })
  })

  it('ignores a static desktop lesson bar or one hidden with the keyboard', () => {
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: { offsetTop: 0, height: 800 } })
    const bar = mountBar('static', 600, 663, '1')
    expect(visibleReadingArea()).toEqual({ top: 0, bottom: 800 })
    bar.style.position = 'sticky'
    bar.style.display = 'none'
    expect(visibleReadingArea()).toEqual({ top: 0, bottom: 800 })
  })

  it('scrolls an overlapped reply clear of the sticky lesson bar without moving focus', () => {
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: { offsetTop: 0, height: 844 } })
    const scrollBy = vi.fn()
    window.scrollBy = scrollBy as unknown as typeof window.scrollBy
    mountBar('sticky', 706, 768, '0')
    const reply = document.createElement('li')
    vi.spyOn(reply, 'getBoundingClientRect').mockReturnValue({ top: 565, bottom: 727, height: 162 } as DOMRect)
    const focusBefore = document.activeElement
    document.body.append(reply)

    revealElement(reply, 'smooth')
    expect(scrollBy).toHaveBeenCalledWith({ top: 727 - (706 - REVEAL_GAP_PX), behavior: 'smooth' })
    expect(document.activeElement).toBe(focusBefore)

    // Already clear of the bar: does not scroll.
    scrollBy.mockClear()
    vi.spyOn(reply, 'getBoundingClientRect').mockReturnValue({ top: 400, bottom: 690, height: 290 } as DOMRect)
    revealElement(reply, 'smooth')
    expect(scrollBy).not.toHaveBeenCalled()
  })
})
