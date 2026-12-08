// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { MemoryRouter, Routes, Route } from 'react-router-dom'
import { expect, it, vi } from 'vitest'
const auth = vi.hoisted(() => ({ isSignedIn: true, isLoading: false }))
vi.mock('./contexts/AuthContext', () => ({ useAuthContext: () => auth }))
vi.mock('./pages/Home', () => ({ HomePage: () => <p>Marketing landing</p> }))
import { HintHandoffFallback, HomeRoute } from './App'
import { HINT_HANDOFF_GLOBAL, handoffMemory, takeHintHandoff } from './lib/hintHandoff'
it('takes a signed-in root visit to Today', async () => {
  const node = document.createElement('div')
  const root = createRoot(node)
  await act(async () => root.render(<MemoryRouter initialEntries={['/']}><Routes><Route path="/" element={<HomeRoute />} /><Route path="/dashboard" element={<p>Today destination</p>} /></Routes></MemoryRouter>))
  expect(node.textContent).toContain('Today destination')
  await act(async () => root.unmount())
})

it.each([true, false])('renders marketing immediately with loading=%s for a signed-out visitor', async (isLoading) => {
  auth.isSignedIn = false
  auth.isLoading = isLoading
  const node = document.createElement('div')
  const root = createRoot(node)
  await act(async () => root.render(<MemoryRouter><HomeRoute /></MemoryRouter>))
  expect(node.textContent).toContain('Marketing landing')
  await act(async () => root.unmount())
})

it.each(['/hint-handoff', '/HINT-HANDOFF/'])('takes %s to Today and keeps nothing when the head script did not run', async (path) => {
  ;(window as unknown as Record<string, unknown>)[HINT_HANDOFF_GLOBAL] = { lesson: '42', block: '8', payload: 'z.CANARY7f3a', loadedAt: Date.now() }
  takeHintHandoff()
  const node = document.createElement('div')
  const root = createRoot(node)
  await act(async () => root.render(<MemoryRouter initialEntries={[`${path}?lesson=42&block=8#handoff=z.CANARY7f3a`]}><Routes><Route path="/hint-handoff" element={<HintHandoffFallback />} /><Route path="/dashboard" element={<p>Today destination</p>} /></Routes></MemoryRouter>))
  expect(node.textContent).toContain('Today destination')
  expect(handoffMemory.holding()).toBe(false)
  await act(async () => root.unmount())
})
