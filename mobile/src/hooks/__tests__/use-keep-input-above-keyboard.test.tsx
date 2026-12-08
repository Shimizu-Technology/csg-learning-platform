import { act, render, renderHook, screen } from '@testing-library/react-native';
import { Dimensions, Keyboard, Platform, Text, TextInput, type EmitterSubscription, type HostInstance, type KeyboardMetrics, type NativeScrollEvent, type NativeSyntheticEvent, type ScrollView, type View } from 'react-native';
import { INPUT_KEYBOARD_GAP, KeepInputAboveKeyboard, useKeepInputAboveKeyboard, useKeepInputProps } from '../use-keep-input-above-keyboard';

const originalOs = Platform.OS;
const setOs = (os: typeof Platform.OS) => Object.defineProperty(Platform, 'OS', { value: os, configurable: true });
const keyboardTop = 609;
let metrics: KeyboardMetrics | undefined;
let didShow: (() => void) | undefined;
type Measure = (callback: (x: number, y: number, width: number, height: number) => void) => void;

// Each input's frame in window points: its top edge and height.
const frame = { y: 500, height: 140 };
const fakeInput = { measureInWindow: ((callback) => callback(20, frame.y, 360, frame.height)) as Measure } as unknown as HostInstance;
const otherInput = { measureInWindow: ((callback) => callback(20, 560, 360, 140)) as Measure } as unknown as HostInstance;
// The scroll view's top edge in window points.
const scrollTop = { y: 100 };
let focused: HostInstance | null = null;
const scrollTo = jest.fn();
const scroll = { current: { scrollTo, getNativeScrollRef: () => ({ measureInWindow: ((callback) => callback(0, scrollTop.y, 440, 800)) as Measure }) } as unknown as ScrollView };
const scrolled = (y: number) => ({ nativeEvent: { contentOffset: { x: 0, y } } }) as NativeSyntheticEvent<NativeScrollEvent>;
// Focuses an input the way TextInput does: it becomes the focused input, then its onFocus runs.
const focus = (hook: { result: { current: ReturnType<typeof useKeepInputAboveKeyboard> } }, node = fakeInput) => {
  focused = node;
  act(() => { hook.result.current.inputProps.onFocus(); jest.runOnlyPendingTimers(); });
};

beforeEach(() => {
  jest.useFakeTimers();
  setOs('ios');
  frame.y = 500;
  frame.height = 140;
  scrollTop.y = 100;
  focused = null;
  metrics = { screenX: 0, screenY: keyboardTop, width: 440, height: 347 };
  scrollTo.mockClear();
  jest.spyOn(TextInput.State, 'currentlyFocusedInput').mockImplementation(() => focused as HostInstance);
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
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  act(() => hook.result.current.scrollProps.onScroll(scrolled(300)));
  focus(hook);
  // No keyboard yet: nothing to clear.
  expect(scrollTo).not.toHaveBeenCalled();
  metrics = { screenX: 0, screenY: keyboardTop, width: 440, height: 347 };
  act(() => { didShow?.(); jest.runOnlyPendingTimers(); });
  // 500 + 140 + gap would end below the keyboard's 609pt top; scroll exactly that much further.
  expect(scrollTo).toHaveBeenCalledWith({ y: 300 + 500 + 140 + INPUT_KEYBOARD_GAP - keyboardTop, animated: true });
});

it('keeps the top of an input taller than the room above the keyboard in view', () => {
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  frame.y = 400;
  frame.height = 600;
  focus(hook);
  // Its end would need 403pt, but its top (and an empty box's caret) may only rise to the scroll view's top.
  expect(scrollTo).toHaveBeenCalledWith({ y: 400 - scrollTop.y - INPUT_KEYBOARD_GAP, animated: true });
});

it('follows the text as it grows a line, without animating mid-typing', () => {
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  frame.y = 300;
  focus(hook);
  // Already clear of the keyboard: stay put.
  expect(scrollTo).not.toHaveBeenCalled();
  frame.height = 320;
  act(() => hook.result.current.inputProps.onContentSizeChange());
  expect(scrollTo).toHaveBeenLastCalledWith({ y: 300 + 320 + INPUT_KEYBOARD_GAP - keyboardTop, animated: false });
  // The next line scrolls on from where the last one left off, even before a scroll event reports it.
  frame.height = 340;
  frame.y = 300 - (300 + 320 + INPUT_KEYBOARD_GAP - keyboardTop);
  act(() => hook.result.current.inputProps.onContentSizeChange());
  expect(scrollTo).toHaveBeenLastCalledWith({ y: 300 + 340 + INPUT_KEYBOARD_GAP - keyboardTop, animated: false });
});

it('serves every input in a form, measuring the one that has focus', () => {
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  frame.y = 200;
  focus(hook);
  expect(scrollTo).not.toHaveBeenCalled();
  focus(hook, otherInput);
  expect(scrollTo).toHaveBeenCalledWith({ y: 560 + 140 + INPUT_KEYBOARD_GAP - keyboardTop, animated: true });
});

it('ignores growth after the input loses focus', () => {
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  focus(hook);
  scrollTo.mockClear();
  focused = null;
  act(() => hook.result.current.inputProps.onContentSizeChange());
  act(() => { didShow?.(); jest.runOnlyPendingTimers(); });
  expect(scrollTo).not.toHaveBeenCalled();
});

it('measures from the top of a page sheet, which sits below the top of the screen', () => {
  const window = Dimensions.get('window').height;
  const sheet = { current: { measureInWindow: ((callback) => callback(0, 0, 440, window - 54)) as Measure } as unknown as View };
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll, sheet));
  focus(hook);
  // The keyboard's top is 54pt higher in the sheet's own coordinates.
  expect(scrollTo).toHaveBeenCalledWith({ y: 500 + 140 + INPUT_KEYBOARD_GAP - (keyboardTop - 54), animated: true });
});

it('leaves Android to its ScrollView, which already follows the focused caret', () => {
  setOs('android');
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  focus(hook);
  act(() => { didShow?.(); jest.runOnlyPendingTimers(); });
  expect(scrollTo).not.toHaveBeenCalled();
});

it('hands the input props to child components, and none outside a provider', () => {
  const inputProps = { onFocus: jest.fn(), onContentSizeChange: jest.fn() };
  function Child() {
    const props = useKeepInputProps();
    return <Text>{props.onFocus === inputProps.onFocus ? 'provided' : 'none'}</Text>;
  }
  render(<><KeepInputAboveKeyboard value={inputProps}><Child /></KeepInputAboveKeyboard><Child /></>);
  expect(screen.getByText('provided')).toBeTruthy();
  expect(screen.getByText('none')).toBeTruthy();
});
