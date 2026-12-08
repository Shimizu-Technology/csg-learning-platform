import { platformBrand } from '@/lib/platform-brand';
import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { Button } from '@/components/ui/button';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { useSignIn, useSSO } from '@clerk/expo';
import * as AuthSession from 'expo-auth-session';
import * as WebBrowser from 'expo-web-browser';
import {
  AlertCircle,
  ArrowLeft,
  ArrowRight,
  Eye,
  EyeOff,
  LockKeyhole,
  Mail,
  MailOpen,
  ShieldCheck,
} from 'lucide-react-native';
import { useEffect, useMemo, useRef, useState } from 'react';
import {
  ActivityIndicator,
  Image,
  KeyboardAvoidingView,
  Linking,
  Platform,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  useWindowDimensions,
  View,
} from 'react-native';
import { SafeAreaView, useSafeAreaInsets } from 'react-native-safe-area-context';

import { fontScaleLimits, fonts } from '@/constants/csg-theme';
import { useKeepInputAboveKeyboard } from '@/hooks/use-keep-input-above-keyboard';
import { authErrorMessage, isAuthCancellation } from '@/lib/auth-errors';

WebBrowser.maybeCompleteAuthSession();

const INVITATION_HELP_EMAIL = platformBrand.supportEmail;
const INVITATION_HELP_MAILTO = `mailto:${INVITATION_HELP_EMAIL}?subject=${encodeURIComponent(`${platformBrand.productName} invitation`)}`;
const SIGN_IN_HELP_MAILTO = `mailto:${INVITATION_HELP_EMAIL}?subject=${encodeURIComponent(`${platformBrand.productName} sign-in help`)}`;

const OAUTH_REDIRECT_URL = AuthSession.makeRedirectUri({
  scheme: 'csgconnect',
  path: 'oauth-callback',
});

type AuthStep = 'methods' | 'password' | 'verification' | 'reset-code' | 'new-password';
type VerificationStrategy = 'email_code' | 'phone_code' | 'totp';

