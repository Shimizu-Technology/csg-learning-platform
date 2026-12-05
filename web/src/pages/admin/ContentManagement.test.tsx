// @vitest-environment jsdom
import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { MemoryRouter, Routes, Route, useLocation, useNavigate } from 'react-router-dom'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'

const session = vi.hoisted(() => ({ user: { is_admin: true } as { is_admin: boolean } }))
const mocks = vi.hoisted(() => ({ createModule: vi.fn(), createExercise: vi.fn(), updateCurriculum: vi.fn(), createCurriculum: vi.fn(), deleteCurriculum: vi.fn(), confirm: vi.fn(), getAccessibleCohorts: vi.fn(), getCurricula: vi.fn(), getCurriculum: vi.fn(), updateModule: vi.fn(), reorderModules: vi.fn(), getCurriculumCopyPreview: vi.fn(), copyCurriculumForCohort: vi.fn(), error: vi.fn(), success: vi.fn() }))
vi.mock('../../contexts/ConfirmContext', () => ({ useConfirm: () => mocks.confirm }))
vi.mock('../../lib/api', () => ({ api: mocks }))
vi.mock('../../contexts/AuthContext', () => ({ useAuthContext: () => session }))
vi.mock('../../contexts/ToastContext', () => ({ useToast: () => ({ error: mocks.error, success: mocks.success }) }))
const startVideoUpload = vi.hoisted(() => vi.fn())
vi.mock('../../contexts/UploadContext', () => ({ useUpload: () => ({ attachUpload: vi.fn(), startVideoUpload }) }))
vi.mock('./CourseResourcesPanel', () => ({ CourseResourcesPanel: () => null }))
vi.mock('../../components/admin/CurriculumTemplateFilesPanel', () => ({ CurriculumTemplateFilesPanel: () => null }))
vi.mock('./NewExerciseModal', () => ({
  NewExerciseModal: (props: {
    defaultWeek: number
    defaultDayIndex: number
    onCreate: (data: { title: string; pending_video_file?: File }) => Promise<void>
  }) => <>
    <div data-testid="exercise-placement">{props.defaultWeek}:{props.defaultDayIndex}</div>
    <button onClick={() => void props.onCreate({ title: 'New exercise' })}>Create test exercise</button>
    <button onClick={() => void props.onCreate({
      title: 'Hosted exercise',
      pending_video_file: new File(['video'], 'demo.mp4', { type: 'video/mp4' }),
    })}>Create exercise with hosted video</button>
  </>,
}))

import { ContentManagement } from './ContentManagement'

let container: HTMLDivElement
let root: Root
const lessons = [0, 2, 4].map((release_day, index) => ({ id: index + 1, title: `Exercise ${index + 1}`, release_day, position: index, content_blocks_count: 1, lesson_type: 'exercise', archived_at: null, updated_at: '2026-10-22' }))
const module = { id: 10, name: 'Foundations', module_type: 'live_class', position: 0, schedule_days: 'mwf', week_count: 1, updated_at: '2026-10-22', lessons }
beforeEach(() => {
  vi.clearAllMocks()
  session.user = { is_admin: true }
  mocks.confirm.mockResolvedValue(true)
  mocks.getAccessibleCohorts.mockResolvedValue({ data: { cohorts: [] } })
  mocks.getCurricula.mockResolvedValue({ data: { curricula: [{ id: 1, name: 'Python', status: 'active', modules_count: 1 }] } })
  mocks.getCurriculum.mockResolvedValue({ data: { curriculum: { id: 1, name: 'Python', status: 'active', modules: [module] } } })
  mocks.updateModule.mockResolvedValue({ data: { module: { schedule_days: 'weekdays', updated_at: '2026-10-23' } } })
  container = document.createElement('div'); document.body.appendChild(container); root = createRoot(container)
})
afterEach(() => { act(() => root.unmount()); container.remove(); vi.restoreAllMocks() })
const button = (text: string) => Array.from(container.querySelectorAll('button')).find(item => item.textContent?.includes(text))!
async function mount() { await act(async () => root.render(<MemoryRouter><ContentManagement /></MemoryRouter>)); await act(async () => button('Foundations').click()) }
async function changeSchedule() {
  const select = container.querySelector<HTMLSelectElement>('select[aria-label="Schedule pattern for Foundations"]')!
  await act(async () => { select.value = 'weekdays'; select.dispatchEvent(new Event('change', { bubbles: true })) })
}
it('widening MWF keeps exercise days and never renders empty authoring rows', async () => {
  const confirm = mocks.confirm
  await mount(); mocks.getCurriculum.mockResolvedValue({ data: { curriculum: { id: 1, name: 'Python', status: 'active', modules: [{ ...module, schedule_days: 'weekdays' }] } } }); await changeSchedule()
  expect(confirm).toHaveBeenCalledWith(expect.objectContaining({ description: 'Adds Tuesday/Thursday as options for new exercises. Existing exercises keep their saved days; empty days stay hidden.' }))
  expect(mocks.updateModule).toHaveBeenCalledWith(10, { schedule_days: 'weekdays', base_updated_at: '2026-10-22' })
  expect(Array.from(container.querySelectorAll('h4')).map(item => item.textContent)).toEqual(['Day 1 · Monday', 'Day 3 · Wednesday', 'Day 5 · Friday'])
  expect(container.textContent).not.toContain('Show empty days')
  expect(container.textContent).not.toContain('Tuesday')
  expect(container.textContent).toContain('Exercise 3')
})
it('cancels schedule changes before writing and surfaces server narrowing errors', async () => {
  mocks.confirm.mockResolvedValue(false)
  await mount(); await changeSchedule()
  expect(mocks.updateModule).not.toHaveBeenCalled()
  mocks.confirm.mockResolvedValue(true)
  mocks.updateModule.mockResolvedValue({ error: 'Schedule days would exclude 2 restorable lessons' })
  await changeSchedule()
  expect(mocks.error).toHaveBeenCalledWith('Schedule days would exclude 2 restorable lessons')
  expect(container.querySelector<HTMLSelectElement>('select[aria-label="Schedule pattern for Foundations"]')!.value).toBe('mwf')
})


