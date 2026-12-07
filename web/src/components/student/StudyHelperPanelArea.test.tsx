// @vitest-environment jsdom
import { act, type ReactNode } from 'react'
import { createRoot } from 'react-dom/client'
import { expect, it, vi } from 'vitest'
import { StudyHelperPanelArea } from './StudyHelperPanelArea'

const getPanel = vi.hoisted(() => vi.fn().mockResolvedValue({ data: null, error: null, status: 200 }))
vi.mock('../../lib/api', () => ({ api: { getStudyHelperPanel: getPanel } }))

const withStuck = { id: 7, body: 'Sum the list.\n\n<details><summary>Stuck? One way to write it</summary>Start from zero.</details>\n\n## If you get stuck\n\n1. Rewatch the loop part of the video.' }
const pointer = 'Try the If you get stuck section in this exercise.'
const unavailable = "The hint helper isn't available for this exercise."

async function render(node: ReactNode) {
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  await act(async () => root.render(node))
  return {
    host,
    rerender: async (next: ReactNode) => { await act(async () => root.render(next)) },
    close: async () => { await act(async () => root.unmount()); host.remove() },
  }
}

async function unavailableText(body: string) {
  const view = await render(<StudyHelperPanelArea block={{ id: 8, body, study_helper_panel: 'unavailable' }} savedData={false} helpAt="top" />)
  expect(view.host.querySelector('[data-study-helper-panel="unavailable"]')).not.toBeNull()
  const text = view.host.textContent
  await view.close()
  return text
}

it('points to the exercise’s own If you get stuck section, as course pages write it', async () => {
  for (const body of [
    withStuck.body,
    'Run it.\n\n**If you get stuck:** Save your smallest code sample and the exact error.',
    'Run it.\n\n### Common errors and if you get stuck\n\n| What you see | What it means |',
    '<p>Run it.</p><h3>If you get stuck</h3><ol><li>Read the error out loud.</li></ol>',
  ]) {
    expect(await unavailableText(body)).toBe(unavailable + pointer)
  }
})

it('shows only the unavailable note when the exercise has no If you get stuck section', async () => {
  for (const body of [
    'Sum the list.',
    '',
    // Collapsed boxes that aren't an If you get stuck section.
    'Sum the list.\n\n<details><summary>Warm-up</summary>What does range(3) print?</details>',
    'Sum the list.\n\n<details><summary>More practice (optional)</summary>Sum only the even numbers.</details>',
    'Sum the list.\n\n<details><summary>Stuck? One way to write it</summary>Start from zero.</details>',
    // A passing mention, like the AI stage line, isn't a section.
    'AI: tutor only for this course; use the prompt in If you get stuck.\n\nSum the list.',
  ]) {
    expect(await unavailableText(body)).toBe(unavailable)
  }
})

it('shows the panel area only when the server says the block is available', async () => {
  const view = await render(<StudyHelperPanelArea block={{ ...withStuck, study_helper_panel: 'available' }} cohortId={3} savedData={false} helpAt="top" />)
  const panel = view.host.querySelector('[data-study-helper-panel="available"]')
  expect(panel?.getAttribute('aria-labelledby')).toBe('hint-helper-7')
  expect(view.host.querySelector('#hint-helper-7')?.textContent).toBe('Hint helper')
  expect(getPanel).toHaveBeenCalledWith(3, 7)
  await view.close()
})

it('switches to the unavailable note when the server closes the helper after the page loaded', async () => {
  getPanel.mockResolvedValueOnce({ data: null, error: 'unavailable', status: 403 })
  const view = await render(<StudyHelperPanelArea block={{ ...withStuck, study_helper_panel: 'available' }} cohortId={3} savedData={false} helpAt="top" />)
  expect(view.host.querySelector('[data-study-helper-panel="unavailable"]')).not.toBeNull()
  expect(view.host.textContent).toBe(unavailable + pointer)
  await view.close()
})

it('a lesson refresh that drops the helper hides the area, even after the panel closed itself', async () => {
  getPanel.mockResolvedValueOnce({ data: null, error: 'unavailable', status: 403 })
  const view = await render(<StudyHelperPanelArea block={{ ...withStuck, study_helper_panel: 'available' }} cohortId={3} savedData={false} helpAt="top" />)
  expect(view.host.querySelector('[data-study-helper-panel="unavailable"]')).not.toBeNull()
  await view.rerender(<StudyHelperPanelArea block={{ ...withStuck }} cohortId={3} savedData={false} helpAt="top" />)
  expect(view.host.innerHTML).toBe('')
  await view.close()
})

it('shows nothing when the helper is off for the cohort, or for a saved copy of the lesson', async () => {
  for (const [block, savedData] of [
    [{ ...withStuck }, false],
    [{ ...withStuck, study_helper_panel: 'available' as const }, true],
    [{ ...withStuck, study_helper_panel: 'unavailable' as const }, true],
  ] as const) {
    const view = await render(<StudyHelperPanelArea block={block} savedData={savedData} helpAt="top" />)
    expect(view.host.innerHTML).toBe('')
    await view.close()
  }
})

const signedIn = "Your code from Hafa Code wasn't attached because you signed in. Go back to Hafa Code and tap Get a hint again, or paste it below."

it('says under the heading why Hafa Code’s code is missing after sign-in', async () => {
  const view = await render(<StudyHelperPanelArea block={{ ...withStuck, study_helper_panel: 'available' }} cohortId={3} savedData={false} helpAt="top" arrival={{ kind: 'signin' }} />)
  const note = view.host.querySelector('[data-hint-arrival="signin"]')
  expect(note?.textContent).toBe(signedIn)
  expect(view.host.querySelector('#hint-helper-7')?.nextElementSibling).toBe(note)
  await view.close()
})

it('says the helper isn’t available on a Get a hint arrival to a block with no helper state', async () => {
  expect(await render(<StudyHelperPanelArea block={{ ...withStuck }} cohortId={3} savedData={false} helpAt="top" />).then(async (view) => { const html = view.host.innerHTML; await view.close(); return html })).toBe('')
  const view = await render(<StudyHelperPanelArea block={{ ...withStuck }} cohortId={3} savedData={false} helpAt="top" arrival={{ kind: 'unavailable' }} />)
  expect(view.host.textContent).toBe(unavailable + pointer)
  await view.close()
})

it('drops the arrival when the server closes the helper, so attached code is never sent', async () => {
  getPanel.mockResolvedValueOnce({ data: null, error: 'unavailable', status: 403 })
  const closed = vi.fn()
  const view = await render(<StudyHelperPanelArea block={{ ...withStuck, study_helper_panel: 'available' }} cohortId={3} savedData={false} helpAt="top" arrival={{ kind: 'attached', payload: 'z.CANARY' }} onArrivalClosed={closed} />)
  expect(closed).toHaveBeenCalled()
  expect(view.host.textContent).toBe(unavailable + pointer)
  await view.close()
})
