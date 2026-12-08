import { act, fireEvent, render } from '@testing-library/react-native';
import { AccessibilityInfo, Dimensions, Keyboard, Platform, StyleSheet, Text, TextInput, type EmitterSubscription, type KeyboardEventName } from 'react-native';
import appConfig from '../../../app.json';
import { setMaintenanceState } from '@/lib/maintenance-mode';
import { AppRecovery } from '../app-recovery';
import { OTA_NOTICE_HEADER_CLEARANCE, OTA_NOTICE_MAX_HEIGHT_RATIO, OTA_NOTICE_MIN_HEIGHT, OtaRestartRow, OtaUpdateNotice, OtaUpdateProvider, otaNoticeMaxHeight } from '../ota-update-notice';

const nativeAppName = appConfig.expo.name;
const mockBrand = { productName: 'CSG Learn' };
let mockReady = true;
let mockCohortClearance = 0;

jest.mock('react-native-safe-area-context', () => ({
  useSafeAreaInsets: () => ({ top: 47, right: 4, bottom: 34, left: 3 }),
}));
jest.mock('@/hooks/use-ota-updates', () => ({
  useOtaUpdates: () => mockReady,
}));
jest.mock('@/lib/brand', () => ({
  get brand() {
    return mockBrand;
  },
}));
jest.mock('@/lib/analytics', () => ({ analyticsClient: null }));
jest.mock('@/hooks/use-cohort-notice-clearance', () => ({ useCohortNoticeClearance: () => mockCohortClearance }));

const originalOs = Platform.OS;
const setOs = (os: typeof Platform.OS) => Object.defineProperty(Platform, 'OS', { value: os, configurable: true });
const keyboardListeners = new Map<KeyboardEventName, Set<() => void>>();
const emitKeyboard = (event: KeyboardEventName) => act(() => keyboardListeners.get(event)?.forEach((listener) => listener()));

beforeEach(() => {
  mockReady = true;
  keyboardListeners.clear();
  jest.mocked(AccessibilityInfo.announceForAccessibilityWithOptions).mockClear();
  jest.spyOn(Keyboard, 'isVisible').mockReturnValue(false);
  jest.spyOn(Keyboard, 'addListener').mockImplementation((event, listener) => {
    const listeners = keyboardListeners.get(event) ?? new Set();
    listeners.add(listener as () => void);
    keyboardListeners.set(event, listeners);
    return { remove: () => listeners.delete(listener as () => void) } as unknown as EmitterSubscription;
  });
});

afterEach(() => {
  mockCohortClearance = 0;
  act(() => setMaintenanceState({ active: false }));
  mockBrand.productName = 'CSG Learn';
  setOs(originalOs);
  jest.restoreAllMocks();
});

describe('OtaUpdateNotice branding', () => {
  it('names the installed app, which is what the app switcher shows', () => {
    setOs('ios');
    const ios = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    expect(ios.getByText(`Swipe ${nativeAppName} away in the app switcher, then reopen it.`, { exact: false })).toBeTruthy();
    ios.unmount();

    setOs('android');
    const android = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    expect(android.getByText(`Close ${nativeAppName} from recent apps, then reopen it.`, { exact: false })).toBeTruthy();
  });

  it('keeps the app name when the school has its own product name', () => {
    mockBrand.productName = 'Actualize Learn';
    setOs('ios');
    const ios = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    expect(ios.getByText(`Swipe ${nativeAppName} away in the app switcher, then reopen it.`, { exact: false })).toBeTruthy();
    expect(ios.queryByText(/Actualize Learn|CSG Learn/)).toBeNull();
  });
});

