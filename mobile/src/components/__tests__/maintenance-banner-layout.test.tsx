import { act, fireEvent, render } from '@testing-library/react-native';
import { KeyboardAvoidingView, StyleSheet, Text } from 'react-native';
import { SafeAreaProvider, useSafeAreaInsets } from 'react-native-safe-area-context';

import {
  MaintenanceBannerLayout,
  useMaintenanceBannerHeight,
} from '@/components/maintenance-banner';
import {
  clearMaintenanceState,
  resetMaintenanceStateForTests,
  setMaintenanceState,
} from '@/lib/maintenance-mode';
import { ThemeProvider } from '@/providers/theme-provider';

jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => (name === '__esModule' ? false : () => null) }));

jest.mock('@/providers/session-provider', () => ({
  useSession: () => ({
    user: { id: 3, time_zone: 'Pacific/Guam' },
    deviceZone: 'Pacific/Guam',
  }),
}));

const OUTER_METRICS = {
  frame: { x: 0, y: 0, width: 440, height: 956 },
  insets: { top: 62, right: 0, bottom: 34, left: 0 },
};

function LayoutProbe() {
  const insets = useSafeAreaInsets();
  const bannerHeight = useMaintenanceBannerHeight();
  return (
    <KeyboardAvoidingView
      behavior="padding"
      keyboardVerticalOffset={bannerHeight}
    >
      <Text testID="probe-insets">{`${insets.top},${insets.bottom}`}</Text>
      <Text testID="probe-banner-height">{String(bannerHeight)}</Text>
    </KeyboardAvoidingView>
  );
}

function renderWithOuterSafeArea() {
  return render(
    <SafeAreaProvider initialMetrics={OUTER_METRICS}>
      <ThemeProvider>
        <MaintenanceBannerLayout>
          <LayoutProbe />
        </MaintenanceBannerLayout>
      </ThemeProvider>
    </SafeAreaProvider>,
  );
}

describe('MaintenanceBannerLayout', () => {
  beforeEach(() => {
    resetMaintenanceStateForTests();
  });

  afterEach(() => {
    act(() => {
      resetMaintenanceStateForTests();
    });
  });

  it('preserves full outer safe-area insets and zero keyboard offset when maintenance is off', () => {
    const screen = renderWithOuterSafeArea();

    expect(screen.queryByTestId('maintenance-banner')).toBeNull();
    expect(screen.getByTestId('probe-insets').props.children).toBe('62,34');
    expect(screen.getByTestId('probe-banner-height').props.children).toBe('0');
    expect(screen.UNSAFE_getByType(KeyboardAvoidingView).props.keyboardVerticalOffset).toBe(0);
    screen.unmount();
  });

  it('consumes top safe-area inset once without an extra spacer and passes measured banner height to KeyboardAvoidingView', () => {
    setMaintenanceState({
      active: true,
      message: "We're doing scheduled maintenance.",
      endsAt: '2026-12-02T00:53:00Z',
      retryAfter: 300,
    });

    const screen = renderWithOuterSafeArea();
    const banner = screen.getByTestId('maintenance-banner');

    // Banner text and ChST end time remain identical.
    expect(
      screen.getByText(
        "We're doing scheduled maintenance. You can still read lessons and messages, but you can't make changes until about 10:53 AM ChST.",
      ),
    ).toBeTruthy();

    // Banner uses the outer top safe-area inset with no fixed-height spacer.
    const bannerStyle = StyleSheet.flatten(banner.props.style);
    expect(bannerStyle.paddingTop).toBe(62);
    expect(bannerStyle.height).toBeUndefined();
    expect(bannerStyle.minHeight).toBeUndefined();

    // Nested SafeAreaProvider clears top inset while preserving bottom inset so child SafeAreaViews do not double-pad.
    const providers = screen.UNSAFE_getAllByType(SafeAreaProvider);
    expect(providers).toHaveLength(2);
    expect(providers[1].props.initialMetrics.insets).toEqual({
      top: 0,
      right: 0,
      bottom: 34,
      left: 0,
    });
    expect(screen.getByTestId('probe-insets').props.children).toBe('0,34');

    // Measuring the banner updates the keyboard vertical offset for descendants.
    fireEvent(banner, 'layout', { nativeEvent: { layout: { x: 0, y: 0, width: 440, height: 118 } } });
    expect(screen.getByTestId('probe-banner-height').props.children).toBe('118');
    expect(screen.UNSAFE_getByType(KeyboardAvoidingView).props.keyboardVerticalOffset).toBe(118);

    // Clearing maintenance removes the banner and resets keyboardVerticalOffset to 0.
    act(() => {
      clearMaintenanceState();
    });
    expect(screen.queryByTestId('maintenance-banner')).toBeNull();
    expect(screen.getByTestId('probe-banner-height').props.children).toBe('0');
    expect(screen.UNSAFE_getByType(KeyboardAvoidingView).props.keyboardVerticalOffset).toBe(0);
    screen.unmount();
  });
});
