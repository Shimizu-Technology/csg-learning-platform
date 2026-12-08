import { createContext, useContext, useEffect, useMemo, useRef, useState, type PropsWithChildren } from 'react';
import { AccessibilityInfo, Platform, ScrollView, StyleSheet, Text, View, useWindowDimensions } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { Button } from '@/components/ui/button';
import { fontScaleLimits, fonts, typography } from '@/constants/csg-theme';
import { useCohortNoticeClearance } from '@/hooks/use-cohort-notice-clearance';
import { useKeyboardOpen } from '@/hooks/use-keyboard-open';
import { useOtaUpdates } from '@/hooks/use-ota-updates';
import { useMaintenanceMode } from '@/lib/maintenance-mode';
import * as Updates from 'expo-updates';
import { themedAlert as Alert } from '@/lib/alerts';
import { platformBrand } from '@/lib/platform-brand';
import { makeStyles } from '@/providers/theme-provider';

type OtaNoticeState = { ready: boolean; dismissed: boolean; dismiss: () => void; claimAnnouncement: () => boolean };
const OtaReady = createContext<OtaNoticeState | null>(null);

/** Tallest share of the window the notice may take, so it never reaches a screen's header. */
export const OTA_NOTICE_MAX_HEIGHT_RATIO = 0.4;
/** Room kept clear below the safe area for a tab root's header row (Updates: 12 + 44 control + 14). */
export const OTA_NOTICE_HEADER_CLEARANCE = 72;

/** Shortest card that still fits the title, "Later" and a few lines of copy; the copy scrolls below that. */
export const OTA_NOTICE_MIN_HEIGHT = 120;

/**
 * Card height cap for a card whose lower edge sits `bottom` above the window bottom: the ratio, but never
 * into the header. Null when even the minimum would reach the header, so the card hides instead.
 */
export function otaNoticeMaxHeight(windowHeight: number, bottom: number, topInset: number) {
  const room = windowHeight - bottom - topInset - OTA_NOTICE_HEADER_CLEARANCE;
  if (room < OTA_NOTICE_MIN_HEIGHT) return null;
  return Math.min(Math.round(windowHeight * OTA_NOTICE_MAX_HEIGHT_RATIO), room);
}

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
 * Nonmodal notice; dismissing it never restarts or navigates away from work. It takes real layout
 * space, so nothing scrolls under it: dock it at the bottom of a flex column (inside the tab bar, or
 * under the observer screen's ScrollView) so the screen ends above it. `hostBottom` is how far that
 * column ends above the window bottom and `bottomOffset` where the card's lower edge sits; the gap
 * between them is left for other bottom chrome, such as the cohort notice. Never dock it on a screen
 * with a composer or a bottom action bar. `inline` flows it into scrolling content with no inputs at
 * all, such as the error fallback. Pass `active={false}` while the host screen is covered (a pushed
 * screen keeps the tab roots mounted) so it neither shows nor announces there. Docked, it shows only
 * when no other notice does: it yields to the maintenance banner and the cohort notice.
 */
export function OtaUpdateNotice({ bottomOffset, hostBottom, inline = false, active = true }: { bottomOffset?: number; hostBottom?: number; inline?: boolean; active?: boolean }) {
  const ota = useContext(OtaReady);
  const keyboardOpen = useKeyboardOpen();
  const maintenance = useMaintenanceMode();
  const cohortNoticeShown = useCohortNoticeClearance() > 0;
  // The app switcher shows the installed app's name, not the school's product name.
  const restartCopy = Platform.OS === 'ios' ? `Swipe ${platformBrand.productName} away in the app switcher, then reopen it.` : `Close ${platformBrand.productName} from recent apps, then reopen it.`;
  const copy = `Finish any message, upload or submission first. ${restartCopy}`;

  // Hidden, not collapsed, while the keyboard is up: the student is typing and every point of the screen is in use.
  if (!ota || !active || !ota.ready || ota.dismissed || keyboardOpen) return null;
  // One notice at a time: maintenance and offline or access notices say whether work can happen now, so the update
  // waits (unannounced) until they clear. The Profile restart row still offers it. The error fallback never yields.
  if (!inline && (maintenance.active || cohortNoticeShown)) return null;
  return <NoticeCard copy={copy} ota={ota} bottomOffset={bottomOffset} hostBottom={hostBottom} inline={inline} />;
}

function NoticeCard({ copy, ota, bottomOffset, hostBottom, inline }: { copy: string; ota: OtaNoticeState; bottomOffset?: number; hostBottom?: number; inline: boolean }) {
  const styles = useStyles();
  const insets = useSafeAreaInsets();
  const { height } = useWindowDimensions();
  const host = hostBottom ?? insets.bottom;
  const bottom = Math.max(bottomOffset ?? insets.bottom + 12, host);
  // Docked, it hides rather than reach the header when other bottom chrome leaves too little room.
  const maxHeight = inline ? undefined : otaNoticeMaxHeight(height, bottom, insets.top);
  const shown = maxHeight !== null;

  useEffect(() => {
    // Android reads the polite live region below; iOS has no live regions, so queue one announcement.
    if (shown && Platform.OS === 'ios' && ota.claimAnnouncement()) AccessibilityInfo.announceForAccessibilityWithOptions(`Update ready. ${copy}`, { queue: true });
  }, [copy, ota, shown]);

  if (maxHeight === null) return null;
  const placement = maxHeight === undefined ? styles.inline : [styles.docked, { marginLeft: insets.left + 12, marginRight: insets.right + 12, marginBottom: bottom - host, maxHeight }];
  return <View testID="ota-update-notice" style={placement}>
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

const useStyles = makeStyles(({ colors: c, shadow }) => StyleSheet.create({
  // The top padding counts toward maxHeight, so the gap above the card stays inside the cap.
  docked: { paddingTop: 8 },
  inline: { alignSelf: 'stretch' },
  content: { flexShrink: 1, backgroundColor: c.surface.raised, paddingLeft: 16, paddingRight: 4, paddingTop: 4, paddingBottom: 12, borderWidth: 1, borderColor: c.border.subtle, borderRadius: 16, ...shadow.overlay },
  titleRow: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  title: { ...typography.body, flex: 1, paddingVertical: 8, fontFamily: fonts.bold, color: c.text.strong },
  later: { flexShrink: 0 },
  copyScroll: { flexGrow: 0, flexShrink: 1, paddingRight: 12 },
  copy: { ...typography.support, fontFamily: fonts.regular, color: c.text.body },
}));
