import { Directory, File, Paths } from 'expo-file-system';
import * as Sharing from 'expo-sharing';
import { CalendarPlus } from 'lucide-react-native';
import { useRef, useState } from 'react';
import { Linking, Platform, View } from 'react-native';

import { Button } from '@/components/ui/button';
import { themedAlert as Alert } from '@/lib/alerts';
import { brand } from '@/lib/brand';
import { calendarFile, googleCalendarUrl, scheduledSessionEvent, type CalendarEvent, type ClassOccurrence } from '@/lib/calendar-event';

export function AddToCalendar({ event, schoolSlug }: { event: CalendarEvent | null; schoolSlug?: string | null }) {
  const busy = useRef(false);
  const [sharing, setSharing] = useState(false);
  if (!event || !schoolSlug) return null;

  const googleUrl = googleCalendarUrl(event, brand.schoolName, brand.appUrl);

  async function share() {
    if (busy.current || !event || !schoolSlug) return;
    busy.current = true;
    setSharing(true);
    let file: File | undefined;
    let shared = false;
    try {
      const calendar = calendarFile(event, { slug: schoolSlug, name: brand.schoolName }, brand.appUrl);
      if (!calendar || !(await Sharing.isAvailableAsync())) throw new Error('Calendar sharing is unavailable.');
      const directory = new Directory(Paths.cache, 'calendar-exports');
      directory.create({ idempotent: true });
      // Android can open a shared file after the chooser returns. Keep recent
      // exports in the cache and remove older ones on the next export.
      for (const entry of directory.list()) {
        if (entry instanceof File && entry.modificationTime && entry.modificationTime < Date.now() - 86_400_000) entry.delete();
      }
      file = new File(directory, calendar.filename);
      file.create({ overwrite: true });
      file.write(calendar.content);
      await Sharing.shareAsync(file.uri, { mimeType: 'text/calendar', UTI: 'com.apple.ical.ics', dialogTitle: 'Add to calendar' });
      shared = true;
    } catch {
      Alert.alert('Could not share calendar event', 'Try adding it again.');
    } finally {
      try {
        if (file?.exists && (!shared || Platform.OS !== 'android')) file.delete();
      } catch {
        // The OS can reclaim the cache while sharing is in progress.
      }
      busy.current = false;
      setSharing(false);
    }
  }
  return (
    <View style={{ flexDirection: 'row', flexWrap: 'wrap', gap: 8 }}>
      <Button variant="secondary" loading={sharing} disabled={sharing} label="Add to calendar" onPress={() => void share()} style={{ maxWidth: '100%' }} />
      {googleUrl && (
        <Button
          variant="secondary"
          accessibilityLabel="Add to Google Calendar"
          style={{ maxWidth: '100%' }}
          onPress={() => void Linking.openURL(googleUrl).catch(() => {
            Alert.alert('Could not open Google Calendar', 'Try adding it again.');
          })}
        >
          <CalendarPlus size={16} color="currentColor" />
          Add to Google Calendar
        </Button>
      )}
    </View>
  );
}

export function ScheduledSessionCalendar({ session, schoolSlug, path }: { session: ClassOccurrence; schoolSlug?: string | null; path: string }) {
  return <AddToCalendar event={scheduledSessionEvent(session, path)} schoolSlug={schoolSlug} />;
}
