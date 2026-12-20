jest.mock('../message-author-context', () => ({ MessageAuthorContext: () => null }));
import { fireEvent, render } from '@testing-library/react-native';

import { MessageFormattingToolbar } from '../message-formatting-toolbar';

// babel-jest hoists this above the imports.
jest.mock('lucide-react-native', () => new Proxy({}, { get: (_target, name) => name === '__esModule' ? false : () => null }));

const gitInitReply = '**What `git init` does:** it turns the folder into a repo.\n\n```bash\ncd ~\nls -a\n```';

describe('MessageFormattingToolbar Preview (Markdown mode)', () => {
  it('shows the draft through the message renderer and hides it again', () => {
    const screen = render(
      <MessageFormattingToolbar value={gitInitReply} selection={{ start: 0, end: 0 }} visible onChange={jest.fn()} onSelectionChange={jest.fn()} onComposerFocus={jest.fn()} onLimitExceeded={jest.fn()} />,
    );
    expect(screen.queryByTestId('composer-preview')).toBeNull();
    fireEvent.press(screen.getByLabelText('Preview'));
    expect(screen.getByLabelText('Preview of message')).toBeTruthy();
    expect(screen.getByText('git init')).toBeTruthy();
    expect(screen.getByText(/ls -a/)).toBeTruthy();
    expect(screen.getByLabelText('Preview').props.accessibilityState).toMatchObject({ selected: true });
    fireEvent.press(screen.getByLabelText('Preview'));
    expect(screen.queryByTestId('composer-preview')).toBeNull();
  });

  it('previews exactly the body Send posts: unfenced multi-line code shows as code', () => {
    const draft = '\n```js\n  const answer = 42;\nconsole.log(answer);\n```\n\n';
    const screen = render(
      <MessageFormattingToolbar value={draft} selection={{ start: 0, end: 0 }} visible onChange={jest.fn()} onSelectionChange={jest.fn()} onComposerFocus={jest.fn()} onLimitExceeded={jest.fn()} />,
    );
    fireEvent.press(screen.getByLabelText('Preview'));
    expect(screen.getByTestId('message-code-block')).toBeTruthy();
    expect(screen.getByTestId('message-code-text').props.children).toBe('  const answer = 42;\nconsole.log(answer);');
  });

  it('has nothing to preview for an empty draft', () => {
    const screen = render(
      <MessageFormattingToolbar value="" selection={{ start: 0, end: 0 }} visible onChange={jest.fn()} onSelectionChange={jest.fn()} onComposerFocus={jest.fn()} onLimitExceeded={jest.fn()} />,
    );
    expect(screen.getByLabelText('Preview').props.accessibilityState).toMatchObject({ disabled: true });
  });

  it('exits Preview when the draft is cleared after sending so the next message starts in Write mode', () => {
    const props = { selection: { start: 0, end: 0 }, visible: true, onChange: jest.fn(), onSelectionChange: jest.fn(), onComposerFocus: jest.fn(), onLimitExceeded: jest.fn() };
    const screen = render(<MessageFormattingToolbar {...props} value="**Hello**" />);
    fireEvent.press(screen.getByLabelText('Preview'));
    expect(screen.getByTestId('composer-preview')).toBeTruthy();

    screen.rerender(<MessageFormattingToolbar {...props} value="" />);
    expect(screen.queryByTestId('composer-preview')).toBeNull();

    screen.rerender(<MessageFormattingToolbar {...props} value="Next message" />);
    expect(screen.queryByTestId('composer-preview')).toBeNull();
    expect(screen.getByLabelText('Preview').props.accessibilityState).toMatchObject({ selected: false });
  });
});

it('opens and dismisses phone formatting help', () => {
  const props = { value: '', selection: { start: 0, end: 0 }, onChange: jest.fn(), onSelectionChange: jest.fn(), onComposerFocus: jest.fn(), onLimitExceeded: jest.fn() };
  const screen = render(<MessageFormattingToolbar {...props} visible={false} />);
  expect(screen.queryByLabelText('Formatting help')).toBeNull();
  screen.rerender(<MessageFormattingToolbar {...props} visible />);
  fireEvent.press(screen.getByLabelText('Formatting help'));
  expect(screen.getByText('**bold** · bold')).toBeTruthy();
  fireEvent.press(screen.getByLabelText('Close formatting help'));
  expect(screen.queryByText('**bold** · bold')).toBeNull();
});

it('keeps the link address above the keyboard: the dialog centers in the room the keyboard leaves', () => {
  const { KeyboardAvoidingView } = jest.requireActual('react-native');
  const screen = render(
    <MessageFormattingToolbar value="" selection={{ start: 0, end: 0 }} visible onChange={jest.fn()} onSelectionChange={jest.fn()} onComposerFocus={jest.fn()} onLimitExceeded={jest.fn()} />,
  );
  fireEvent.press(screen.getByLabelText('Add link'));
  let node = screen.getByLabelText('Link address').parent;
  while (node && node.type !== KeyboardAvoidingView) node = node.parent;
  expect(node?.props.behavior).toBe('padding');
});
