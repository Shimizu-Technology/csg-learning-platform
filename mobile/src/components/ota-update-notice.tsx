import { createContext, useContext, useEffect, useMemo, useRef, useState, type PropsWithChildren } from 'react';
import { AccessibilityInfo, Keyboard, Platform, ScrollView, StyleSheet, Text, View, useWindowDimensions } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { Button } from '@/components/ui/button';
import { fontScaleLimits, fonts, typography } from '@/constants/csg-theme';
import { useOtaUpdates } from '@/hooks/use-ota-updates';
import * as Updates from 'expo-updates';
import { themedAlert as Alert } from '@/lib/alerts';
import { platformBrand } from '@/lib/platform-brand';
import { makeStyles } from '@/providers/theme-provider';

type OtaNoticeState = { ready: boolean; dismissed: boolean; dismiss: () => void; claimAnnouncement: () => boolean };
const OtaReady = createContext<OtaNoticeState | null>(null);

/** Tallest share of the window the notice may take, so it never reaches a screen's header. */
export const OTA_NOTICE_MAX_HEIGHT_RATIO = 0.4;

/** Owns the download check and the dismissal. It renders nothing itself, so it never changes screen layout. */
export function OtaUpdateProvider({ children }: PropsWithChildren) {
  const ready = useOtaUpdates();
  const [dismissed, setDismissed] = useState(false);
  const announced = useRef(false);
  const value = useMemo<OtaNoticeState>(() => ({
    ready,
    dismissed,
    dismiss: () => setDismissed(true),
    claimAnnouncement: () => {
      if (announced.current) return false;
      announced.current = true;
      return true;
    },
  }), [dismissed, ready]);
  return <OtaReady.Provider value={value}>{children}</OtaReady.Provider>;
}

export function OtaRestartRow() {
  const ready = useContext(OtaReady)?.ready ?? false;
  if (!ready) return null;
  return <Button variant="secondary" label="Update ready — tap to restart" onPress={() => Alert.alert('Restart to update?', 'Finish any message, upload or submission first.', [
    { text: 'Later', style: 'cancel' },
    { text: 'Restart', onPress: () => void Updates.reloadAsync().catch(() => Alert.alert('Could not restart', 'Close and reopen the app to finish updating.')) },
  ])} />;
}

/**
 * Nonmodal floating notice; dismissing it never restarts or navigates away from work.
 * Mount it only where the strip above `bottomOffset` holds no controls (above the tab bar),
 * never on a screen with a composer or a bottom action bar. `inline` flows it into a screen
 * that has no inputs at all, such as the error fallback.
 */
export function OtaUpdateNotice({ bottomOffset, inline = false }: { bottomOffset?: number; inline?: boolean }) {
  const ota = useContext(OtaReady);
  const keyboardOpen = useKeyboardOpen();
  const styles = useStyles();
  const insets = useSafeAreaInsets();
  const { height } = useWindowDimensions();
  // The app switcher shows the installed app's name, not the school's product name.
  const restartCopy = Platform.OS === 'ios' ? `Swipe ${platformBrand.productName} away in the app switcher, then reopen it.` : `Close ${platformBrand.productName} from recent apps, then reopen it.`;
  const copy = `Finish any message, upload or submission first. ${restartCopy}`;
  const visible = Boolean(ota?.ready && !ota.dismissed && !keyboardOpen);

  useEffect(() => {
    // Android reads the polite live region below; iOS has no live regions, so queue one announcement.
    if (visible && Platform.OS === 'ios' && ota?.claimAnnouncement()) AccessibilityInfo.announceForAccessibilityWithOptions(`Update ready. ${copy}`, { queue: true });
  }, [copy, ota, visible]);

  // Hidden, not collapsed, while the keyboard is up: the student is typing and every point of the screen is in use.
  if (!ota || !visible) return null;

  const placement = inline ? styles.inline : [styles.overlay, { bottom: bottomOffset ?? insets.bottom + 12, left: insets.left + 12, right: insets.right + 12, maxHeight: Math.round(height * OTA_NOTICE_MAX_HEIGHT_RATIO) }];
  return <View testID="ota-update-overlay" style={placement}>
    <View accessibilityLiveRegion="polite" style={styles.content}>
      <View style={styles.titleRow}>
        <Text accessibilityRole="header" maxFontSizeMultiplier={fontScaleLimits.title} style={styles.title}>Update ready</Text>
        <Button label="Later" size="sm" variant="quiet" onPress={ota.dismiss} style={styles.later} />
      </View>
      <ScrollView style={styles.copyScroll} bounces={false} showsVerticalScrollIndicator>
        <Text maxFontSizeMultiplier={fontScaleLimits.content} style={styles.copy}>{copy}</Text>
      </ScrollView>
    </View>
  </View>;
}

function useKeyboardOpen() {
  const [open, setOpen] = useState(() => Keyboard.isVisible());
  useEffect(() => {
    // iOS "will" events hide the notice before the keyboard animates over it.
    const show = Keyboard.addListener(Platform.OS === 'ios' ? 'keyboardWillShow' : 'keyboardDidShow', () => setOpen(true));
    const hide = Keyboard.addListener(Platform.OS === 'ios' ? 'keyboardWillHide' : 'keyboardDidHide', () => setOpen(false));
    return () => { show.remove(); hide.remove(); };
  }, []);
  return open;
}

const useStyles = makeStyles(({ colors: c, shadow }) => StyleSheet.create({
  overlay: { position: 'absolute', zIndex: 10 },
  inline: { alignSelf: 'stretch' },
  content: { flexShrink: 1, backgroundColor: c.surface.raised, paddingLeft: 16, paddingRight: 4, paddingTop: 4, paddingBottom: 12, borderWidth: 1, borderColor: c.border.subtle, borderRadius: 16, ...shadow.overlay },
  titleRow: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  title: { ...typography.body, flex: 1, paddingVertical: 8, fontFamily: fonts.bold, color: c.text.strong },
  later: { flexShrink: 0 },
  copyScroll: { flexGrow: 0, flexShrink: 1, paddingRight: 12 },
  copy: { ...typography.support, fontFamily: fonts.regular, color: c.text.body },
}));
