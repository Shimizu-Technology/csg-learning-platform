// @vitest-environment jsdom

import { afterEach, expect, it, vi } from 'vitest'
import { clampPlaybackRate, readPlaybackRate, rememberPlaybackRate } from './playbackRate'

const key = 'csg:playback-rate:v1:17'

afterEach(() => {
  vi.restoreAllMocks()
  localStorage.clear()
})

it.each(['3', '0', 'NaN', 'abc'])('falls back to normal speed for stored %s', (value) => {
  localStorage.setItem(key, value)
  expect(readPlaybackRate(17)).toBe(1)
})

it.each([NaN, Infinity, -Infinity])('clamps non-finite speed %s to normal speed', (rate) => {
  expect(clampPlaybackRate(rate)).toBe(1)
})

it('keeps playback usable if storage throws on read or write', () => {
  vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => { throw new Error('Storage denied') })
  vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => { throw new Error('Storage denied') })
  expect(readPlaybackRate(17)).toBe(1)
  expect(() => rememberPlaybackRate(17, 1.5)).not.toThrow()
})
