import { Wrench } from 'lucide-react-native';
import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useState,
  type PropsWithChildren,
} from 'react';
import { ScrollView, StyleSheet, Text, View, useWindowDimensions, type LayoutChangeEvent } from 'react-native';
import {
  SafeAreaFrameContext,
  SafeAreaInsetsContext,
  SafeAreaProvider,
  useSafeAreaInsets,
  type EdgeInsets,
  type Metrics,
  type Rect,
} from 'react-native-safe-area-context';
import { fontScaleLimits, fonts } from '@/constants/csg-theme';
import { formatMaintenanceMessage, useMaintenanceMode } from '@/lib/maintenance-mode';
import { useSession } from '@/providers/session-provider';
import { makeStyles, useTheme } from '@/providers/theme-provider';

const ZERO_INSETS: EdgeInsets = { top: 0, right: 0, bottom: 0, left: 0 };
const ZERO_FRAME: Rect = { x: 0, y: 0, width: 0, height: 0 };
const ZERO_METRICS: Metrics = { frame: ZERO_FRAME, insets: ZERO_INSETS };
const FALLBACK_INSETS_CONTEXT = createContext<EdgeInsets | null>(null);
const FALLBACK_FRAME_CONTEXT = createContext<Rect | null>(null);

const MaintenanceBannerHeightContext = createContext(0);

/** Tallest share of the window the banner's copy may take; at the largest text it scrolls inside the banner instead of pushing the screen's header and tab bar away. */
export const MAINTENANCE_BANNER_MAX_COPY_RATIO = 0.25;

export function useMaintenanceBannerHeight(): number {
  return useContext(MaintenanceBannerHeightContext);
}

export interface MaintenanceBannerProps {
  onHeightChange?: (height: number) => void;
}

export function MaintenanceBanner({ onHeightChange }: MaintenanceBannerProps = {}) {
  const maintenance = useMaintenanceMode();
  const { user, deviceZone } = useSession();
  const insets = useSafeAreaInsets();
  const { height } = useWindowDimensions();
  const { colors: c } = useTheme();
  const styles = useStyles();

  useEffect(() => {
    if (!maintenance.active) {
      onHeightChange?.(0);
    }
  }, [maintenance.active, onHeightChange]);

  const handleLayout = useCallback(
    (event: LayoutChangeEvent) => {
      const { height } = event.nativeEvent.layout;
      onHeightChange?.(Number.isFinite(height) && height > 0 ? height : 0);
    },
    [onHeightChange],
  );

  if (!maintenance.active) return null;

  const message = formatMaintenanceMessage(maintenance, user?.time_zone || deviceZone || null);

  return (
    <View
      testID="maintenance-banner"
      accessibilityRole="alert"
      accessibilityLiveRegion="polite"
      onLayout={handleLayout}
      style={[styles.container, { paddingTop: Math.max(insets.top, 10), maxHeight: Math.max(insets.top, 10) + 10 + Math.round(height * MAINTENANCE_BANNER_MAX_COPY_RATIO) }]}
    >
      <View style={styles.row}>
        <Wrench color={c.status.warning.fg} size={16} style={styles.icon} />
        <ScrollView style={styles.copyScroll} bounces={false} showsVerticalScrollIndicator>
          <Text maxFontSizeMultiplier={fontScaleLimits.content} style={styles.text}>{message}</Text>
        </ScrollView>
      </View>
    </View>
  );
}

export function MaintenanceBannerLayout({ children }: PropsWithChildren) {
  const styles = useStyles();
  const maintenance = useMaintenanceMode();
  const [measuredHeight, setMeasuredHeight] = useState(0);
  const parentInsets = useContext(SafeAreaInsetsContext ?? FALLBACK_INSETS_CONTEXT);
  const parentFrame = useContext(SafeAreaFrameContext ?? FALLBACK_FRAME_CONTEXT);

  const handleHeightChange = useCallback((nextHeight: number) => {
    const normalized = Number.isFinite(nextHeight) && nextHeight > 0 ? nextHeight : 0;
    setMeasuredHeight((current) => (current === normalized ? current : normalized));
  }, []);

  const bannerHeight = maintenance.active ? measuredHeight : 0;

  const initialMetrics = useMemo<Metrics>(() => {
    if (!parentInsets && !parentFrame) return ZERO_METRICS;
    const baseInsets = parentInsets ?? ZERO_INSETS;
    const baseFrame = parentFrame ?? ZERO_FRAME;
    return {
      frame: baseFrame,
      insets: maintenance.active ? { ...baseInsets, top: 0 } : baseInsets,
    };
  }, [maintenance.active, parentFrame, parentInsets]);

  const content = (
    <MaintenanceBannerHeightContext.Provider value={bannerHeight}>
      {children}
    </MaintenanceBannerHeightContext.Provider>
  );

  return (
    <View style={styles.layoutRoot}>
      <MaintenanceBanner onHeightChange={handleHeightChange} />
      {typeof SafeAreaProvider === 'function' ? (
        <SafeAreaProvider
          testID="maintenance-content-safe-area"
          initialMetrics={initialMetrics}
          style={styles.layoutContent}
        >
          {content}
        </SafeAreaProvider>
      ) : (
        <View testID="maintenance-content-safe-area" style={styles.layoutContent}>
          {content}
        </View>
      )}
    </View>
  );
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  layoutRoot: {
    flex: 1,
    backgroundColor: c.surface.page,
  },
  layoutContent: {
    flex: 1,
  },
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
    flexShrink: 1,
    gap: 8,
  },
  copyScroll: {
    flex: 1,
    alignSelf: 'stretch',
  },
  icon: {
    marginTop: 2,
  },
  text: {
    color: c.status.warning.fg,
    fontFamily: fonts.medium,
    fontSize: 13,
    lineHeight: 18,
  },
}));
