// @vitest-environment jsdom
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { renderBrandTemplate } from '../../brand-build'
import { createBrand } from './brand'
import { HINT_HANDOFF_GLOBAL, HINT_HANDOFF_TTL_MS, handoffMemory, hintArrivalState, isHintHandoffPath, signInRedirectTarget, takeHintHandoff } from './hintHandoff'

// What a learner's code looks like in the fragment; it must never show up
// anywhere outside page memory.
const CANARY = 'CANARY7f3a'
const indexHtml = renderBrandTemplate(readFileSync(resolve(__dirname, '../../index.html'), 'utf8'), createBrand())
const headScripts = [...indexHtml.slice(0, indexHtml.indexOf('</head>')).matchAll(/<script>([\s\S]*?)<\/script>/g)].map((match) => match[1])
const reader = headScripts[0]

function arrive(path: string) {
  window.history.replaceState({ kept: true }, '', path)
  new Function(reader)()
  return window.location.pathname + window.location.search + window.location.hash
}

afterEach(() => {
  delete (window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL]
  handoffMemory.discard()
  vi.useRealTimers()
  window.history.replaceState(null, '', '/')
})

describe('index.html hand-off reader', () => {
  it('is the first script, ahead of every other script and the app bundle', () => {
    expect(reader).toContain('/^#handoff=/i')
    expect(indexHtml.indexOf('<script')).toBe(indexHtml.indexOf(`<script>${reader}`))
    expect(indexHtml.indexOf(reader)).toBeLessThan(indexHtml.indexOf('src="/src/main.tsx"'))
  })

  it.each(['/hint-handoff', '/hint-handoff/', '/HINT-HANDOFF', '/Hint-Handoff/'])('turns %s into the exercise address and holds the code in memory only', (path) => {
    const address = arrive(`${path}?lesson=42&block=8&cohort_id=2&extra=${CANARY}#handoff=z.${CANARY}`)
    expect(address).toBe('/lessons/42?cohort_id=2&hint=1#block-8')
    expect(window.location.href).not.toContain(CANARY)
    const held = (window as unknown as Record<string, { lesson: string; block: string; payload: string; loadedAt: number }>)[HINT_HANDOFF_GLOBAL]
    expect(held).toMatchObject({ lesson: '42', block: '8', payload: `z.${CANARY}` })
    // Take-once: the accessor is gone after the first read.
    expect((window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL]).toBeUndefined()
  })

  it('accepts #HANDOFF= in any case', () => {
    expect(arrive(`/hint-handoff?lesson=42&block=8#HANDOFF=${CANARY}`)).toBe('/lessons/42?hint=1#block-8')
    expect((window as unknown as Record<string, { payload: string }>)[HINT_HANDOFF_GLOBAL].payload).toBe(CANARY)
  })

  it('asks for a paste when there is no code, the fragment is empty, or the address is over 32,000 characters', () => {
    expect(arrive('/hint-handoff?lesson=42&block=8&cohort_id=2')).toBe('/lessons/42?cohort_id=2&hint=paste#block-8')
    expect(arrive('/hint-handoff?lesson=42&block=8#handoff=')).toBe('/lessons/42?hint=paste#block-8')
    expect(arrive(`/hint-handoff?lesson=42&block=8#handoff=${CANARY}${'a'.repeat(32_000)}`)).toBe('/lessons/42?hint=paste#block-8')
    expect(window.location.href).not.toContain(CANARY)
    expect((window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL]).toBeUndefined()
  })

  it.each([
    '/hint-handoff?block=8',
    '/hint-handoff?lesson=0&block=8',
    '/hint-handoff?lesson=42&block=8x',
    '/hint-handoff?lesson=42&block=8&cohort_id=',
    '/hint-handoff?lesson=42&block=8&cohort_id=-1',
    '/hint-handoff?lesson=1234567890123456789&block=8',
  ])('sends %s to Today without the code', (path) => {
    expect(arrive(`${path}#handoff=${CANARY}`)).toBe('/dashboard')
    expect((window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL]).toBeUndefined()
  })

  it.each(['/lessons/42', '/lessons/42?cohort_id=2', '/admin/lessons/42/edit', '/'])('clears a hand-off fragment on %s and keeps nothing', (path) => {
    for (const fragment of [`#handoff=${CANARY}`, `#HANDOFF=${CANARY}`]) {
      expect(arrive(`${path}${fragment}`)).toBe(path)
      expect(window.history.state).toEqual({ kept: true })
      expect((window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL]).toBeUndefined()
    }
  })

  it('leaves every other address alone', () => {
    for (const path of ['/lessons/42?cohort_id=2#block-8', '/messages/dm/6?message_id=42#message-42', '/hint-handoffs?lesson=42&block=8']) {
      expect(arrive(path)).toBe(path)
    }
    expect(arrive('/hint-handoffs?lesson=42&block=8#handoff=x')).toBe('/hint-handoffs?lesson=42&block=8')
  })

  it('falls back to Today if anything throws', () => {
    const replace = vi.spyOn(window.history, 'replaceState')
    window.history.replaceState(null, '', `/hint-handoff?lesson=42&block=8#handoff=${CANARY}`)
    replace.mockImplementationOnce(() => { throw new Error('blocked') })
    new Function(reader)()
    replace.mockRestore()
    expect(window.location.pathname).toBe('/dashboard')
    expect(window.location.href).not.toContain(CANARY)
  })
})

