import { fireEvent, render } from '@testing-library/react-native';
import { Platform, StyleSheet } from 'react-native';
import appConfig from '../../../app.json';
import { OtaRestartRow, OtaUpdateNotice, OtaUpdateProvider } from '../ota-update-notice';

const nativeAppName = appConfig.expo.name;
const mockBrand = { productName: 'CSG Learn' };

jest.mock('react-native-safe-area-context', () => ({
  useSafeAreaInsets: () => ({ top: 0, right: 0, bottom: 0, left: 0 }),
}));
jest.mock('@/hooks/use-ota-updates', () => ({
  useOtaUpdates: () => true,
}));
jest.mock('@/lib/brand', () => ({
  get brand() {
    return mockBrand;
  },
}));

describe('OtaUpdateNotice branding', () => {
  const originalOs = Platform.OS;

  afterEach(() => {
    mockBrand.productName = 'CSG Learn';
    Object.defineProperty(Platform, 'OS', { value: originalOs, configurable: true });
  });

  it('names the installed app, which is what the app switcher shows', () => {
    Object.defineProperty(Platform, 'OS', { value: 'ios', configurable: true });
    const ios = render(<OtaUpdateNotice />);
    expect(ios.getByText(`Swipe ${nativeAppName} away in the app switcher, then reopen it.`, { exact: false })).toBeTruthy();
    ios.unmount();

    Object.defineProperty(Platform, 'OS', { value: 'android', configurable: true });
    const android = render(<OtaUpdateNotice />);
    expect(android.getByText(`Close ${nativeAppName} from recent apps, then reopen it.`, { exact: false })).toBeTruthy();
  });

  it('keeps the app name when the school has its own product name', () => {
    mockBrand.productName = 'Actualize Learn';
    Object.defineProperty(Platform, 'OS', { value: 'ios', configurable: true });
    const ios = render(<OtaUpdateNotice />);
    expect(ios.getByText(`Swipe ${nativeAppName} away in the app switcher, then reopen it.`, { exact: false })).toBeTruthy();
    expect(ios.queryByText(/Actualize Learn|CSG Learn/)).toBeNull();
  });
});

it('puts the notice in layout and keeps the restart row after dismissal', () => {
  const screen = render(<OtaUpdateProvider><OtaRestartRow /></OtaUpdateProvider>);
  expect(StyleSheet.flatten(screen.getByTestId('ota-update-overlay').props.style).position).toBeUndefined();
  fireEvent.press(screen.getByText('Later'));
  expect(screen.queryByText('Update ready')).toBeNull();
  expect(screen.getByText('Update ready — tap to restart')).toBeTruthy();
});
