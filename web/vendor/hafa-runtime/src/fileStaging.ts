import { RunnerValidationError, type RuntimeFile } from './protocol.ts'

/** Validates and normalizes a workspace-relative path (supports nested subdirectories, blocks traversal). */
export function safeProjectPath(path: string): string {
  const normalized = path.trim().replace(/\\/g, '/').replace(/^\/+/, '')
  if (!normalized || normalized.includes('\0') || /[\r\n"]/.test(normalized)) {
    throw new RunnerValidationError(`Unsupported project path: ${path}`)
  }
  const segments = normalized.split('/')
  if (segments.some((segment) => !segment || segment === '.' || segment === '..')) {
    throw new RunnerValidationError(`Unsupported project path: ${path}`)
  }
  return segments.join('/')
}

export function parentDirectory(path: string): string {
  return path.includes('/') ? path.split('/').slice(0, -1).join('/') : ''
}

const MAX_FILES = 50
const MAX_FILE_BYTES = 500_000
const MAX_TOTAL_BYTES = 2_000_000
const MAX_PATH_CHARS = 160

/** Refuses a project outside the shared limits: count, sizes, path rules and duplicates. */
export function validateProjectFiles(files: RuntimeFile[]) {
  if (files.length === 0 || files.length > MAX_FILES) throw new RunnerValidationError(`A project needs 1 to ${MAX_FILES} files.`)
  const seen = new Set<string>()
  let total = 0
  for (const { path, content } of files) {
    if (path.length > MAX_PATH_CHARS || safeProjectPath(path) !== path || path.split('/').some(segment => segment.startsWith('.'))) {
      throw new RunnerValidationError(`Unsupported project path: ${path}`)
    }
    if (seen.has(path)) throw new RunnerValidationError(`Duplicate project path: ${path}`)
    seen.add(path)
    const bytes = new TextEncoder().encode(content).length
    total += bytes
    if (bytes > MAX_FILE_BYTES || total > MAX_TOTAL_BYTES) throw new RunnerValidationError('This project is too large to run.')
  }
}

/** Validates a project and returns its entry file's source. */
export function stageProjectFiles(files: RuntimeFile[], entryPath: string): { files: RuntimeFile[]; source: string } {
  validateProjectFiles(files)
  const entry = files.find(file => file.path === entryPath)
  if (!entry) throw new RunnerValidationError(`Entry file not found: ${entryPath}`)
  return { files, source: entry.content }
}

/**
 * Shared Ruby `require_relative` resolver that normalizes `.` and `..` segments across nested paths.
 * Used by both interactive Run (DefaultRubyVM) and multi-file WASI staging.
 */
export const RUBY_REQUIRE_RELATIVE_RESOLVER = String.raw`
$hafa_code_resolve_path = ->(caller_path, rel_path) {
  base = caller_path.include?("/") ? caller_path.split("/")[0...-1] : []
  parts = rel_path.start_with?("/") ? rel_path.sub(%r{\A/+}, "").split("/") : base + rel_path.split("/")
  normalized = []
  parts.each do |segment|
    next if segment.empty? || segment == "."
    if segment == ".."
      normalized.pop
    else
      normalized.push(segment)
    end
  end
  candidate = normalized.join("/")
  candidate = "#{candidate}.rb" unless candidate.end_with?(".rb")
  candidate
}
`

// ─── JavaScript multi-file ESM bundler ───────────────────────────────────────

export function normalizeModulePath(fromPath: string, specifier: string): string {
  if (!specifier.startsWith('.') && !specifier.startsWith('/')) return specifier
  const basePath = specifier.startsWith('/') ? '' : parentDirectory(fromPath)
  const segments = `${basePath ? `${basePath}/` : ''}${specifier.replace(/^\/+/, '')}`.split('/')
  const normalized: string[] = []
  segments.forEach((segment) => {
    if (!segment || segment === '.') return
    if (segment === '..') normalized.pop()
    else normalized.push(segment)
  })
  return normalized.join('/')
}

export function resolveModulePath(fromPath: string, specifier: string, modulePaths: Set<string>): string {
  const normalized = normalizeModulePath(fromPath, specifier)
  if (!specifier.startsWith('.') && !specifier.startsWith('/')) return normalized
  if (modulePaths.has(normalized)) return normalized

  const candidates = [
    `${normalized}.js`,
    `${normalized}.mjs`,
    `${normalized}.cjs`,
    `${normalized}/index.js`,
  ]
  return candidates.find((candidate) => modulePaths.has(candidate)) ?? normalized
}

function exportTarget(name: string) {
  return `__hafa_exports__[${JSON.stringify(name)}]`
}

function replaceOutsideBlockComments(
  code: string,
  pattern: RegExp,
  replacer: (match: string, ...groups: string[]) => string,
) {
  const blockCommentRanges: Array<[number, number]> = []
  code.replace(/\/\*[\s\S]*?\*\//g, (match, offset: number) => {
    blockCommentRanges.push([offset, offset + match.length])
    return match
  })

  return code.replace(pattern, (match: string, ...args: Array<string | number>) => {
    const offset = args[args.length - 2] as number
    const isInsideBlockComment = blockCommentRanges.some(([start, end]) => offset >= start && offset < end)
    if (isInsideBlockComment) return match
    return replacer(match, ...(args.slice(0, -2) as string[]))
  })
}

