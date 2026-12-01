import type { ReactNode } from 'react'

const auth = {
  getToken: async () => 'mock-observer-token',
  isLoaded: true,
  isSignedIn: true,
  userId: 'observer-fixture',
  sessionId: 'observer-fixture-session',
  signOut: async () => undefined,
}

export const useAuth = () => auth
export const useUser = () => ({ user: { id: auth.userId } })
export const useClerk = () => auth
export const ClerkProvider = ({ children }: { children: ReactNode }) => children
export const ClerkFailed = () => null
export const ClerkLoading = () => null
export const SignIn = () => null
export const SignUp = () => null
