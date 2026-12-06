/*
 * jsdom has no layout, and its Range has no getClientRects or
 * getBoundingClientRect. The rich-text composer (TipTap/ProseMirror) calls
 * them when it measures or scrolls to the selection, sometimes from a timer
 * that fires after a test has finished, which surfaced as an unhandled
 * "getClientRects is not a function" error in full runs. Give every jsdom
 * test an empty layout instead. Tests that need real geometry still stub
 * their own.
 */
if (typeof Range !== 'undefined') {
  if (!Range.prototype.getClientRects) {
    Range.prototype.getClientRects = function getClientRects() {
      return [] as unknown as DOMRectList
    }
  }
  if (!Range.prototype.getBoundingClientRect) {
    Range.prototype.getBoundingClientRect = function getBoundingClientRect() {
      return { top: 0, left: 0, right: 0, bottom: 0, width: 0, height: 0, x: 0, y: 0, toJSON: () => ({}) } as DOMRect
    }
  }
}

// Shortcut keys pressed in one test are not still "held" in the next (heldKeys.ts): tests
// often dispatch keydown without keyup.
import { afterEach, beforeEach, vi } from 'vitest'
import { api } from '../lib/api'
import { resetHeldKeys } from '../lib/heldKeys'
import { installGradingQueueFromSubmissions } from './gradingQueueMock'
afterEach(() => resetHeldKeys())

// Tests describe grading work as the api.getSubmissions list; the paged queue endpoint
// (GET /grading_queue) is served from that list with the server's rules (gradingQueueMock.ts).
// AI grading suggestions default to school_switch_disabled so unrelated review tests do not
// issue unmocked fetches; AI grading tests spy on api.getAiGradingSuggestion explicitly.
beforeEach(() => {
  installGradingQueueFromSubmissions()
  if (typeof api.getAiGradingSuggestion === 'function') {
    vi.spyOn(api, 'getAiGradingSuggestion').mockResolvedValue({
      data: null,
      error: 'AI grading suggestion is not available for this submission',
      errorCode: 'school_switch_disabled',
      status: 403,
      errorKind: 'forbidden',
    })
  }
})

// A grading draft kept in localStorage by one test must not restore into the next (gradingDrafts.ts).
import { clearViewerGradingDrafts, resetGradingDraftViewerForTests } from '../lib/gradingDrafts'
afterEach(() => {
  clearViewerGradingDrafts(null)
  resetGradingDraftViewerForTests()
})

// jsdom models the open attribute without the browser's dialog methods.
if (typeof HTMLDialogElement !== 'undefined' && !HTMLDialogElement.prototype.showModal) {
  HTMLDialogElement.prototype.showModal = function showModal() { this.open = true }
  HTMLDialogElement.prototype.close = function close() { this.open = false }
}

// Use a fixed device zone for signed-in screens while honoring explicit formatter zones.
Intl.DateTimeFormat = new Proxy(Intl.DateTimeFormat, {
  construct(target, args, newTarget) {
    return Reflect.construct(target, args.length ? args : [undefined, { timeZone: 'Pacific/Guam' }], newTarget)
  },
})
