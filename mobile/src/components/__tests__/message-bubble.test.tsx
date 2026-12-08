jest.mock('../message-author-context', () => ({ MessageAuthorContext: () => null }));
import { fireEvent, render } from '@testing-library/react-native';
import { openExternalPage } from '@/lib/external-links';
jest.mock('@/lib/external-links', () => ({ openExternalPage: jest.fn().mockResolvedValue(undefined) }));

import type { Message } from '@/lib/types';
import { MessageBubble } from '../message-bubble';

jest.mock('lucide-react-native', () => {
  const Icon = () => null;
  return {
    Check: Icon,
    CheckCheck: Icon,
    ChevronRight: Icon,
    Copy: Icon,
    Download: Icon,
    Eye: Icon,
    FileText: Icon,
    Heart: Icon,
    Laugh: Icon,
    Lightbulb: Icon,
    MessageSquare: Icon,
    MoreHorizontal: Icon,
    MoveHorizontal: Icon,
    PartyPopper: Icon,
    Pin: Icon,
    RefreshCw: Icon,
    ThumbsUp: Icon,
    TriangleAlert: Icon,
    Users: Icon,
  };
});

const message: Message = {
  id: 42,
  channel_id: 7,
  direct_conversation_id: null,
  parent_message_id: null,
  body: 'Here is the screenshot.',
  mention_user_ids: [],
  edited_at: null,
  deleted_at: null,
  pinned_at: null,
  created_at: '2026-07-25T00:00:00.000Z',
  updated_at: '2026-07-25T00:00:00.000Z',
  mine: false,
  reactions: [{
    emoji: '👍',
    count: 2,
    reacted: true,
    users: [
      { id: 2, full_name: 'Maya Santos', avatar_url: null },
      { id: 3, full_name: 'Kai Perez', avatar_url: null },
    ],
  }],
  attachments: [{
    id: 9,
    filename: 'layout.png',
    content_type: 'image/png',
    byte_size: 1_024,
    image: true,
    url: 'https://example.com/layout.png',
  }],
  author: { id: 2, full_name: 'Maya Santos', role: 'student', avatar_url: null },
};

