// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { REVEAL_DELAY_MS, REVEAL_GAP_PX, keepFieldAboveKeyboard, revealDelta, revealElement, visibleArea, visibleReadingArea } from './revealAboveKeyboard'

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

  it('brings the composer action row, box or label clear of the sticky bar when they fit with the reply', () => {
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: { offsetTop: 0, height: 844 } })
    const scrollBy = vi.fn()
    window.scrollBy = scrollBy as unknown as typeof window.scrollBy
    const header = document.createElement('header')
    header.className = 'hide-with-keyboard'
    header.style.position = 'sticky'
    vi.spyOn(header, 'getBoundingClientRect').mockReturnValue({ top: 0, bottom: 56, height: 56 } as DOMRect)
    document.body.append(header)
    mountBar('sticky', 706, 768, '0')

    const reply = document.createElement('li')
    const label = document.createElement('label')
    const box = document.createElement('textarea')
    const actions = document.createElement('div')
    document.body.append(reply, label, box, actions)

    // Reply clears the bar on its own, while label, composer and action row sit under it: scrolls to clear the action row.
    const replyRect = vi.spyOn(reply, 'getBoundingClientRect').mockReturnValue({ top: 536, bottom: 698, height: 162 } as DOMRect)
    const labelRect = vi.spyOn(label, 'getBoundingClientRect').mockReturnValue({ top: 713, bottom: 732, height: 19 } as DOMRect)
    const boxRect = vi.spyOn(box, 'getBoundingClientRect').mockReturnValue({ top: 742, bottom: 836, height: 94 } as DOMRect)
    const actionsRect = vi.spyOn(actions, 'getBoundingClientRect').mockReturnValue({ top: 868, bottom: 912, height: 44 } as DOMRect)
    revealElement(reply, 'smooth', [actions, box, label])
    expect(scrollBy).toHaveBeenCalledWith({ top: 912 - (706 - REVEAL_GAP_PX), behavior: 'smooth' })

    // Tall reply + action row exceed the 634px reading room, but reply + box still fit: falls back to the box.
    scrollBy.mockClear()
    replyRect.mockReturnValue({ top: 200, bottom: 698, height: 498 } as DOMRect)
    labelRect.mockReturnValue({ top: 713, bottom: 732, height: 19 } as DOMRect)
    boxRect.mockReturnValue({ top: 742, bottom: 834, height: 92 } as DOMRect)
    actionsRect.mockReturnValue({ top: 866, bottom: 910, height: 44 } as DOMRect)
    revealElement(reply, 'auto', [actions, box, label])
    expect(scrollBy).toHaveBeenCalledWith({ top: 834 - (706 - REVEAL_GAP_PX), behavior: 'auto' })

    // Longer reply + box exceed the 634px reading room, but reply + label still fit: falls back to the label.
    scrollBy.mockClear()
    replyRect.mockReturnValue({ top: 150, bottom: 703, height: 553 } as DOMRect)
    labelRect.mockReturnValue({ top: 715, bottom: 735, height: 20 } as DOMRect)
    boxRect.mockReturnValue({ top: 743, bottom: 831, height: 88 } as DOMRect)
    actionsRect.mockReturnValue({ top: 863, bottom: 907, height: 44 } as DOMRect)
    revealElement(reply, 'auto', [actions, box, label])
    expect(scrollBy).toHaveBeenCalledWith({ top: 735 - (706 - REVEAL_GAP_PX), behavior: 'auto' })

    // Very tall reply that fills the reading room on its own: reply wins and keeps its top in view.
    scrollBy.mockClear()
    replyRect.mockReturnValue({ top: 120, bottom: 780, height: 660 } as DOMRect)
    labelRect.mockReturnValue({ top: 792, bottom: 812, height: 20 } as DOMRect)
    boxRect.mockReturnValue({ top: 820, bottom: 908, height: 88 } as DOMRect)
    actionsRect.mockReturnValue({ top: 940, bottom: 984, height: 44 } as DOMRect)
    revealElement(reply, 'auto', [actions, box, label])
    expect(scrollBy).toHaveBeenCalledWith({ top: 120 - (56 + REVEAL_GAP_PX), behavior: 'auto' })
  })
})

describe('keepFieldAboveKeyboard', () => {
  const originalViewport = window.visualViewport
  const originalScrollBy = window.scrollBy
  afterEach(() => {
    vi.useRealTimers()
    Object.defineProperty(window, 'visualViewport', { configurable: true, value: originalViewport })
    window.scrollBy = originalScrollBy
    document.body.innerHTML = ''
  })

  it('brings the furthest extra target that fits with the field above the keyboard, falling back to Send', () => {
    vi.useFakeTimers()
    const scrollBy = vi.fn()
    window.scrollBy = scrollBy as unknown as typeof window.scrollBy
    Object.defineProperty(window, 'visualViewport', {
      configurable: true,
      value: { offsetTop: 0, height: 420, addEventListener: vi.fn(), removeEventListener: vi.fn() },
    })

    const group = document.createElement('div')
    const field = document.createElement('textarea')
    const send = document.createElement('button')
    const reminder = document.createElement('p')
    group.append(field)
    document.body.append(group, send, reminder)
    field.focus()

    // Field (110px) + Send + 3-line reminder (total 224px) fit inside 404px room: clears the reminder.
    const groupRect = vi.spyOn(group, 'getBoundingClientRect').mockReturnValue({ top: 320, bottom: 430, height: 110 } as DOMRect)
    const sendRect = vi.spyOn(send, 'getBoundingClientRect').mockReturnValue({ top: 442, bottom: 486, height: 44 } as DOMRect)
    const reminderRect = vi.spyOn(reminder, 'getBoundingClientRect').mockReturnValue({ top: 494, bottom: 544, height: 50 } as DOMRect)

    let stop = keepFieldAboveKeyboard(field, group, [reminder, send], 'smooth')
    vi.advanceTimersByTime(REVEAL_DELAY_MS)
    expect(scrollBy).toHaveBeenCalledWith({ top: 544 - (420 - REVEAL_GAP_PX), behavior: 'smooth' })
    stop()

    // Taller field (300px): field + reminder (430px) exceed 404px room, but field + Send (360px) fit: falls back to Send.
    scrollBy.mockClear()
    groupRect.mockReturnValue({ top: 180, bottom: 480, height: 300 } as DOMRect)
    sendRect.mockReturnValue({ top: 496, bottom: 540, height: 44 } as DOMRect)
    reminderRect.mockReturnValue({ top: 548, bottom: 610, height: 62 } as DOMRect)

    stop = keepFieldAboveKeyboard(field, group, [reminder, send], 'auto')
    vi.advanceTimersByTime(REVEAL_DELAY_MS)
    expect(scrollBy).toHaveBeenCalledWith({ top: 540 - (420 - REVEAL_GAP_PX), behavior: 'auto' })
    stop()
  })
})