function namedImportPattern(bindings: string) {
  return `{ ${bindings
    .replace(/[{}]/g, '')
    .split(',')
    .map((part) => {
      const [importedName, localName] = part.split(/\s+as\s+/).map((value) => value.trim()).filter(Boolean)
      return localName ? `${importedName}: ${localName}` : importedName
    })
    .filter(Boolean)
    .join(', ')} }`
}

export function transformJavaScriptModule(path: string, code: string, modulePaths: Set<string>): string {
  const exportedNames = new Set<string>()
  const exportAliases: Array<{ localName: string; exportedName: string }> = []
  let hasDefaultExport = false
  let reExportIndex = 0
  let transformed = code

  transformed = transformed.replace(/import\s+([\s\S]+?)\s+from\s+['"]([^'"]+)['"];?/g, (_match, bindings: string, specifier: string) => {
    const resolved = resolveModulePath(path, specifier, modulePaths)
    const trimmed = bindings.trim()
    if (trimmed.startsWith('{')) return `const ${namedImportPattern(trimmed)} = __hafa_require__(${JSON.stringify(resolved)});`
    if (trimmed.startsWith('* as ')) return `const ${trimmed.replace('* as ', '').trim()} = __hafa_require__(${JSON.stringify(resolved)});`
    return `const ${trimmed} = __hafa_require__(${JSON.stringify(resolved)}).default;`
  })

  transformed = transformed.replace(/import\s+['"]([^'"]+)['"];?/g, (_match, specifier: string) => {
    const resolved = resolveModulePath(path, specifier, modulePaths)
    return `__hafa_require__(${JSON.stringify(resolved)});`
  })

  transformed = transformed.replace(/export\s+\*\s+from\s+['"]([^'"]+)['"];?/g, (_match, specifier: string) => {
    const resolved = resolveModulePath(path, specifier, modulePaths)
    return `Object.assign(__hafa_exports__, __hafa_require__(${JSON.stringify(resolved)}));`
  })

  transformed = transformed.replace(/export\s+\{([^}]+)\}\s+from\s+['"]([^'"]+)['"];?/g, (_match, names: string, specifier: string) => {
    const resolved = resolveModulePath(path, specifier, modulePaths)
    return names.split(',').map((part: string) => {
      const [importedName, exportedName] = part.split(/\s+as\s+/).map((value) => value.trim()).filter(Boolean)
      if (!importedName) return ''
      const sourceName = importedName === 'default' ? 'default' : importedName
      const targetName = exportedName || importedName
      const sourceIdentifier = `__hafa_reexport_${reExportIndex++}__`
      return `const ${sourceIdentifier} = __hafa_require__(${JSON.stringify(resolved)})[${JSON.stringify(sourceName)}];\n${exportTarget(targetName)} = ${sourceIdentifier};`
    }).filter(Boolean).join('\n')
  })

  transformed = replaceOutsideBlockComments(transformed, /(^|[;\n])(\s*)export\s+default\s+/g, (_match, prefix: string, spacing: string) => {
    hasDefaultExport = true
    return `${prefix}${spacing}const __hafa_default__ = `
  })
  if (hasDefaultExport) exportedNames.add('default')

  transformed = transformed.replace(/export\s+(function|class)\s+([A-Za-z_$][\w$]*)/g, (_match, keyword: string, name: string) => {
    exportedNames.add(name)
    return `${keyword} ${name}`
  })

  transformed = transformed.replace(/export\s+(const|let|var)\s+([A-Za-z_$][\w$]*)/g, (_match, keyword: string, name: string) => {
    exportedNames.add(name)
    return `${keyword} ${name}`
  })

  transformed = transformed.replace(/export\s+\{([^}]+)\};?/g, (_match, names: string) => {
    names.split(',').forEach((part: string) => {
      const [localName, exportedName] = part.split(/\s+as\s+/).map((value) => value.trim()).filter(Boolean)
      if (localName) exportAliases.push({ localName, exportedName: exportedName || localName })
    })
    return ''
  })

  const exportLines = Array.from(exportedNames).map((name) => {
    if (name === 'default') return `${exportTarget('default')} = __hafa_default__;`
    return `${exportTarget(name)} = ${name};`
  }).concat(exportAliases.map(({ localName, exportedName }) => {
    const localExpression = localName === 'default' ? '__hafa_default__' : localName
    return `${exportTarget(exportedName)} = ${localExpression};`
  }))

  return `${transformed}\n${exportLines.join('\n')}`
}

