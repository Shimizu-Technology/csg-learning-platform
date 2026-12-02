import { Wrench } from 'lucide-react-native';
import { StyleSheet, Text, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { fonts } from '@/constants/csg-theme';
import { formatMaintenanceMessage, useMaintenanceMode } from '@/lib/maintenance-mode';
import { useSession } from '@/providers/session-provider';
import { makeStyles, useTheme } from '@/providers/theme-provider';

export function MaintenanceBanner() {
  const maintenance = useMaintenanceMode();
  const { user, deviceZone } = useSession();
  const insets = useSafeAreaInsets();
  const { colors: c } = useTheme();
  const styles = useStyles();

  if (!maintenance.active) return null;

  const message = formatMaintenanceMessage(maintenance, user?.time_zone || deviceZone || null);

  return (
    <View
      testID="maintenance-banner"
      accessibilityRole="alert"
      accessibilityLiveRegion="polite"
      style={[styles.container, { paddingTop: Math.max(insets.top, 10) }]}
    >
      <View style={styles.row}>
        <Wrench color={c.status.warning.fg} size={16} style={styles.icon} />
        <Text style={styles.text}>{message}</Text>
      </View>
    </View>
  );
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  container: {
    backgroundColor: c.status.warning.bg,
    borderBottomWidth: StyleSheet.hairlineWidth,
    borderBottomColor: c.status.warning.border,
    paddingHorizontal: 16,
    paddingBottom: 10,
  },
  row: {
    flexDirection: 'row',
    alignItems: 'flex-start',
    gap: 8,
  },
  icon: {
    marginTop: 2,
  },
  text: {
    flex: 1,
    color: c.status.warning.fg,
    fontFamily: fonts.medium,
    fontSize: 13,
    lineHeight: 18,
  },
}));
