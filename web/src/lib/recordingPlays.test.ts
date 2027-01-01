import { afterEach, expect, it, vi } from 'vitest'
import { recordingPlays } from './recordingPlays'

afterEach(() => { vi.restoreAllMocks() })

function player() {
  const report = vi.fn()
  let wall = 0
  vi.spyOn(performance, 'now').mockImplementation(() => wall * 1000)
  const plays = recordingPlays(report)
  function tick(time: number, playing = true) {
    wall++
    plays.sample(time, playing)
  }
  return { plays, report, tick }
}

it('excludes stalls, jumps and paused time, and counts a replay with a new ID', () => {
  const { plays, report, tick } = player()
  tick(0)
  tick(1)
  tick(2, false)
  tick(2, false)
  tick(2)
  tick(2)
  plays.seek()
  tick(70)
  tick(71)
  tick(72)
  expect(report).not.toHaveBeenCalled()
  tick(73)
  tick(74)
  tick(75)
  expect(report).toHaveBeenCalledTimes(1)
  plays.end(75)
  for (let i = 0; i <= 5; i++) tick(i)
  expect(report).toHaveBeenCalledTimes(2)
  expect(report.mock.calls[0][0]).not.toEqual(report.mock.calls[1][0])
})

it('only counts a short clip played from the beginning', () => {
  const { plays, report, tick } = player()
  tick(2)
  tick(3, false)
  plays.end(3)
  expect(report).not.toHaveBeenCalled()
  tick(0)
  tick(1)
  tick(2)
  tick(3, false)
  plays.end(3)
  expect(report).toHaveBeenCalledTimes(1)
})

it('allows a pause but no skipped footage in a four-second clip', () => {
  const { plays, report, tick } = player()
  tick(0)
  tick(1)
  tick(2, false)
  tick(2, false)
  tick(2)
  tick(3)
  expect(report).not.toHaveBeenCalled()
  tick(4, false)
  plays.end(4)
  expect(report).toHaveBeenCalledTimes(1)

  tick(0)
  tick(1)
  plays.seek()
  tick(3)
  tick(4, false)
  plays.end(4)
  expect(report).toHaveBeenCalledTimes(1)
})

it('requires advancing YouTube player time', () => {
  const report = vi.fn()
  const plays = recordingPlays(report)
  let time = 0
  vi.spyOn(performance, 'now').mockImplementation(() => time * 1000)
  plays.youtube({ event: 'onStateChange', info: 1 })
  expect(report).not.toHaveBeenCalled()
  for (; time <= 6; time++) plays.youtube({ event: 'infoDelivery', info: { currentTime: time } })
  expect(report).toHaveBeenCalledTimes(1)
})
