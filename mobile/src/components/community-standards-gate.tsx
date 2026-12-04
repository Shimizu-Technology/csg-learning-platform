import { PressableScale as Pressable } from '@/components/ui/pressable-scale';
import { Button } from '@/components/ui/button';
import { haptic } from '@/lib/haptics';
import { useSchoolBrand } from '@/lib/school-brand';
import { makeStyles, useTheme } from '@/providers/theme-provider';
import { Check, ShieldCheck } from 'lucide-react-native';
import { useState } from 'react';
import { Alert, Linking, ScrollView, StyleSheet, Text, useWindowDimensions, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { fonts, fontScaleLimits, typography } from '@/constants/csg-theme';
import type { CommunityPolicy } from '@/lib/types';

/**
 * Shown once before a learner joins the community. It names the account it
 * applies to and offers a way out ("Use a different account") for anyone who
 * signed in with the wrong email.
 */
export function CommunityStandardsGate({ policy, onAccept, onSwitchSchool, onSignOut, accountEmail }: {
  policy: CommunityPolicy;
  onAccept: () => Promise<void>;
  onSwitchSchool?: () => void;
  onSignOut?: () => Promise<void> | void;
  accountEmail?: string | null;
}) {
  const brand = useSchoolBrand();
  const styles = useStyles();
  const { colors: c } = useTheme();
  const { fontScale } = useWindowDimensions();
  const largeText = fontScale >= 1.5;
  const [agreed, setAgreed] = useState(false);
  const [saving, setSaving] = useState(false);
  const [signingOut, setSigningOut] = useState(false);
  const busy = saving || signingOut;
  const signOut = async () => {
    if (!onSignOut || signingOut || saving) return;
    setSigningOut(true); setError('');
    try { await onSignOut(); }
    catch (requestError) { setError(requestError instanceof Error ? requestError.message : 'Could not sign out. Try again.'); }
    finally { setSigningOut(false); }
  };
  const [error, setError] = useState('');
  const acceptDisabled = !agreed || busy;

  const accept = async () => {
    if (acceptDisabled) return;
    setSaving(true); setError('');
    try { await onAccept(); haptic('success'); }
    catch (requestError) { setError(requestError instanceof Error ? requestError.message : 'Could not save your acceptance. Try again.'); haptic('error'); }
    finally { setSaving(false); }
  };

  const emailSupport = () => {
    const address = brand.supportEmail;
    const mailto = `mailto:${encodeURIComponent(address).replace('%40', '@')}`;
    void Linking.openURL(mailto).catch(() => Alert.alert('Contact support', `Email ${address} for help.`));
  };

  return (
    <SafeAreaView style={styles.safe}>
      <ScrollView contentContainerStyle={styles.content}>
        <View style={[styles.topRow, largeText && styles.topRowLarge]}>
          <View style={styles.icon}><ShieldCheck color={c.text.strong} size={28} /></View>
          {(onSwitchSchool || onSignOut) && (
            <View testID="community-gate-secondary-actions" style={[styles.secondaryActions, largeText && styles.secondaryActionsLarge]}>
              {onSwitchSchool && (
                <Pressable
                  accessibilityRole="button"
                  accessibilityState={{ disabled: busy }}
                  disabled={busy}
                  onPress={onSwitchSchool}
                  style={({ pressed }) => [styles.secondaryAction, largeText && styles.secondaryActionLarge, pressed && styles.pressed]}
                >
                  <Text style={styles.secondaryActionText}>Switch school</Text>
                </Pressable>
              )}
              {onSignOut && (
                <Pressable
                  accessibilityRole="button"
                  accessibilityLabel="Use a different account"
                  accessibilityHint="Signs out so you can sign in with another email"
                  accessibilityState={{ disabled: busy, busy: signingOut }}
                  disabled={busy}
                  onPress={() => void signOut()}
                  style={({ pressed }) => [styles.secondaryAction, largeText && styles.secondaryActionLarge, pressed && styles.pressed]}
                >
                  <Text style={styles.secondaryActionText}>Use a different account</Text>
                </Pressable>
              )}
            </View>
          )}
        </View>
        {onSignOut && !!accountEmail && <Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.accountText}>Signed in as {accountEmail}</Text>}
        <Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.eyebrow}>BEFORE YOU PARTICIPATE</Text>
        <Text accessibilityRole="header" maxFontSizeMultiplier={fontScaleLimits.display} style={styles.heading}>Keep the {brand.schoolAbbreviation} community safe</Text>
        <Text style={styles.intro}>These rules apply when you send messages, upload work, ask for help, or share files. You only need to agree once.</Text>
        <View style={styles.rules}>
          <Rule>Be respectful. Harassment, threats, hate, sexual content, scams, and sharing private information are prohibited.</Rule>
          <Rule>Use report and block tools when something feels unsafe or inappropriate. Authorized staff review reports.</Rule>
          <Rule>Your learning records and content are handled as described in our Privacy Policy.</Rule>
        </View>
        <View style={styles.links}>
          <Button accessibilityRole="link" onPress={() => void Linking.openURL(policy.terms_url)} variant="quiet" size="sm" label="Terms and community guidelines" foregroundColor={c.status.info.fg} textStyle={styles.link} />
          <Button accessibilityRole="link" onPress={() => void Linking.openURL(policy.privacy_url)} variant="quiet" size="sm" label="Privacy policy" foregroundColor={c.status.info.fg} textStyle={styles.link} />
        </View>
        <Pressable accessibilityRole="checkbox" accessibilityState={{ checked: agreed, disabled: busy }} disabled={busy} onPress={() => setAgreed((value) => !value)} style={[styles.agreement, agreed && styles.agreementSelected]}>
          <View style={[styles.checkbox, agreed && styles.checkboxSelected]}>{agreed && <Check color={c.text.strong} size={16} strokeWidth={3} />}</View>
          <Text style={styles.agreementText}>I agree to the Terms and Community Guidelines and acknowledge the Privacy Policy.</Text>
        </Pressable>
        {!!error && <Text accessibilityRole="alert" style={styles.error}>{error}</Text>}
        <Button
          accessibilityLabel="Agree and continue"
          variant={!agreed ? 'secondary' : 'primary'}
          disabled={acceptDisabled}
          loading={saving}
          onPress={() => void accept()}
          label={saving ? 'Saving…' : 'Agree and continue'}
          style={styles.accept}
        />
        <Button accessibilityRole="link" accessibilityLabel={`Need help? Email ${brand.supportEmail}`} variant="quiet" size="sm" foregroundColor={c.text.body} onPress={emailSupport}>
          <Text style={styles.supportText}>Need help? Email <Text style={[styles.link, styles.supportAddress]}>{brand.supportEmail}</Text></Text>
        </Button>
      </ScrollView>
    </SafeAreaView>
  );
}

