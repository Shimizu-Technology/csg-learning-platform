#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
baseline=${COMMS_GOLDENS_BASE_SHA:-$(git merge-base origin/main HEAD)}
[[ "$baseline" =~ ^[0-9a-f]{40}$ ]]
git cat-file -e "$baseline^{commit}"
printf 'Capturing flag-off parity from base SHA %s\n' "$baseline"
database="csg_comms_goldens_$(ruby -rsecurerandom -e 'puts SecureRandom.hex(8)')"
db_user=${COMMS_GOLDENS_DB_USER:-agent}
[[ "$db_user" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]]
database_url="postgresql://$db_user@127.0.0.1:5432/$database"
export RAILS_ENV=test PARALLEL_WORKERS=1 DATABASE_URL="$database_url"
export PRIMARY_DATABASE_URL="$DATABASE_URL"
export PUBLIC_FRONTEND_URL="http://localhost:5173"
unset WEB_PUSH_PUBLIC_KEY WEB_PUSH_PRIVATE_KEY WEB_PUSH_SUBJECT

scratch=$(mktemp -d)
fixture_dir="$root/api/test/fixtures"
fixture_temp=
database_owned=0
db() {
  printf 'DATABASE_URL=%s\nPRIMARY_DATABASE_URL=%s\n' "$DATABASE_URL" "$PRIMARY_DATABASE_URL"
  [[ "$DATABASE_URL" == "$database_url" && "$PRIMARY_DATABASE_URL" == "$database_url" && "$database" =~ ^csg_comms_goldens_[0-9a-f]{16}$ ]] || return 1
  "$@"
}
cleanup() {
  local status=$?
  if [[ "$database_owned" == 1 ]]; then
    db dropdb --maintenance-db="${database_url%/*}/postgres" "$database" || status=1
  fi
  [[ -z "$fixture_temp" ]] || rm -f "$fixture_temp"
  rm -rf "$scratch"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

git -C "$root" archive "$baseline" api docs | tar -x -C "$scratch"
cp "$root/api/test/integration/school_communications_legacy_parity_test.rb" "$scratch/api/test/integration/"
cd "$scratch/api"
db createdb --maintenance-db="${database_url%/*}/postgres" "$database"
database_owned=1
db bin/rails db:schema:load
db env CAPTURE_COMMS_GOLDENS="$scratch" bin/rails test test/integration/school_communications_legacy_parity_test.rb
fixture_temp=$(mktemp "$fixture_dir/.school_communications_legacy.XXXXXXXX")
ruby -EUTF-8 -rjson -e '
  combined = ARGV.to_h do |name|
    data = JSON.parse(File.read("../#{name}.json"))
    abort "Invalid capture for #{name}: missing http array" unless data["http"].is_a?(Array) && data["http"].any?
    abort "Invalid capture for #{name}: missing cable object" unless data["cable"].is_a?(Hash) && data["cable"]["broadcasts"].is_a?(Array)
    [ name, data ]
  end
  puts JSON.pretty_generate(combined)
' no_memberships csg_memberships > "$fixture_temp"
mv "$fixture_temp" "$fixture_dir/school_communications_legacy.json"
fixture_temp=
printf 'Wrote %s from baseline %s\n' "$fixture_dir/school_communications_legacy.json" "$baseline"