it('sends complete module permutations for keyboard and drag reordering and keeps server errors visible', async () => {
  mocks.getCurriculum.mockResolvedValue({ data: { curriculum: { id: 1, name: 'Python', status: 'active', modules: [module, { ...module, id: 20, name: 'Next', position: 1 }] } } })
  mocks.reorderModules.mockResolvedValue({ error: 'Order could not be saved' })
  await mount()
  const down = container.querySelector<HTMLButtonElement>('button[aria-label="Move Foundations down"]')!
  await act(async () => { down.focus(); down.click() })
  expect(mocks.reorderModules).toHaveBeenLastCalledWith(1, [20, 10])
  expect(mocks.error).toHaveBeenCalledWith('Order could not be saved')
  const source = container.querySelector('[aria-label="Drag Next"]')!
  const target = container.querySelector('[aria-label="Drag Foundations"]')!.parentElement!.parentElement!
  const transfer = { type: '', value: '', setData(type: string, value: string) { this.type = type; this.value = value }, getData(type: string) { return type === this.type ? this.value : '' } }
  await act(async () => {
    const start = new Event('dragstart', { bubbles: true }); Object.defineProperty(start, 'dataTransfer', { value: transfer }); source.dispatchEvent(start)
    const drop = new Event('drop', { bubbles: true }); Object.defineProperty(drop, 'dataTransfer', { value: transfer }); target.dispatchEvent(drop)
  })
  expect(transfer.type).toBe('application/x-csg-module-id')
  expect(mocks.reorderModules).toHaveBeenLastCalledWith(1, [20, 10])
})

