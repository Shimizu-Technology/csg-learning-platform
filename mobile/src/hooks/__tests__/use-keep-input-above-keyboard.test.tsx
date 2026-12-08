import { act, renderHook } from '@testing-library/react-native';
import { Dimensions, Keyboard, Platform, type EmitterSubscription, type KeyboardMetrics, type NativeScrollEvent, type NativeSyntheticEvent, type ScrollView, type TextInput, type View } from 'react-native';
import { INPUT_KEYBOARD_GAP, useKeepInputAboveKeyboard } from '../use-keep-input-above-keyboard';

const originalOs = Platform.OS;
const setOs = (os: typeof Platform.OS) => Object.defineProperty(Platform, 'OS', { value: os, configurable: true });
const keyboardTop = 609;
let metrics: KeyboardMetrics | undefined;
let didShow: (() => void) | undefined;

// The input's frame in window points: its top edge and height.
const frame = { y: 500, height: 140 };
const fakeInput = { measureInWindow: (callback: (x: number, y: number, width: number, height: number) => void) => callback(20, frame.y, 360, frame.height) } as unknown as TextInput;
const scrollTo = jest.fn();
const scroll = { current: { scrollTo } as unknown as ScrollView };
const scrolled = (y: number) => ({ nativeEvent: { contentOffset: { x: 0, y } } }) as NativeSyntheticEvent<NativeScrollEvent>;
// Renders the hook with the input mounted, as spreading inputProps onto a TextInput would.
function mount(sheet?: { current: View }) {
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll, sheet));
  (hook.result.current.inputProps.ref as { current: TextInput | null }).current = fakeInput;
  return hook;
}

beforeEach(() => {
  jest.useFakeTimers();
  setOs('ios');
  frame.y = 500;
  frame.height = 140;
  metrics = { screenX: 0, screenY: keyboardTop, width: 440, height: 347 };
  scrollTo.mockClear();
  jest.spyOn(Keyboard, 'metrics').mockImplementation(() => metrics);
  jest.spyOn(Keyboard, 'addListener').mockImplementation((event, listener) => {
    if (event === 'keyboardDidShow') didShow = listener as () => void;
    return { remove: jest.fn() } as unknown as EmitterSubscription;
  });
});

afterEach(() => {
  setOs(originalOs);
  jest.useRealTimers();
  jest.restoreAllMocks();
});

it('scrolls the focused input fully above the keyboard when the keyboard opens', () => {
  metrics = undefined;
  const { result } = mount();
  act(() => result.current.scrollProps.onScroll(scrolled(300)));
  act(() => { result.current.inputProps.onFocus(); jest.runOnlyPendingTimers(); });
  // No keyboard yet: nothing to clear.
  expect(scrollTo).not.toHaveBeenCalled();
  metrics = { screenX: 0, screenY: keyboardTop, width: 440, height: 347 };
  act(() => { didShow?.(); jest.runOnlyPendingTimers(); });
  // 500 + 140 + gap would end below the keyboard's 609pt top; scroll exactly that much further.
  expect(scrollTo).toHaveBeenCalledWith({ y: 300 + 500 + 140 + INPUT_KEYBOARD_GAP - keyboardTop, animated: true });
});

it('follows the text as it grows a line, without animating mid-typing', () => {
  const { result } = mount();
  frame.y = 300;
  act(() => { result.current.inputProps.onFocus(); jest.runOnlyPendingTimers(); });
  // Already clear of the keyboard: stay put.
  expect(scrollTo).not.toHaveBeenCalled();
  frame.height = 320;
  act(() => result.current.inputProps.onContentSizeChange());
  expect(scrollTo).toHaveBeenLastCalledWith({ y: 300 + 320 + INPUT_KEYBOARD_GAP - keyboardTop, animated: false });
  // The next line scrolls on from where the last one left off, even before a scroll event reports it.
  frame.height = 340;
  frame.y = 300 - (300 + 320 + INPUT_KEYBOARD_GAP - keyboardTop);
  act(() => result.current.inputProps.onContentSizeChange());
  expect(scrollTo).toHaveBeenLastCalledWith({ y: 300 + 340 + INPUT_KEYBOARD_GAP - keyboardTop, animated: false });
});

it('ignores growth after the input loses focus', () => {
  const { result } = mount();
  act(() => { result.current.inputProps.onBlur(); });
  act(() => result.current.inputProps.onContentSizeChange());
  expect(scrollTo).not.toHaveBeenCalled();
});

it('measures from the top of a page sheet, which sits below the top of the screen', () => {
  const window = Dimensions.get('window').height;
  const sheet = { current: { measureInWindow: (callback: (x: number, y: number, width: number, height: number) => void) => callback(0, 0, 440, window - 54) } as unknown as View };
  const { result } = mount(sheet);
  act(() => { result.current.inputProps.onFocus(); jest.runOnlyPendingTimers(); });
  // The keyboard's top is 54pt higher in the sheet's own coordinates.
  expect(scrollTo).toHaveBeenCalledWith({ y: 500 + 140 + INPUT_KEYBOARD_GAP - (keyboardTop - 54), animated: true });
});

it('leaves Android to its ScrollView, which already follows the focused caret', () => {
  setOs('android');
  const { result } = mount();
  act(() => { result.current.inputProps.onFocus(); jest.runOnlyPendingTimers(); });
  act(() => { didShow?.(); jest.runOnlyPendingTimers(); });
  expect(scrollTo).not.toHaveBeenCalled();
});