describe('OtaUpdateNotice layout', () => {
  it('never changes the layout of the screen under it', () => {
    // The root composition renders the screen exactly as it would with no update pending.
    const screen = () => <AppRecovery><TextInput accessibilityLabel="Reply" /><Text>Composer</Text></AppRecovery>;
    const withUpdate = render(screen());
    expect(withUpdate.queryByText('Update ready')).toBeNull();
    const shown = withUpdate.toJSON();
    withUpdate.unmount();
    mockReady = false;
    expect(render(screen()).toJSON()).toEqual(shown);
  });

  it('docks in the layout above the given bottom chrome, so the screen ends above it', () => {
    // The tab bar is 88pt tall and a cohort notice needs the 8pt above it.
    const screen = render(<OtaUpdateProvider><Text>Tab root</Text><OtaUpdateNotice hostBottom={88} bottomOffset={96} /></OtaUpdateProvider>);
    const style = StyleSheet.flatten(screen.getByTestId('ota-update-notice').props.style);
    expect(style.position).toBeUndefined();
    expect(style).toMatchObject({ paddingTop: 8, marginBottom: 8, marginLeft: 15, marginRight: 16 });
    // Capped well short of the window, so even the largest text scrolls inside the card instead of reaching the header.
    expect(OTA_NOTICE_MAX_HEIGHT_RATIO).toBeLessThanOrEqual(0.4);
    expect(style.maxHeight).toBe(otaNoticeMaxHeight(Dimensions.get('window').height, 96, 47));
    expect(screen.getByText('Tab root')).toBeTruthy();
  });

  it('stops short of the header when other bottom chrome pushes it up on a small screen', () => {
    // iPhone SE window (667pt, 20pt status bar) with a tall cohort notice stacked under the card.
    expect(otaNoticeMaxHeight(667, 420, 20)).toBe(667 - 420 - 20 - OTA_NOTICE_HEADER_CLEARANCE);
    // With room to spare, the ratio still caps it.
    expect(otaNoticeMaxHeight(667, 96, 20)).toBe(Math.round(667 * OTA_NOTICE_MAX_HEIGHT_RATIO));
    // Exactly the minimum still fits.
    expect(otaNoticeMaxHeight(667, 667 - 20 - OTA_NOTICE_HEADER_CLEARANCE - OTA_NOTICE_MIN_HEIGHT, 20)).toBe(OTA_NOTICE_MIN_HEIGHT);
    // The card's top edge never passes the header row, at any bottom offset on any window.
    for (const [height, top] of [[568, 20], [667, 20], [844, 47], [956, 62]]) {
      for (let bottom = 0; bottom <= height; bottom += 4) {
        const cap = otaNoticeMaxHeight(height, bottom, top);
        if (cap !== null) expect(bottom + cap).toBeLessThanOrEqual(height - top - OTA_NOTICE_HEADER_CLEARANCE);
      }
    }
  });

  it('hides instead of reaching the header when the room left is under the minimum', () => {
    // A 568pt window, 20pt status bar and 500pt of bottom chrome would put a 120pt card's top at -52pt.
    expect(otaNoticeMaxHeight(568, 500, 20)).toBeNull();
    setOs('ios');
    const { height } = Dimensions.get('window');
    const tooHigh = height - 47 - OTA_NOTICE_HEADER_CLEARANCE - OTA_NOTICE_MIN_HEIGHT + 1;
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice hostBottom={88} bottomOffset={tooHigh} /></OtaUpdateProvider>);
    expect(screen.queryByTestId('ota-update-notice')).toBeNull();
    // Hidden for lack of room is not shown: the one iOS announcement waits for the card.
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).not.toHaveBeenCalled();
    screen.rerender(<OtaUpdateProvider><OtaUpdateNotice hostBottom={88} bottomOffset={96} /></OtaUpdateProvider>);
    expect(screen.getByText('Update ready')).toBeTruthy();
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).toHaveBeenCalledTimes(1);
  });

  it('sits above the home indicator by default and flows inline on the error fallback', () => {
    const docked = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    expect(StyleSheet.flatten(docked.getByTestId('ota-update-notice').props.style)).toMatchObject({ marginBottom: 12 });
    docked.unmount();
    const inline = render(<OtaUpdateProvider><OtaUpdateNotice inline /></OtaUpdateProvider>);
    const inlineStyle = StyleSheet.flatten(inline.getByTestId('ota-update-notice').props.style);
    expect(inlineStyle.position).toBeUndefined();
    expect(inlineStyle.maxHeight).toBeUndefined();
  });

  it.each([['ios', 'keyboardWillShow', 'keyboardWillHide'], ['android', 'keyboardDidShow', 'keyboardDidHide']] as const)('hides on %s while the keyboard is open and returns after it closes', (os, showEvent, hideEvent) => {
    setOs(os);
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    expect(screen.getByText('Update ready')).toBeTruthy();
    emitKeyboard(showEvent);
    expect(screen.queryByTestId('ota-update-notice')).toBeNull();
    emitKeyboard(hideEvent);
    expect(screen.getByText('Update ready')).toBeTruthy();
  });

  it('settles on iOS did-show and did-hide events when the will events are missed', () => {
    setOs('ios');
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    // Mounted mid-animation: only the did event arrives.
    emitKeyboard('keyboardDidShow');
    expect(screen.queryByTestId('ota-update-notice')).toBeNull();
    emitKeyboard('keyboardDidHide');
    expect(screen.getByText('Update ready')).toBeTruthy();
    // An interactive drag-to-dismiss that springs back reports the keyboard as shown again.
    emitKeyboard('keyboardWillShow');
    emitKeyboard('keyboardWillHide');
    emitKeyboard('keyboardDidShow');
    expect(screen.queryByTestId('ota-update-notice')).toBeNull();
    screen.unmount();
    expect([...keyboardListeners.values()].every((listeners) => listeners.size === 0)).toBe(true);
  });

  it('starts hidden when it mounts while the keyboard is already open', () => {
    jest.spyOn(Keyboard, 'isVisible').mockReturnValue(true);
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    expect(screen.queryByTestId('ota-update-notice')).toBeNull();
  });
});