it('refocuses the moved module in the available direction after reload', async () => {
  const next = { ...module, id: 20, name: 'Next', position: 1 }
  mocks.getCurriculum.mockResolvedValueOnce({ data: { curriculum: { id: 1, name: 'Python', status: 'active', modules: [module, next] } } })
  mocks.getCurriculum.mockResolvedValue({ data: { curriculum: { id: 1, name: 'Python', status: 'active', modules: [next, module] } } })
  mocks.reorderModules.mockResolvedValue({ data: {} })
  await mount()
  const down = container.querySelector<HTMLButtonElement>('button[aria-label="Move Foundations down"]')!
  await act(async () => { down.focus(); down.click() })
  expect(document.activeElement).toBe(container.querySelector('button[aria-label="Move Foundations up"]'))
})
it('cancels reordering before saving when active self-paced learners are affected', async () => {
  mocks.getCurriculum.mockResolvedValue({ data: { curriculum: { id: 1, name: 'Python', status: 'active', active_self_paced_learners: true, modules: [module, { ...module, id: 20, name: 'Next' }] } } })
  const confirm = mocks.confirm.mockResolvedValue(false)
  await mount()
  await act(async () => container.querySelector<HTMLButtonElement>('button[aria-label="Move Foundations down"]')!.click())
  expect(confirm).toHaveBeenCalledWith(expect.objectContaining({ description: "Reordering changes active self-paced learners' next lesson. Save this order?" }))
  expect(mocks.reorderModules).not.toHaveBeenCalled()
})
it('shows Edit to an instructor only on curricula an admin gave them editing access for, in Calendar and Sequence', async () => {
  session.user = { is_admin: false }
  const granted = { can_edit: true, reason: 'granted', message: null, grants: [], shared_with: [] }
  const editButton = () => container.querySelector('[aria-label="Edit Exercise 1"]')
  const cases = [
    { editing: granted, badge: 'You can edit', canEdit: true },
    { editing: { ...granted, can_edit: false, reason: 'shared', copy_cohorts: [{ id: 3, name: 'Cohort 3' }] }, badge: 'Read only: shared with other cohorts', canEdit: false, copy: 'Make a copy for Cohort 3' },
    { editing: { ...granted, can_edit: false, reason: 'no_grant', grants: [] }, badge: null, canEdit: false },
  ]
  for (const { editing, badge, canEdit, copy } of cases as { editing: typeof granted; badge: string | null; canEdit: boolean; copy?: string }[]) {
    act(() => root.unmount()); root = createRoot(container)
    mocks.getCurriculum.mockResolvedValue({ data: { curriculum: { id: 1, name: 'Python', status: 'active', modules: [module], editing } } })
    await mount()
    for (const view of ['Calendar', 'Sequence']) {
      await act(async () => button(view).click())
      expect(button(view).getAttribute('aria-pressed')).toBe('true')
      if (badge) expect(container.textContent).toContain(badge)
      expect(Boolean(copy && button(copy)), `${editing.reason} copy action`).toBe(Boolean(copy))
      expect(Boolean(editButton()), `${editing.reason} instructor, ${view}`).toBe(canEdit)
      expect(container.querySelector('[aria-label="Preview Exercise 1 as a student"]')).toBeTruthy()
    }
    expect(container.querySelector('select[aria-label="Schedule pattern for Foundations"]')).toBeNull()
  }
})

it("keeps the cohort filter on the copied cohort's curriculum after Make a copy, with the cohort under Used by", async () => {
  session.user = { is_admin: false }
  const editing = { can_edit: false, reason: 'shared', message: null, grants: [], shared_with: [{ id: 5, name: 'Cohort 4' }], shared_with_others_count: 0, copy_cohorts: [{ id: 3, name: 'Cohort 3' }], copy_of: null }
  mocks.getAccessibleCohorts.mockResolvedValue({ data: { cohorts: [
    { id: 3, name: 'Cohort 3', curriculum_id: 1, course_delivery: 'live' }, { id: 5, name: 'Cohort 4', curriculum_id: 1, course_delivery: 'live' },
  ] } })
  mocks.getCurriculum.mockImplementation(async (id: number) => ({ data: { curriculum: id === 1
    ? { id: 1, name: 'Python', status: 'active', modules: [module], editing }
    : { id: 11, name: 'Python (Cohort 3)', status: 'active', modules: [module], editing: { ...editing, can_edit: true, reason: 'granted', shared_with: [], shared_with_others_count: 0, copy_cohorts: [], copy_of: { cohort: { id: 3, name: 'Cohort 3' }, source_curriculum: { id: 1, name: 'Python' }, created_at: '2026-11-16T00:00:00Z' } } } } }))
  mocks.getCurriculumCopyPreview.mockResolvedValue({ data: { curriculum_copy_preview: {
    cohort: { id: 3, name: 'Cohort 3' }, source_curriculum: { id: 1, name: 'Python' }, copy_name: 'Python (Cohort 3)', shared_with: [{ id: 5, name: 'Cohort 4' }], shared_with_others_count: 0,
    already_copied: false, copy_curriculum_id: null, can_copy: true, blockers: [], counts: { lessons: 3 },
  } } })
  mocks.copyCurriculumForCohort.mockImplementation(async () => {
    mocks.getCurricula.mockResolvedValue({ data: { curricula: [{ id: 1, name: 'Python', status: 'active', modules_count: 1 }, { id: 11, name: 'Python (Cohort 3)', status: 'active', modules_count: 1 }] } })
    return { data: { curriculum_copy: {
      id: 9, cohort: { id: 3, name: 'Cohort 3' }, source_curriculum: { id: 1, name: 'Python' }, copy_curriculum: { id: 11, name: 'Python (Cohort 3)' },
      created_by: null, created_at: '2026-11-16T00:00:00Z', already_copied: false, counts: {}, lesson_ids: {},
    } } }
  })
  await renderAt('/admin/content?cohort=3&curriculum=1&pane=detail')
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })
  expect(container.querySelector('select')?.value).toBe('3')

  await act(async () => button('Make a copy for Cohort 3').click())
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })
  const dialog = document.querySelector('[role="dialog"]')!
  await act(async () => Array.from(dialog.querySelectorAll('button')).find((item) => item.textContent === 'Make a copy')!.click())
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)) })

  expect(mocks.copyCurriculumForCohort).toHaveBeenCalledWith(3, 1)
  expect(urlText()).toContain('cohort=3')
  expect(urlText()).toContain('curriculum=11')
  const nav = container.querySelector('nav')!.textContent!
  expect(nav).toContain('Python (Cohort 3)')
  expect(Array.from(container.querySelectorAll('nav button')).map((item) => item.textContent)).not.toContainEqual(expect.stringMatching(/^Python(?! \(Cohort 3\))/))
  const usedBy = Array.from(container.querySelectorAll<HTMLAnchorElement>('a[href^="/admin/cohorts/"]')).map((link) => link.textContent)
  expect(usedBy).toEqual(['Cohort 3'])
  expect(mocks.getAccessibleCohorts).toHaveBeenCalledOnce()
})

