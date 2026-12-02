// @vitest-environment jsdom

import { afterEach, expect, it, vi } from 'vitest'
import { clampPlaybackRate, readPlaybackRate, rememberPlaybackRate, subscribePlaybackRate } from './playbackRate'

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

it('tells only the same viewer about a new speed, from this tab or another', () => {
  const heard: number[] = []
  const stop = subscribePlaybackRate(17, (rate) => heard.push(rate))
  rememberPlaybackRate(17, 1.5)
  rememberPlaybackRate(18, 2)
  rememberPlaybackRate(17, 9)
  window.dispatchEvent(new StorageEvent('storage', { key, newValue: '1.25' }))
  window.dispatchEvent(new StorageEvent('storage', { key, newValue: null }))
  window.dispatchEvent(new StorageEvent('storage', { key: 'csg:playback-rate:v1:18', newValue: '0.75' }))
  expect(heard).toEqual([1.5, 1.25])
  stop()
  rememberPlaybackRate(17, 2)
  expect(heard).toEqual([1.5, 1.25])
  expect(subscribePlaybackRate(undefined, () => heard.push(0))).toBeTypeOf('function')
})

it('still updates players on the page when storage is blocked', () => {
  vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => { throw new Error('Storage denied') })
  const heard: number[] = []
  const stop = subscribePlaybackRate(17, (rate) => heard.push(rate))
  rememberPlaybackRate(17, 1.75)
  stop()
  expect(heard).toEqual([1.75])
})