export default function SignIn() {
  const styles = useStyles();
  const { fontScale } = useWindowDimensions();
  const { colors: c, scheme } = useTheme();
  const { signIn, fetchStatus } = useSignIn();
  const { startSSOFlow } = useSSO();
  const insets = useSafeAreaInsets();
  const [step, setStep] = useState<AuthStep>('methods');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [code, setCode] = useState('');
  const [showPassword, setShowPassword] = useState(false);
  const [socialLoading, setSocialLoading] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [inviteFallback, setInviteFallback] = useState(false);
  const [supportFallback, setSupportFallback] = useState(false);
  const [verificationStrategy, setVerificationStrategy] = useState<VerificationStrategy>('email_code');

  const scrollRef = useRef<ScrollView>(null);
  const keyboardSpace = useKeepInputAboveKeyboard(scrollRef);
  const pendingOAuth = useRef<AbortController | null>(null);

  useEffect(() => () => pendingOAuth.current?.abort(), []);

  // Clerk's hook errors can outlive this screen. Each action owns its own error.
  const loading = socialLoading || fetchStatus === 'fetching';
  const emailValue = email.trim().toLowerCase();

  const heading = useMemo(() => {
    if (step === 'verification') return 'Confirm it’s you';
    if (step === 'reset-code') return 'Check your inbox';
    if (step === 'new-password') return 'Choose a new password';
    return 'Welcome back';
  }, [step]);

  const description = useMemo(() => {
    if (step === 'verification') {
      if (verificationStrategy === 'totp') return 'Enter the code from your authenticator app.';
      return `Enter the verification code sent to ${emailValue}.`;
    }
    if (step === 'reset-code') return `We sent a password reset code to ${emailValue}.`;
    if (step === 'new-password') return 'Use at least eight characters for your new password.';
    return 'Use the email address for your school account.';
  }, [emailValue, step, verificationStrategy]);

  function clearError() {
    if (message) setMessage(null);
  }

  function returnToMethods() {
    void signIn.reset();
    setStep('methods');
    setCode('');
    setPassword('');
    setMessage(null);
  }

  async function finalizePasswordSignIn() {
    const result = await signIn.finalize();
    if (result.error) setMessage(authErrorMessage(result.error, 'We could not finish signing you in. Please try again.'));
  }

  async function prepareSecondFactor() {
    const strategies = signIn.supportedSecondFactors.map((factor) => factor.strategy);

    if (strategies.includes('email_code')) {
      const result = await signIn.mfa.sendEmailCode();
      if (result.error) throw result.error;
      setVerificationStrategy('email_code');
    } else if (strategies.includes('phone_code')) {
      const result = await signIn.mfa.sendPhoneCode();
      if (result.error) throw result.error;
      setVerificationStrategy('phone_code');
    } else if (strategies.includes('totp')) {
      setVerificationStrategy('totp');
    } else {
      setMessage('This account needs an authentication method that is not available in the mobile app. Try Google sign-in or contact support.');
      return;
    }

    setCode('');
    setStep('verification');
  }

  async function handleGoogleSignIn() {
    pendingOAuth.current?.abort();
    const attempt = new AbortController();
    pendingOAuth.current = attempt;
    setSocialLoading(true);
    setMessage(null);
    try {
      const result = await startSSOFlow({
        strategy: 'oauth_google',
        redirectUrl: OAUTH_REDIRECT_URL,
      });

      if (attempt.signal.aborted) return;

      if (result.createdSessionId && result.setActive) {
        await result.setActive({ session: result.createdSessionId });
        return;
      }

      if (result.authSessionResult?.type !== 'cancel' && result.authSessionResult?.type !== 'dismiss') {
        setMessage('Google sign-in did not finish. Please try again or use your email and password.');
      }
    } catch (error) {
      if (!attempt.signal.aborted && !isAuthCancellation(error)) {
        setMessage(authErrorMessage(error, 'Google sign-in is unavailable right now. Please try again or use email.'));
      }
    } finally {
      if (!attempt.signal.aborted) {
        pendingOAuth.current = null;
        setSocialLoading(false);
      }
    }
  }

  async function handlePasswordSignIn() {
    if (!emailValue || !password) {
      setMessage('Enter your email and password.');
      return;
    }

    setMessage(null);
    try {
      const result = await signIn.password({ emailAddress: emailValue, password });
      if (result.error) throw result.error;

      if (signIn.status === 'complete') {
        await finalizePasswordSignIn();
      } else if (signIn.status === 'needs_second_factor' || signIn.status === 'needs_client_trust') {
        await prepareSecondFactor();
      } else {
        setMessage('This account needs an additional sign-in step. Try Google sign-in or contact support.');
      }
    } catch (error) {
      setMessage(authErrorMessage(error, 'We could not sign you in. Check your email and password, then try again.'));
    }
  }

  async function handleVerification() {
    if (!code.trim()) {
      setMessage('Enter the verification code.');
      return;
    }

    setMessage(null);
    try {
      const params = { code: code.trim() };
      const result = verificationStrategy === 'email_code'
        ? await signIn.mfa.verifyEmailCode(params)
        : verificationStrategy === 'phone_code'
          ? await signIn.mfa.verifyPhoneCode(params)
          : await signIn.mfa.verifyTOTP(params);
      if (result.error) throw result.error;

      if (signIn.status === 'complete') await finalizePasswordSignIn();
      else setMessage('That code could not complete sign-in. Please request a new code and try again.');
    } catch (error) {
      setMessage(authErrorMessage(error, 'That verification code is not valid. Please try again.'));
    }
  }

  async function handleForgotPassword() {
    if (!emailValue) {
      setMessage('Enter your email first, then choose “Forgot password?”');
      return;
    }

    setMessage(null);
    try {
      const createResult = await signIn.create({ identifier: emailValue });
      if (createResult.error) throw createResult.error;
      const sendResult = await signIn.resetPasswordEmailCode.sendCode();
      if (sendResult.error) throw sendResult.error;
      setCode('');
      setStep('reset-code');
    } catch (error) {
      setMessage(authErrorMessage(error, 'We could not send a reset code. Check your email and try again.'));
    }
  }

  async function handleResetCode() {
    if (!code.trim()) {
      setMessage('Enter the reset code from your email.');
      return;
    }

    setMessage(null);
    try {
      const result = await signIn.resetPasswordEmailCode.verifyCode({ code: code.trim() });
      if (result.error) throw result.error;
      if (signIn.status === 'needs_new_password') {
        setPassword('');
        setCode('');
        setStep('new-password');
      } else {
        setMessage('That code could not be verified. Please request a new one.');
      }
    } catch (error) {
      setMessage(authErrorMessage(error, 'That reset code is not valid. Please try again.'));
    }
  }

  async function handleNewPassword() {
    if (password.length < 8) {
      setMessage('Your new password must be at least eight characters.');
      return;
    }

    setMessage(null);
    try {
      const result = await signIn.resetPasswordEmailCode.submitPassword({ password });
      if (result.error) throw result.error;
      if (signIn.status === 'complete') await finalizePasswordSignIn();
      else setMessage('We could not finish resetting your password. Please try again.');
    } catch (error) {
      setMessage(authErrorMessage(error, 'We could not update your password. Please try again.'));
    }
  }

  const submitLabel = step === 'verification'
    ? 'Verify and continue'
    : step === 'reset-code'
      ? 'Verify reset code'
      : step === 'new-password'
        ? 'Save new password'
        : 'Sign in';

  const handleSubmit = step === 'verification'
    ? handleVerification
    : step === 'reset-code'
      ? handleResetCode
      : step === 'new-password'
        ? handleNewPassword
        : handlePasswordSignIn;

  return (
    <SafeAreaView style={styles.safe} edges={['top']}>
      <View pointerEvents="none" style={styles.rubyGlow} />
      <View pointerEvents="none" style={styles.grid}>
        {Array.from({ length: 7 }, (_, index) => <View key={`v-${index}`} style={[styles.gridVertical, { left: `${index * 18}%` }]} />)}
        {Array.from({ length: 8 }, (_, index) => <View key={`h-${index}`} style={[styles.gridHorizontal, { top: `${index * 14}%` }]} />)}
      </View>

      <KeyboardAvoidingView style={styles.flex} behavior={Platform.OS === 'ios' ? 'padding' : 'height'}>
        <ScrollView
          ref={scrollRef}
          {...keyboardSpace.scrollProps}
          contentContainerStyle={[styles.content, { paddingBottom: Math.max(insets.bottom, 18) + 18 }]}
          keyboardShouldPersistTaps="handled"
          showsVerticalScrollIndicator={false}
        >
          <View style={styles.brandRow}>
            <Image source={require('../../../assets/brand/hafa-class/icon.png')} style={styles.mark} accessible={false} />
            <Text maxFontSizeMultiplier={fontScaleLimits.title} style={styles.brandName}>{platformBrand.productName}</Text>
          </View>

          <View style={styles.hero}>
            <View style={styles.accessPill}><ShieldCheck color={c.status.success.fg} size={14} /><Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.accessPillText}>Private cohort access</Text></View>
            <Text maxFontSizeMultiplier={fontScaleLimits.display} style={styles.heroTitle}>Class stays close.</Text>
            <Text maxFontSizeMultiplier={fontScaleLimits.content} style={styles.heroCopy}>Questions, updates, and the people helping you move forward—all in one place.</Text>
          </View>

          <View style={styles.card}>
            {step !== 'methods' && (
              <Pressable accessibilityRole="button" accessibilityLabel="Back to sign-in methods" onPress={returnToMethods} style={({ pressed }) => [styles.backButton, pressed && styles.pressed]}>
                <ArrowLeft color={c.text.body} size={18} />
              </Pressable>
            )}

            <Text maxFontSizeMultiplier={fontScaleLimits.title} style={styles.cardTitle}>{heading}</Text>
            <Text maxFontSizeMultiplier={fontScaleLimits.content} style={styles.cardCopy}>{description}</Text>

            {message && (
              <View accessibilityLiveRegion="polite" style={styles.errorBanner}>
                <AlertCircle color={c.status.danger.fg} size={18} />
                <Text style={styles.errorText}>{message}</Text>
              </View>
            )}

            {step === 'methods' && (
              <>
                <Pressable accessibilityRole="button" onPress={() => void handleGoogleSignIn()} disabled={loading} style={({ pressed }) => [styles.googleButton, pressed && styles.pressed, loading && styles.disabled]}>
                  {socialLoading ? <ActivityIndicator color={c.text.strong} /> : <View style={styles.googleMark}><Text style={styles.googleMarkText}>G</Text></View>}
                  <Text style={styles.googleButtonText}>{socialLoading ? 'Opening Google…' : 'Continue with Google'}</Text>
                </Pressable>

                <View style={styles.divider}><View style={styles.dividerLine} /><Text style={styles.dividerText}>OR</Text><View style={styles.dividerLine} /></View>

                <Pressable accessibilityRole="button" onPress={() => { setStep('password'); setMessage(null); }} disabled={loading} style={({ pressed }) => [styles.emailButton, pressed && styles.pressed]}>
                  <LockKeyhole color={c.text.strong} size={18} />
                  <Text style={styles.emailButtonText}>Use email and password</Text>
                  <ArrowRight color={c.text.body} size={18} />
                </Pressable>

                <View style={styles.invite} testID="invitation-help">
                  <View style={styles.inviteHeading}><MailOpen color={c.text.strong} size={18} /><Text style={styles.inviteTitle}>First time here?</Text></View>
                  <Text style={styles.inviteCopy}>Open your invitation email on this phone and tap <Text style={styles.inviteStrong}>Accept invitation</Text>. Finish creating your account on the web (with Google or a password), then come back and sign in here the same way.</Text>
                  <Text style={styles.inviteCopy}>Can’t find it? Check spam or promotions for your school’s invitation, or ask us for help getting a new one.</Text>
                  <Pressable accessibilityRole="button" accessibilityHint="Opens your email app to ask for a new invitation" onPress={() => { setInviteFallback(false); void Linking.openURL(INVITATION_HELP_MAILTO).catch(() => setInviteFallback(true)); }} style={({ pressed }) => [styles.inviteButton, pressed && styles.pressed]}>
                    <Mail color={c.text.strong} size={17} />
                    <Text style={styles.inviteButtonText}>Ask for a new invitation</Text>
                  </Pressable>
                  {inviteFallback && <Text accessibilityLiveRegion="polite" selectable style={styles.inviteCopy}>No email app opened. Email {INVITATION_HELP_EMAIL} and ask for a new invitation.</Text>}
                </View>
              </>
            )}

            {step !== 'methods' && (
              <View style={styles.form}>
                {step === 'password' && (
                  <View style={styles.fieldGroup}>
                    <Text style={styles.label}>Email address</Text>
                    <TextInput {...keyboardSpace.inputProps} keyboardAppearance={scheme}
                      accessibilityLabel="Email address"
                      autoCapitalize="none"
                      autoComplete="email"
                      autoCorrect={false}
                      keyboardType="email-address"
                      onChangeText={(value) => { setEmail(value); clearError(); }}
                      placeholder="you@example.com"
                      placeholderTextColor={c.text.body}
                      returnKeyType="next"
                      style={styles.input}
                      value={email}
                    />
                  </View>
                )}

                {(step === 'password' || step === 'new-password') && (
                  <View style={styles.fieldGroup}>
                    <View testID="password-label-row" style={[styles.labelRow, fontScale >= 1.5 && styles.stackedLabelRow]}>
                      <Text style={styles.label}>{step === 'new-password' ? 'New password' : 'Password'}</Text>
                      {step === 'password' && <Pressable style={{ minHeight: 44, justifyContent: 'center' }} accessibilityRole="button" accessibilityLabel="Reset password" hitSlop={10} onPress={() => void handleForgotPassword()}><Text style={styles.forgotText}>Forgot password?</Text></Pressable>}
                    </View>
                    <View style={styles.passwordField}>
                      <TextInput {...keyboardSpace.inputProps} keyboardAppearance={scheme}
                        accessibilityLabel={step === 'new-password' ? 'New password' : 'Password'}
                        autoCapitalize="none"
                        autoComplete={step === 'new-password' ? 'new-password' : 'current-password'}
                        onChangeText={(value) => { setPassword(value); clearError(); }}
                        onSubmitEditing={() => void handleSubmit()}
                        placeholder={step === 'new-password' ? 'At least 8 characters' : 'Enter your password'}
                        placeholderTextColor={c.text.body}
                        returnKeyType="go"
                        secureTextEntry={!showPassword}
                        style={styles.passwordInput}
                        value={password}
                      />
                      <Pressable accessibilityRole="button" accessibilityLabel={showPassword ? 'Hide password' : 'Show password'} hitSlop={10} onPress={() => setShowPassword((visible) => !visible)} style={styles.eyeButton}>
                        {showPassword ? <EyeOff color={c.text.body} size={19} /> : <Eye color={c.text.body} size={19} />}
                      </Pressable>
                    </View>
                  </View>
                )}

                {(step === 'verification' || step === 'reset-code') && (
                  <View style={styles.fieldGroup}>
                    <Text style={styles.label}>Verification code</Text>
                    <TextInput {...keyboardSpace.inputProps} keyboardAppearance={scheme}
                      accessibilityLabel="Verification code"
                      autoComplete="one-time-code"
                      keyboardType="number-pad"
                      maxLength={8}
                      onChangeText={(value) => { setCode(value); clearError(); }}
                      onSubmitEditing={() => void handleSubmit()}
                      placeholder="Enter code"
                      placeholderTextColor={c.text.body}
                      returnKeyType="done"
                      style={[styles.input, styles.codeInput]}
                      value={code}
                    />
                  </View>
                )}

                <Button onPress={() => void handleSubmit()} loading={loading} disabled={loading} label={submitLabel} />
              </View>
            )}
          </View>

          <View style={styles.supportFooter}>
            <Pressable
              accessibilityRole="button"
              accessibilityLabel={`Need help signing in? Email ${INVITATION_HELP_EMAIL}`}
              onPress={() => { setSupportFallback(false); void Linking.openURL(SIGN_IN_HELP_MAILTO).catch(() => setSupportFallback(true)); }}
              style={({ pressed }) => [styles.supportLink, pressed && styles.pressed]}
            >
              <Mail color={c.text.body} size={15} />
              <Text style={styles.supportLinkText}>Trouble signing in? Email {INVITATION_HELP_EMAIL}</Text>
            </Pressable>
            {supportFallback && <Text accessibilityLiveRegion="polite" selectable style={styles.supportFallback}>No email app opened. Email {INVITATION_HELP_EMAIL} for help.</Text>}
          </View>

          <View style={styles.footer}>
            <LockKeyhole color={c.text.muted} size={13} />
            <Text style={styles.footerText}>Access is limited to invited students and staff.</Text>
          </View>
        </ScrollView>
      </KeyboardAvoidingView>
    </SafeAreaView>
  );
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  invite: { borderRadius: 18, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.sunken, padding: 16, gap: 9, marginTop: 18 },
  inviteHeading: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  inviteTitle: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 15 },
  inviteCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 13, lineHeight: 20 },
  inviteStrong: { color: c.text.strong, fontFamily: fonts.bold },
  inviteButton: { minHeight: 46, borderRadius: 14, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8, marginTop: 4 },
  inviteButtonText: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 14 },
  safe: { flex: 1, backgroundColor: c.surface.brandPublic },
  flex: { flex: 1 },
  rubyGlow: { position: 'absolute', top: -120, right: -100, width: 320, height: 320, borderRadius: 160, backgroundColor: c.surface.sunken, opacity: 0.82 },
  grid: { position: 'absolute', inset: 0, opacity: 0.25, overflow: 'hidden' },
  gridVertical: { position: 'absolute', top: 0, bottom: 0, width: StyleSheet.hairlineWidth, backgroundColor: c.border.subtle },
  gridHorizontal: { position: 'absolute', left: 0, right: 0, height: StyleSheet.hairlineWidth, backgroundColor: c.border.subtle },
  content: { flexGrow: 1, paddingHorizontal: 22, paddingTop: 16 },
  brandRow: { flexDirection: 'row', alignItems: 'center', gap: 13 },
  mark: { width: 46, height: 46, borderRadius: 15 },
  brandName: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 22, letterSpacing: -0.7, marginTop: 1 },
  hero: { marginTop: 34, marginBottom: 26 },
  accessPill: { alignSelf: 'flex-start', flexDirection: 'row', alignItems: 'center', gap: 6, minHeight: 30, borderRadius: 15, paddingHorizontal: 10, backgroundColor: c.status.success.bg, borderWidth: 1, borderColor: c.status.success.border },
  accessPillText: { color: c.status.success.fg, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 0.25 },
  heroTitle: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 40, lineHeight: 44, letterSpacing: -1.8, marginTop: 15 },
  heroCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 14, lineHeight: 22, marginTop: 10, maxWidth: 350 },
  card: { borderRadius: 24, backgroundColor: c.surface.raised, borderWidth: StyleSheet.hairlineWidth, borderColor: c.border.subtle, padding: 20, shadowColor: c.brand.tile, shadowOpacity: 0.14, shadowRadius: 24, shadowOffset: { width: 0, height: 10 }, elevation: 4 },
  backButton: { width: 44, height: 44, marginLeft: -10, marginTop: -10, marginBottom: 2, alignItems: 'center', justifyContent: 'center' },
  cardTitle: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 25, lineHeight: 31, letterSpacing: -0.8 },
  cardCopy: { color: c.text.body, fontFamily: fonts.regular, fontSize: 14, lineHeight: 20, marginTop: 5 },
  errorBanner: { flexDirection: 'row', alignItems: 'flex-start', gap: 9, marginTop: 16, padding: 12, borderRadius: 14, backgroundColor: c.status.danger.bg, borderWidth: 1, borderColor: c.status.danger.border },
  errorText: { flex: 1, color: c.status.danger.fg, fontFamily: fonts.medium, fontSize: 13, lineHeight: 19 },
  googleButton: { minHeight: 54, borderRadius: 14, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.raised, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 10, marginTop: 20 },
  googleMark: { width: 25, height: 25, borderRadius: 13, alignItems: 'center', justifyContent: 'center', backgroundColor: c.surface.sunken },
  googleMarkText: { color: c.text.body, fontFamily: fonts.extraBold, fontSize: 17, letterSpacing: -1 },
  googleButtonText: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 15 },
  divider: { flexDirection: 'row', alignItems: 'center', gap: 11, marginVertical: 17 },
  dividerLine: { flex: 1, height: StyleSheet.hairlineWidth, backgroundColor: c.border.subtle },
  dividerText: { color: c.text.muted, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 1.3 },
  emailButton: { minHeight: 54, borderRadius: 14, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.sunken, flexDirection: 'row', alignItems: 'center', paddingHorizontal: 16, gap: 11 },
  emailButtonText: { flex: 1, color: c.text.strong, fontFamily: fonts.bold, fontSize: 15 },
  form: { gap: 16, marginTop: 20 },
  fieldGroup: { gap: 7 },
  labelRow: { minHeight: 20, flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between' },
  stackedLabelRow: { flexDirection: 'column', alignItems: 'stretch' },
  label: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12, letterSpacing: 0.15 },
  forgotText: { color: c.text.body, fontFamily: fonts.bold, fontSize: 12 },
  input: { minHeight: 52, borderRadius: 14, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.page, color: c.text.strong, fontFamily: fonts.medium, fontSize: 16, paddingHorizontal: 15 },
  passwordField: { minHeight: 52, borderRadius: 14, borderWidth: 1, borderColor: c.border.strong, backgroundColor: c.surface.page, flexDirection: 'row', alignItems: 'center' },
  passwordInput: { flex: 1, minHeight: 50, color: c.text.strong, fontFamily: fonts.medium, fontSize: 16, paddingLeft: 15, paddingRight: 6 },
  eyeButton: { width: 48, height: 48, alignItems: 'center', justifyContent: 'center' },
  codeInput: { fontFamily: fonts.bold, fontSize: 20, letterSpacing: 4, textAlign: 'center' },
  primaryButton: { minHeight: 54, borderRadius: 15, backgroundColor: c.action.primary, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 9, marginTop: 2 },
  primaryPressed: { backgroundColor: c.action.primaryPressed },
  primaryButtonText: { color: c.text.onAction, fontFamily: fonts.bold, fontSize: 14 },
  pressed: { opacity: 0.78 },
  disabled: { opacity: 0.55 },
  footer: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 7, marginTop: 10 },
  footerText: { color: c.text.body, fontFamily: fonts.medium, fontSize: 12 },
  supportFooter: { alignItems: 'center', marginTop: 14, gap: 6 },
  supportLink: { minHeight: 44, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 7, paddingHorizontal: 12 },
  supportLinkText: { color: c.text.strong, fontFamily: fonts.semibold, fontSize: 13 },
  supportFallback: { color: c.text.body, fontFamily: fonts.regular, fontSize: 12, textAlign: 'center', lineHeight: 18 },
}));
