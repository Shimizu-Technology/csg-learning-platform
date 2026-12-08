import { act, fireEvent, render, waitFor } from '@testing-library/react-native';
import { Dimensions, Linking } from 'react-native';

jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => (name === '__esModule' ? false : () => null) }));
const mockSignInState = {
  signIn: { password: jest.fn(), supportedSecondFactors: [], reload: jest.fn(), finalize: jest.fn(), status: null as string | null, createdSessionId: null as string | null },
  errors: { fields: {}, global: null as { message: string }[] | null },
  fetchStatus: 'idle',
};
const mockStartSSOFlow = jest.fn();
jest.mock('@clerk/expo', () => ({ useSignIn: () => mockSignInState, useSSO: () => ({ startSSOFlow: mockStartSSOFlow }) }));
jest.mock('expo-auth-session', () => ({ makeRedirectUri: () => 'csgconnect://oauth-callback' }));
jest.mock('expo-web-browser', () => ({ maybeCompleteAuthSession: jest.fn() }));
jest.mock('react-native-safe-area-context', () => ({ SafeAreaView: jest.requireActual('react-native').View, useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }) }));

// Native dependencies must be mocked before loading the screen.
// eslint-disable-next-line import/first
import SignIn from '../../app/(auth)/sign-in';
// eslint-disable-next-line import/first
import { expectKeptAboveKeyboard } from '@/test-utils/keyboard';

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

it('does not activate a Google session that returns after the sign-in screen unmounts', async () => {
  const setActive = jest.fn();
  const session = { createdSessionId: 'late-session', setActive };
  let completeOAuth!: (result: typeof session) => void;
  mockStartSSOFlow.mockReturnValueOnce(new Promise<typeof session>((resolve) => {
    completeOAuth = resolve;
  }));

  const screen = render(<SignIn />);
  fireEvent.press(screen.getByText('Continue with Google'));
  expect(mockStartSSOFlow).toHaveBeenCalledTimes(1);
  screen.unmount();

  await act(async () => { completeOAuth(session); });
  expect(setActive).not.toHaveBeenCalled();
});

it('explains when the account requires a second factor the app does not support', async () => {
  mockSignInState.signIn.password.mockImplementationOnce(async () => {
    mockSignInState.signIn.status = 'needs_second_factor';
    return { error: null };
  });
  try {
    const screen = render(<SignIn />);
    fireEvent.press(screen.getByText('Use email and password'));
    fireEvent.changeText(screen.getByLabelText('Email address'), 'learner@example.test');
    fireEvent.changeText(screen.getByLabelText('Password'), 'example-password');
    fireEvent.press(screen.getByText('Sign in'));

    expect(await screen.findByText(/authentication method that is not available in the mobile app/)).toBeTruthy();
  } finally {
    mockSignInState.signIn.status = null;
  }
});

it.each([
  { fontScale: 1, flexDirection: 'row', alignItems: 'center' },
  { fontScale: 3.12, flexDirection: 'column', alignItems: 'stretch' },
] as const)('lays out the password label and reset button as a $flexDirection at font scale $fontScale', ({ fontScale, flexDirection, alignItems }) => {
  const dimensions = Dimensions.get('window');
  const getDimensions = jest.spyOn(Dimensions, 'get').mockReturnValue({ ...dimensions, fontScale });
  try {
    const screen = render(<SignIn />);
    fireEvent.press(screen.getByText('Use email and password'));

    const resetButton = screen.getByRole('button', { name: 'Reset password' });
    expect(screen.getByTestId('password-label-row')).toHaveStyle({ flexDirection, alignItems });
    expect(resetButton).toHaveStyle({ minHeight: 44 });
    expect(screen.getByText('Forgot password?')).not.toHaveProp('numberOfLines');
    expect(screen.getByRole('button', { name: 'Show password' })).toBeVisible();
  } finally {
    getDimensions.mockRestore();
  }
});

it('keeps the email, password and verification code inputs above the keyboard, with the hero and card text capped', async () => {
  mockSignInState.signIn.password.mockImplementationOnce(async () => {
    mockSignInState.signIn.status = 'needs_second_factor';
    return { error: null };
  });
  const factors = mockSignInState.signIn.supportedSecondFactors;
  mockSignInState.signIn.supportedSecondFactors = [{ strategy: 'totp' }] as never[];
  try {
    const screen = render(<SignIn />);
    // At the largest text on an SE, the hero and card copy pushed every field far below the keyboard's top.
    for (const text of ['Hafa Class', 'Private cohort access', 'Class stays close.', /^Questions, updates/, 'Welcome back']) expect(screen.getByText(text).props.maxFontSizeMultiplier).toBeDefined();
    fireEvent.press(screen.getByText('Use email and password'));
    const scroll = expectKeptAboveKeyboard(screen.getByLabelText('Email address'));
    expect(expectKeptAboveKeyboard(screen.getByLabelText('Password'))).toBe(scroll);
    expect(scroll.props.keyboardShouldPersistTaps).toBe('handled');
    fireEvent.changeText(screen.getByLabelText('Email address'), 'learner@example.test');
    fireEvent.changeText(screen.getByLabelText('Password'), 'example-password');
    fireEvent.press(screen.getByText('Sign in'));

    expect(expectKeptAboveKeyboard(await screen.findByLabelText('Verification code'))).toBe(scroll);
  } finally {
    mockSignInState.signIn.status = null;
    mockSignInState.signIn.supportedSecondFactors = factors;
  }
});
