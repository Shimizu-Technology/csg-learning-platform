export function pythonFilename(filename?: string | null) {
  return filename && !filename.includes('\0') && !/[/\\\r\n"]/.test(filename) && !['.', '..'].includes(filename) ? filename : 'main.py'
}