it('scrolls a curriculum search deep link after loading while preserving module URL state', async () => {
  const scroll = vi.fn()
  Object.defineProperty(HTMLElement.prototype, 'scrollIntoView', { configurable: true, value: scroll })
  await act(async () => root.render(<MemoryRouter initialEntries={['/admin/content?open=10#curriculum-1']}><ContentManagement /></MemoryRouter>))
  expect(scroll).toHaveBeenCalledWith({ block: 'start' })
  expect(button('Foundations').getAttribute('aria-expanded')).toBe('true')
  delete (HTMLElement.prototype as { scrollIntoView?: unknown }).scrollIntoView
})

it('loads only selected detail and lists Active, Draft, Archived in separate groups', async () => {
  mocks.getCurricula.mockResolvedValue({ data: { curricula: [
    { id: 3, name: 'Archived course', status: 'archived', modules_count: 0 },
    { id: 2, name: 'Draft course', status: 'draft', modules_count: 0 },
    { id: 1, name: 'Python', status: 'active', modules_count: 1 }
  ] } })
  await mount()
  expect(mocks.getCurriculum.mock.calls.map(call => call[0])).toEqual([1])
  const rail = container.querySelector('nav[aria-label="Curricula"]')!
  expect(Array.from(rail.querySelectorAll('button[aria-current], button.my-1')).map(b => b.textContent?.split('0 modules')[0].split('1 modules')[0])).toEqual(['Python', 'Draft course', 'Archived course'])
  await act(async () => Array.from(rail.querySelectorAll('button')).find(b => b.textContent === 'Draft')!.click())
  expect(rail.textContent).not.toContain('Archived course')
  expect(rail.textContent).toContain('Draft course')
})

it('renders visible editor and preview anchors with return context and readable block counts', async () => {
  await mount()
  const edit = container.querySelector<HTMLAnchorElement>('a[aria-label="Edit Exercise 1"]')!
  const preview = container.querySelector<HTMLAnchorElement>('a[aria-label="Preview Exercise 1 as a student"]')!
  expect(edit.getAttribute('href')).toBe('/admin/lessons/1/edit')
  expect(preview.getAttribute('href')).toContain('preview=true')
  expect(container.textContent).toContain('1 block')
  expect(container.textContent).not.toContain('1b')
})

it('defaults self-paced curricula to a sortable sequence and restores open/week URL state', async () => {
  mocks.getAccessibleCohorts.mockResolvedValue({ data: { cohorts: [{ id: 4, name: 'Self-paced', curriculum_id: 1, course_delivery: 'self_paced' }] } })
  await act(async () => root.render(<MemoryRouter initialEntries={['/admin/content?curriculum=1&pane=detail&open=10&week=10:1']}><ContentManagement /></MemoryRouter>))
  expect(button('Sequence').getAttribute('aria-pressed')).toBe('true')
  expect(button('Foundations').getAttribute('aria-expanded')).toBe('true')
  expect(container.querySelector('section[aria-label="Lesson sequence"]')).not.toBeNull()
  expect(container.querySelector('select')?.textContent).toContain('All cohorts')
  expect(container.querySelector('button[title="Add a new week"]')).toBeNull()
})

