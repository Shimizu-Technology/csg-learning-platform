import { ScrollView } from 'react-native';
import type { ReactTestInstance } from 'react-test-renderer';

/** The vertical ScrollView an input scrolls with. */
export function scrollAround(input: ReactTestInstance) {
  let node = input.parent;
  while (node && (node.type !== ScrollView || node.props.horizontal)) node = node.parent;
  if (!node) throw new Error('The input is not inside a vertical ScrollView');
  return node;
}

/**
 * Asserts useKeepInputAboveKeyboard keeps the input clear of the keyboard: its scroll view tracks its offset, and the
 * input reports focus and growth to it, on the input itself or as focus bubbles up to the scroll view.
 */
export function expectKeptAboveKeyboard(input: ReactTestInstance) {
  const scroll = scrollAround(input);
  expect(typeof scroll.props.onScroll).toBe('function');
  const bubbled = typeof scroll.props.onFocus === 'function' && typeof scroll.props.onContentSizeChange === 'function';
  if (!bubbled) {
    expect(typeof input.props.onFocus).toBe('function');
    expect(typeof input.props.onContentSizeChange).toBe('function');
  }
  return scroll;
}
