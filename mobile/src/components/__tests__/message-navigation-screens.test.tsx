/* eslint-disable @typescript-eslint/no-require-imports, react-hooks/globals -- Jest factories and the controlled native list expose events to these screen tests. */
import AsyncStorage from '@react-native-async-storage/async-storage';
import { act, fireEvent, render, waitFor } from '@testing-library/react-native';
import { useWorkspace, WorkspaceProvider } from '@/providers/workspace-provider';
import { Alert, Keyboard, KeyboardAvoidingView, Pressable, Text } from 'react-native';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import type { PropsWithChildren } from 'react';
import ConversationScreen from '../../app/(app)/conversation/[kind]/[id]';
import ThreadScreen from '../../app/(app)/thread/[id]';
import { MaintenanceBannerLayout } from '@/components/maintenance-banner';
import { clearMaintenanceState, resetMaintenanceStateForTests, setMaintenanceState } from '@/lib/maintenance-mode';
import type { ConnectionStatus } from '@/lib/cable';
import { messagingKeys, type ConversationSnapshot } from '@/lib/messaging-cache';
import type { Message } from '@/lib/types';
import { expectKeptAboveKeyboard } from '@/test-utils/keyboard';

let mockParams: Record<string, string>;
let mockList: Record<string, any>;
let mockReceive: (event: unknown) => void;
let mockSetConnectionStatus: ((status: ConnectionStatus) => void) | undefined;
const mockScrollIndex = jest.fn();
const mockScrollOffset = jest.fn();
const mockScrollEnd = jest.fn();
const mockRouter = { canGoBack: () => false, push: jest.fn(), back: jest.fn(), setParams: jest.fn() };
const mockSelectWorkspace = jest.fn();
const mockApi = { availableUsers: jest.fn().mockResolvedValue({ users: [] }), channel: jest.fn(), directConversation: jest.fn(), messageThread: jest.fn(), messageDestination: jest.fn(), workspace: jest.fn(), markRead: jest.fn(), workspaces: jest.fn(), sendMessage: jest.fn(), studentContext: jest.fn(), updateMessage: jest.fn() };
const mockUser = { id: 9, is_staff: false };
let mockUseRealWorkspace = false;
const mockSelectCohort = jest.fn();
const mockCohort = { selectedCohortId: 1, selectCohort: mockSelectCohort };
const mockWorkspaces = [{ id: 11, cohort_id: 1, workspace_type: 'cohort' }, { id: 12, cohort_id: 2, workspace_type: 'cohort' }, { id: 13, cohort_id: null, workspace_type: 'community' }];
jest.mock('expo-router', () => ({ usePathname: () => '/', useLocalSearchParams: () => mockParams, useRouter: () => mockRouter, useFocusEffect: (effect: () => void) => { require('react').useEffect(effect, [effect]); } }));
jest.mock('@/providers/auth-provider', () => ({ useCsgAuth: () => ({ demo: false }) }));
jest.mock('@/providers/session-provider', () => ({ useSession: () => ({ api: mockApi, user: mockUser }) }));
jest.mock('@/providers/cohort-provider', () => ({ useCohort: () => mockCohort }));
jest.mock('@/providers/workspace-provider', () => { const actual = jest.requireActual('@/providers/workspace-provider'); return { ...actual, useWorkspace: () => mockUseRealWorkspace ? actual.useWorkspace() : ({ workspaces: mockWorkspaces, selectWorkspace: mockSelectWorkspace }) }; });
jest.mock('@/lib/cable', () => ({
  subscribeToStaffPresence: () => jest.fn(),
  subscribeToMessages: (_api: unknown, _kind: unknown, _id: unknown, receive: typeof mockReceive, onStatus: typeof mockSetConnectionStatus) => {
    mockReceive = receive;
    mockSetConnectionStatus = onStatus;
    return Object.assign(jest.fn(), { perform: jest.fn() });
  },
}));
jest.mock('@/hooks/use-voice-draft', () => ({ useVoiceDraft: () => ({ state: 'idle', cancel: async () => {}, markSent: jest.fn() }) }));
jest.mock('@/lib/attachments', () => ({ pendingAttachment: jest.fn(), uploadAttachment: jest.fn() }));
jest.mock('expo-clipboard', () => ({}));
jest.mock('expo-document-picker', () => ({ getDocumentAsync: jest.fn() }));
jest.mock('expo-image-picker', () => ({}));
jest.mock('@react-native-async-storage/async-storage', () => require('@react-native-async-storage/async-storage/jest/async-storage-mock'));
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? false : () => null }));
jest.mock('react-native-safe-area-context', () => {
  const { View } = jest.requireActual('react-native');
  return {
    SafeAreaView: View,
    SafeAreaProvider: View,
    useSafeAreaInsets: () => ({ top: 0, right: 0, bottom: 0, left: 0 }),
  };
});
jest.mock('@/components/message-bubble', () => ({ MessageBubble: ({ message, onOpenAuthor, onLongPress }: { message: Message; onOpenAuthor?: (author: Message['author']) => void; onLongPress?: (message: Message) => void }) => { const { Text, Pressable } = require('react-native'); return <><Text>{message.body}</Text><Pressable accessibilityLabel={`Author ${message.id}`} onPress={() => onOpenAuthor?.(message.author)}><Text>Author</Text></Pressable><Pressable accessibilityLabel={`Actions ${message.id}`} onPress={() => onLongPress?.(message)}><Text>Actions</Text></Pressable></>; } }));
jest.mock('@/components/voice-draft-controls', () => ({ VoiceDraftButton: () => null, VoiceDraftPanel: () => null }));
jest.mock('@/components/message-formatting-toolbar', () => ({ FormattingToggleButton: () => null, MessageFormattingToolbar: () => null }));
jest.mock('@/components/image-preview', () => ({ ImagePreview: () => null }));
jest.mock('@/components/reaction-details-sheet', () => ({ ReactionDetailsSheet: () => null }));
jest.mock('react-native', () => {
  const actual = jest.requireActual('react-native');
  const React = require('react');
  return Object.create(actual, { FlatList: { value: React.forwardRef(function ControlledList(props: any, ref: any) {
    mockList = props;
    React.useImperativeHandle(ref, () => ({ scrollToIndex: mockScrollIndex, scrollToOffset: mockScrollOffset, scrollToEnd: mockScrollEnd }));
    return <actual.View>{props.ListHeaderComponent}{props.data.map((item: any, index: number) => <actual.View key={props.keyExtractor(item)}>{props.renderItem({ item, index })}</actual.View>)}{props.ListFooterComponent}</actual.View>;
  }) } });
});
const message = (id: number, parent: number | null = null) => ({ id, channel_id: 4, direct_conversation_id: null, parent_message_id: parent, body: `Message ${id}`, created_at: new Date(2026, 0, 1, 0, id).toISOString(), author: { id: 2, full_name: 'Learner', role: 'student' }, mine: false, attachments: [], reactions: [], mention_user_ids: [] } as unknown as Message);
let client: QueryClient;
function Wrapper({ children }: PropsWithChildren) { return <QueryClientProvider client={client}>{children}</QueryClientProvider>; }
beforeEach(async () => {
  await AsyncStorage.clear();
  jest.clearAllMocks();
  mockList = {};
  mockSetConnectionStatus = undefined;
  mockUser.is_staff = false;
  mockApi.studentContext.mockResolvedValue({ enrollments: [{ id: 1, cohort_id: 2, cohort_name: 'Python', status: 'active' }] });
  mockCohort.selectedCohortId = 1;
  mockSelectCohort.mockImplementation(async (id) => { mockCohort.selectedCohortId = id; });
  mockUseRealWorkspace = false;
  mockApi.workspaces.mockResolvedValue({ workspaces: mockWorkspaces });
  Object.defineProperty(require('react-native').AppState, 'currentState', { configurable: true, value: 'active' });
  mockParams = { kind: 'channel', id: '4' };
  client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity } } });
  mockApi.channel.mockResolvedValue({ channel: { id: 4, workspace_id: 12, name: 'B', unread_count: 100 }, messages: [message(200), message(201)], pinned_messages: [], meta: { oldest_message_id: 200, newest_message_id: 201, has_older: true, has_newer: false } });
  mockApi.workspace.mockResolvedValue({ workspace: { members: [] } });
  mockApi.markRead.mockResolvedValue({});
  mockApi.messageDestination.mockImplementation(async (id: number) => ({ message_id: id, thread_root_id: id === 200 ? 200 : 1, channel_id: 4, direct_conversation_id: null, workspace_id: 12 }));
  mockApi.messageThread.mockResolvedValue({ root_message: message(1), replies: Array.from({ length: 210 }, (_, index) => message(index + 2, 1)) });
  mockSelectWorkspace.mockResolvedValue(undefined);
});
afterEach(() => client.clear());
it('resolves a reply outside the feed window, preserves its anchor and synchronizes B before Back', async () => {
  mockParams.messageId = '150';
  render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockRouter.push).toHaveBeenCalledWith({ pathname: '/thread/[id]', params: { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12', messageId: '150' } }));
  expect(mockApi.channel).toHaveBeenCalledWith(4, { message_limit: 80, around_message_id: 1 });
  await waitFor(() => expect(mockSelectWorkspace).toHaveBeenCalledWith(12));
  expect(mockApi.markRead).not.toHaveBeenCalled();
  expect(mockApi.messageThread).not.toHaveBeenCalled();
});
it('includes the learner clock in the accessible direct-message header', async () => {
  mockParams = { id: '4', kind: 'dm' };
  mockUser.is_staff = true;
  mockApi.directConversation.mockResolvedValue({
    direct_conversation: {
      id: 4, workspace_id: 12, title: 'Learner', unread_count: 0,
      users: [{ id: mockUser.id }, { id: 2, full_name: 'Learner', role: 'student', time_zone: 'America/Chicago' }],
    },
    messages: [], pinned_messages: [], meta: { has_older: false, has_newer: false },
  });
  const screen = render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(screen.getByLabelText('Open pinned messages').props.accessibilityValue?.text).toMatch(/It's .* for Learner/));
});

it('shows paused for maintenance and keeps the ordinary reconnecting label', async () => {
  const screen = render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockSetConnectionStatus).toEqual(expect.any(Function)));
  expect(screen.getByText('Connecting…')).toBeTruthy();

  act(() => mockSetConnectionStatus?.('paused'));
  expect(screen.getByText('Paused during maintenance')).toBeTruthy();
  expect(screen.queryByText('Reconnecting…')).toBeNull();

  act(() => mockSetConnectionStatus?.('offline'));
  expect(screen.getByText('Reconnecting…')).toBeTruthy();
  expect(screen.queryByText('Paused during maintenance')).toBeNull();
});

it('opens at latest with an unread backlog, and does not yank history on a new arrival', async () => {
  render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockList?.data).toHaveLength(2));
  act(() => mockList.onContentSizeChange());
  await waitFor(() => expect(mockScrollOffset).toHaveBeenCalledWith({ animated: false, offset: 0 }));
  expect(mockScrollIndex).not.toHaveBeenCalled();
  act(() => mockList.onScrollBeginDrag());
  act(() => mockList.onScroll({ nativeEvent: { contentOffset: { y: 600 }, contentSize: { height: 2000 }, layoutMeasurement: { height: 500 } } }));
  mockScrollOffset.mockClear();
  act(() => mockReceive({ event: 'created', channel_id: 4, message: message(202) }));
  expect(mockScrollOffset).not.toHaveBeenCalled();
  expect(mockApi.markRead).not.toHaveBeenCalled();
});
it('highlights a root anchor and waits for it to be displayed before marking it read', async () => {
  mockParams.messageId = '200';
  mockApi.messageDestination.mockImplementation(async (id: number) => ({ message_id: id, thread_root_id: id === 200 ? 200 : 1, channel_id: 4, direct_conversation_id: null, workspace_id: 12 }));
  mockApi.messageThread.mockResolvedValue({ root_message: message(200), replies: [] });
  render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockSelectWorkspace).toHaveBeenCalledWith(12));
  expect(mockApi.markRead).not.toHaveBeenCalled();
  act(() => mockList.onViewableItemsChanged({ viewableItems: [{ item: { message: message(200) }, isViewable: true }] }));
  expect(mockApi.markRead).toHaveBeenCalledWith('channel', 4, 200);
});
it('does not synchronize or read an inaccessible/deleted destination', async () => {
  mockParams.messageId = '150'; mockApi.messageDestination.mockRejectedValue(new Error('Not found'));
  const screen = render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(screen.getByText('Not found')).toBeTruthy());
  expect(mockSelectWorkspace).not.toHaveBeenCalled(); expect(mockApi.markRead).not.toHaveBeenCalled();
});
it('positions and highlights a reply in a long thread, retries an unmeasured row, and reads only the displayed anchor', async () => {
  mockParams = { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12', messageId: '150' };
  const screen = render(<ThreadScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(screen.getByTestId('thread-message-150')).toBeTruthy());
  await waitFor(() => expect(mockSelectWorkspace).toHaveBeenCalledWith(12));
  act(() => mockList.onContentSizeChange());
  await waitFor(() => expect(mockScrollIndex).toHaveBeenCalledWith({ index: 149, animated: false, viewPosition: 0.5 }));
  expect(screen.getByTestId('thread-message-150').props.style).toBeTruthy();
  act(() => mockList.onScrollToIndexFailed({ index: 149, averageItemLength: 90 }));
  expect(mockScrollOffset).toHaveBeenCalledWith({ offset: 13410, animated: false });
  expect(mockApi.markRead).not.toHaveBeenCalled();
  act(() => mockList.onViewableItemsChanged({ viewableItems: [{ item: message(150, 1), isViewable: true }, { item: message(151, 1), isViewable: true }] }));
  expect(mockApi.markRead).toHaveBeenCalledWith('channel', 4, 150);
  mockScrollIndex.mockClear();
  act(() => mockList.onContentSizeChange());
  expect(mockScrollIndex).not.toHaveBeenCalled();
});

it('keeps the unread divider when loading history after opening at latest', async () => {
  const latest = { channel: { id: 4, workspace_id: 12, name: 'B', unread_count: 100, last_read_at: message(50).created_at }, messages: [message(200), message(201)], pinned_messages: [], meta: { oldest_message_id: 200, newest_message_id: 201, has_older: true, has_newer: false } };
  mockApi.channel.mockResolvedValueOnce(latest).mockResolvedValueOnce({ ...latest, messages: [message(49), message(50), message(51)], meta: { ...latest.meta, oldest_message_id: 49, has_older: false } });
  const screen = render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockList?.data).toHaveLength(2));
  expect(screen.queryByText('New messages')).toBeNull();
  await act(async () => mockList.onEndReached());
  await waitFor(() => expect(screen.getByText('New messages')).toBeTruthy());
  expect(mockScrollIndex).not.toHaveBeenCalled();
});
it('does not reset a deliberate workspace change when provider data refreshes', async () => {
  const screen = render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockSelectWorkspace).toHaveBeenCalledWith(12));
  mockSelectWorkspace.mockClear();
  screen.rerender(<ConversationScreen />);
  expect(mockSelectWorkspace).not.toHaveBeenCalled();
});

