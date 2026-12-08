import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type RefObject } from 'react';
import { Dimensions, Keyboard, Platform, TextInput, type HostInstance, type LayoutChangeEvent, type NativeScrollEvent, type NativeSyntheticEvent, type ScrollView, type ScrollViewProps, type TextInputChangeEvent, type View } from 'react-native';

/** Room kept between the focused input's lower edge and the keyboard. */
export const INPUT_KEYBOARD_GAP = 12;

/** The scroll view each hook's onFocus keeps inputs in, so tests can prove an input serves the scroll view it sits in. */
export const keepInputScrollViews = new WeakMap<object, RefObject<ScrollView | null>>();

type KeepInputProps = { onFocus: () => void; onContentSizeChange: () => void; onChange: (event: TextInputChangeEvent) => void };

/**
 * Where a page sheet's top edge sits on screen, given its laid-out height. Views inside a page-sheet Modal measure from
 * that edge, not the screen's top, and nothing inside the sheet can measure the edge itself. A page sheet ends at the
 * screen's bottom edge on a phone and on an iPad in portrait (checked on the simulator). Should one float above the
 * bottom, this puts its top lower than it is, so inputs scroll a little further than needed, never too little.
 * Null until the sheet has a height.
 */
export function pageSheetTop(sheetHeight: number) {
  if (!(sheetHeight > 0)) return null;
  return Math.max(0, Dimensions.get('window').height - sheetHeight);
}

/**
 * A KeyboardAvoidingView inside a page sheet measures its frame from the sheet's top, so without an offset it leaves
 * the sheet's last controls behind the keyboard. Put onSheetLayout on the sheet's root view and pass
 * keyboardVerticalOffset to the KeyboardAvoidingView.
 */
export function usePageSheetKeyboardOffset() {
  const [keyboardVerticalOffset, setOffset] = useState(0);
  const onSheetLayout = useCallback((event: LayoutChangeEvent) => {
    const top = pageSheetTop(event.nativeEvent.layout.height);
    if (top !== null) setOffset(top);
  }, []);
  return { keyboardVerticalOffset, onSheetLayout };
}

/** Whether an edit from `before` to `after` changed the end of the text, where the caret then sits. */
function editedAtEnd(before: string, after: string) {
  let prefix = 0;
  while (prefix < before.length && prefix < after.length && before[prefix] === after[prefix]) prefix += 1;
  return prefix === before.length || prefix === after.length || before[before.length - 1] !== after[after.length - 1];
}

/**
 * Keeps a scroll view's inputs fully above the keyboard while one is focused: when the keyboard opens and each time
 * the text grows a line. The grading screen does the same on keyboardDidShow; this scrolls to the input instead of
 * the end, so the caret stays in view when actions follow the input. Give the scroll view
 * `automaticallyAdjustKeyboardInsets` (or wrap it in a KeyboardAvoidingView) too: on the New Architecture that adds
 * the room to scroll but never scrolls to the input itself. Android's ScrollView already follows the focused caret,
 * so this is iOS-only. Inside a page-sheet Modal, pass the sheet's root view: the sheet measures from its own top,
 * below the screen's.
 */
