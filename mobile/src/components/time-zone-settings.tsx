import { useEffect, useMemo, useState } from 'react';
import { ScrollView, Text, TextInput, View } from 'react-native';
import { Button } from '@/components/ui/button';
import { matchingTimeZones, preservesLegacyViewerTime, resolveViewerZone, timeZoneName, timeZoneOptionsLabel } from '@/lib/school-time';
import { useKeepInputProps } from '@/hooks/use-keep-input-above-keyboard';
import { useSession } from '@/providers/session-provider';
import { makeStyles } from '@/providers/theme-provider';

function getHintStorage() {
  try {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const storage = require('@react-native-async-storage/async-storage');
    return (storage.default ?? storage) as typeof import('@react-native-async-storage/async-storage').default;
  } catch {
    return null;
  }
}

export function TimeZoneSettings() {
  const { user, deviceZone, updateTimeZone } = useSession();
  const styles = useStyles();
  const [open, setOpen] = useState(false);
  const [search, setSearch] = useState('');
  const keepInput = useKeepInputProps();
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const [unseenHint, setUnseenHint] = useState<string | null>(null);
  const zones = useMemo(() => open ? matchingTimeZones(search) : [], [open, search]);
  const manual = user?.time_zone_source === 'manual';
  const zone = resolveViewerZone(user);
  const hintKey = user && manual && deviceZone && !preservesLegacyViewerTime(zone, deviceZone)
    ? `csg.time-zone.hint.${user.id}.${zone}.${deviceZone}` : null;

  useEffect(() => {
    if (!hintKey) return;
    // Load storage only when a manual zone differs from this device.
    const storage = getHintStorage();
    let current = true;
    void (storage?.getItem(hintKey) ?? Promise.resolve(null)).catch(() => null).then((seen) => {
      if (current && !seen) setUnseenHint(hintKey);
    });
    return () => { current = false; };
  }, [hintKey]);

  if (!user || !updateTimeZone) return null;
  const showHint = deviceZone !== undefined && hintKey !== null && hintKey === unseenHint;
  const acknowledge = () => {
    if (!showHint) return;
    setUnseenHint(null);
    void getHintStorage()?.setItem(hintKey, 'seen').catch(() => undefined);
  };

  async function save(next: string | null, source: 'auto' | 'manual') {
    setSaving(true);
    setError('');
    try {
      await updateTimeZone?.(next, source);
      setOpen(false);
      setSearch('');
    } catch {
      setError('Could not save your time zone. Try again.');
    } finally {
      setSaving(false);
    }
  }

  return <View style={styles.card}>
    <Text accessibilityRole="header" style={styles.title}>Time zone</Text>
    <Text style={styles.copy}>{manual ? timeZoneName(zone) : `Automatic (${timeZoneName(zone)})`}</Text>
    {!manual && deviceZone && !preservesLegacyViewerTime(zone, deviceZone) && <Text style={styles.copy}>Detected device zone · {timeZoneName(deviceZone)}</Text>}
    <Button label={open ? 'Close' : 'Change time zone'} variant="secondary" disabled={saving} onPress={() => { acknowledge(); setOpen(!open); }} />
    {showHint && <View style={styles.group}>
      <Text style={styles.copy}>Your device is on {timeZoneName(deviceZone)}. Times are shown in {timeZoneName(zone)}.</Text>
      <Button label="Dismiss" variant="quiet" onPress={acknowledge} />
    </View>}
    {open && <View style={styles.group}>
      <Button label="Use automatic" variant="secondary" disabled={saving} onPress={() => void save(deviceZone ?? null, 'auto')} />
      <TextInput {...keepInput} accessibilityLabel="Search time zones" placeholder="Search time zones" value={search} onChangeText={setSearch} style={styles.input} autoCapitalize="none" />
      <ScrollView style={styles.results} keyboardShouldPersistTaps="handled" nestedScrollEnabled>
        {zones.map((option) => <Button key={option} label={timeZoneOptionsLabel(option)} variant={manual && option === zone ? 'primary' : 'quiet'} disabled={saving} onPress={() => void save(option, 'manual')} />)}
        {zones.length === 0 && <Text style={styles.copy}>No matching time zones.</Text>}
      </ScrollView>
      {error !== '' && <Text accessibilityRole="alert" style={styles.copy}>{error}</Text>}
    </View>}
  </View>;
}

const useStyles = makeStyles(({ colors: c }) => ({
  card: { borderColor: c.border.subtle, borderWidth: 1, borderRadius: 16, padding: 16, gap: 8 },
  group: { gap: 8 },
  title: { color: c.text.body, fontSize: 16, fontWeight: 600 as const },
  copy: { color: c.text.body },
  input: { borderColor: c.border.subtle, borderWidth: 1, borderRadius: 12, minHeight: 44, paddingHorizontal: 12, color: c.text.body },
  results: { maxHeight: 240 },
}));
