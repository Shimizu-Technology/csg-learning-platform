#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
baseline=97697d4a
scratch=$(mktemp -d)
database="csg_teaching_goldens_$$"
export RAILS_ENV=test PARALLEL_WORKERS=1 DATABASE_URL="postgresql://agent@127.0.0.1:5432/$database"
db() {
  printf 'DATABASE_URL=%s\n' "$DATABASE_URL"
  [[ "$DATABASE_URL" == "postgresql://agent@127.0.0.1:5432/$database" && "$database" =~ ^csg_teaching_goldens_[0-9]+$ ]]
  "$@"
}
cleanup() {
  if [[ -f "$scratch/api/bin/rails" ]]; then
    (cd "$scratch/api" && db bin/rails db:drop)
  fi
  rm -rf "$scratch"
}
trap cleanup EXIT

git -C "$root" archive "$baseline" api docs | tar -x -C "$scratch"
cp "$root/api/test/integration/school_teaching_spine_legacy_parity_test.rb" "$scratch/api/test/integration/"
cd "$scratch/api"
db bin/rails db:create db:schema:load
db env CAPTURE_TEACHING_SPINE_GOLDENS="$scratch" bin/rails test test/integration/school_teaching_spine_legacy_parity_test.rb
ruby -rjson -e 'puts JSON.pretty_generate(ARGV.to_h { |name| [name, JSON.parse(File.read("../#{name}.json"))] })' \
  no_memberships csg_memberships > "$root/api/test/fixtures/school_teaching_spine_legacy.json"
