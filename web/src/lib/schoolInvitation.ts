const storageKey = 'csg-learn:school-invitation'

export type SchoolInvitation = { slug: string; token: string }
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
  const authLanding = ['/school-invitation', '/sign-in', '/sign-up'].includes(url.pathname)
  const hasInviteParams = url.searchParams.has('invite') || (authLanding && url.searchParams.has('school'))
  if (!authLanding && !hasInviteParams) return
  const invitation = authLanding ? invitationFrom(url.searchParams) : null
  if (invitation) {
    pending = invitation
    try {
      sessionStorage.setItem(storageKey, new URLSearchParams({ school: invitation.slug, invite: invitation.token }).toString())
    } catch {
      // Keep the invitation in memory when storage is disabled.
    }
  } else if (authLanding && hasInviteParams) {
    clearSchoolInvitation()
  }
  url.searchParams.delete('school')
  url.searchParams.delete('invite')
  if (url.pathname === '/school-invitation') {
    // This landing is for an existing account. Normal verified sign-in is enough.
    url.pathname = '/sign-in'
    url.searchParams.delete('__clerk_ticket')
    url.searchParams.delete('__clerk_status')
  }
  if (hasInviteParams || url.pathname !== window.location.pathname) {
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

export function clearSchoolInvitation(invitation?: SchoolInvitation) {
  const current = readSchoolInvitation()
  if (invitation && (current?.slug !== invitation.slug || current.token !== invitation.token)) return
  pending = null
  try {
    sessionStorage.removeItem(storageKey)
  } catch {
    // Storage may be disabled.
  }
}