describe('OtaUpdateNotice dismissal and announcement', () => {
  it('dismisses everywhere with Later and keeps the restart row', () => {
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice /><OtaUpdateNotice inline /><OtaRestartRow /></OtaUpdateProvider>);
    expect(screen.getAllByText('Update ready')).toHaveLength(2);
    fireEvent.press(screen.getAllByRole('button', { name: 'Later' })[0]);
    expect(screen.queryByText('Update ready')).toBeNull();
    emitKeyboard('keyboardWillShow');
    emitKeyboard('keyboardWillHide');
    expect(screen.queryByText('Update ready')).toBeNull();
    expect(screen.getByText('Update ready — tap to restart')).toBeTruthy();
  });

  it('stays out of the way until an update is ready', () => {
    mockReady = false;
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice /><OtaRestartRow /></OtaUpdateProvider>);
    expect(screen.queryByTestId('ota-update-notice')).toBeNull();
    expect(screen.queryByText('Update ready — tap to restart')).toBeNull();
  });

  it('keeps the polite live region for Android screen readers', () => {
    setOs('android');
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    expect(screen.UNSAFE_getByProps({ accessibilityLiveRegion: 'polite' })).toBeTruthy();
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).not.toHaveBeenCalled();
  });

  it('queues one VoiceOver announcement on iOS, not one per keyboard cycle', () => {
    setOs('ios');
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).toHaveBeenCalledTimes(1);
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).toHaveBeenCalledWith(`Update ready. Finish any message, upload or submission first. Swipe ${nativeAppName} away in the app switcher, then reopen it.`, { queue: true });
    emitKeyboard('keyboardWillShow');
    emitKeyboard('keyboardWillHide');
    expect(screen.getByText('Update ready')).toBeTruthy();
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).toHaveBeenCalledTimes(1);
  });

  it('waits for its screen to be focused before showing or announcing', () => {
    setOs('ios');
    // A pushed screen covers the tab roots without unmounting them.
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice active={false} /></OtaUpdateProvider>);
    expect(screen.queryByTestId('ota-update-notice')).toBeNull();
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).not.toHaveBeenCalled();
    screen.rerender(<OtaUpdateProvider><OtaUpdateNotice active /></OtaUpdateProvider>);
    expect(screen.getByText('Update ready')).toBeTruthy();
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).toHaveBeenCalledTimes(1);
    screen.rerender(<OtaUpdateProvider><OtaUpdateNotice active={false} /></OtaUpdateProvider>);
    screen.rerender(<OtaUpdateProvider><OtaUpdateNotice active /></OtaUpdateProvider>);
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).toHaveBeenCalledTimes(1);
  });

  it('does not announce while the keyboard hides the notice', () => {
    setOs('ios');
    jest.spyOn(Keyboard, 'isVisible').mockReturnValue(true);
    render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).not.toHaveBeenCalled();
  });
});

describe('OtaUpdateNotice one notice at a time', () => {
  const docked = () => <OtaUpdateProvider><OtaUpdateNotice hostBottom={88} bottomOffset={96} /></OtaUpdateProvider>;

  it.each(['ios', 'android'] as const)('yields on %s to the maintenance banner and the cohort notice, then returns', (os) => {
    setOs(os);
    act(() => setMaintenanceState({ active: true }));
    const screen = render(docked());
    expect(screen.queryByTestId('ota-update-notice')).toBeNull();
    act(() => setMaintenanceState({ active: false }));
    mockCohortClearance = 136;
    screen.rerender(docked());
    expect(screen.queryByTestId('ota-update-notice')).toBeNull();
    mockCohortClearance = 0;
    screen.rerender(docked());
    expect(screen.getByText('Update ready')).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Later' })).toBeTruthy();
    expect(screen.UNSAFE_getByProps({ accessibilityLiveRegion: 'polite' })).toBeTruthy();
  });

  it('spends the one iOS announcement only when the card actually shows', () => {
    setOs('ios');
    mockCohortClearance = 136;
    const screen = render(docked());
    act(() => setMaintenanceState({ active: true }));
    mockCohortClearance = 0;
    screen.rerender(docked());
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).not.toHaveBeenCalled();
    act(() => setMaintenanceState({ active: false }));
    expect(screen.getByText('Update ready')).toBeTruthy();
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).toHaveBeenCalledTimes(1);
    // Yielding again and coming back is the same card, not a new announcement.
    act(() => setMaintenanceState({ active: true }));
    expect(screen.queryByTestId('ota-update-notice')).toBeNull();
    act(() => setMaintenanceState({ active: false }));
    expect(screen.getByText('Update ready')).toBeTruthy();
    expect(AccessibilityInfo.announceForAccessibilityWithOptions).toHaveBeenCalledTimes(1);
  });

  it('keeps the rollback guidance on the error fallback and the restart row while it yields', () => {
    act(() => setMaintenanceState({ active: true }));
    mockCohortClearance = 136;
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice /><OtaUpdateNotice inline /><OtaRestartRow /></OtaUpdateProvider>);
    expect(screen.getAllByTestId('ota-update-notice')).toHaveLength(1);
    expect(StyleSheet.flatten(screen.getByTestId('ota-update-notice').props.style).maxHeight).toBeUndefined();
    expect(screen.getByText('Update ready — tap to restart')).toBeTruthy();
  });
});