it('uses the shared confirmation for deletion and retains the curriculum on server refusal', async () => {
  mocks.deleteCurriculum.mockResolvedValue({ error: 'Curriculum has learner files' })
  await mount()
  const openDelete = async () => {
    await act(async () => container.querySelector<HTMLButtonElement>('button[aria-label="More curriculum actions"]')!.click())
    await act(async () => Array.from(container.querySelectorAll<HTMLButtonElement>('[role="menuitem"]')).find(item => item.textContent?.includes('Delete curriculum'))!.click())
  }
  mocks.confirm.mockResolvedValue(false)
  await openDelete()
  expect(mocks.deleteCurriculum).not.toHaveBeenCalled()
  mocks.confirm.mockResolvedValue(true)
  await openDelete()
  expect(mocks.deleteCurriculum).toHaveBeenCalledWith(1)
  expect(mocks.error).toHaveBeenCalledWith('Curriculum has learner files')
  expect(container.textContent).toContain('Python')
})

it('finds an exact lesson number in a collapsed module and a later week', async () => {
  const later = { ...lessons[0], id: 218, title: 'Sort a seedling list', release_day: 91 }
  const competing = { ...lessons[0], title: 'References for lesson 218' }
  mocks.getCurriculum.mockResolvedValue({ data: { curriculum: {
    id: 1, name: 'Python', status: 'active',
    modules: [{ ...module, lessons: [competing] }, { ...module, id: 11, name: 'Advanced', lessons: [later] }],
  } } })
  await act(async () => root.render(<MemoryRouter initialEntries={['/admin/content?curriculum=1&pane=detail&content=lesson+218']}><ContentManagement /></MemoryRouter>))
  expect(container.querySelector('a[aria-label="Edit Sort a seedling list"]')?.getAttribute('href')).toBe('/admin/lessons/218/edit')
  expect(container.textContent).toContain('218 · Sort a seedling list')
  expect(container.textContent).not.toContain(competing.title)
})

it('restores a later saved week from the URL with real lesson links', async () => {
  mocks.getCurriculum.mockResolvedValue({ data: { curriculum: { id: 1, name: 'Python', status: 'active', modules: [{ ...module, lessons: [...lessons, { ...lessons[0], id: 99, title: 'Week fourteen exercise', release_day: 91 }] }] } } })
  await act(async () => root.render(<MemoryRouter initialEntries={['/admin/content?curriculum=1&pane=detail&open=10&week=10:14']}><ContentManagement /></MemoryRouter>))
  expect(container.querySelector('[role="tablist"][aria-label$="weeks"] button[role="tab"][aria-selected="true"]')?.textContent).toBe('Week 14')
  expect(container.querySelector('a[aria-label="Edit Week fourteen exercise"]')?.getAttribute('href')).toBe('/admin/lessons/99/edit')
})

function LocationProbe() {
  const location = useLocation()
  const navigate = useNavigate()
  return <><output data-testid="url">{location.pathname}{location.search}{location.hash}</output>
    {location.pathname.includes('/lessons/') && <button onClick={() => navigate((location.state as { returnTo: string }).returnTo)}>Return to content</button>}
  </>
}
async function renderAt(url: string) {
  await act(async () => root.render(<MemoryRouter initialEntries={[url]}><LocationProbe /><Routes>
    <Route path="/admin/content" element={<ContentManagement />} />
    <Route path="/admin/lessons/:id/edit" element={<LocationProbe />} />
  </Routes></MemoryRouter>))
}
const urlText = () => container.querySelector('[data-testid="url"]')!.textContent!
async function inputValue(input: HTMLInputElement, value: string) {
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, value)
    input.dispatchEvent(new Event('input', { bubbles: true }))
  })
}

