import { Modal as NativeModal, type ModalProps } from 'react-native';
import { KeepInputAboveKeyboard } from '@/hooks/use-keep-input-above-keyboard';

/**
 * React Native's Modal, with the keyboard context reset at its edge. React context crosses a Modal, so without the reset
 * an input in a sheet over a screen that keeps its inputs above the keyboard would scroll that screen, hidden behind
 * the sheet, and not the sheet. A sheet with inputs provides its own (see useKeepInputAboveKeyboard).
 */
export function Modal({ children, ...props }: ModalProps) {
  return <NativeModal {...props}><KeepInputAboveKeyboard value={null}>{children}</KeepInputAboveKeyboard></NativeModal>;
}
