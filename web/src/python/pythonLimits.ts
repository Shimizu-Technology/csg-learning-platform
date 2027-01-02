// Both sides of the worker boundary count JS string length, including the marker.
export const PYTHON_RESULT_TEXT_LIMIT = 200_000
export const PYTHON_OUTPUT_LIMIT_MESSAGE = 'Output is too long. Try printing less.'
const TRUNCATED = '…(truncated)'

export function pythonResultText(text: string, limit = PYTHON_RESULT_TEXT_LIMIT, clipped = false) {
  if (!clipped && text.length <= limit) return text
  const prefix = text.slice(0, limit - TRUNCATED.length)
  // Avoid splitting a surrogate pair at the boundary.
  return prefix.replace(/[\uD800-\uDBFF]$/, '') + TRUNCATED
}