it.each(['?curriculum=999&pane=detail', '#curriculum-999'])('replaces an unknown curriculum and falls back without requesting it: %s', async suffix => {
  await renderAt('/admin/content' + suffix)
  expect(urlText()).not.toContain('999')
  expect(container.querySelector('h2[tabindex="-1"]')?.textContent).toBe('Python')
  expect(mocks.getCurriculum.mock.calls.map(call => call[0])).toEqual([1])
  expect(container.textContent).not.toContain('Retry')
})
it('clears an unknown cohort after accessible cohorts load', async () => {
  await renderAt('/admin/content?cohort=999&pane=detail')
  expect(urlText()).not.toContain('cohort=')
  expect(container.querySelector('nav')?.textContent).toContain('Python')
  expect(container.querySelector('select')?.value).toBe('')
})
it('aborts a late reload and preserves the selection when switching curricula', async () => {
  const summaries = [{ id: 1, name: 'Python', status: 'active' }, { id: 2, name: 'Self paced', status: 'active' }]
  mocks.getCurricula.mockResolvedValue({ data: { curricula: summaries } })
  const detail = (id: number) => ({ data: { curriculum: { ...summaries[id - 1], modules: [module, { ...module, id: 20, name: 'Next' }] } } })
  mocks.getCurriculum.mockImplementation(async (id: number) => detail(id))
  mocks.reorderModules.mockResolvedValue({ data: {} })
  await renderAt('/admin/content?curriculum=1&pane=detail')
  let release!: (value: unknown) => void
  mocks.getCurriculum.mockImplementationOnce(() => new Promise(resolve => { release = resolve }))
  await act(async () => container.querySelector<HTMLButtonElement>('[aria-label="Move Foundations down"]')!.click())
  const signal = mocks.getCurriculum.mock.calls.at(-1)![1] as AbortSignal
  await act(async () => button('Self paced').click())
  expect(signal.aborted).toBe(true)
  await act(async () => release(detail(1)))
  expect(container.querySelector('h2[tabindex="-1"]')?.textContent).toBe('Self paced')
  expect(container.textContent).not.toContain('Retry')
})
it('fetches a curriculum deep link once and consumes its hash', async () => {
  Object.defineProperty(HTMLElement.prototype, 'scrollIntoView', { configurable: true, value: vi.fn() })
  await renderAt('/admin/content?open=10#curriculum-1')
  expect(mocks.getCurriculum).toHaveBeenCalledTimes(1)
  expect(urlText()).toContain('curriculum=1')
  expect(urlText()).not.toContain('#')
  delete (HTMLElement.prototype as { scrollIntoView?: unknown }).scrollIntoView
})
it('keeps next exercise placement based on all lessons and allows collapsing search results', async () => {
  await renderAt('/admin/content?curriculum=1&pane=detail&open=10')
  await inputValue(container.querySelector('input[type="search"][class*="mt-1"]')!, 'Exercise 1')
  await act(async () => button('Exercise').click())
  expect(container.querySelector('[data-testid="exercise-placement"]')?.textContent).toBe('2:0')
  await act(async () => button('Foundations').click())
  expect(button('Foundations').getAttribute('aria-expanded')).toBe('false')
})
it('uses global usage aggregates even when no cohorts are accessible', async () => {
  mocks.getCurricula.mockResolvedValue({ data: { curricula: [{ id: 1, name: 'Python', status: 'active', cohorts_count: 3, course_delivery_modes: ['self_paced'] }] } })
  await renderAt('/admin/content?curriculum=1&pane=detail&open=10')
  expect(button('Sequence').getAttribute('aria-pressed')).toBe('true')
  expect(container.querySelector('nav')?.textContent).toContain('3 cohorts')
})
it('returns from the editor with filters, open module and saved week intact', async () => {
  const initial = '/admin/content?curriculum=1&pane=detail&open=10&week=10:1&status=active'
  await renderAt(initial)
  await act(async () => container.querySelector<HTMLAnchorElement>('a[aria-label="Edit Exercise 1"]')!.click())
  expect(urlText()).toBe('/admin/lessons/1/edit')
  await act(async () => button('Return to content').click())
  expect(urlText()).toBe(initial)
  expect(button('Foundations').getAttribute('aria-expanded')).toBe('true')
  expect(container.querySelector('a[aria-label="Edit Exercise 1"]')).not.toBeNull()
})
it('jumps to a newly created curriculum and removes filters hiding it', async () => {
  const created = { id: 9, name: 'Created course', status: 'draft', modules: [] }
  mocks.createCurriculum.mockResolvedValue({ data: { curriculum: created } })
  await renderAt('/admin/content?status=active&pane=detail')
  mocks.getCurricula.mockResolvedValue({ data: { curricula: [created] } })
  mocks.getCurriculum.mockResolvedValue({ data: { curriculum: created } })
  await act(async () => button('New curriculum').click())
  await inputValue(container.querySelector('input[placeholder="e.g. Full Stack Web Development"]') || container.querySelector('[aria-modal] input')!, 'Created course')
  await act(async () => container.querySelector<HTMLFormElement>('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
  expect(mocks.createCurriculum).toHaveBeenCalled()
  expect(urlText()).toContain('curriculum=9')
  expect(urlText()).not.toContain('status=active')
  expect(container.querySelector('h2[tabindex="-1"]')?.textContent).toBe('Created course')
})

it('does not intercept shortcuts already handled or while a modal is open', async () => {
  await renderAt('/admin/content?curriculum=1&pane=detail')
  const handled = new KeyboardEvent('keydown', { key: '/', metaKey: true, bubbles: true, cancelable: true })
  handled.preventDefault()
  await act(async () => window.dispatchEvent(handled))
  expect(urlText()).toContain('pane=detail')
  await act(async () => button('New curriculum').click())
  await act(async () => window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', metaKey: true, bubbles: true, cancelable: true })))
  expect(urlText()).toContain('pane=detail')
})
it('closes the curriculum menu on Escape and outside pointer down', async () => {
  await renderAt('/admin/content?curriculum=1&pane=detail')
  const trigger = container.querySelector<HTMLButtonElement>('button[aria-label="More curriculum actions"]')!
  await act(async () => trigger.click())
  expect(container.querySelector('[role="menu"]')).not.toBeNull()
  expect(container.querySelector('[role="menu"]')?.textContent).not.toContain('Learner files')
  await act(async () => document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })))
  expect(container.querySelector('[role="menu"]')).toBeNull()
  expect(document.activeElement).toBe(trigger)
  await act(async () => trigger.click())
  expect(container.querySelector('[role="menu"]')).not.toBeNull()
  await act(async () => container.dispatchEvent(new Event('pointerdown', { bubbles: true })))
  expect(container.querySelector('[role="menu"]')).toBeNull()
})
it('resets explicit view choice when choosing a different curriculum', async () => {
  mocks.getCurricula.mockResolvedValue({ data: { curricula: [
    { id: 1, name: 'Python', status: 'active' },
    { id: 2, name: 'Self paced', status: 'active', course_delivery_modes: ['self_paced'] }
  ] } })
  mocks.getCurriculum.mockImplementation(async (id: number) => ({ data: { curriculum: { id, name: id === 1 ? 'Python' : 'Self paced', status: 'active', modules: [] } } }))
  await renderAt('/admin/content?curriculum=1&pane=detail&view=calendar')
  await act(async () => button('Self paced').click())
  expect(urlText()).not.toContain('view=')
  expect(button('Sequence').getAttribute('aria-pressed')).toBe('true')
})