describe('handoffMemory', () => {
  function hold(lesson = '42', block = '8') {
    window.history.replaceState(null, '', `/hint-handoff?lesson=${lesson}&block=${block}#handoff=${CANARY}`)
    new Function(reader)()
    takeHintHandoff()
  }

  it('gives the code once, to the exercise it was sent to', () => {
    hold()
    expect(handoffMemory.take(42, 9, 5)).toBeNull()
    expect(handoffMemory.take(41, 8, 5)).toBeNull()
    expect(handoffMemory.take(42, 8, 5)).toBe(CANARY)
    expect(handoffMemory.take(42, 8, 5)).toBeNull()
    expect(handoffMemory.holding()).toBe(false)
  })

  it("follows a cohort copy's ids", () => {
    hold()
    expect(handoffMemory.take(70, 90, 5, { lesson_id: 42, block_ids: { 8: 90 } })).toBe(CANARY)
  })

  it('is bound to the first learner who asks', () => {
    hold()
    expect(handoffMemory.take(42, 9, 5)).toBeNull()
    expect(handoffMemory.take(42, 8, 6)).toBeNull()
    expect(handoffMemory.holding()).toBe(false)
  })

  it('expires 2 minutes after the page loaded', () => {
    vi.useFakeTimers()
    hold()
    vi.advanceTimersByTime(HINT_HANDOFF_TTL_MS + 1)
    expect(handoffMemory.take(42, 8, 5)).toBeNull()
    expect(handoffMemory.holding()).toBe(false)
  })

  it('holds nothing when the reader kept nothing or the value is malformed', () => {
    takeHintHandoff()
    expect(handoffMemory.holding()).toBe(false)
    ;(window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL] = { lesson: '42', block: '<b>', payload: CANARY, loadedAt: Date.now() }
    takeHintHandoff()
    expect(handoffMemory.holding()).toBe(false)
    expect((window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL]).toBeUndefined()
  })

  it('holds nothing when the load time is not a real time', () => {
    for (const loadedAt of [Number.NaN, Number.POSITIVE_INFINITY]) {
      ;(window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL] = { lesson: '42', block: '8', payload: CANARY, loadedAt }
      takeHintHandoff()
      expect(handoffMemory.holding()).toBe(false)
    }
  })
})

describe('signInRedirectTarget', () => {
  it('drops the code and says the learner signed in', () => {
    window.history.replaceState(null, '', `/hint-handoff?lesson=42&block=8&cohort_id=2#handoff=${CANARY}`)
    new Function(reader)()
    takeHintHandoff()
    expect(signInRedirectTarget(window.location)).toBe('/lessons/42?cohort_id=2&hint=signin#block-8')
    expect(handoffMemory.holding()).toBe(false)
    expect(signInRedirectTarget({ pathname: '/lessons/42', search: '?hint=paste', hash: '#block-8' })).toBe('/lessons/42?hint=signin#block-8')
  })

  it('leaves out anything that names a hand-off, even if the reader missed it', () => {
    expect(signInRedirectTarget({ pathname: '/lessons/42', search: '?cohort_id=2&hint=1', hash: `#HANDOFF=${CANARY}` })).toBe('/lessons/42?cohort_id=2&hint=signin')
    expect(signInRedirectTarget({ pathname: '/lessons/42', search: `?x=handoff%3D${CANARY}&Handoff=${CANARY}`, hash: `#a&handoff=${CANARY}` })).toBe('/lessons/42')
    expect(signInRedirectTarget({ pathname: `/handoff=${CANARY}`, search: '', hash: '' })).toBe('/dashboard')
  })

  it('keeps every other destination as it was', () => {
    expect(signInRedirectTarget({ pathname: '/messages/dm/6', search: '?message_id=42', hash: '#message-42' })).toBe('/messages/dm/6?message_id=42#message-42')
    expect(signInRedirectTarget({ pathname: '/lessons/42', search: '', hash: '#redo' })).toBe('/lessons/42#redo')
  })
})

it('matches the hand-off path and marker the same way everywhere', () => {
  expect(['/hint-handoff', '/hint-handoff/', '/HINT-HANDOFF'].every(isHintHandoffPath)).toBe(true)
  expect(['/hint-handoffs', '/lessons/hint-handoff', '/hint-handoff//'].some(isHintHandoffPath)).toBe(false)
  expect(hintArrivalState('?cohort_id=2&hint=1')).toBe('1')
  expect(hintArrivalState('?hint=signin')).toBe('signin')
  expect(hintArrivalState('?hint=other')).toBeNull()
})
