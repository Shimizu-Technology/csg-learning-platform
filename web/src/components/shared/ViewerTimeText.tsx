/** Keep the class time and its label together on narrow screens. */
export function ViewerTimeText({ value }: { value: string }) {
  const separator = ' your time · '
  const index = value.indexOf(separator)
  if (index === -1) return value

  const classStart = index + separator.length
  return <>{value.slice(0, classStart)}<span className="inline-block max-w-full">{value.slice(classStart)}</span></>
}
