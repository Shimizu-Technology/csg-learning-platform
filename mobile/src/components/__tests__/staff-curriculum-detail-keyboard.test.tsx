import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { render } from '@testing-library/react-native';
import { Dimensions, StyleSheet } from 'react-native';
import { expectKeptAboveKeyboard } from '@/test-utils/keyboard';

jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? true : () => null }));
jest.mock('expo-router', () => ({ useLocalSearchParams: () => ({ id: '1' }), usePathname: () => '/', useRouter: () => ({ canGoBack: () => false, back: jest.fn(), push: jest.fn(), replace: jest.fn() }) }));
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({ user: { id: 7, is_staff: true, is_admin: false, role: 'instructor' }, api: {} }) }));
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: () => ({ demo: true }) }));
// eslint-disable-next-line import/first
import StaffCurriculumScreen from '../../app/(app)/staff/curriculum/[id]';

let client: QueryClient;
beforeEach(() => { client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity } } }); });
afterEach(() => client.clear());

it('keeps the curriculum search above the keyboard below a header that stops growing', async () => {
  const screen = render(<QueryClientProvider client={client}><StaffCurriculumScreen /></QueryClientProvider>);
  const search = await screen.findByLabelText('Search curriculum');
  const scroll = expectKeptAboveKeyboard(search);
  expect({ insets: scroll.props.automaticallyAdjustKeyboardInsets, taps: scroll.props.keyboardShouldPersistTaps }).toEqual({ insets: true, taps: 'handled' });
  for (const text of ['CONTENT', 'STAFF TOOLS']) expect(screen.getByText(text).props.maxFontSizeMultiplier).toBeDefined();
});

it('stacks the staff tools pill and the curriculum status under their text at large text sizes', async () => {
  const window = Dimensions.get('window');
  Dimensions.set({ window: { ...window, fontScale: 3 }, screen: { ...Dimensions.get('screen'), fontScale: 3 } });
  try {
    const screen = render(<QueryClientProvider client={client}><StaffCurriculumScreen /></QueryClientProvider>);
    await screen.findByLabelText('Search curriculum');
    // Beside the name, the pill squeezed the kicker and name to a few letters; beside the eyebrow, the status ran off the card.
    const pill = StyleSheet.flatten(screen.getByText('STAFF TOOLS').parent?.parent?.props.style);
    expect({ alignSelf: pill.alignSelf, marginTop: pill.marginTop }).toEqual({ alignSelf: 'flex-start', marginTop: 6 });
    // Stacked, the header grows past its minimum height: padding keeps it off the top edge and the hairline.
    let header = screen.getByText('STAFF TOOLS').parent;
    while (header && StyleSheet.flatten(header.props.style)?.borderBottomWidth === undefined) header = header.parent;
    expect(StyleSheet.flatten(header?.props.style).paddingVertical).toBe(8);
    const hero = StyleSheet.flatten(screen.getByText('CURRICULUM').parent?.parent?.props.style);
    expect(hero.flexDirection).toBeUndefined();
  } finally {
    Dimensions.set({ window, screen: Dimensions.get('screen') });
  }
});
