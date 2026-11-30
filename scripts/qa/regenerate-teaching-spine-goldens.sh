#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
baseline=92642b5f
database="csg_teaching_goldens_$(ruby -rsecurerandom -e 'puts SecureRandom.hex(8)')"
db_user=${TEACHING_GOLDENS_DB_USER:-agent}
[[ "$db_user" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]]
database_url="postgresql://$db_user@127.0.0.1:5432/$database"
export RAILS_ENV=test PARALLEL_WORKERS=1 DATABASE_URL="$database_url"
export PRIMARY_DATABASE_URL="$DATABASE_URL"

scratch=$(mktemp -d)
fixture_dir="$root/api/test/fixtures"
fixture_temp=
database_owned=0
db() {
  printf 'DATABASE_URL=%s\nPRIMARY_DATABASE_URL=%s\n' "$DATABASE_URL" "$PRIMARY_DATABASE_URL"
  [[ "$DATABASE_URL" == "$database_url" && "$PRIMARY_DATABASE_URL" == "$database_url" && "$database" =~ ^csg_teaching_goldens_[0-9a-f]{16}$ ]] || return 1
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
cp "$root/api/test/integration/school_teaching_spine_legacy_parity_test.rb" "$scratch/api/test/integration/"
cd "$scratch/api"
db createdb --maintenance-db="${database_url%/*}/postgres" "$database"
database_owned=1
db bin/rails db:schema:load
db env CAPTURE_TEACHING_SPINE_GOLDENS="$scratch" bin/rails test test/integration/school_teaching_spine_legacy_parity_test.rb
fixture_temp=$(mktemp "$fixture_dir/.school_teaching_spine_legacy.XXXXXXXX")
ruby -rjson -e 'puts JSON.pretty_generate(ARGV.to_h { |name| [name, JSON.parse(File.read("../#{name}.json"))] })' \
  no_memberships csg_memberships > "$fixture_temp"
mv "$fixture_temp" "$fixture_dir/school_teaching_spine_legacy.json"
fixture_temp=
