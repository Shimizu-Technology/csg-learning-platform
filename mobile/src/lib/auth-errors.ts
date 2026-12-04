import { brand } from './brand'
interface ClerkErrorShape {
  code?: string;
  errors?: ClerkErrorShape[];
}

const FRIENDLY_MESSAGES: Record<string, string> = {
  form_identifier_not_found: `No ${brand.schoolShortName} account was found for that email.`,
  form_password_incorrect: 'That password is not correct. Please try again.',
  strategy_for_user_invalid: 'This account uses a different sign-in method. Try Google sign-in instead.',
  verification_expired: 'That code has expired. Request a new code and try again.',
  form_code_incorrect: 'That verification code is not correct. Please try again.',
  form_password_pwned: 'That password has appeared in a data breach. Choose a different password.',
  form_password_not_strong_enough: 'Choose a stronger password. Try a longer password or passphrase.',
  too_many_requests: 'Too many attempts. Wait a few minutes and try again.',
  session_exists: 'You are already signed in.',
};

function errorShape(error: unknown): ClerkErrorShape | null {
  if (!error || typeof error !== 'object') return null;
  return error as ClerkErrorShape;
}

export function authErrorMessage(error: unknown, fallback: string) {
  const outer = errorShape(error);
  const clerkError = outer?.errors?.[0] ?? outer;
  const code = clerkError?.code;
  return code && Object.hasOwn(FRIENDLY_MESSAGES, code) ? FRIENDLY_MESSAGES[code] : fallback;
}

export function isAuthCancellation(error: unknown) {
  const clerkError = errorShape(error);
  const code = clerkError?.errors?.[0]?.code ?? clerkError?.code;
  return code === 'oauth_access_denied' || code === 'user_cancelled' || code === 'ERR_REQUEST_CANCELED';
}
