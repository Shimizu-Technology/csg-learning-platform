import { fireEvent, render } from '@testing-library/react-native';
import { expectKeptAboveKeyboard } from '@/test-utils/keyboard';

jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? true : () => null }));
// eslint-disable-next-line import/first
import { SchoolPicker } from '../school-picker';

const school = { id: 1, slug: 'csg', name: 'Code School of Guam', short_name: 'CSG', logo_url: null, accent_color: null };

it('keeps the school code above the keyboard, with Continue working in one tap', () => {
  const onSelect = jest.fn();
  const screen = render(<SchoolPicker schools={[]} onSelect={onSelect} />);
  const scroll = expectKeptAboveKeyboard(screen.getByLabelText('School code'));
  expect({ insets: scroll.props.automaticallyAdjustKeyboardInsets, taps: scroll.props.keyboardShouldPersistTaps }).toEqual({ insets: true, taps: 'handled' });
  expect(screen.getByText('School code').props.maxFontSizeMultiplier).toBeDefined();
  fireEvent.changeText(screen.getByLabelText('School code'), 'csg');
  fireEvent.press(screen.getByTestId('school-slug-submit'));
  expect(onSelect).toHaveBeenCalledWith({ slug: 'csg' });
});

it('keeps the manual school code below the school list above the keyboard', () => {
  const screen = render(<SchoolPicker schools={[school]} onSelect={jest.fn()} />);
  fireEvent.press(screen.getByTestId('school-picker-manual-toggle'));
  expectKeptAboveKeyboard(screen.getByLabelText('School code'));
});
