// @vitest-environment jsdom
import { act, type ReactNode } from 'react'
import { createRoot } from 'react-dom/client'
import { expect, it } from 'vitest'
import { StudyHelperPanelArea } from './StudyHelperPanelArea'

const withStuck = { id: 7, body: 'Sum the list.\n\n<details><summary>Stuck?</summary>Start from zero.</details>' }

async function render(node: ReactNode) {
  const host = document.createElement('div')
  document.body.append(host)
  const root = createRoot(host)
  await act(async () => root.render(node))
  return { host, close: async () => { await act(async () => root.unmount()); host.remove() } }
}

it('shows the unavailable note, pointing to the exercise’s own If you get stuck section when it has one', async () => {
  const view = await render(<StudyHelperPanelArea block={{ ...withStuck, study_helper_panel: 'unavailable' }} savedData={false} />)
  expect(view.host.textContent).toContain("The hint helper isn't available for this exercise.")
  expect(view.host.textContent).toContain('Try the If you get stuck section in this exercise.')
  expect(view.host.querySelector('[data-study-helper-panel="unavailable"]')).not.toBeNull()
  await view.close()

  const plain = await render(<StudyHelperPanelArea block={{ id: 8, body: 'Sum the list.', study_helper_panel: 'unavailable' }} savedData={false} />)
  expect(plain.host.textContent).toBe("The hint helper isn't available for this exercise.")
  await plain.close()
})

it('shows the panel area only when the server says the block is available', async () => {
  const view = await render(<StudyHelperPanelArea block={{ ...withStuck, study_helper_panel: 'available' }} savedData={false} />)
  const panel = view.host.querySelector('[data-study-helper-panel="available"]')
  expect(panel?.getAttribute('aria-labelledby')).toBe('hint-helper-7')
  expect(view.host.textContent).toBe('Hint helper')
  await view.close()
})

it('shows nothing when the helper is off for the cohort, or for a saved copy of the lesson', async () => {
  for (const [block, savedData] of [
    [{ ...withStuck }, false],
    [{ ...withStuck, study_helper_panel: 'available' as const }, true],
    [{ ...withStuck, study_helper_panel: 'unavailable' as const }, true],
  ] as const) {
    const view = await render(<StudyHelperPanelArea block={block} savedData={savedData} />)
    expect(view.host.innerHTML).toBe('')
    await view.close()
  }
})
