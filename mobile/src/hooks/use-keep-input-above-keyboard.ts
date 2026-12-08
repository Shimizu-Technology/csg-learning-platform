import { useCallback, useEffect, useMemo, useRef, type RefObject } from 'react';
import { Dimensions, Keyboard, Platform, type NativeScrollEvent, type NativeSyntheticEvent, type ScrollView, type TextInput, type View } from 'react-native';

/** Room kept between the focused input's lower edge and the keyboard. */
export const INPUT_KEYBOARD_GAP = 12;

/**
 * Keeps a scroll view's input fully above the keyboard while it is focused: when the keyboard opens and each time the
 * text grows a line. The grading screen does the same on keyboardDidShow; this scrolls to the input instead of
 * the end, so the caret stays in view when actions follow the input. Give the scroll view
 * `automaticallyAdjustKeyboardInsets` too: on the New Architecture that prop adds the room to scroll but never
 * scrolls to the input itself. Android's ScrollView already follows the focused caret, so this is iOS-only.
 * Inside a page-sheet Modal, pass the sheet's root view: the sheet measures from its own top, below the screen's.
 */
export function useKeepInputAboveKeyboard(scrollRef: RefObject<ScrollView | null>, sheetRef?: RefObject<View | null>) {
  const offset = useRef(0);
  const input = useRef<TextInput>(null);
  const focused = useRef(false);

  // Animated once the keyboard is up; instant as the text grows, so quick typing never measures mid-scroll.
  const reveal = useCallback((animated: boolean) => {
    const node = input.current;
    const keyboard = Keyboard.metrics();
    if (Platform.OS !== 'ios' || !focused.current || !node || !keyboard) return;
    const measure = (sheetTop: number) => node.measureInWindow((_x, y, _width, height) => {
      const overlap = y + height + INPUT_KEYBOARD_GAP - (keyboard.screenY - sheetTop);
      if (overlap <= 0) return;
      offset.current += overlap;
      scrollRef.current?.scrollTo({ y: offset.current, animated });
    });
    // A page sheet ends at the screen's bottom edge, so its top is the window height less its own.
    const sheet = sheetRef?.current;
    if (sheet) sheet.measureInWindow((_x, _y, _width, sheetHeight) => measure(Dimensions.get('window').height - sheetHeight));
    else measure(0);
  }, [scrollRef, sheetRef]);

  useEffect(() => {
    const subscription = Keyboard.addListener('keyboardDidShow', () => requestAnimationFrame(() => reveal(true)));
    return () => subscription.remove();
  }, [reveal]);

  // Spread scrollProps onto the scroll view and inputProps onto the one input it keeps in view.
  return useMemo(() => ({
    scrollProps: { onScroll: (event: NativeSyntheticEvent<NativeScrollEvent>) => { offset.current = event.nativeEvent.contentOffset.y; }, scrollEventThrottle: 16 },
    inputProps: {
      ref: input,
      onFocus: () => { focused.current = true; requestAnimationFrame(() => reveal(true)); },
      onBlur: () => { focused.current = false; },
      onContentSizeChange: () => reveal(false),
    },
  }), [reveal]);
}