export function useKeepInputAboveKeyboard(scrollRef: RefObject<ScrollView | null>, sheetRef?: RefObject<View | null>) {
  const offset = useRef(0);
  // The input this scroll view kept in view last. Taken on focus, so one inputProps can serve every input in a form.
  const input = useRef<HostInstance | null>(null);
  // The focused input's text as of its last change, and whether that change was at the end, where the caret then is.
  const text = useRef<string | null>(null);
  const typingAtEnd = useRef(false);
  // The focused input's height when last measured, to tell how much a change grew it.
  const inputHeight = useRef<number | null>(null);
  const frames = useRef(new Set<number>());
  const mounted = useRef(true);

  // On focus, animated, and never past the input's top: a box taller than the room above the keyboard keeps its first
  // line (and an empty box's caret) in view. As the text grows, instant, so quick typing never measures mid-scroll:
  // typing at the end brings the end, where the caret is, into view; an edit elsewhere scrolls only by what it grew, so
  // the caret, which moved down with it, stays where it was on screen. Both wait a frame: the size event can arrive
  // before the new height is laid out, and measuring then misses the new line.
  const reveal = useCallback((growing: boolean) => {
    const node = input.current;
    const keyboard = Keyboard.metrics();
    // Each step re-checks these: focus can move, the keyboard can close or the screen unmount before a measure returns.
    const scrollView = () => mounted.current && node && node === TextInput.State.currentlyFocusedInput() ? scrollRef.current : null;
    if (Platform.OS !== 'ios' || !node || !keyboard || !scrollView()) return;
    const measure = (sheetTop: number) => node.measureInWindow((_x, y, _width, height) => {
      const grown = inputHeight.current === null ? 0 : height - inputHeight.current;
      inputHeight.current = height;
      const overlap = y + height + INPUT_KEYBOARD_GAP - (keyboard.screenY - sheetTop);
      const current = scrollView();
      if (overlap <= 0 || !current) return;
      current.getNativeScrollRef()?.measureInWindow((_scrollX, scrollTop) => {
        const scroll = scrollView();
        const shift = !growing ? Math.min(overlap, y - scrollTop - INPUT_KEYBOARD_GAP) : typingAtEnd.current ? overlap : Math.min(overlap, grown);
        if (!scroll || shift <= 0) return;
        offset.current += shift;
        scroll.scrollTo({ y: offset.current, animated: !growing });
      });
    });
    const sheet = sheetRef?.current;
    if (!sheet) measure(0);
    else sheet.measureInWindow((_x, _y, _width, sheetHeight) => {
      const top = pageSheetTop(sheetHeight);
      if (top !== null) measure(top);
    });
  }, [scrollRef, sheetRef]);

  const nextFrame = useCallback((growing: boolean) => {
    const frame = requestAnimationFrame(() => { frames.current.delete(frame); reveal(growing); });
    frames.current.add(frame);
  }, [reveal]);

  useEffect(() => {
    mounted.current = true;
    const pending = frames.current;
    const subscription = Keyboard.addListener('keyboardDidShow', () => nextFrame(false));
    return () => {
      mounted.current = false;
      subscription.remove();
      pending.forEach(cancelAnimationFrame);
      pending.clear();
    };
  }, [nextFrame]);

  // Spread scrollProps onto the scroll view and inputProps onto each input it keeps in view (or provide them with
  // KeepInputAboveKeyboard for inputs inside child components). A sheet whose callers own its inputs can instead spread
  // bubbledProps onto its scroll view: focus and text changes bubble up from any input inside, and the scroll view's
  // content grows with the input.
  const props = useMemo(() => {
    const inputProps = {
      onFocus: () => {
        input.current = TextInput.State.currentlyFocusedInput();
        text.current = null;
        typingAtEnd.current = false;
        inputHeight.current = null;
        nextFrame(false);
      },
      onContentSizeChange: () => nextFrame(true),
      onChange: (event: TextInputChangeEvent) => {
        const next = event.nativeEvent.text;
        typingAtEnd.current = text.current !== null && editedAtEnd(text.current, next);
        text.current = next;
      },
    } satisfies KeepInputProps;
    // A ScrollView's props don't list onChange, but React Native hands it the bubbled text change all the same.
    const bubbledProps = inputProps as unknown as Pick<ScrollViewProps, 'onFocus' | 'onContentSizeChange'>;
    return {
      scrollProps: { onScroll: (event: NativeSyntheticEvent<NativeScrollEvent>) => { offset.current = event.nativeEvent.contentOffset.y; }, scrollEventThrottle: 16 },
      inputProps,
      bubbledProps,
    };
  }, [nextFrame]);
  useEffect(() => { keepInputScrollViews.set(props.inputProps.onFocus, scrollRef); }, [props, scrollRef]);
  return props;
}

const KeepInputContext = createContext<KeepInputProps | null>(null);

/**
 * Hands a scroll view's inputProps to inputs rendered by child components, such as an editor's fields. Context crosses
 * Modal boundaries, so `@/components/ui/modal` resets it to null: a sheet's inputs never scroll the screen behind it.
 */
export const KeepInputAboveKeyboard = KeepInputContext.Provider;

/** The enclosing scroll view's inputProps, or none when nothing above keeps inputs in view. */
export function useKeepInputProps(): Partial<KeepInputProps> {
  return useContext(KeepInputContext) ?? {};
}
