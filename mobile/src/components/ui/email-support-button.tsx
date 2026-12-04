import { Mail } from 'lucide-react-native';
import { Button } from './button';

export function EmailSupportButton({ onPress }: { onPress: () => void }) {
  return (
    <Button variant="secondary" accessibilityRole="link" accessibilityLabel="Email support" onPress={onPress}>
      <Mail color="currentColor" size={17} accessible={false} />
      Email support
    </Button>
  );
}
