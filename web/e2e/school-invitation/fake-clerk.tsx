import type { ReactNode } from 'react'

const signedIn = sessionStorage.getItem('fake-clerk-signed-in') === 'yes'
const user = { id: 'fake-clerk-user' }
const getToken = async () => 'fake-clerk-token'

export function ClerkProvider({ children }: { children: ReactNode }) { return children }
export function ClerkLoading() { return null }
export function ClerkFailed() { return null }
export function useAuth() { return { isLoaded: true, isSignedIn: signedIn, userId: signedIn ? user.id : null, getToken } }
export function useUser() { return { user: signedIn ? user : null } }
export function useClerk() { return { loaded: true } }

function completeAuth() {
  sessionStorage.setItem('fake-clerk-signed-in', 'yes')
  // A full navigation mirrors returning from provider-hosted authentication.
  window.location.assign('/sign-in?auth_return=1')
}

export function SignIn() { return <button onClick={completeAuth}>Complete fake sign-in</button> }
export function SignUp() { return <button onClick={completeAuth}>Complete fake sign-up</button> }
