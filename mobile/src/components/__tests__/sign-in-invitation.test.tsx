import { fireEvent, render, waitFor } from '@testing-library/react-native';
import { Linking } from 'react-native';

jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => (name === '__esModule' ? false : () => null) }));
const mockSignInState = {
  signIn: { reload: jest.fn(), finalize: jest.fn(), status: null as string | null, createdSessionId: null as string | null },
  errors: { fields: {}, global: null as { message: string }[] | null },
  fetchStatus: 'idle',
};
jest.mock('@clerk/expo', () => ({ useSignIn: () => mockSignInState, useSSO: () => ({ startSSOFlow: jest.fn() }) }));
jest.mock('expo-auth-session', () => ({ makeRedirectUri: () => 'csgconnect://oauth-callback' }));
jest.mock('expo-web-browser', () => ({ maybeCompleteAuthSession: jest.fn() }));
jest.mock('react-native-safe-area-context', () => ({ SafeAreaView: jest.requireActual('react-native').View, useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }) }));

// Native dependencies must be mocked before loading the screen.
// eslint-disable-next-line import/first
import SignIn from '../../app/(auth)/sign-in';

describe('sign-in invitation help', () => {
  it('tells first-time learners they can finish creating their account on the web with Google or a password', () => {
    const screen = render(<SignIn />);

    expect(screen.getByText('First time here?')).toBeTruthy();
    expect(screen.getByText(/with Google or a password/i)).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Ask for a new invitation' })).toBeTruthy();
    expect(screen.getByText(/Trouble signing in\? Email support@shimizu-technology\.com/)).toBeTruthy();
  });

  it('keeps the support email contact visible on the email and password step', () => {
    const screen = render(<SignIn />);

    fireEvent.press(screen.getByText('Use email and password'));
    expect(screen.getByText(/Trouble signing in\? Email support@shimizu-technology\.com/)).toBeTruthy();
  });

  it('shows the help address in the panel when no email app opens', async () => {
    jest.spyOn(Linking, 'openURL').mockRejectedValueOnce(new Error('No mail app'));
    const screen = render(<SignIn />);

    fireEvent.press(screen.getByRole('button', { name: 'Ask for a new invitation' }));

    await waitFor(() => expect(screen.getByText('No email app opened. Email support@shimizu-technology.com and ask for a new invitation.')).toBeTruthy());
  });
});

it('opens a fresh screen after sign-out when Clerk still holds the previous attempt and error', () => {
  const priorScreen = render(<SignIn />);
  priorScreen.unmount();
  const staleError = 'We were unable to complete a GET request for this Client. No sign in attempt was found. Please try again.';
  mockSignInState.signIn.status = 'complete';
  mockSignInState.signIn.createdSessionId = 'previous-session';
  mockSignInState.errors.global = [{ message: staleError }];
  try {
    const screen = render(<SignIn />);
    expect(screen.getByText('Welcome back')).toBeTruthy();
    expect(screen.queryByText(staleError)).toBeNull();
    expect(mockSignInState.signIn.reload).not.toHaveBeenCalled();
    expect(mockSignInState.signIn.finalize).not.toHaveBeenCalled();
  } finally {
    mockSignInState.errors.global = null;
    mockSignInState.signIn.status = null;
    mockSignInState.signIn.createdSessionId = null;
  }
});
