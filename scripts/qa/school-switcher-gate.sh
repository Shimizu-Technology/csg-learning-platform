#!/usr/bin/env bash
# Uses the existing QA harness with two disposable local databases.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ -e .qa-local/state.json ]]; then
  echo 'An existing QA harness owns this worktree.' >&2
  exit 1
fi

clean_owned_database() {
  [[ -f .qa-local/state.json ]] || return 0
  local owned
  owned=$(python3 -c 'import json; print(json.load(open(".qa-local/state.json"))["database"])')
  [[ "$owned" == "$QA_DATABASE" ]] || return 1
  scripts/qa/run clean
  if [[ -n ${DEV_LIFECYCLE_SESSION:-} ]]; then
    for pid in "${owned_pids[@]}"; do
      dev-lifecycle release --session "$DEV_LIFECYCLE_SESSION" process "$pid"
    done
    owned_pids=()
  fi
}

export QA_SPEC=school-switcher.spec.ts
unset ACTIVE_SCHOOL_SLUGS
for mode in on off; do
  owned_pids=()
  export QA_SCHOOL_SWITCHER="$mode"
  export QA_DATABASE="csg_qa_switch_${mode}_$$_$(date +%s)"
  export DATABASE_URL="postgresql://localhost/$QA_DATABASE"
  export PRIMARY_DATABASE_URL="$DATABASE_URL"
  trap clean_owned_database EXIT
  scripts/qa/run start
  if [[ -n ${DEV_LIFECYCLE_SESSION:-} ]]; then
    while read -r pid; do
      dev-lifecycle claim --session "$DEV_LIFECYCLE_SESSION" process "$pid" --reason 'School switcher browser QA'
      owned_pids+=("$pid")
    done < <(python3 -c 'import json; print(*[p["pid"] for p in json.load(open(".qa-local/state.json"))["processes"]], sep="\n")')
  fi
  node web/node_modules/@playwright/test/cli.js test --config scripts/qa/playwright.config.ts
  clean_owned_database
  trap - EXIT
done
