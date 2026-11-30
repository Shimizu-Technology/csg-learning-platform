/** Keep the class time and its label together on narrow screens. */
export function ViewerTimeText({ value }: { value: string }) {
  const parts = /^(.*? your time · )(.+? class time \([^)]+\))(.*)$/s.exec(value)
  if (!parts) return value

  const [, viewer, classTime, trailing] = parts
  return <>{viewer}<span className="inline-block max-w-full">{classTime}</span>{trailing}</>
}
