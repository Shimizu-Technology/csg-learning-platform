const storageKey = 'csg-learn:school-invitation'

type SchoolInvitation = { slug: string; token: string }
let pending: SchoolInvitation | null = null

function invitationFrom(params: URLSearchParams): SchoolInvitation | null {
  const slug = params.get('school')
  const token = params.get('invite')
  return slug && /^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(slug) && token && /^[\w=+/-]{1,2048}$/.test(token)
    ? { slug, token }
    : null
}

export function captureSchoolInvitation() {
  const url = new URL(window.location.href)
  if (url.pathname !== '/school-invitation' && url.pathname !== '/sign-in' && url.pathname !== '/sign-up') return
  const invitation = invitationFrom(url.searchParams)
  if (invitation) {
    pending = invitation
    try {
      sessionStorage.setItem(storageKey, new URLSearchParams({ school: invitation.slug, invite: invitation.token }).toString())
    } catch {
      // Keep the invitation in memory when storage is disabled.
    }
    url.searchParams.delete('school')
    url.searchParams.delete('invite')
  }
  if (url.pathname === '/school-invitation') {
    // This landing is for an existing account. Normal verified sign-in is enough.
    url.pathname = '/sign-in'
    url.searchParams.delete('__clerk_ticket')
    url.searchParams.delete('__clerk_status')
  }
  if (invitation || url.pathname !== window.location.pathname) {
    window.history.replaceState(window.history.state, '', url)
  }
}

export function readSchoolInvitation() {
  if (pending) return pending
  try {
    return invitationFrom(new URLSearchParams(sessionStorage.getItem(storageKey) ?? ''))
  } catch {
    return null
  }
}

export function clearSchoolInvitation(invitation: SchoolInvitation) {
  const current = readSchoolInvitation()
  if (current?.slug !== invitation.slug || current.token !== invitation.token) return
  pending = null
  try {
    sessionStorage.removeItem(storageKey)
  } catch {
    // Storage may be disabled.
  }
}
