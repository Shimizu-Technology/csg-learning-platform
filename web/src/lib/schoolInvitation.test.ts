// @vitest-environment jsdom
import { afterEach, expect, it, vi } from 'vitest'

afterEach(() => {
  sessionStorage.clear()
  window.history.replaceState(null, '', '/')
  vi.resetModules()
})

it('captures only the school grant and retains Clerk and course parameters across a reload', async () => {
  window.history.replaceState(null, '', '/sign-in?school=school-one&invite=abc%2B%2F%3D&__clerk_ticket=synthetic&offering_id=5')
  const initial = await import('./schoolInvitation')
  initial.captureSchoolInvitation()
  expect(window.location.search).toBe('?__clerk_ticket=synthetic&offering_id=5')

  vi.resetModules()
  const afterReload = await import('./schoolInvitation')
  const invitation = afterReload.readSchoolInvitation()!
  expect(invitation).toEqual({ slug: 'school-one', token: 'abc+/=' })
  afterReload.clearSchoolInvitation({ slug: 'other-school', token: invitation.token })
  expect(afterReload.readSchoolInvitation()).toEqual(invitation)
  afterReload.clearSchoolInvitation(invitation)
  expect(afterReload.readSchoolInvitation()).toBeNull()
})

it('ignores invitation parameters on unrelated routes and rejects invalid header values', async () => {
  const { captureSchoolInvitation, readSchoolInvitation } = await import('./schoolInvitation')
  window.history.replaceState(null, '', '/lessons/4?school=school-one&invite=abc')
  captureSchoolInvitation()
  expect(readSchoolInvitation()).toBeNull()
  expect(window.location.search).toBe('')
  window.history.replaceState(null, '', '/sign-in?school=school-one&invite=bad%0Atoken')
  captureSchoolInvitation()
  expect(readSchoolInvitation()).toBeNull()
})


it.each(['school=invalid+slug&invite=secret', 'invite=secret'])('scrubs malformed grant %s from the landing URL', async (query) => {
  const { captureSchoolInvitation, readSchoolInvitation } = await import('./schoolInvitation')
  window.history.replaceState(null, '', `/sign-in?${query}&offering_id=5`)
  captureSchoolInvitation()
  expect(window.location.search).toBe('?offering_id=5')
  expect(readSchoolInvitation()).toBeNull()
})
