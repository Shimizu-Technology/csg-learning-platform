export function sendTimeLabel(instant: string, timeZone: string) {
  return new Intl.DateTimeFormat(undefined, {
    timeZone, year: 'numeric', month: 'short', day: 'numeric',
    hour: 'numeric', minute: '2-digit', timeZoneName: 'shortOffset',
  }).format(new Date(instant))
}
