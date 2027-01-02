export type EditableRunnerLanguage = 'ruby' | 'javascript';
export type CodeRunnerLanguage = EditableRunnerLanguage | 'python';

export function isEditableRunnerLanguage(language: string): language is EditableRunnerLanguage {
  return language === 'ruby' || language === 'javascript';
}

export function isRunnerLanguage(value: unknown): value is string {
  return typeof value === 'string' && value.trim().length > 0;
}

export interface CodeRunnerConfig {
  enabled: boolean;
  languagePicked?: boolean; // Device draft only. A toggle does not imply a language choice.
  language: string; // Preserve languages introduced on the web before the next app update.
}

export function codeRunnerLanguageForFilename(filename: string): CodeRunnerLanguage {
  const extension = filename.trim().split('.').pop()?.toLowerCase();
  return ['js', 'jsx', 'mjs', 'cjs', 'ts', 'tsx'].includes(extension || '') ? 'javascript' : 'ruby';
}

export function normalizeCodeRunnerConfig(config: unknown, fallback: string): CodeRunnerConfig {
  const runner = config && typeof config === 'object' ? (config as { runner?: unknown }).runner : null;
  if (!runner || typeof runner !== 'object') return { enabled: false, language: fallback };
  const candidate = runner as { enabled?: unknown; language?: unknown };
  return {
    enabled: candidate.enabled === true,
    language: isRunnerLanguage(candidate.language) ? candidate.language : fallback,
  };
}

function canChangeLanguage(from: string, to: string) {
  return isEditableRunnerLanguage(from) && isEditableRunnerLanguage(to);
}

export function runnerForDraft(server: CodeRunnerConfig, draft?: CodeRunnerConfig, sameVersion = false): CodeRunnerConfig {
  if (!draft) return server;
  // Older pickers saved only the language. A difference proves a pick only on the same revision.
  const legacyPick = sameVersion && draft.languagePicked === undefined && draft.language !== server.language;
  if ((draft.languagePicked === true || legacyPick) && canChangeLanguage(server.language, draft.language)) {
    return { ...draft, languagePicked: true };
  }
  return { enabled: draft.enabled, language: server.language };
}

// Starter code and automated checks are authored on the web; keep them when the phone edits the runner.
export function submissionConfigWithRunner(existing: Record<string, unknown> | undefined, runner: CodeRunnerConfig, isTextSubmission: boolean) {
  const current = existing?.runner && typeof existing.runner === 'object' ? existing.runner as Record<string, unknown> : {};
  return {
    ...(existing || {}),
    runner: {
      ...current,
      enabled: isTextSubmission && runner.enabled,
      language: isRunnerLanguage(current.language) && !canChangeLanguage(current.language, runner.language)
        ? current.language
        : runner.language,
    },
  };
}
