import { act, render, renderHook, screen } from '@testing-library/react-native';
import { Dimensions, Keyboard, Platform, Text, TextInput, type EmitterSubscription, type FocusEvent, type HostInstance, type KeyboardMetrics, type LayoutChangeEvent, type NativeScrollEvent, type NativeSyntheticEvent, type ScrollView, type TextInputChangeEvent, type View } from 'react-native';
import { INPUT_KEYBOARD_GAP, KeepInputAboveKeyboard, pageSheetTop, useKeepInputAboveKeyboard, useKeepInputProps, usePageSheetKeyboardOffset } from '../use-keep-input-above-keyboard';

const originalOs = Platform.OS;
const setOs = (os: typeof Platform.OS) => Object.defineProperty(Platform, 'OS', { value: os, configurable: true });
const setPad = (isPad: boolean) => Object.defineProperty(Platform, 'isPad', { value: isPad, configurable: true });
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

// The text grows a line; the hook measures it on the next frame, once the new height is laid out.
const grow = (hook: { result: { current: ReturnType<typeof useKeepInputAboveKeyboard> } }) => {
  act(() => { hook.result.current.inputProps.onContentSizeChange(); jest.runOnlyPendingTimers(); });
};

beforeEach(() => {
  jest.useFakeTimers();
  setOs('ios');
  setPad(false);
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
  setPad(false);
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
  grow(hook);
  expect(scrollTo).toHaveBeenLastCalledWith({ y: 300 + 320 + INPUT_KEYBOARD_GAP - keyboardTop, animated: false });
  // The next line scrolls on from where the last one left off, even before a scroll event reports it.
  frame.height = 340;
  frame.y = 300 - (300 + 320 + INPUT_KEYBOARD_GAP - keyboardTop);
  grow(hook);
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
  grow(hook);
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
  const inputProps = { onFocus: jest.fn(), onContentSizeChange: jest.fn(), onChange: jest.fn() };
  function Child() {
    const props = useKeepInputProps();
    return <Text>{props.onFocus === inputProps.onFocus ? 'provided' : 'none'}</Text>;
  }
  render(<><KeepInputAboveKeyboard value={inputProps}><Child /></KeepInputAboveKeyboard><Child /></>);
  expect(screen.getByText('provided')).toBeTruthy();
  expect(screen.getByText('none')).toBeTruthy();
});

const changed = (text: string) => ({ nativeEvent: { text } }) as TextInputChangeEvent;

it('keeps the caret in place while the user edits inside a tall box, and follows typing at its end', () => {
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  // 600pt tall: more than the 509pt between the scroll view's top and the keyboard.
  frame.y = 150;
  frame.height = 600;
  focus(hook);
  const afterFocus = 150 - scrollTop.y - INPUT_KEYBOARD_GAP;
  expect(scrollTo).toHaveBeenLastCalledWith({ y: afterFocus, animated: true });
  scrollTo.mockClear();
  frame.y = scrollTop.y + INPUT_KEYBOARD_GAP;
  // An edit before the end that wraps a line moves the caret down by that line: scroll by just that much, so the caret
  // stays where it was, rather than to the box's end. A first change after focus that says neither the caret nor the
  // text before it does the same.
  act(() => hook.result.current.inputProps.onChange(changed('First line\nSecond line')));
  frame.height = 620;
  grow(hook);
  expect(scrollTo).toHaveBeenLastCalledWith({ y: afterFocus + 20, animated: false });
  act(() => hook.result.current.inputProps.onChange(changed('First line\nAdded\nSecond line')));
  frame.y -= 20;
  frame.height = 650;
  grow(hook);
  expect(scrollTo).toHaveBeenLastCalledWith({ y: afterFocus + 20 + 30, animated: false });
  // Typing at the end: its end, where the caret is, comes into view.
  act(() => hook.result.current.inputProps.onChange(changed('First line\nAdded\nSecond line\nThird')));
  frame.y -= 30;
  frame.height = 670;
  grow(hook);
  expect(scrollTo).toHaveBeenLastCalledWith({ y: afterFocus + 20 + 30 + frame.y + 670 + INPUT_KEYBOARD_GAP - keyboardTop, animated: false });
});

it('cancels a pending reveal when the screen unmounts', () => {
  const cancel = jest.spyOn(globalThis, 'cancelAnimationFrame');
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  focused = fakeInput;
  act(() => hook.result.current.inputProps.onFocus());
  act(() => didShow?.());
  hook.unmount();
  expect(cancel).toHaveBeenCalledTimes(2);
  act(() => { jest.runOnlyPendingTimers(); });
  expect(scrollTo).not.toHaveBeenCalled();
});