it('updates the real workspace provider to B for the inbox behind a pushed conversation', async () => {
  mockUseRealWorkspace = true;
  function InboxBehindConversation() { const workspace = useWorkspace(); return <><Text testID="inbox-workspace">{workspace.activeWorkspaceId}</Text><Pressable accessibilityLabel="Select community" onPress={() => void workspace.selectWorkspace(13)}><Text>Community</Text></Pressable></>; }
  const screen = render(<WorkspaceProvider><InboxBehindConversation /><ConversationScreen /></WorkspaceProvider>, { wrapper: Wrapper });
  await waitFor(() => expect(screen.getByTestId('inbox-workspace').props.children).toBe(12));
  expect(mockSelectCohort).toHaveBeenCalledWith(2);
  fireEvent.press(screen.getByLabelText('Select community'));
  await waitFor(() => expect(screen.getByTestId('inbox-workspace').props.children).toBe(13));
});

it('retains server unread counts until displayed messages are acknowledged', async () => {
  render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockList?.data).toHaveLength(2));
  await act(async () => Promise.resolve());
  expect(client.getQueryData<ConversationSnapshot>(messagingKeys.conversation(9, 'channel', 4))?.summary.unread_count).toBe(100);
  expect(mockApi.markRead).not.toHaveBeenCalled();
});