export interface JsAnalysis {
  moduleProgram: boolean
  syntaxError?: { path: string; line: number; column: number; message: string }
  entry: { path: string; topLevelNames: string[]; exportNames: string[]; hasDefault: boolean }
  exportOrigins: Record<string, { path: string; relativeFromEntry: string }[]>
}

/** Interim: only `moduleProgram` is real. The 0.2 release parses every module and fills in the names. */
export function analyzeJavaScriptProject(files: RuntimeFile[], entryPath: string): JsAnalysis {
  const { source } = stageProjectFiles(files, entryPath)
  return {
    moduleProgram: files.length > 1 || /^\s*(?:import|export)\b/m.test(source),
    entry: { path: entryPath, topLevelNames: [], exportNames: [], hasDefault: false },
    exportOrigins: {},
  }
}

/**
 * A single file with no import or export runs as written, so its top-level names stay global.
 * Anything else becomes one script that evaluates to the entry module's exports.
 */
export function bundleJavaScriptProject(files: RuntimeFile[], entryPath: string, analysis: JsAnalysis): { code: string; moduleProgram: boolean; entryPath: string } {
  const { source } = stageProjectFiles(files, entryPath)
  if (!analysis.moduleProgram) return { code: source, moduleProgram: false, entryPath }
  const modulePaths = new Set(files.map(file => file.path))
  const modules = Object.fromEntries(files.map(file => [file.path, transformJavaScriptModule(file.path, file.content, modulePaths)]))
  const code = `(() => {
const __hafa_modules__ = ${JSON.stringify(modules)};
const __hafa_cache__ = Object.create(null);
function __hafa_require__(path) {
  if (__hafa_cache__[path]) return __hafa_cache__[path].exports;
  const source = __hafa_modules__[path];
  if (source === undefined) throw new Error("Cannot find module " + path);
  const module = { exports: Object.create(null) };
  __hafa_cache__[path] = module;
  new Function("__hafa_require__", "__hafa_exports__", "module", source)(__hafa_require__, module.exports, module);
  return module.exports;
}
return __hafa_require__(${JSON.stringify(entryPath)});
})()`
  return { code, moduleProgram: true, entryPath }
}