describe('when a measure returns late', () => {
  let measured: ((x: number, y: number, width: number, height: number) => void) | undefined;
  const lateInput = { measureInWindow: ((callback) => { measured = callback; }) as Measure } as unknown as HostInstance;
  beforeEach(() => { measured = undefined; });

  it('does nothing once focus has moved to another input', () => {
    const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
    focus(hook, lateInput);
    focused = otherInput;
    act(() => measured?.(20, 500, 360, 140));
    expect(scrollTo).not.toHaveBeenCalled();
  });

  it('does nothing once the keyboard has closed and nothing has focus', () => {
    const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
    focus(hook, lateInput);
    focused = null;
    act(() => measured?.(20, 500, 360, 140));
    expect(scrollTo).not.toHaveBeenCalled();
  });

  it('does nothing once the scroll view has gone', () => {
    const gone = { current: scroll.current as ScrollView | null };
    const hook = renderHook(() => useKeepInputAboveKeyboard(gone));
    focus(hook, lateInput);
    gone.current = null;
    act(() => measured?.(20, 500, 360, 140));
    expect(scrollTo).not.toHaveBeenCalled();
  });

  it('does nothing once the screen has unmounted', () => {
    const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
    focus(hook, lateInput);
    hook.unmount();
    act(() => measured?.(20, 500, 360, 140));
    expect(scrollTo).not.toHaveBeenCalled();
  });
});

it('waits for a page sheet with no height yet instead of measuring from the bottom of the screen', () => {
  const sheet = { current: { measureInWindow: ((callback) => callback(0, 0, 0, 0)) as Measure } as unknown as View };
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll, sheet));
  focus(hook);
  expect(scrollTo).not.toHaveBeenCalled();
});

it('measures an iPad page sheet from the bottom-anchored top, which never leaves the input short', () => {
  setPad(true);
  const window = Dimensions.get('window').height;
  // On an iPad in portrait the page sheet ends at the screen's bottom edge, 200pt below its top less its height.
  const sheet = { current: { measureInWindow: ((callback) => callback(0, 0, 820, window - 200)) as Measure } as unknown as View };
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll, sheet));
  focus(hook);
  expect(scrollTo).toHaveBeenCalledWith({ y: 500 + 140 + INPUT_KEYBOARD_GAP - (keyboardTop - 200), animated: true });
});

it('places a page sheet on a phone and on an iPad, and none before it has a height', () => {
  const window = Dimensions.get('window').height;
  expect(pageSheetTop(0)).toBeNull();
  expect(pageSheetTop(window - 54)).toBe(54);
  setPad(true);
  expect(pageSheetTop(window - 42)).toBe(42);
  expect(pageSheetTop(window + 10)).toBe(0);
});

it('gives a page sheet keyboard avoiding view the sheet top as its offset', () => {
  const window = Dimensions.get('window').height;
  const layout = (height: number) => ({ nativeEvent: { layout: { x: 0, y: 0, width: 390, height } } }) as LayoutChangeEvent;
  const hook = renderHook(() => usePageSheetKeyboardOffset());
  expect(hook.result.current.keyboardVerticalOffset).toBe(0);
  act(() => hook.result.current.onSheetLayout(layout(0)));
  expect(hook.result.current.keyboardVerticalOffset).toBe(0);
  act(() => hook.result.current.onSheetLayout(layout(window - 47)));
  expect(hook.result.current.keyboardVerticalOffset).toBe(47);
});

it('hands bubbled focus and text changes to a scroll view whose callers own the inputs', () => {
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  const { bubbledProps, inputProps } = hook.result.current;
  expect(bubbledProps).toBe(inputProps);
  expect(typeof (bubbledProps as unknown as { onChange?: unknown }).onChange).toBe('function');
});

const changedAt = (text: string, caret: number) => ({ nativeEvent: { text, selection: { start: caret, end: caret } } }) as unknown as TextInputChangeEvent;
const focusedWith = (text: string) => ({ nativeEvent: { text } }) as unknown as FocusEvent;
// A Switch inside a sheet: its change bubbles to the sheet's scroll view with a value and no text.
const switched = (value: boolean) => ({ nativeEvent: { value, target: 7 } }) as unknown as TextInputChangeEvent;

it('ignores a bubbled Switch change before and after typing, and keeps following the text', () => {
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  const { bubbledProps } = hook.result.current;
  const onChange = (bubbledProps as unknown as { onChange: (event: TextInputChangeEvent) => void }).onChange;
  frame.y = 150;
  frame.height = 600;
  focused = fakeInput;
  act(() => { bubbledProps.onFocus?.(focusedWith('Draft')); jest.runOnlyPendingTimers(); });
  const afterFocus = 150 - scrollTop.y - INPUT_KEYBOARD_GAP;
  expect(scrollTo).toHaveBeenLastCalledWith({ y: afterFocus, animated: true });
  frame.y = scrollTop.y + INPUT_KEYBOARD_GAP;
  // Toggled before typing: no throw, and the next keystroke still compares against the text at focus.
  expect(() => act(() => onChange(switched(true)))).not.toThrow();
  expect(() => act(() => onChange(changed('Draft more')))).not.toThrow();
  frame.height = 620;
  grow(hook);
  // Typing at the end brings the end into view.
  expect(scrollTo).toHaveBeenLastCalledWith({ y: afterFocus + frame.y + 620 + INPUT_KEYBOARD_GAP - keyboardTop, animated: false });
  const afterTyping = afterFocus + frame.y + 620 + INPUT_KEYBOARD_GAP - keyboardTop;
  frame.y -= frame.y + 620 + INPUT_KEYBOARD_GAP - keyboardTop;
  // Toggled after typing: still no throw, and typing at the end keeps following.
  expect(() => act(() => onChange(switched(false)))).not.toThrow();
  act(() => onChange(changed('Draft more and more')));
  frame.height = 640;
  grow(hook);
  expect(scrollTo).toHaveBeenLastCalledWith({ y: afterTyping + 20, animated: false });
});