describe('MessageBubble', () => {
  it('keeps nested message actions in the native accessibility tree', () => {
    const onLongPress = jest.fn();
    const screen = render(<MessageBubble message={message} showAuthor mentionUsers={[]} onLongPress={onLongPress} />);

    expect(screen.getByTestId('message-row-42').props.accessible).toBe(false);
    expect(screen.getByLabelText('Preview layout.png')).toBeTruthy();
    expect(screen.getByLabelText('Thumbs up, 2')).toBeTruthy();
    fireEvent.press(screen.getByLabelText('Actions for message from Maya Santos'));
    expect(onLongPress).toHaveBeenCalledWith(message);
    fireEvent(screen.getByTestId('message-bubble-42'), 'longPress');
    expect(onLongPress).toHaveBeenCalledTimes(2);
  });

  it('opens reaction details on press when no quick-toggle handler is provided, and toggles in one tap when onToggleReaction is wired', () => {
    const onOpenReaction = jest.fn();
    const screen = render(<MessageBubble message={message} showAuthor mentionUsers={[]} onOpenReaction={onOpenReaction} />);

    fireEvent.press(screen.getByLabelText('Thumbs up, 2'));
    expect(onOpenReaction).toHaveBeenCalledWith(message, '👍');

    const onToggleReaction = jest.fn();
    onOpenReaction.mockClear();
    screen.rerender(
      <MessageBubble
        message={message}
        showAuthor
        mentionUsers={[]}
        onToggleReaction={onToggleReaction}
        onOpenReaction={onOpenReaction}
      />,
    );

    fireEvent.press(screen.getByLabelText('Thumbs up, 2'));
    expect(onToggleReaction).toHaveBeenCalledWith(message, '👍');
    expect(onOpenReaction).not.toHaveBeenCalled();

    fireEvent(screen.getByLabelText('Thumbs up, 2'), 'longPress');
    expect(onOpenReaction).toHaveBeenCalledWith(message, '👍');

    fireEvent.press(screen.getByLabelText('Who reacted'));
    expect(onOpenReaction).toHaveBeenCalledTimes(2);
  });

  it('opens image attachments in the native preview flow', () => {
    const onOpenImage = jest.fn();
    const screen = render(<MessageBubble message={message} showAuthor mentionUsers={[]} onOpenImage={onOpenImage} />);

    fireEvent.press(screen.getByLabelText('Preview layout.png'));

    expect(onOpenImage).toHaveBeenCalledWith(message.attachments[0], message.attachments);
  });

  it('keeps an uploading attachment visible with progress and an inline retry after failure', () => {
    const uploading = { ...message, mine: true, client_status: 'sending' as const, client_upload_progress: 0.5 };
    const onRetry = jest.fn();
    const screen = render(<MessageBubble message={uploading} showAuthor mentionUsers={[]} onRetry={onRetry} />);

    expect(screen.getByText('Uploading 50%')).toBeTruthy();
    expect(screen.getByLabelText('Preview layout.png')).toBeTruthy();

    const failed = { ...uploading, client_status: 'failed' as const, client_error: 'Upload interrupted' };
    screen.rerender(<MessageBubble message={failed} showAuthor mentionUsers={[]} onRetry={onRetry} />);
    expect(screen.getByText('Not sent')).toBeTruthy();
    fireEvent.press(screen.getByLabelText('Retry message'));
    expect(onRetry).toHaveBeenCalledWith(failed);
  });

  it('does not render blocked message content, attachments, or reactions', () => {
    const blocked = { ...message, blocked: true, body: '', attachments: [], reactions: [] };
    const screen = render(<MessageBubble message={blocked} showAuthor mentionUsers={[]} />);

    expect(screen.getByText('Message hidden — you blocked this user')).toBeTruthy();
    expect(screen.queryByText('Here is the screenshot.')).toBeNull();
    expect(screen.queryByLabelText('Preview layout.png')).toBeNull();
    expect(screen.queryByLabelText('Thumbs up, 2')).toBeNull();
  });

  it('does not render reaction controls on deleted messages', () => {
    const deleted = { ...message, deleted_at: '2026-07-25T01:00:00.000Z', body: '' };
    const screen = render(
      <MessageBubble
        message={deleted}
        showAuthor
        mentionUsers={[]}
        onToggleReaction={jest.fn()}
        onOpenReaction={jest.fn()}
      />,
    );

    expect(screen.getByText('Message removed')).toBeTruthy();
    expect(screen.queryByLabelText('Thumbs up, 2')).toBeNull();
    expect(screen.queryByLabelText('Who reacted')).toBeNull();
  });

  it('renders fenced code, lists, quotes, and inline formatting without showing markdown markers', () => {
    const formatted = {
      ...message,
      body: '```sh\nls - list\n```\n\n- **First**\n- `Second`\n\n> Remember this',
      attachments: [],
    };
    const screen = render(<MessageBubble message={formatted} showAuthor mentionUsers={[]} />);

    expect(screen.getByText('sh')).toBeTruthy();
    expect(screen.getByText('ls - list')).toBeTruthy();
    expect(screen.getByText('First')).toBeTruthy();
    expect(screen.getByText('Second')).toBeTruthy();
    expect(screen.getByText('Remember this')).toBeTruthy();
    expect(screen.queryByText(/```/)).toBeNull();
  });

  it('opens safe links from formatted message text', () => {
    const openUrl = jest.mocked(openExternalPage);
    const linked = { ...message, body: 'Read [the guide](https://example.com/docs).', attachments: [] };
    const screen = render(<MessageBubble message={linked} showAuthor mentionUsers={[]} />);

    fireEvent.press(screen.getByRole('link'));

    expect(openUrl).toHaveBeenCalledWith('https://example.com/docs', undefined);
  });

  it('opens the complete destination when a markdown link URL contains parentheses', () => {
    const openUrl = jest.mocked(openExternalPage);
    const href = 'https://en.wikipedia.org/wiki/Function_(computer_programming)';
    const linked = { ...message, body: `Read [about functions](${href}).`, attachments: [] };
    const screen = render(<MessageBubble message={linked} showAuthor mentionUsers={[]} />);

    fireEvent.press(screen.getByRole('link'));

    expect(openUrl).toHaveBeenCalledWith(href, undefined);
    expect(screen.queryByText(').')).toBeNull();
  });
});


it('opens author identity from both avatar and name while retaining long-press and More', () => {
  const openAuthor = jest.fn(); const openActions = jest.fn();
  const screen = render(<MessageBubble message={message} showAuthor mentionUsers={[]} onOpenAuthor={openAuthor} onLongPress={openActions} />);
  fireEvent.press(screen.getByLabelText('View Maya Santos'));
  fireEvent.press(screen.getByLabelText('View profile for Maya Santos'));
  expect(openAuthor.mock.calls).toEqual([[message.author], [message.author]]);
  fireEvent(screen.getByTestId('message-bubble-42'), 'longPress');
  expect(openActions).toHaveBeenCalledWith(message);
});
