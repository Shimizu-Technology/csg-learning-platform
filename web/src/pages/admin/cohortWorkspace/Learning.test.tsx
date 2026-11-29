// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { ToastProvider } from '../../../contexts/ToastContext'
import { saveBlob } from '../../../lib/saveBlob'
import { Learning } from './Learning'

vi.mock('../../../lib/saveBlob', () => ({ saveBlob: vi.fn() }))

;(globalThis as typeof globalThis & { IS_REACT_ACT_ENVIRONMENT: boolean }).IS_REACT_ACT_ENVIRONMENT = true

let host: HTMLDivElement
let root: Root

beforeEach(() => {
  host = document.createElement('div')
  document.body.append(host)
  root = createRoot(host)
})

afterEach(async () => {
  await act(async () => root.unmount())
  host.remove()
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.clearAllMocks()
})

async function render(available: boolean | undefined, isAdmin = false) {
  const cohort = {
    id: 12,
    curriculum_id: 3,
    curriculum_name: 'Python',
    modules: [],
    grade_progress_csv_available: available,
  }
  await act(async () => root.render(
    <MemoryRouter>
      <ToastProvider><Learning cohort={cohort} isAdmin={isAdmin} /></ToastProvider>
    </MemoryRouter>,
  ))
  return host.querySelector('button')
}

function exportResponse(content: string) {
  return new Response(content, { headers: { 'Content-Disposition': 'attachment; filename="python-grades.csv"' } })
}

it.each([false, undefined])('hides the download when availability is %s', async (available) => {
  expect(await render(available, true)).toBeNull()
  expect(host.querySelector('input[type="checkbox"]')).toBeNull()
})

it('shows a busy button until the file finishes and announces the download', async () => {
  let finish!: (response: Response) => void
  const fetchMock = vi.fn(() => new Promise<Response>((resolve) => { finish = resolve }))
  vi.stubGlobal('fetch', fetchMock)
  const button = (await render(true))!
  expect(host.querySelector('input[type="checkbox"]')).toBeNull()
  expect(button.textContent).toBe('Download grades (CSV)')
  await act(async () => button.click())
  expect(fetchMock).toHaveBeenCalledWith(expect.stringMatching(/\/cohorts\/12\/grade_progress\.csv$/), expect.any(Object))
  expect(button.disabled).toBe(true)
  expect(button.getAttribute('aria-busy')).toBe('true')
  expect(button.textContent).toBe('Downloading grades…')

  await act(async () => finish(exportResponse('Learner,Grade\r\nSam,B\r\nTotal rows: 1\r\n')))
  expect(saveBlob).toHaveBeenCalledOnce()
  expect(vi.mocked(saveBlob).mock.calls[0][1]).toBe('python-grades.csv')
  expect(await vi.mocked(saveBlob).mock.calls[0][0].text()).toBe('Learner,Grade\r\nSam,B\r\n')
  expect(host.querySelector('[role="status"]')?.textContent).toContain('Grades CSV downloaded.')
  expect(button.disabled).toBe(false)
  expect(button.getAttribute('aria-busy')).toBe('false')
})

it('disables the checked option while downloading and resets it after success', async () => {
  const content = 'Learner,Grade\r\nSam,B\r\nTotal rows: 1\r\n'
  let finish!: (response: Response) => void
  const fetchMock = vi.fn()
    .mockResolvedValueOnce(exportResponse(content))
    .mockImplementationOnce(() => new Promise<Response>((resolve) => { finish = resolve }))
  vi.stubGlobal('fetch', fetchMock)
  const button = (await render(true, true))!
  const checkbox = host.querySelector<HTMLInputElement>('input[type="checkbox"]')!
  expect(checkbox.labels?.[0].textContent).toBe('Include former learners')
  expect(checkbox.checked).toBe(false)
  await act(async () => button.click())
  expect(fetchMock).toHaveBeenLastCalledWith(expect.stringMatching(/\/grade_progress\.csv$/), expect.any(Object))

  await act(async () => checkbox.click())
  expect(checkbox.checked).toBe(true)
  await act(async () => button.click())
  expect(fetchMock).toHaveBeenLastCalledWith(
    expect.stringMatching(/\/grade_progress\.csv\?include_former_learners=1$/),
    expect.any(Object),
  )
  expect(checkbox.disabled).toBe(true)
  expect(checkbox.checked).toBe(true)
  expect(checkbox.labels?.[0].classList).toContain('cursor-not-allowed')
  await act(async () => finish(exportResponse(content)))
  expect(checkbox.checked).toBe(false)
  expect(checkbox.disabled).toBe(false)
  expect(checkbox.labels?.[0].classList).not.toContain('cursor-not-allowed')
  expect(saveBlob).toHaveBeenCalledTimes(2)
})

it('shows the API error and lets staff try again', async () => {
  const denied = JSON.stringify({ error: 'Grade CSV downloads are disabled for this cohort' })
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(denied, { status: 403 })))
  const button = (await render(true))!
  await act(async () => button.click())
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('Grade CSV downloads are disabled for this cohort')
  expect(button.disabled).toBe(false)
  expect(saveBlob).not.toHaveBeenCalled()
})

it('reports an incomplete CSV before saving it', async () => {
  vi.stubGlobal('fetch', vi.fn().mockResolvedValue(exportResponse('Learner,Grade\r\nSam,B\r\n')))
  const button = (await render(true))!
  await act(async () => button.click())
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('The grades CSV was incomplete. Try again.')
  expect(button.disabled).toBe(false)
  expect(saveBlob).not.toHaveBeenCalled()
})

it('times out while reading the body even after headers arrived', async () => {
  vi.useFakeTimers()
  const readBlob = vi.fn()
  vi.stubGlobal('fetch', vi.fn(async (_url: string, options: RequestInit) => ({
    ok: true,
    status: 200,
    headers: new Headers(),
    blob: readBlob.mockImplementation(() => new Promise<Blob>((_resolve, reject) => {
      options.signal?.addEventListener('abort', () => reject(options.signal?.reason), { once: true })
    })),
  })))
  const button = (await render(true))!
  await act(async () => button.click())
  expect(readBlob).toHaveBeenCalledOnce()
  await act(async () => vi.advanceTimersByTimeAsync(119_999))
  expect(button.getAttribute('aria-busy')).toBe('true')
  await act(async () => vi.advanceTimersByTimeAsync(1))
  expect(host.querySelector('[role="alert"]')?.textContent).toContain('The download timed out. Try again.')
  expect(button.disabled).toBe(false)
  expect(saveBlob).not.toHaveBeenCalled()
})