function Rule({ children }: { children: string }) {
  const styles = useStyles();
  const { colors: c } = useTheme(); return <View style={styles.rule}><View style={styles.ruleIcon}><Check color={c.status.success.fg} size={15} strokeWidth={3} /></View><Text style={styles.ruleText}>{children}</Text></View>; }

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  safe: { flex: 1, backgroundColor: c.surface.page },
  content: { flexGrow: 1, padding: 24, paddingBottom: 40 },
  icon: { width: 58, height: 58, borderRadius: 20, backgroundColor: c.selection.bg, alignItems: 'center', justifyContent: 'center' },
  eyebrow: { ...typography.label, color: c.text.body, fontFamily: fonts.bold, letterSpacing: 1.7, marginTop: 24 },
  heading: { color: c.text.strong, fontFamily: fonts.extraBold, fontSize: 34, lineHeight: 38, letterSpacing: -1.2, marginTop: 8 },
  intro: { color: c.text.body, fontFamily: fonts.regular, fontSize: 15, lineHeight: 24, marginTop: 12 },
  rules: { gap: 14, marginTop: 26 },
  rule: { flexDirection: 'row', alignItems: 'flex-start', gap: 11 },
  ruleIcon: { width: 26, height: 26, borderRadius: 9, backgroundColor: c.status.success.bg, alignItems: 'center', justifyContent: 'center', marginTop: 1 },
  ruleText: { flex: 1, color: c.text.strong, fontFamily: fonts.medium, fontSize: 13, lineHeight: 21 },
  links: { flexDirection: 'row', flexWrap: 'wrap', gap: 5, marginTop: 22 },
  link: { textDecorationLine: 'underline' },
  supportText: { ...typography.support, fontFamily: fonts.regular, textAlign: 'center', flexShrink: 1 },
  supportAddress: { color: c.status.info.fg, fontFamily: fonts.bold },
  agreement: { minHeight: 76, borderRadius: 18, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised, padding: 15, flexDirection: 'row', alignItems: 'flex-start', gap: 12, marginTop: 14 },
  agreementSelected: { borderColor: c.selection.indicator, backgroundColor: c.selection.bg },
  checkbox: { width: 24, height: 24, borderRadius: 8, borderWidth: 1.5, borderColor: c.text.body, alignItems: 'center', justifyContent: 'center' },
  checkboxSelected: { backgroundColor: c.selection.bg, borderColor: c.selection.indicator },
  agreementText: { flex: 1, color: c.text.strong, fontFamily: fonts.semibold, fontSize: 13, lineHeight: 20 },
  error: { color: c.status.danger.fg, backgroundColor: c.status.danger.bg, borderRadius: 13, padding: 12, fontFamily: fonts.semibold, fontSize: 12, marginTop: 12 },
  accept: { marginTop: 16 },
  topRow: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', gap: 12 },
  topRowLarge: { flexDirection: 'column', alignItems: 'stretch' },
  secondaryActions: { flexDirection: 'row', flexWrap: 'wrap', flexShrink: 1, alignItems: 'center', justifyContent: 'flex-end', gap: 8 },
  secondaryActionsLarge: { flexDirection: 'column', flexWrap: 'nowrap', alignItems: 'stretch' },
  secondaryAction: { minHeight: 44, maxWidth: '100%', justifyContent: 'center', paddingHorizontal: 14, borderRadius: 14, borderWidth: 1, borderColor: c.border.subtle, backgroundColor: c.surface.raised },
  secondaryActionLarge: { paddingVertical: 8 },
  secondaryActionText: { color: c.text.strong, fontFamily: fonts.bold, fontSize: 14, textAlign: 'center' },
  accountText: { color: c.text.body, fontFamily: fonts.regular, fontSize: 13, lineHeight: 19, marginTop: 12 },
  pressed: { opacity: 0.82 },
}));
