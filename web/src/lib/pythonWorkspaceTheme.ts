import { useLayoutEffect, useSyncExternalStore } from 'react'
import type { editor, languages } from 'monaco-editor'
import { defineMonacoThemes, MONACO_THEME_NAMES } from './monacoTheme'
import type { ResolvedTheme } from './themeColors'

export const PYTHON_WORKSPACE_LANGUAGE = 'csg-python'

// Monaco's theme is shared by all editors on the page. Add only rules with a
// private language suffix. Surface colors live on the workspace DOM instead.
export const workspaceTokens = {
  source: 'e6ebf7', keyword: 'd8a8ff', string: 'ffb27a', 'string.escape': 'ff9ed0',
  number: 'b8e6a0', function: 'ffe08a', type: '6fe0c5', identifier: '9ed4ff',
  comment: '909bb8', delimiter: 'b3bdd6',
}

const keywords = 'and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return try while with yield'.split(' ')
const builtins = 'abs aiter all any anext ascii bin bool breakpoint bytearray bytes callable chr classmethod compile complex delattr dict dir divmod enumerate eval exec filter float format frozenset getattr globals hasattr hash help hex id input int isinstance issubclass iter len list locals map max memoryview min next object oct open ord pow print property range repr reversed round set setattr slice sorted staticmethod str sum super tuple type vars zip'.split(' ')

function stringRules(quote: string, formatted: boolean): languages.IMonarchLanguageRule[] {
  const rules: languages.IMonarchLanguageRule[] = [
    [new RegExp(quote), 'string', '@pop'],
    [/\\./, 'string.escape'],
  ]
  if (formatted) rules.push([/\{\{|\}\}/, 'string.escape'], [/\{/, 'string.escape', '@expression'])
  rules.push([new RegExp(`[^\\\\${quote[0]}${formatted ? '{}' : ''}]+|.`), 'string'])
  return rules
}

export function workspaceLanguage(python: languages.IMonarchLanguage): languages.IMonarchLanguage {
  return {
    ...python, tokenPostfix: '.' + PYTHON_WORKSPACE_LANGUAGE, defaultToken: 'source',
    keywords, builtins, literals: ['True', 'False', 'None'],
    tokenizer: {
      ...python.tokenizer,
      root: [
        [/\s+/, 'source'], [/#.*/, 'comment'],
        [/(def)(\s+)([a-zA-Z_]\w*)/, ['keyword', 'source', 'function']],
        [/(class)(\s+)([a-zA-Z_]\w*)/, ['keyword', 'source', 'type']],
        [/(?:[fF][rR]?|[rR][fF])"""/, 'string', '@formatTripleDouble'],
        [/(?:[fF][rR]?|[rR][fF])'''/, 'string', '@formatTripleSingle'],
        [/[fF][rR]?"|[rR][fF]"/, 'string', '@formatDouble'],
        [/[fF][rR]?'|[rR][fF]'/, 'string', '@formatSingle'],
        [/"""/, 'string', '@tripleDouble'], [/'''/, 'string', '@tripleSingle'],
        [/[bBrRuU]?"/, 'string', '@double'], [/[bBrRuU]?'/, 'string', '@single'],
        [/[a-zA-Z_]\w*(?=\s*\()/, { cases: { '@keywords': 'keyword', '@builtins': 'type', '@default': 'function' } }],
        [/[a-zA-Z_]\w*/, { cases: { '@literals': 'number', '@keywords': 'keyword', '@builtins': 'type', '@default': 'identifier' } }],
        [/0[xX][\da-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|(?:\d[\d_]*(?:\.[\d_]*)?|\.\d[\d_]*)(?:[eE][+-]?[\d_]+)?[jJ]?/, 'number'],
        [/[{}[\]()]/, 'delimiter'], [/[+\-*/%=!<>:;,.&|^~@]+/, 'delimiter'],
      ],
      single: stringRules("'", false), double: stringRules('"', false),
      tripleSingle: stringRules("'''", false), tripleDouble: stringRules('"""', false),
      formatSingle: stringRules("'", true), formatDouble: stringRules('"', true),
      formatTripleSingle: stringRules("'''", true), formatTripleDouble: stringRules('"""', true),
      expression: [[/\}/, 'string.escape', '@pop'], [/\{/, 'delimiter', '@nested'], { include: '@root' }],
      nested: [[/\}/, 'delimiter', '@pop'], [/\{/, 'delimiter', '@push'], { include: '@root' }],
    },
  }
}

type Monaco = typeof import('monaco-editor')
type PythonDefinition = { conf: languages.LanguageConfiguration; language: languages.IMonarchLanguage }
const initialized = new WeakSet<Monaco>()
export function defineWorkspaceThemes(monaco: Monaco) {
  if (initialized.has(monaco)) return
  // The pinned Monaco basic-languages contribution exposes its lazy loader
  // on the Python entry. Reuse its pairing, indentation and comment settings.
  const python = monaco.languages.getLanguages().find(item => item.id === 'python') as
    (languages.ILanguageExtensionPoint & { loader(): Promise<PythonDefinition> })
  monaco.languages.register({ id: PYTHON_WORKSPACE_LANGUAGE })
  monaco.languages.registerTokensProviderFactory(PYTHON_WORKSPACE_LANGUAGE, {
    async create() {
      const { conf, language } = await python.loader()
      monaco.languages.setLanguageConfiguration(PYTHON_WORKSPACE_LANGUAGE, { ...conf })
      return workspaceLanguage(language)
    },
  })
  const rules = Object.entries(workspaceTokens).map(([token, foreground]) => ({
    token: token + '.' + PYTHON_WORKSPACE_LANGUAGE, foreground, fontStyle: token === 'comment' ? 'italic' : '',
  }))
  defineMonacoThemes({ editor: { defineTheme(name, data) {
    const base = data as editor.IStandaloneThemeData
    monaco.editor.defineTheme(name, base)
    monaco.editor.defineTheme('workspace-' + name, { ...base, rules: [...base.rules, ...rules] })
  } } })
  initialized.add(monaco)
}

// Use the same augmented token map regardless of which editor mounts last,
// and restore the regular theme when the last Python workspace unmounts.
const listeners = new Set<() => void>()
let workspaces = 0
function subscribe(listener: () => void) {
  listeners.add(listener)
  return () => { listeners.delete(listener) }
}
export function useEditorTheme(theme: ResolvedTheme, workspace: boolean) {
  const mixed = useSyncExternalStore(subscribe, () => workspaces > 0, () => false)
  useLayoutEffect(() => {
    if (!workspace) return
    workspaces++
    listeners.forEach(listener => listener())
    return () => {
      workspaces--
      listeners.forEach(listener => listener())
    }
  }, [workspace])
  return workspace || mixed
    ? { theme: 'workspace-' + MONACO_THEME_NAMES[theme], beforeMount: defineWorkspaceThemes }
    : { theme: MONACO_THEME_NAMES[theme], beforeMount: defineMonacoThemes }
}