it('ignores bubbled focus while no text input has it', () => {
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  frame.y = 150;
  frame.height = 600;
  focus(hook);
  scrollTo.mockClear();
  frame.y = scrollTop.y + INPUT_KEYBOARD_GAP;
  act(() => hook.result.current.inputProps.onChange(changedAt('Draft', 5)));
  // A focusable control takes focus after the input has blurred: the input's state stays as it was.
  focused = null;
  act(() => { hook.result.current.inputProps.onFocus(); jest.runOnlyPendingTimers(); });
  focused = fakeInput;
  frame.height = 620;
  grow(hook);
  expect(scrollTo).toHaveBeenLastCalledWith({ y: 150 - scrollTop.y - INPUT_KEYBOARD_GAP + frame.y + 620 + INPUT_KEYBOARD_GAP - keyboardTop, animated: false });
});

it('follows the first line wrapped at the end of a tall pre-filled box, using the caret iOS reports', () => {
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  frame.y = 150;
  frame.height = 600;
  focus(hook);
  const afterFocus = 150 - scrollTop.y - INPUT_KEYBOARD_GAP;
  frame.y = scrollTop.y + INPUT_KEYBOARD_GAP;
  // The box's end is still under the keyboard after focus; the first keystroke at its end wraps a line.
  act(() => hook.result.current.inputProps.onChange(changedAt('Long draft x', 12)));
  frame.height = 620;
  grow(hook);
  expect(scrollTo).toHaveBeenLastCalledWith({ y: afterFocus + frame.y + 620 + INPUT_KEYBOARD_GAP - keyboardTop, animated: false });
  // A wrap with the caret before the end scrolls by the growth only.
  const atEnd = afterFocus + frame.y + 620 + INPUT_KEYBOARD_GAP - keyboardTop;
  frame.y -= frame.y + 620 + INPUT_KEYBOARD_GAP - keyboardTop;
  act(() => hook.result.current.inputProps.onChange(changedAt('Long xx draft x', 7)));
  frame.height = 640;
  grow(hook);
  expect(scrollTo).toHaveBeenLastCalledWith({ y: atEnd + 20, animated: false });
});

it('keeps a late measure of the input that lost focus from replacing the focused input height', () => {
  let measured: ((x: number, y: number, width: number, height: number) => void) | undefined;
  const lateInput = { measureInWindow: ((callback) => { measured = callback; }) as Measure } as unknown as HostInstance;
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  frame.y = 150;
  frame.height = 600;
  focus(hook, lateInput);
  focus(hook);
  scrollTo.mockClear();
  frame.y = scrollTop.y + INPUT_KEYBOARD_GAP;
  act(() => measured?.(20, 500, 360, 900));
  // Grew 20pt from its own 600pt, not from the other input's 900pt.
  frame.height = 620;
  grow(hook);
  expect(scrollTo).toHaveBeenLastCalledWith({ y: 150 - scrollTop.y - INPUT_KEYBOARD_GAP + 20, animated: false });
});

it('scrolls once when iOS reports the keyboard shown twice before the first scroll moves the input', () => {
  const hook = renderHook(() => useKeepInputAboveKeyboard(scroll));
  focused = fakeInput;
  metrics = undefined;
  act(() => { hook.result.current.inputProps.onFocus(); jest.runOnlyPendingTimers(); });
  metrics = { screenX: 0, screenY: keyboardTop, width: 440, height: 347 };
  // Both measure the input where it was: the second would scroll the same amount again, past where it needs to be.
  act(() => { didShow?.(); didShow?.(); jest.advanceTimersByTime(16); });
  const once = 500 + 140 + INPUT_KEYBOARD_GAP - keyboardTop;
  expect(scrollTo).toHaveBeenCalledTimes(1);
  expect(scrollTo).toHaveBeenLastCalledWith({ y: once, animated: true });
  // Once the scroll ends, the second measures afresh: the input already clears the keyboard.
  frame.y -= once;
  act(() => { jest.advanceTimersByTime(400); });
  expect(scrollTo).toHaveBeenCalledTimes(1);
  // A keyboard that grows after that is still followed.
  metrics = { screenX: 0, screenY: keyboardTop - 40, width: 440, height: 387 };
  act(() => { didShow?.(); jest.advanceTimersByTime(16); });
  expect(scrollTo).toHaveBeenLastCalledWith({ y: once + 40, animated: true });
});
