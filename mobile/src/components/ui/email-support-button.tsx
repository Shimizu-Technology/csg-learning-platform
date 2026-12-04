import { Mail } from 'lucide-react-native';
import { StyleSheet, Text, View } from 'react-native';
import { fonts, typography } from '@/constants/csg-theme';
import { makeStyles } from '@/providers/theme-provider';
import { Button } from './button';

export function EmailSupportButton({ onPress, supportEmail }: { onPress: () => void; supportEmail: string }) {
  const styles = useStyles();

  return (
    <View style={styles.container}>
      <Button variant="secondary" accessibilityRole="link" accessibilityLabel="Email support" onPress={onPress}>
        <Mail color="currentColor" size={17} accessible={false} />
        Email support
      </Button>
      <Text selectable style={styles.address}>{supportEmail}</Text>
    </View>
  );
}

const useStyles = makeStyles(({ colors: c }) => StyleSheet.create({
  container: { maxWidth: '100%', flexShrink: 1, gap: 4 },
  address: { ...typography.support, fontFamily: fonts.regular, color: c.text.muted, flexShrink: 1, textAlign: 'center' },
}));
