#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
# origin/main at the time of capture. Advance deliberately after reviewing main changes.
baseline=02fa2e5d8ddcf4139b8dd47744379e0362cdd651
database="csg_411p4_$(ruby -rsecurerandom -e 'puts SecureRandom.hex(8)')"
db_user=${FILE_RECORDING_GOLDENS_DB_USER:-agent}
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
  [[ "$DATABASE_URL" == "$database_url" && "$PRIMARY_DATABASE_URL" == "$database_url" && "$database" =~ ^csg_411p4_[0-9a-f]{16}$ ]] || return 1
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
cp "$root/api/test/integration/school_files_and_recordings_legacy_parity_test.rb" "$scratch/api/test/integration/"
cd "$scratch/api"
db createdb --maintenance-db="${database_url%/*}/postgres" "$database"
database_owned=1
db bin/rails db:schema:load
db env CAPTURE_FILE_RECORDING_GOLDENS="$scratch" bin/rails test test/integration/school_files_and_recordings_legacy_parity_test.rb -i /flag_off_matches_main/
fixture_temp=$(mktemp "$fixture_dir/.school_files_and_recordings_legacy.XXXXXXXX")
ruby -rjson -e '
  captures = ARGV.to_h do |name|
    responses = JSON.parse(File.binread("../#{name}.json"))
    abort "Invalid capture for #{name}" unless responses.is_a?(Array) && responses.size == 31 &&
      responses.all? { |row| row.is_a?(Hash) && [200, 204].include?(row["status"]) && row["body"].is_a?(String) && row["headers"].is_a?(Hash) }
    [name, responses]
  end
  puts JSON.pretty_generate(captures)
' \
  no_memberships csg_memberships > "$fixture_temp"
chmod 644 "$fixture_temp"
mv "$fixture_temp" "$fixture_dir/school_files_and_recordings_legacy.json"
fixture_temp=
