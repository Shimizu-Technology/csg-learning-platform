import { useEffect, useState } from 'react';
import { Keyboard, Platform } from 'react-native';

/**
 * True while the software keyboard is up. iOS "will" events fire before the keyboard animates in;
 * its "did" events settle a mount mid-animation and an interactive drag-to-dismiss that springs back.
 */
export function useKeyboardOpen() {
  const [open, setOpen] = useState(() => Keyboard.isVisible());
  useEffect(() => {
    const showEvents = Platform.OS === 'ios' ? ['keyboardWillShow', 'keyboardDidShow'] as const : ['keyboardDidShow'] as const;
    const hideEvents = Platform.OS === 'ios' ? ['keyboardWillHide', 'keyboardDidHide'] as const : ['keyboardDidHide'] as const;
    const subscriptions = [
      ...showEvents.map((event) => Keyboard.addListener(event, () => setOpen(true))),
      ...hideEvents.map((event) => Keyboard.addListener(event, () => setOpen(false))),
    ];
    return () => subscriptions.forEach((subscription) => subscription.remove());
  }, []);
  return open;
}
