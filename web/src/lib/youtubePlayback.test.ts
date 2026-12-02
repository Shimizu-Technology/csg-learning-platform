// @vitest-environment jsdom
import { afterEach, expect, it, vi } from 'vitest'
import { rememberPlaybackRate } from './playbackRate'
import { connectYouTubePlayback } from './youtubePlayback'

afterEach(() => {
  document.body.innerHTML = ''
  localStorage.clear()
})

it('moves an open YouTube player to the viewer’s new speed from another player', () => {
  const iframe = document.createElement('iframe')
  iframe.src = 'https://www.youtube.com/embed/synthetic?enablejsapi=1'
  document.body.append(iframe)
  const post = vi.spyOn(iframe.contentWindow!, 'postMessage').mockImplementation(() => {})
  const stop = connectYouTubePlayback(iframe, 7, 17)
  const deliver = (data: object) => window.dispatchEvent(new MessageEvent('message', {
    origin: 'https://www.youtube.com', source: iframe.contentWindow, data: JSON.stringify(data),
  }))
  const rates = () => post.mock.calls.map(([message]) => JSON.parse(String(message)))
    .filter((message) => message.func === 'setPlaybackRate').map((message) => message.args[0])

  deliver({ event: 'initialDelivery', info: { playbackRate: 1, availablePlaybackRates: [0.25, 0.5, 1, 1.25, 1.5, 2] } })
  expect(rates()).toEqual([])
  rememberPlaybackRate(17, 1.75)
  expect(rates()).toEqual([1.5])
  deliver({ event: 'onPlaybackRateChange', info: 1.5 })
  // Its own confirmation isn't saved back over the viewer's 1.75 choice.
  expect(localStorage.getItem('csg:playback-rate:v1:17')).toBe('1.75')
  rememberPlaybackRate(18, 2)
  rememberPlaybackRate(17, 1.5)
  expect(rates()).toEqual([1.5])
  stop()
  rememberPlaybackRate(17, 2)
  expect(rates()).toEqual([1.5])
})

it('sends a quick change back before YouTube confirms the first one', () => {
  const iframe = document.createElement('iframe')
  iframe.src = 'https://www.youtube.com/embed/synthetic?enablejsapi=1'
  document.body.append(iframe)
  const post = vi.spyOn(iframe.contentWindow!, 'postMessage').mockImplementation(() => {})
  const stop = connectYouTubePlayback(iframe, 7, 17)
  window.dispatchEvent(new MessageEvent('message', {
    origin: 'https://www.youtube.com', source: iframe.contentWindow,
    data: JSON.stringify({ event: 'initialDelivery', info: { playbackRate: 1, availablePlaybackRates: [0.5, 1, 1.5, 2] } }),
  }))
  rememberPlaybackRate(17, 1.5)
  rememberPlaybackRate(17, 1)
  const rates = post.mock.calls.map(([message]) => JSON.parse(String(message)))
    .filter((message) => message.func === 'setPlaybackRate').map((message) => message.args[0])
  expect(rates).toEqual([1.5, 1])
  stop()
})
