import { act, renderHook } from '@testing-library/react-native';
import { useSignIn, useSignUp } from '@clerk/expo';

import { ClerkAuthProvider, useCsgAuth } from '../auth-provider';

const mockGetToken = jest.fn();
let mockUserId: string | null;
let mockSignIn: ReturnType<typeof attempt>;
let mockSignUp: ReturnType<typeof attempt>;

// Clerk 6.29.1 ignores an empty resource update until the hook attempt is discardable.
function attempt(session: string | null, publish: (session: string | null) => void) {
  return {
    createdSessionId: session,
    canBeDiscarded: session === null,
    async reset() {
      this.canBeDiscarded = true;
      publish(null);
    },
  };
}

function publishSignIn(session: string | null) {
  if (session || mockSignIn.canBeDiscarded) mockSignIn = attempt(session, publishSignIn);
}

function publishSignUp(session: string | null) {
  if (session || mockSignUp.canBeDiscarded) mockSignUp = attempt(session, publishSignUp);
}

const mockClerk = {
  signOut: jest.fn(async () => { mockUserId = null; }),
  client: {
    resetSignIn: () => publishSignIn(null),
    resetSignUp: () => publishSignUp(null),
  },
};

jest.mock('@clerk/expo', () => ({
  useAuth: () => ({ isLoaded: true, isSignedIn: Boolean(mockUserId), userId: mockUserId, getToken: mockGetToken }),
  useClerk: () => mockClerk,
  useSignIn: () => ({ signIn: mockSignIn }),
  useSignUp: () => ({ signUp: mockSignUp }),
}));

it('clears the previous Clerk hook attempts on sign-out and starts account B cleanly', async () => {
  mockUserId = 'account-a';
  mockSignIn = attempt('session-a', publishSignIn);
  mockSignUp = attempt('signup-a', publishSignUp);

  const { result, rerender } = renderHook(() => ({
    auth: useCsgAuth(),
    signIn: useSignIn().signIn,
    signUp: useSignUp().signUp,
  }), { wrapper: ClerkAuthProvider });

  expect(result.current.auth.subject).toBe('account-a');
  expect(result.current.signIn.createdSessionId).toBe('session-a');
  await act(async () => { await result.current.auth.signOut(); });
  rerender(undefined);

  expect(mockClerk.signOut).toHaveBeenCalledTimes(1);
  expect(result.current.auth.signedIn).toBe(false);
  expect(result.current.signIn.createdSessionId).toBeNull();
  expect(result.current.signUp.createdSessionId).toBeNull();

  mockUserId = 'account-b';
  rerender(undefined);
  expect(result.current.auth.subject).toBe('account-b');
  expect(result.current.signIn.createdSessionId).toBeNull();

  publishSignIn('session-b');
  rerender(undefined);
  expect(result.current.signIn.createdSessionId).toBe('session-b');
});