it('advances only to displayed replies after intentional anchor scrolling and never regresses', async () => {
  mockParams = { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12', messageId: '150' };
  render(<ThreadScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockSelectWorkspace).toHaveBeenCalledWith(12));
  act(() => mockList.onContentSizeChange());
  act(() => mockList.onViewableItemsChanged({ viewableItems: [{ item: message(150, 1), isViewable: true }, { item: message(151, 1), isViewable: true }] }));
  expect(mockApi.markRead).toHaveBeenLastCalledWith('channel', 4, 150);
  act(() => mockList.onScrollBeginDrag());
  act(() => mockList.onViewableItemsChanged({ viewableItems: [{ item: message(155, 1), isViewable: true }] }));
  expect(mockApi.markRead).toHaveBeenLastCalledWith('channel', 4, 155);
  mockApi.markRead.mockClear();
  act(() => mockList.onViewableItemsChanged({ viewableItems: [{ item: message(151, 1), isViewable: true }] }));
  expect(mockApi.markRead).not.toHaveBeenCalled();
});
it('continues thread bottom follow through measurement and viewport changes until a drag away', async () => {
  mockParams = { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12' };
  render(<ThreadScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockList?.data).toHaveLength(211));
  act(() => mockList.onContentSizeChange());
  await waitFor(() => expect(mockScrollEnd).toHaveBeenCalled());
  mockScrollEnd.mockClear();
  act(() => mockList.onContentSizeChange());
  act(() => mockList.onLayout());
  await waitFor(() => expect(mockScrollEnd).toHaveBeenCalled());
  act(() => mockList.onScrollBeginDrag());
  act(() => mockList.onScroll({ nativeEvent: { contentOffset: { y: 400 }, contentSize: { height: 5000 }, layoutMeasurement: { height: 500 } } }));
  mockScrollEnd.mockClear();
  act(() => mockList.onContentSizeChange());
  act(() => mockList.onLayout());
  expect(mockScrollEnd).not.toHaveBeenCalled();
});
it('continues conversation bottom follow across row measurement and viewport changes', async () => {
  render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockList?.data).toHaveLength(2));
  act(() => mockList.onContentSizeChange());
  await waitFor(() => expect(mockScrollOffset).toHaveBeenCalled());
  mockScrollOffset.mockClear();
  act(() => mockList.onContentSizeChange());
  act(() => mockList.onLayout());
  await waitFor(() => expect(mockScrollOffset).toHaveBeenCalled());
});
it('requests one bounded thread window around its anchor and pages in both directions', async () => {
  mockParams = { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12', messageId: '150' };
  mockApi.messageThread.mockResolvedValueOnce({ root_message: message(1), replies: [message(149, 1), message(150, 1)], meta: { oldest_message_id: 149, newest_message_id: 150, has_older: true, has_newer: true } });
  const screen = render(<ThreadScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(screen.getByTestId('thread-message-150')).toBeTruthy());
  expect(mockApi.messageThread).toHaveBeenCalledTimes(1);
  expect(mockApi.messageThread).toHaveBeenCalledWith(1, { around_message_id: 150, message_limit: 80 });
  mockApi.messageThread.mockResolvedValueOnce({ root_message: message(1), replies: [message(148, 1)], meta: { oldest_message_id: 148, newest_message_id: 148, has_older: false, has_newer: true } });
  fireEvent.press(screen.getByText('Load earlier replies'));
  await waitFor(() => expect(screen.getByTestId('thread-message-148')).toBeTruthy());
  expect(mockApi.messageThread).toHaveBeenLastCalledWith(1, { before_message_id: 149, message_limit: 80 });
  mockApi.messageThread.mockResolvedValueOnce({ root_message: message(1), replies: [message(151, 1)], meta: { oldest_message_id: 151, newest_message_id: 151, has_older: true, has_newer: false } });
  fireEvent.press(screen.getByText('Load newer replies'));
  await waitFor(() => expect(screen.getByTestId('thread-message-151')).toBeTruthy());
  expect(mockApi.messageThread).toHaveBeenLastCalledWith(1, { after_message_id: 150, message_limit: 80 });
});

it.each(['thread', 'conversation'])('follows keyboard frame and hide changes only while at latest (%s)', async (surface) => {
  const callbacks = new Map<string, () => void>();
  const addListener = Keyboard.addListener.bind(Keyboard);
  const listener = jest.spyOn(Keyboard, 'addListener').mockImplementation((event, callback) => { callbacks.set(event, callback as () => void); return addListener(event, callback); });
  try {
    if (surface === 'thread') mockParams = { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12' };
    render(surface === 'thread' ? <ThreadScreen /> : <ConversationScreen />, { wrapper: Wrapper });
    await waitFor(() => expect(mockList?.data.length).toBeGreaterThan(0));
    act(() => mockList.onContentSizeChange());
    await act(async () => new Promise((resolve) => setTimeout(resolve, 30)));
    const scroll = surface === 'thread' ? mockScrollEnd : mockScrollOffset;
    scroll.mockClear();
    act(() => callbacks.get('keyboardDidChangeFrame')?.());
    await waitFor(() => expect(scroll).toHaveBeenCalled());
    act(() => mockList.onScrollBeginDrag());
    act(() => mockList.onScroll({ nativeEvent: { contentOffset: { y: 600 }, contentSize: { height: 5000 }, layoutMeasurement: { height: 500 } } }));
    scroll.mockClear();
    act(() => callbacks.get('keyboardDidHide')?.());
    await act(async () => new Promise((resolve) => setTimeout(resolve, 30)));
    expect(scroll).not.toHaveBeenCalled();
  } finally { listener.mockRestore(); }
});

it('keeps paging at the loaded boundary separate from latest follow and queues historical arrivals', async () => {
  mockParams = { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12', messageId: '150' };
  const meta = { oldest_message_id: 110, newest_message_id: 189, has_older: true, has_newer: true };
  mockApi.messageThread.mockResolvedValueOnce({ root_message: message(1), replies: Array.from({ length: 80 }, (_, n) => message(110 + n, 1)), meta });
  const screen = render(<ThreadScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(screen.getByTestId('thread-message-150')).toBeTruthy());
  act(() => mockList.onContentSizeChange());
  act(() => mockList.onScrollBeginDrag());
  // Reaching the bottom of an old window must never arm bottom-follow.
  act(() => mockList.onScroll({ nativeEvent: { contentOffset: { y: 1500 }, contentSize: { height: 2000 }, layoutMeasurement: { height: 500 } } }));
  act(() => mockList.onScrollEndDrag());
  mockScrollEnd.mockClear(); mockApi.markRead.mockClear();
  act(() => mockReceive({ event: 'created', channel_id: 4, message: message(601, 1) }));
  act(() => mockReceive({ event: 'created', channel_id: 4, message: message(601, 1) }));
  expect(screen.queryByTestId('thread-message-601')).toBeNull();
  expect(screen.getByText('New replies (1)')).toBeTruthy();
  mockApi.messageThread.mockResolvedValueOnce({ root_message: message(1), replies: Array.from({ length: 80 }, (_, n) => message(190 + n, 1)), meta: { ...meta, oldest_message_id: 190, newest_message_id: 269 } });
  fireEvent.press(screen.getByText('Load newer replies'));
  await waitFor(() => expect(screen.getByTestId('thread-message-269')).toBeTruthy());
  act(() => mockList.onContentSizeChange());
  act(() => mockList.onLayout());
  await act(async () => new Promise((resolve) => setTimeout(resolve, 30)));
  expect(mockScrollEnd).not.toHaveBeenCalled();
  expect(mockApi.markRead).not.toHaveBeenCalled();
  expect(screen.queryByTestId('thread-message-601')).toBeNull();
  mockApi.messageThread.mockResolvedValueOnce({ root_message: message(1), replies: [message(600, 1), message(601, 1)], meta: { oldest_message_id: 600, newest_message_id: 601, has_older: true, has_newer: false } });
  fireEvent.press(screen.getByText('New replies (1)'));
  await waitFor(() => expect(screen.getByTestId('thread-message-601')).toBeTruthy());
  expect(mockApi.messageThread).toHaveBeenLastCalledWith(1, { message_limit: 80 });
  act(() => mockList.onContentSizeChange());
  await waitFor(() => expect(mockScrollEnd).toHaveBeenCalled());
  expect(screen.queryByText('New replies (1)')).toBeNull();
  expect(mockApi.markRead).not.toHaveBeenCalled();
  act(() => mockList.onViewableItemsChanged({ viewableItems: [{ item: message(601, 1), isViewable: true }] }));
  expect(mockApi.markRead).toHaveBeenLastCalledWith('channel', 4, 601);
});

it('queues live roots outside a historical conversation until an explicit latest fetch', async () => {
  mockParams.messageId = '200';
  const response = { channel: { id: 4, workspace_id: 12, name: 'B' }, messages: [message(200), message(201)], pinned_messages: [], meta: { oldest_message_id: 200, newest_message_id: 201, has_older: true, has_newer: true } };
  mockApi.channel.mockResolvedValue(response);
  const screen = render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockList?.data).toHaveLength(2));
  mockApi.markRead.mockClear();
  act(() => mockReceive({ event: 'created', channel_id: 4, message: message(601) }));
  expect(mockList.data.map((item: any) => item.message.id)).not.toContain(601);
  expect(screen.getByText('1 new')).toBeTruthy();
  expect(mockApi.markRead).not.toHaveBeenCalled();
  mockApi.channel.mockResolvedValueOnce({ ...response, messages: [message(600), message(601)], meta: { ...response.meta, oldest_message_id: 600, newest_message_id: 601, has_newer: false } });
  fireEvent.press(screen.getByLabelText('Jump to latest message'));
  await waitFor(() => expect(mockList.data.map((item: any) => item.message.id)).toContain(601));
  expect(mockApi.channel).toHaveBeenLastCalledWith(4, { message_limit: 80 });
});


it('keeps a confirmed own send outside a historical conversation until latest is requested', async () => {
  mockParams.messageId = '200';
  const response = { channel: { id: 4, workspace_id: 12, name: 'B' }, messages: [message(200), message(201)], pinned_messages: [], meta: { oldest_message_id: 200, newest_message_id: 201, has_older: true, has_newer: true } };
  mockApi.channel.mockResolvedValue(response);
  mockApi.sendMessage.mockResolvedValue({ message: { ...message(601), mine: true, author: mockUser } });
  const screen = render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockSelectWorkspace).toHaveBeenCalledWith(12));
  mockScrollOffset.mockClear();
  fireEvent.changeText(screen.getByLabelText('Message composer'), 'Reply while reading history');
  fireEvent.press(screen.getByLabelText('Send message'));
  await waitFor(() => expect(screen.getByText('1 new')).toBeTruthy());
  expect(mockList.data.map((item: any) => item.message.id)).not.toContain(601);
  expect(mockScrollOffset).not.toHaveBeenCalled();
  expect(mockApi.markRead).not.toHaveBeenCalled();
});


