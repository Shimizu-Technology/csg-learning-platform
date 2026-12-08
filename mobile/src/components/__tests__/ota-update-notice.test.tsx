import { act, fireEvent, render } from '@testing-library/react-native';
import { AccessibilityInfo, Dimensions, Keyboard, Platform, StyleSheet, Text, TextInput, type EmitterSubscription, type KeyboardEventName } from 'react-native';
import appConfig from '../../../app.json';
import { AppRecovery } from '../app-recovery';
import { OTA_NOTICE_HEADER_CLEARANCE, OTA_NOTICE_MAX_HEIGHT_RATIO, OtaRestartRow, OtaUpdateNotice, OtaUpdateProvider, otaNoticeMaxHeight } from '../ota-update-notice';

const nativeAppName = appConfig.expo.name;
const mockBrand = { productName: 'CSG Learn' };
let mockReady = true;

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

  it('floats above the given bottom chrome without covering the header', () => {
    const screen = render(<OtaUpdateProvider><Text>Tab root</Text><OtaUpdateNotice bottomOffset={96} /></OtaUpdateProvider>);
    const style = StyleSheet.flatten(screen.getByTestId('ota-update-overlay').props.style);
    expect(style).toMatchObject({ position: 'absolute', bottom: 96, left: 15, right: 16 });
    // Capped well short of the window, so even the largest text scrolls inside the card instead of reaching the header.
    expect(OTA_NOTICE_MAX_HEIGHT_RATIO).toBeLessThanOrEqual(0.4);
    expect(style.maxHeight).toBeGreaterThan(0);
    expect(screen.getByText('Tab root')).toBeTruthy();
  });

  it('stops short of the header when other bottom chrome pushes it up on a small screen', () => {
    // iPhone SE window (667pt, 20pt status bar) with a tall cohort notice stacked under the card.
    expect(otaNoticeMaxHeight(667, 420, 20)).toBe(667 - 420 - 20 - OTA_NOTICE_HEADER_CLEARANCE);
    expect(otaNoticeMaxHeight(667, 420, 20) + 420 + 20 + OTA_NOTICE_HEADER_CLEARANCE).toBeLessThanOrEqual(667);
    // With room to spare, the ratio still caps it.
    expect(otaNoticeMaxHeight(667, 96, 20)).toBe(Math.round(667 * OTA_NOTICE_MAX_HEIGHT_RATIO));
    // Never so short that "Later" and a line of copy stop fitting; the copy scrolls instead.
    expect(otaNoticeMaxHeight(568, 500, 20)).toBe(120);

    const { height } = Dimensions.get('window');
    const bottomOffset = height - 300;
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice bottomOffset={bottomOffset} /></OtaUpdateProvider>);
    const style = StyleSheet.flatten(screen.getByTestId('ota-update-overlay').props.style);
    expect(style.maxHeight).toBe(otaNoticeMaxHeight(height, bottomOffset, 47));
    expect(style.maxHeight).toBeLessThan(Math.round(height * OTA_NOTICE_MAX_HEIGHT_RATIO));
  });

  it('sits above the home indicator by default and flows inline on the error fallback', () => {
    const floating = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    expect(StyleSheet.flatten(floating.getByTestId('ota-update-overlay').props.style)).toMatchObject({ position: 'absolute', bottom: 46 });
    floating.unmount();
    const inline = render(<OtaUpdateProvider><OtaUpdateNotice inline /></OtaUpdateProvider>);
    expect(StyleSheet.flatten(inline.getByTestId('ota-update-overlay').props.style).position).toBeUndefined();
  });

  it.each([['ios', 'keyboardWillShow', 'keyboardWillHide'], ['android', 'keyboardDidShow', 'keyboardDidHide']] as const)('hides on %s while the keyboard is open and returns after it closes', (os, showEvent, hideEvent) => {
    setOs(os);
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    expect(screen.getByText('Update ready')).toBeTruthy();
    emitKeyboard(showEvent);
    expect(screen.queryByTestId('ota-update-overlay')).toBeNull();
    emitKeyboard(hideEvent);
    expect(screen.getByText('Update ready')).toBeTruthy();
  });

  it('settles on iOS did-show and did-hide events when the will events are missed', () => {
    setOs('ios');
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    // Mounted mid-animation: only the did event arrives.
    emitKeyboard('keyboardDidShow');
    expect(screen.queryByTestId('ota-update-overlay')).toBeNull();
    emitKeyboard('keyboardDidHide');
    expect(screen.getByText('Update ready')).toBeTruthy();
    // An interactive drag-to-dismiss that springs back reports the keyboard as shown again.
    emitKeyboard('keyboardWillShow');
    emitKeyboard('keyboardWillHide');
    emitKeyboard('keyboardDidShow');
    expect(screen.queryByTestId('ota-update-overlay')).toBeNull();
    screen.unmount();
    expect([...keyboardListeners.values()].every((listeners) => listeners.size === 0)).toBe(true);
  });

  it('starts hidden when it mounts while the keyboard is already open', () => {
    jest.spyOn(Keyboard, 'isVisible').mockReturnValue(true);
    const screen = render(<OtaUpdateProvider><OtaUpdateNotice /></OtaUpdateProvider>);
    expect(screen.queryByTestId('ota-update-overlay')).toBeNull();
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
    expect(screen.queryByTestId('ota-update-overlay')).toBeNull();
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
    expect(screen.queryByTestId('ota-update-overlay')).toBeNull();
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
