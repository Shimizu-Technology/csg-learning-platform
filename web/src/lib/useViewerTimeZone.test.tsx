// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { useViewerTimeZone } from './useViewerTimeZone'

const device = vi.hoisted(() => ({ zone: 'America/Chicago' }))
vi.mock('./schoolTime', () => ({ deviceTimeZone: () => device.zone }))

const account = { id: 12, time_zone: null, time_zone_source: null }
let container: HTMLDivElement
let root: Root
const save = vi.fn()
function Probe() {
  useViewerTimeZone(account, 'learner', save)
  return null
}
const foreground = () => document.dispatchEvent(new Event('visibilitychange'))

beforeEach(() => {
  vi.useFakeTimers()
  vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
  device.zone = 'America/Chicago'
  save.mockReset().mockResolvedValue(undefined)
  container = document.createElement('div')
  root = createRoot(container)
})
afterEach(() => {
  act(() => root.unmount())
  vi.restoreAllMocks()
  vi.useRealTimers()
})

it('debounces repeated foreground events', async () => {
  await act(async () => root.render(<Probe />))
  await act(async () => {
    await vi.advanceTimersByTimeAsync(200)
    foreground()
    await vi.advanceTimersByTimeAsync(399)
  })
  expect(save).not.toHaveBeenCalled()
  await act(async () => { await vi.advanceTimersByTimeAsync(1) })
  expect(save).toHaveBeenCalledTimes(1)
})

it.each([503, 422])('guards repeat HTTP %s failures per zone', async (status) => {
  save.mockRejectedValueOnce(Object.assign(new Error('Save failed'), { status }))
  await act(async () => root.render(<Probe />))
  await act(async () => { await vi.advanceTimersByTimeAsync(400) })
  await act(async () => { foreground(); await vi.advanceTimersByTimeAsync(400) })
  expect(save).toHaveBeenCalledTimes(1)

  await act(async () => {
    await vi.advanceTimersByTimeAsync(60_000)
    foreground()
    await vi.advanceTimersByTimeAsync(400)
  })
  expect(save).toHaveBeenCalledTimes(status === 422 ? 1 : 2)
  device.zone = 'America/Denver'
  await act(async () => { foreground(); await vi.advanceTimersByTimeAsync(400) })
  expect(save).toHaveBeenLastCalledWith(device.zone, 'auto', false, expect.anything())
})
