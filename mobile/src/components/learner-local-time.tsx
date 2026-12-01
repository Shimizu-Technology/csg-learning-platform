import { useEffect, useState } from 'react';
import { Text } from 'react-native';
import { learnerLocalTime } from '@/lib/school-time';
import { makeStyles } from '@/providers/theme-provider';

export function LearnerLocalTime({ name, zone }: { name: string; zone?: string | null }) {
  const styles = useStyles();
  const [, setMinute] = useState(0);
  useEffect(() => {
    if (!zone) return;
    const interval = setInterval(() => setMinute((minute) => minute + 1), 60_000);
    return () => clearInterval(interval);
  }, [zone]);
  const text = learnerLocalTime(name, zone);
  return text ? <Text style={styles.copy}>{text}</Text> : null;
}

const useStyles = makeStyles(({ colors: c }) => ({
  copy: { color: c.text.muted, fontSize: 12 },
}));
