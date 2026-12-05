// @vitest-environment jsdom
import { act } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { RecordingLessonPicker } from './RecordingLessonPicker'

let cleanup = () => {}
afterEach(() => cleanup())

function setInput(input: HTMLInputElement, value: string) {
  act(() => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, value)
    input.dispatchEvent(new Event('input', { bubbles: true }))
  })
}

describe('RecordingLessonPicker', () => {
  it('displays lesson numbers and finds lessons by 218, #218, and lesson 218 with exact id ranked first', () => {
    const host = document.createElement('div')
    document.body.append(host)
    const root = createRoot(host)
    cleanup = () => {
      act(() => root.unmount())
      host.remove()
    }
    const options = [
      { id: 10, title: 'Notes on 218', module_id: 1, module_name: 'Foundations', week: 1, week_starts_on: null },
      { id: 218, title: 'Create the Organizer React Client', module_id: 2, module_name: 'React', week: 4, week_starts_on: null },
    ]
    act(() => {
      root.render(
        <RecordingLessonPicker
          options={options}
          error={null}
          loadOptions={vi.fn()}
          recordedDate=""
          value={[]}
          onChange={vi.fn()}
        />,
      )
    })

    const search = host.querySelector<HTMLInputElement>('input[type="search"]')!
    expect(host.textContent).toContain('218 · Create the Organizer React Client')

    for (const query of ['218', '#218', 'lesson 218']) {
      setInput(search, query)
      const labels = [...host.querySelectorAll('fieldset label')].map((el) => el.textContent || '')
      expect(labels[0]).toContain('218 · Create the Organizer React Client')
    }
  })
})
