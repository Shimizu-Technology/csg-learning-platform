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

// Older drafts may contain a filename fallback in place of the web's language.
export function runnerLanguageForEdit(existing: unknown, selected: string): string {
  return isRunnerLanguage(existing) && !isEditableRunnerLanguage(existing) ? existing : selected;
}

// Starter code and automated checks are authored on the web; keep them when the phone edits the runner.
export function submissionConfigWithRunner(existing: Record<string, unknown> | undefined, runner: CodeRunnerConfig, isTextSubmission: boolean) {
  const current = existing?.runner && typeof existing.runner === 'object' ? existing.runner as Record<string, unknown> : {};
  return {
    ...(existing || {}),
    runner: {
      ...current,
      enabled: isTextSubmission && runner.enabled,
      language: runnerLanguageForEdit(current.language, runner.language),
    },
  };
}
