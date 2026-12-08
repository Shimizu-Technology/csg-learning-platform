import { useEffect, useState } from 'react';
import { Text } from 'react-native';
import { fontScaleLimits } from '@/constants/csg-theme';
import { learnerLocalTime } from '@/lib/school-time';
import { makeStyles } from '@/providers/theme-provider';

export function useLearnerLocalTime(name?: string, zone?: string | null) {
  const [, setMinute] = useState(0);
  useEffect(() => {
    if (!zone) return;
    const interval = setInterval(() => setMinute((minute) => minute + 1), 60_000);
    return () => clearInterval(interval);
  }, [zone]);
  return name ? learnerLocalTime(name, zone) : null;
}

export function LearnerLocalTime({ name, zone }: { name: string; zone?: string | null }) {
  return <LearnerLocalTimeText text={useLearnerLocalTime(name, zone)} />;
}

export function LearnerLocalTimeText({ text }: { text: string | null }) {
  const styles = useStyles();
  // Shown under screen titles, so it stops growing with them.
  return text ? <Text maxFontSizeMultiplier={fontScaleLimits.utility} style={styles.copy}>{text}</Text> : null;
}

const useStyles = makeStyles(({ colors: c }) => ({
  copy: { color: c.text.muted, fontSize: 12 },
}));
