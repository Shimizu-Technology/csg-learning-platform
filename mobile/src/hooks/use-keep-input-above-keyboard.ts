import { createContext, useCallback, useContext, useEffect, useMemo, useRef, type RefObject } from 'react';
import { Dimensions, Keyboard, Platform, TextInput, type HostInstance, type NativeScrollEvent, type NativeSyntheticEvent, type ScrollView, type View } from 'react-native';

/** Room kept between the focused input's lower edge and the keyboard. */
export const INPUT_KEYBOARD_GAP = 12;

type KeepInputProps = { onFocus: () => void; onContentSizeChange: () => void };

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

  // On focus, animated, and never past the input's top: a box taller than the room above the keyboard keeps its first
  // line (and an empty box's caret) in view. As the text grows, instant and to its end, so typing stays visible and
  // quick typing never measures mid-scroll.
  const reveal = useCallback((growing: boolean) => {
    const node = input.current;
    const keyboard = Keyboard.metrics();
    if (Platform.OS !== 'ios' || !node || node !== TextInput.State.currentlyFocusedInput() || !keyboard) return;
    const measure = (sheetTop: number) => node.measureInWindow((_x, y, _width, height) => {
      const overlap = y + height + INPUT_KEYBOARD_GAP - (keyboard.screenY - sheetTop);
      const scroll = scrollRef.current;
      if (overlap <= 0 || !scroll) return;
      const scrollBy = (shift: number) => {
        if (shift <= 0) return;
        offset.current += shift;
        scroll.scrollTo({ y: offset.current, animated: !growing });
      };
      if (growing) scrollBy(overlap);
      else scroll.getNativeScrollRef()?.measureInWindow((_scrollX, scrollTop) => scrollBy(Math.min(overlap, y - scrollTop - INPUT_KEYBOARD_GAP)));
    });
    // A page sheet ends at the screen's bottom edge, so its top is the window height less its own.
    const sheet = sheetRef?.current;
    if (sheet) sheet.measureInWindow((_x, _y, _width, sheetHeight) => measure(Dimensions.get('window').height - sheetHeight));
    else measure(0);
  }, [scrollRef, sheetRef]);

  useEffect(() => {
    const subscription = Keyboard.addListener('keyboardDidShow', () => requestAnimationFrame(() => reveal(false)));
    return () => subscription.remove();
  }, [reveal]);

  // Spread scrollProps onto the scroll view and inputProps onto each input it keeps in view (or provide them with
  // KeepInputAboveKeyboard for inputs inside child components). A sheet whose callers own its inputs can instead give
  // its scroll view inputProps' handlers as onFocus and onContentSizeChange: focus bubbles up from any input inside.
  return useMemo(() => ({
    scrollProps: { onScroll: (event: NativeSyntheticEvent<NativeScrollEvent>) => { offset.current = event.nativeEvent.contentOffset.y; }, scrollEventThrottle: 16 },
    inputProps: {
      onFocus: () => { input.current = TextInput.State.currentlyFocusedInput(); requestAnimationFrame(() => reveal(false)); },
      onContentSizeChange: () => reveal(true),
    } satisfies KeepInputProps,
  }), [reveal]);
}

const KeepInputContext = createContext<KeepInputProps | null>(null);

/** Hands a scroll view's inputProps to inputs rendered by child components, such as an editor's fields. */
export const KeepInputAboveKeyboard = KeepInputContext.Provider;

/** The enclosing scroll view's inputProps, or none when nothing above keeps inputs in view. */
export function useKeepInputProps(): Partial<KeepInputProps> {
  return useContext(KeepInputContext) ?? {};
}