it.each(['thread', 'conversation'])('retains arrivals newer than a deferred latest response without crossing the gap (%s)', async (surface) => {
  const thread = surface === 'thread';
  const parent = thread ? 1 : null;
  mockParams = thread ? { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12', messageId: '200' } : { kind: 'channel', id: '4', messageId: '200' };
  const response = (ids: number[], hasNewer: boolean) => {
    const meta = { oldest_message_id: ids[0], newest_message_id: ids.at(-1), has_older: true, has_newer: hasNewer };
    return thread ? { root_message: message(1), replies: ids.map((id) => message(id, parent)), meta }
      : { channel: { id: 4, workspace_id: 12, name: 'B' }, messages: ids.map((id) => message(id)), pinned_messages: [], meta };
  };
  const loader = thread ? mockApi.messageThread : mockApi.channel;
  loader.mockResolvedValue(response([200, 201], true));
  const screen = render(thread ? <ThreadScreen /> : <ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(screen.getByText('Message 200')).toBeTruthy());
  await waitFor(() => expect(mockSelectWorkspace).toHaveBeenCalledWith(12));
  const emit = (id: number) => act(() => mockReceive({ event: 'created', channel_id: 4, message: message(id, parent) }));
  const pressLatest = () => fireEvent.press(thread ? screen.getByText(/New replies/) : screen.getByLabelText('Jump to latest message'));
  emit(599);
  let resolveLatest!: (value: unknown) => void;
  loader.mockImplementationOnce(() => new Promise((resolve) => { resolveLatest = resolve; }));
  pressLatest();
  await waitFor(() => expect(resolveLatest).toBeDefined());
  emit(600); emit(601); emit(601);
  await act(async () => resolveLatest(response([599, 600], false)));
  expect(screen.queryByText('Message 200')).toBeNull();
  expect(screen.getByText('Message 600')).toBeTruthy();
  expect(screen.queryByText('Message 601')).toBeNull();
  expect(screen.getByText(thread ? 'New replies (1)' : '1 new')).toBeTruthy();
  mockApi.markRead.mockClear();
  emit(602);
  expect(screen.queryByText('Message 602')).toBeNull();
  expect(screen.getByText(thread ? 'New replies (2)' : '2 new')).toBeTruthy();
  // Only a loaded row is eligible for a viewability/read acknowledgement.
  const row600 = thread ? message(600, parent) : { message: message(600) };
  act(() => mockList.onViewableItemsChanged({ viewableItems: [{ item: row600, isViewable: true }] }));
  expect(mockApi.markRead).toHaveBeenLastCalledWith('channel', 4, 600);
  expect(mockApi.markRead.mock.calls.every(([, , id]) => id <= 600)).toBe(true);
  loader.mockResolvedValueOnce(response([600, 601, 602], false));
  pressLatest();
  await waitFor(() => expect(screen.getByText('Message 602')).toBeTruthy());
  expect(screen.getByText('Message 601')).toBeTruthy();
  expect(screen.queryByText(thread ? 'New replies (2)' : '2 new')).toBeNull();
  const row602 = thread ? message(602, parent) : { message: message(602) };
  act(() => mockList.onViewableItemsChanged({ viewableItems: [{ item: row602, isViewable: true }] }));
  expect(mockApi.markRead).toHaveBeenLastCalledWith('channel', 4, 602);
});


it.each(['conversation', 'thread'])('pushes student context from a %s author and preserves its message rows', async (surface) => {
  mockUser.is_staff = true;
  mockParams = surface === 'thread' ? { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12' } : { id: '4', kind: 'channel' };
  const screen = render(surface === 'thread' ? <ThreadScreen /> : <ConversationScreen />, { wrapper: Wrapper });
  const id = surface === 'thread' ? 1 : 200;
  await screen.findByLabelText(`Author ${id}`);
  fireEvent.press(screen.getByLabelText(`Author ${id}`));
  fireEvent.press(await screen.findByText('Student health'));
  await waitFor(() => expect(mockRouter.push).toHaveBeenCalledWith({ pathname: '/staff/student/[id]', params: { id: '2', cohort_id: '2' } }));
  expect(screen.getByText(`Message ${id}`)).toBeTruthy();
});
it.each(['conversation', 'thread'])('offers View student in %s actions', async (surface) => {
  mockUser.is_staff = true;
  mockParams = surface === 'thread' ? { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12' } : { id: '4', kind: 'channel' };
  const screen = render(surface === 'thread' ? <ThreadScreen /> : <ConversationScreen />, { wrapper: Wrapper });
  const id = surface === 'thread' ? 1 : 200;
  await screen.findByLabelText(`Actions ${id}`);
  fireEvent.press(screen.getByLabelText(`Actions ${id}`));
  fireEvent.press(screen.getByText('View student'));
  fireEvent.press(await screen.findByText('Student health'));
  await waitFor(() => expect(mockRouter.push).toHaveBeenCalledWith({ pathname: '/staff/student/[id]', params: { id: '2', cohort_id: '2' } }));
});

it('edits an owned thread message from the action sheet without consuming the reply draft', async () => {
  mockParams = { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12' };
  mockApi.messageThread.mockResolvedValue({ root_message: { ...message(1), mine: true }, replies: [] });
  mockApi.updateMessage.mockResolvedValue({ message: { ...message(1), mine: true, body: 'Revised root' } });
  const screen = render(<ThreadScreen />, { wrapper: Wrapper });
  await screen.findByLabelText('Actions 1');
  fireEvent.changeText(screen.getByLabelText('Reply to thread'), 'My unsent reply');
  fireEvent.press(screen.getByLabelText('Actions 1'));
  fireEvent.press(screen.getByText('Edit message'));
  fireEvent.changeText(screen.getByLabelText('Edit thread message'), 'Revised root');
  fireEvent.press(screen.getByText('Save edit'));
  await screen.findByText('Revised root');
  expect(mockApi.updateMessage).toHaveBeenCalledWith(1, 'Revised root', []);
  expect(screen.getByDisplayValue('My unsent reply')).toBeTruthy();
});

it('keeps the thread edit box and Save above the keyboard under a title that stops growing', async () => {
  mockParams = { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12' };
  mockApi.messageThread.mockResolvedValue({ root_message: { ...message(1), mine: true }, replies: [] });
  const screen = render(<ThreadScreen />, { wrapper: Wrapper });
  await screen.findByLabelText('Actions 1');
  fireEvent.press(screen.getByLabelText('Actions 1'));
  fireEvent.press(screen.getByText('Edit message'));
  const scroll = expectKeptAboveKeyboard(screen.getByLabelText('Edit thread message'));
  expect(scroll.props.keyboardShouldPersistTaps).toBe('handled');
  expect(screen.getByRole('header', { name: 'Edit message' }).props.maxFontSizeMultiplier).toBeDefined();
});

it('normalizes thread edits and rejects code whose fenced body exceeds the limit', async () => {
  mockParams = { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12' };
  mockApi.messageThread.mockResolvedValue({ root_message: { ...message(1), mine: true }, replies: [] });
  mockApi.updateMessage.mockResolvedValue({ message: { ...message(1), mine: true, body: 'Saved code' } });
  const screen = render(<ThreadScreen />, { wrapper: Wrapper });
  await screen.findByLabelText('Actions 1');
  fireEvent.press(screen.getByLabelText('Actions 1'));
  fireEvent.press(screen.getByText('Edit message'));
  const code = 'for price in prices:\n    total = total + price\nprint(total)';
  const tooLong = code + '\n#' + 'x'.repeat(5001 - code.length - 2);
  fireEvent.changeText(screen.getByLabelText('Edit thread message'), tooLong);
  fireEvent.press(screen.getByText('Save edit'));
  expect(mockApi.updateMessage).not.toHaveBeenCalled();
  fireEvent.changeText(screen.getByLabelText('Edit thread message'), code);
  fireEvent.press(screen.getByText('Save edit'));
  await waitFor(() => expect(mockApi.updateMessage).toHaveBeenCalledWith(1, code, []));
});

it('moves from a notification anchor to a selected pin with merged router params', async () => {
  mockParams.message_id = '45';
  mockApi.messageDestination.mockImplementation(async (id: number) => ({ message_id: id, thread_root_id: id, channel_id: 4, workspace_id: 12 }));
  mockApi.channel.mockResolvedValue({ channel: { id: 4, workspace_id: 12, name: 'B' }, messages: [message(45), message(99)], pinned_messages: [message(99)], meta: { has_older: false, has_newer: false } });
  mockRouter.setParams.mockImplementation((params) => { mockParams = { ...mockParams, ...params }; });
  const screen = render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(mockApi.messageDestination).toHaveBeenCalledWith(45));
  fireEvent.press(screen.getByLabelText('Open pinned messages'));
  fireEvent.press(screen.getAllByText('Message 99').at(-1)!);
  screen.rerender(<ConversationScreen />);
  expect(mockParams.message_id).toBe('99');
  expect(mockParams.messageId).toBeUndefined();
  await waitFor(() => expect(mockApi.messageDestination).toHaveBeenCalledWith(99));
});

it('hides the composer and shows the read-only notice on a read-only channel conversation', async () => {
  const reason = 'Your support period has ended. Past messages remain readable.';
  mockApi.channel.mockResolvedValue({
    channel: { id: 4, workspace_id: 12, name: 'Class Chat', can_post: false, post_disabled_reason: reason },
    messages: [{ ...message(200), mine: true }],
    pinned_messages: [],
    meta: { oldest_message_id: 200, newest_message_id: 200, has_older: false, has_newer: false },
  });
  const screen = render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(screen.getByTestId('channel-readonly-notice')).toBeTruthy());
  expect(screen.getByText(reason)).toBeTruthy();
  expect(screen.queryByLabelText('Message composer')).toBeNull();
  expect(screen.queryByLabelText('Send message')).toBeNull();
  fireEvent.press(screen.getByLabelText('Actions 200'));
  expect(screen.queryByText('Edit message')).toBeNull();
  const alert = jest.spyOn(Alert, 'alert').mockImplementation(() => undefined);
  try {
    fireEvent.press(screen.getByText('Delete message'));
    expect(alert).toHaveBeenCalledWith('Delete message?', expect.any(String), expect.arrayContaining([expect.objectContaining({ text: 'Delete', style: 'destructive' })]), expect.anything());
  } finally {
    alert.mockRestore();
  }
});

it('keeps the conversation composer active when can_post is undefined', async () => {
  mockApi.channel.mockResolvedValue({
    channel: { id: 4, workspace_id: 12, name: 'Class Chat' },
    messages: [message(200)],
    pinned_messages: [],
    meta: { oldest_message_id: 200, newest_message_id: 200, has_older: false, has_newer: false },
  });
  const screen = render(<ConversationScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(screen.getByLabelText('Message composer')).toBeTruthy());
  expect(screen.queryByTestId('channel-readonly-notice')).toBeNull();
});

it('hides the reply composer and shows the read-only notice on a read-only channel thread', async () => {
  const reason = 'Your support period has ended. Past messages remain readable.';
  mockParams = { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12' };
  mockApi.channel.mockResolvedValue({
    channel: { id: 4, workspace_id: 12, name: 'Class Chat', can_post: false, post_disabled_reason: reason },
    messages: [message(1)],
    pinned_messages: [],
    meta: { oldest_message_id: 1, newest_message_id: 1, has_older: false, has_newer: false },
  });
  mockApi.messageThread.mockResolvedValue({ root_message: { ...message(1), mine: true }, replies: [] });
  const screen = render(<ThreadScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(screen.getByTestId('thread-readonly-notice')).toBeTruthy());
  expect(screen.getByText(reason)).toBeTruthy();
  expect(screen.queryByLabelText('Reply to thread')).toBeNull();
  expect(screen.queryByLabelText('Send reply')).toBeNull();
  fireEvent.press(screen.getByLabelText('Actions 1'));
  expect(screen.queryByText('Edit message')).toBeNull();
  const alert = jest.spyOn(Alert, 'alert').mockImplementation(() => undefined);
  try {
    fireEvent.press(screen.getByText('Delete message'));
    expect(alert).toHaveBeenCalledWith('Delete message?', expect.any(String), expect.arrayContaining([expect.objectContaining({ text: 'Delete', style: 'destructive' })]), expect.anything());
  } finally {
    alert.mockRestore();
  }
});

it('keeps the thread reply composer active when can_post is undefined', async () => {
  mockParams = { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12' };
  mockApi.channel.mockResolvedValue({
    channel: { id: 4, workspace_id: 12, name: 'Class Chat' },
    messages: [message(1)],
    pinned_messages: [],
    meta: { oldest_message_id: 1, newest_message_id: 1, has_older: false, has_newer: false },
  });
  mockApi.messageThread.mockResolvedValue({ root_message: message(1), replies: [] });
  const screen = render(<ThreadScreen />, { wrapper: Wrapper });
  await waitFor(() => expect(screen.getByLabelText('Reply to thread')).toBeTruthy());
  expect(screen.queryByTestId('thread-readonly-notice')).toBeNull();
});

it('sends a thread attachment with an autocompleted mention', async () => {
  mockParams = { id: '1', kind: 'channel', conversationId: '4', workspaceId: '12' };
  mockApi.messageThread.mockResolvedValue({ root_message: message(1), replies: [] });
  mockApi.workspace.mockResolvedValue({ workspace: { members: [{ id: 42, full_name: 'Maya Santos', role: 'student' }] } });
  mockApi.sendMessage.mockResolvedValue({ message: message(2, 1) });
  const { Alert } = require('react-native');
  const alert = jest.spyOn(Alert, 'alert').mockImplementation(() => undefined);
  const { getDocumentAsync } = jest.requireMock('expo-document-picker');
  const { pendingAttachment, uploadAttachment } = jest.requireMock('@/lib/attachments');
  const file = { uri: 'file:///notes.txt', name: 'notes.txt', size: 12, mimeType: 'text/plain' };
  const payload = { s3_key: 'uploads/notes.txt', filename: 'notes.txt', content_type: 'text/plain', byte_size: 12 };
  getDocumentAsync.mockResolvedValue({ canceled: false, assets: [file] });
  pendingAttachment.mockReturnValue({ ...payload, local_id: 'notes', uri: file.uri, image: false });
  uploadAttachment.mockResolvedValue(payload);
  try {
    const screen = render(<ThreadScreen />, { wrapper: Wrapper });
    const composer = await screen.findByLabelText('Reply to thread');
    fireEvent.changeText(composer, '@May');
    fireEvent(composer, 'selectionChange', { nativeEvent: { selection: { start: 4, end: 4 } } });
    fireEvent.press(await screen.findByText('Maya Santos'));
    fireEvent.press(screen.getByLabelText('Attach'));
    const actions = alert.mock.calls.at(-1)?.[2] as { text: string; onPress?: () => void }[];
    await act(async () => { actions.find(item => item.text === 'Choose a file')?.onPress?.(); });
    expect(screen.getByText('notes.txt')).toBeTruthy();
    expect(screen.getByLabelText('Remove notes.txt')).toBeTruthy();
    fireEvent.press(screen.getByLabelText('Send reply'));
    await waitFor(() => expect(mockApi.sendMessage).toHaveBeenCalledWith('channel', 4, expect.objectContaining({ parent_message_id: 1, mention_user_ids: [42], attachments: [payload] })));
  } finally {
    alert.mockRestore();
  }
});

it('includes the measured maintenance banner height in the DM KeyboardAvoidingView offset', async () => {
  resetMaintenanceStateForTests();
  mockParams = { kind: 'dm', id: '7' };
  mockApi.directConversation.mockResolvedValue({
    direct_conversation: { id: 7, workspace_id: 11, title: 'Native Instructor', participants: [{ id: 2, full_name: 'Native Instructor', role: 'instructor' }] },
    messages: [message(1)],
    pinned_messages: [],
    meta: { oldest_message_id: 1, newest_message_id: 1, has_older: false, has_newer: false },
  });

  setMaintenanceState({
    active: true,
    message: "We're doing scheduled maintenance.",
    endsAt: '2026-12-02T00:53:00Z',
    retryAfter: 300,
  });

  try {
    const screen = render(
      <MaintenanceBannerLayout>
        <ConversationScreen />
      </MaintenanceBannerLayout>,
      { wrapper: Wrapper },
    );

    const banner = await screen.findByTestId('maintenance-banner');
    await waitFor(() => expect(screen.getByLabelText('Message composer')).toBeTruthy());

    fireEvent(banner, 'layout', { nativeEvent: { layout: { x: 0, y: 0, width: 440, height: 118 } } });
    expect(screen.UNSAFE_getByType(KeyboardAvoidingView).props.keyboardVerticalOffset).toBe(118);

    act(() => {
      clearMaintenanceState();
    });
    expect(screen.UNSAFE_getByType(KeyboardAvoidingView).props.keyboardVerticalOffset).toBe(0);
  } finally {
    resetMaintenanceStateForTests();
  }
});
