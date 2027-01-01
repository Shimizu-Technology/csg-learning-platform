import { CSG_LEARN_HOST, surfaceForPath } from './brand'
import { safeInternalReturnPath } from './routes'
import { readSchoolInvitation } from './schoolInvitation'

export function allowsPostHogDestination(search: string) {
  if (readSchoolInvitation()) return false
  const params = new URLSearchParams(search)
  const destinations = [params]
  for (const key of ['redirect_url', 'redirect']) {
    for (const value of params.getAll(key)) {
      const path = safeInternalReturnPath(value, '')
      if (path) destinations.push(new URL(path, window.location.origin).searchParams)
    }
  }
  return destinations.every(target => target.getAll('school_slug').every(slug => slug === 'csg'))
}

export function isPublicCsgPage(pathname: string) {
  return window.location.hostname === CSG_LEARN_HOST && surfaceForPath(pathname) === 'public'
}