it('does not refocus the heading on reload and restores focus to Edit after saving', async () => {
  mocks.updateCurriculum.mockResolvedValue({ data: {} })
  await renderAt('/admin/content?curriculum=1&pane=detail')
  await act(async () => button('Edit curriculum').click())
  await act(async () => container.querySelector<HTMLFormElement>('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
  await vi.waitFor(() => {
    expect(container.querySelector('[role="dialog"]')).toBeNull()
    expect(document.activeElement).toBe(button('Edit curriculum'))
  })
})
it('consumes a module hash once while keeping its expanded state', async () => {
  const scroll = vi.fn()
  Object.defineProperty(HTMLElement.prototype, 'scrollIntoView', { configurable: true, value: scroll })
  await renderAt('/admin/content?curriculum=1&pane=detail&open=10#module-10')
  expect(urlText()).not.toContain('#')
  expect(button('Foundations').getAttribute('aria-expanded')).toBe('true')
  expect(scroll).toHaveBeenCalledTimes(1)
  await act(async () => button('Sequence').click())
  expect(scroll).toHaveBeenCalledTimes(1)
  delete (HTMLElement.prototype as { scrollIntoView?: unknown }).scrollIntoView
})

it('opens and scrolls the saved new module, then opens the created exercise editor with return context', async () => {
  const scroll = vi.fn()
  Object.defineProperty(HTMLElement.prototype, 'scrollIntoView', { configurable: true, value: scroll })
  const createdModule = { ...module, id: 30, name: 'Created module', lessons: [] }
  mocks.createModule.mockResolvedValue({ data: { module: createdModule } })
  await renderAt('/admin/content?curriculum=1&pane=detail&status=active')
  await act(async () => button('New module').click())
  await inputValue(container.querySelector('[aria-modal] input')!, 'Created module')
  mocks.getCurriculum.mockResolvedValue({ data: { curriculum: { id: 1, name: 'Python', status: 'active', modules: [module, createdModule] } } })
  await act(async () => container.querySelector<HTMLFormElement>('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })))
  expect(button('Created module').getAttribute('aria-expanded')).toBe('true')
  expect(urlText()).toContain('open=30')
  expect(urlText()).not.toContain('status=')
  expect(urlText()).not.toContain('#')
  expect(scroll).toHaveBeenCalledWith({ block: 'center' })
  mocks.createExercise.mockResolvedValue({ data: { lesson: { id: 88, title: 'New exercise' } } })
  const section = button('Created module').closest('[id="module-30"]')!
  await act(async () => Array.from(section.querySelectorAll('button')).find(b => b.textContent?.trim() === 'Exercise')!.click())
  await act(async () => button('Create test exercise').click())
  expect(mocks.createExercise).toHaveBeenCalledWith(30, expect.objectContaining({ title: 'New exercise' }))
  expect(urlText()).toBe('/admin/lessons/88/edit')
  await act(async () => button('Return to content').click())
  expect(button('Created module').getAttribute('aria-expanded')).toBe('true')
  delete (HTMLElement.prototype as { scrollIntoView?: unknown }).scrollIntoView
})

it('starts a school video upload only after the exercise reserves a video block', async () => {
  await mount()
  mocks.createExercise.mockImplementation(async () => {
    expect(startVideoUpload).not.toHaveBeenCalled()
    return { data: { lesson: { id: 88, title: 'Hosted exercise', content_blocks: [{ id: 91, block_type: 'video' }] } } }
  })
  const section = button('Foundations').closest('[id="module-10"]')!
  await act(async () => Array.from(section.querySelectorAll('button')).find(b => b.textContent?.trim() === 'Exercise')!.click())
  await act(async () => button('Create exercise with hosted video').click())
  expect(mocks.createExercise).toHaveBeenCalledWith(10, { title: 'Hosted exercise', video_upload_pending: true })
  expect(startVideoUpload).toHaveBeenCalledWith(expect.objectContaining({ name: 'demo.mp4' }), expect.objectContaining({ contentBlockId: 91 }))
})

it('switches between Outline and Learner files tabs and avoids duplicating matching module type names', async () => {
  mocks.getCurriculum.mockResolvedValue({
    data: {
      curriculum: {
        id: 1,
        name: 'Python',
        status: 'active',
        modules: [{ ...module, name: 'Live Class', module_type: 'live_class' }],
      },
    },
  })
  await renderAt('/admin/content?curriculum=1&pane=detail&open=10')
  const moduleBtn = button('Live Class')
  expect(moduleBtn.textContent).not.toMatch(/Live Class.*Live class/i)
  expect(container.textContent).not.toContain('Scroll for more weeks')

  await act(async () => button('Learner files').click())
  expect(urlText()).toContain('pane=files')
  expect(container.querySelector<HTMLElement>('[role="tabpanel"][aria-labelledby$="-tab-files"]')?.hidden).toBe(false)

  await act(async () => button('Outline').click())
  expect(urlText()).toContain('pane=detail')
  expect(container.querySelector<HTMLElement>('[role="tabpanel"][aria-labelledby$="-tab-files"]')?.hidden).toBe(true)
})

it('focuses the files heading on a direct ?pane=files load after detail loads', async () => {
  await renderAt('/admin/content?curriculum=1&pane=files')
  expect(document.activeElement?.textContent).toContain('Curriculum files')
})

it('supports roving tabindex and ArrowLeft/ArrowRight navigation on curriculum tabs without stealing focus', async () => {
  await renderAt('/admin/content?curriculum=1&pane=detail')
  const outlineTab = container.querySelector<HTMLButtonElement>('button[role="tab"][id$="-tab-outline"]')!
  const filesTab = container.querySelector<HTMLButtonElement>('button[role="tab"][id$="-tab-files"]')!
  expect(outlineTab.tabIndex).toBe(0)
  expect(filesTab.tabIndex).toBe(-1)

  outlineTab.focus()
  await act(async () => {
    outlineTab.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }))
  })
  expect(urlText()).toContain('pane=files')
  expect(filesTab.getAttribute('aria-selected')).toBe('true')
  expect(filesTab.tabIndex).toBe(0)
  expect(outlineTab.tabIndex).toBe(-1)
  expect(document.activeElement).toBe(filesTab)

  await act(async () => {
    filesTab.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }))
  })
  expect(urlText()).toContain('pane=detail')
  expect(document.activeElement).toBe(outlineTab)
})
