import { ShieldCheck } from 'lucide-react-native';
import { useState } from 'react';
import { ScrollView, StyleSheet, Text, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { Button } from '@/components/ui/button';
import { fonts, typography } from '@/constants/csg-theme';
import type { components } from '@/lib/api.generated';
import { makeStyles, useTheme } from '@/providers/theme-provider';

type GateProps = {
  acknowledgement?: components['schemas']['ObserverAcknowledgement'];
  accountEmail: string;
  schoolName: string;
  onContinue: () => Promise<void>;
  onSwitchSchool?: () => void;
  onSignOut: () => Promise<void>;
};

export function ObserverAcknowledgementGate({ acknowledgement, accountEmail, schoolName, onContinue, onSwitchSchool, onSignOut }: GateProps) {
  const styles = useStyles();
  const { colors } = useTheme();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  async function run(action: () => Promise<void>, fallback: string) {
    if (busy) return;
    setError('');
    setBusy(true);
    try {
      await action();
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : fallback);
    } finally {
      setBusy(false);
    }
  }

  return (
    <SafeAreaView style={styles.safe}>
      <ScrollView contentContainerStyle={styles.content}>
        <ShieldCheck color={colors.text.strong} size={28} />
        <Text accessibilityRole="header" style={styles.heading}>Student records access</Text>
        <Text style={styles.support}>{schoolName} · {accountEmail}</Text>
        {acknowledgement ? (
          <View style={styles.statements}>
            {acknowledgement.statements.map((statement) => <Text key={statement} style={styles.body}>{statement}</Text>)}
          </View>
        ) : <Text accessibilityLiveRegion="polite" style={styles.body}>Could not load the acknowledgement. Try again to continue.</Text>}
        {!!error && <Text accessibilityRole="alert" style={styles.error}>{error}</Text>}
        <Button
          label={busy ? 'Working…' : acknowledgement ? 'Agree and continue' : 'Try again'}
          disabled={busy}
          onPress={() => void run(onContinue, 'Could not load your access. Try again.')}
        />
        {onSwitchSchool && <Button variant="quiet" label="Switch school" disabled={busy} onPress={onSwitchSchool} />}
        <Button variant="quiet" label="Use a different account" disabled={busy} onPress={() => void run(onSignOut, 'Could not sign out. Try again.')} />
      </ScrollView>
    </SafeAreaView>
  );
}

const useStyles = makeStyles(({ colors }) => StyleSheet.create({
  safe: { flex: 1, backgroundColor: colors.surface.page },
  content: { flexGrow: 1, justifyContent: 'center', gap: 12, padding: 24 },
  heading: { ...typography.title, fontFamily: fonts.extraBold, color: colors.text.strong },
  support: { ...typography.support, color: colors.text.body },
  statements: { gap: 12, marginVertical: 8 },
  body: { ...typography.body, color: colors.text.body },
  error: { ...typography.support, color: colors.status.danger.fg, backgroundColor: colors.status.danger.bg, borderRadius: 12, padding: 12 },
}));
