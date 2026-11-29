/**
 * A mailto: link with the address and subject encoded separately. Each side
 * of the address is encoded on its own, so an ordinary address reads as typed.
 */
export function mailtoHref(address: string, subject?: string): string {
  const [local, ...domain] = address.split('@')
  const encoded = [local, domain.join('@')].filter((part, index) => index === 0 || part).map(encodeURIComponent).join('@')
  return `mailto:${encoded}${subject ? `?subject=${encodeURIComponent(subject)}` : ''}`
}
