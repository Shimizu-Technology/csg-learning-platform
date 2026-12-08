import { render, screen } from '@testing-library/react-native';
import { TextInput } from 'react-native';
import { Modal } from '@/components/ui/modal';
import { KeepInputAboveKeyboard, useKeepInputProps } from '@/hooks/use-keep-input-above-keyboard';

function Field({ label }: { label: string }) {
  return <TextInput accessibilityLabel={label} {...useKeepInputProps()} />;
}

it('stops a screen keyboard handling at the Modal edge, so a sheet input never scrolls the screen behind it', () => {
  const screenProps = { onFocus: jest.fn(), onContentSizeChange: jest.fn(), onChange: jest.fn() };
  render(<KeepInputAboveKeyboard value={screenProps}>
    <Field label="On the screen" />
    <Modal visible presentationStyle="pageSheet"><Field label="In the sheet" /></Modal>
  </KeepInputAboveKeyboard>);
  expect(screen.getByLabelText('On the screen').props.onFocus).toBe(screenProps.onFocus);
  expect(screen.getByLabelText('In the sheet').props.onFocus).toBeUndefined();
});

it('lets a sheet hand its own keyboard handling to its inputs', () => {
  const screenProps = { onFocus: jest.fn(), onContentSizeChange: jest.fn(), onChange: jest.fn() };
  const sheetProps = { onFocus: jest.fn(), onContentSizeChange: jest.fn(), onChange: jest.fn() };
  render(<KeepInputAboveKeyboard value={screenProps}>
    <Modal visible><KeepInputAboveKeyboard value={sheetProps}><Field label="In the sheet" /></KeepInputAboveKeyboard></Modal>
  </KeepInputAboveKeyboard>);
  expect(screen.getByLabelText('In the sheet').props.onFocus).toBe(sheetProps.onFocus);
});
