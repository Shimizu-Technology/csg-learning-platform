#!/usr/bin/env bash
set -euo pipefail

usage() {
  printf 'Usage: %s encrypted-dump age-identity csg_qa_restore_YYYYMMDD [--port PORT] [--keep]\n' "$0" >&2
  exit 2
}

[[ $# -ge 3 ]] || usage
dump=$1 identity=$2 database=$3 keep='' port=5432
shift 3
while [[ $# -gt 0 ]]; do
  case "$1" in
    --keep) keep=true; shift ;;
    --port)
      [[ ${2:-} =~ ^[0-9]{1,5}$ ]] && (( 10#$2 >= 1 && 10#$2 <= 65535 )) || usage
      port=$2
      shift 2
      ;;
    *) usage ;;
  esac
done
[[ "$database" =~ ^csg_qa_restore_[0-9]{8}$ && -f "$dump" && -r "$dump" && -f "$identity" && -r "$identity" ]] || usage

for variable in "${!PG@}"; do
  case "$variable" in
    PGPASSWORD|PGUSER) ;;
    *) printf 'Refusing PostgreSQL environment override %s\n' "$variable" >&2; exit 2 ;;
  esac
done

# Pass the numeric loopback address on every call and bypass user psql startup.
local_connection=(--host=127.0.0.1 --port="$port" --no-password)
server_version=$(psql "${local_connection[@]}" -X -At -v ON_ERROR_STOP=1 -d postgres -c 'SHOW server_version_num')
if [[ ! "$server_version" =~ ^17[0-9]{4}$ ]]; then
  printf 'Restore test requires a PostgreSQL 17 server\n' >&2
  exit 2
fi

created=false
cleanup() {
  local status=$?
  if [[ "$created" == true && ( -z "$keep" || "$status" != 0 ) ]]; then
    dropdb "${local_connection[@]}" --maintenance-db=postgres "$database" || status=1
  fi
  exit "$status"
}

trap cleanup EXIT
createdb "${local_connection[@]}" --maintenance-db=postgres "$database"
created=true
if ! age -d -i "$identity" -- "$dump" 2>/dev/null |
    pg_restore --no-owner --no-acl -f - 2>/dev/null |
    grep -v -E '^ALTER TABLE ONLY .* ALTER COLUMN .* SET \(pg_attver=[0-9]+\);$' |
    psql "${local_connection[@]}" -X -q -v ON_ERROR_STOP=1 -d "$database" >/dev/null 2>&1; then
  printf 'Restore failed while decrypting or loading the archive\n' >&2
  exit 1
fi

q() {
  psql "${local_connection[@]}" -X -At -v ON_ERROR_STOP=1 -d "$database" -c "$1"
}
q "SELECT 'schema_version=' || max(version) FROM public.schema_migrations"
q "SELECT 'migration_count=' || count(*) FROM public.schema_migrations"
q "SELECT 'max_message_at=' || coalesce(max(created_at)::text, '') FROM public.messages"
q "SELECT 'max_progress_at=' || coalesce(max(updated_at)::text, '') FROM public.progresses"
q "SELECT 'max_tick_at=' || coalesce(max(last_succeeded_at)::text, '') FROM public.scheduled_task_runs"
for table in users submissions school_memberships messages schools cohorts enrollments lessons recordings workspaces channels; do
  q "SELECT 'count_$table=' || count(*) FROM public.$table"
done
q "SELECT 'not_valid_constraints=' || count(*) FROM pg_catalog.pg_constraint WHERE NOT convalidated"
q "SELECT 'orphan_submissions_users=' || count(*) FROM public.submissions s LEFT JOIN public.users u ON u.id = s.user_id WHERE u.id IS NULL"
q "SELECT 'orphan_memberships_users=' || count(*) FROM public.school_memberships m LEFT JOIN public.users u ON u.id = m.user_id WHERE u.id IS NULL"
q "SELECT 'orphan_memberships_schools=' || count(*) FROM public.school_memberships m LEFT JOIN public.schools s ON s.id = m.school_id WHERE s.id IS NULL"
q "SELECT 'orphan_messages_authors=' || count(*) FROM public.messages m LEFT JOIN public.users u ON u.id = m.author_id WHERE m.author_id IS NOT NULL AND u.id IS NULL"
q "SELECT 'orphan_enrollments_cohorts=' || count(*) FROM public.enrollments e LEFT JOIN public.cohorts c ON c.id = e.cohort_id WHERE c.id IS NULL"
