import type { User } from '../types/api'

export function requiresObserverAcknowledgement(user: Pick<User, 'role' | 'observer_acknowledgement'> | null) {
  return user?.role === 'observer' && !user.observer_acknowledgement?.accepted
}
