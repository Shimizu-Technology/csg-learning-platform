import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { render } from '@testing-library/react-native';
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
