#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
baseline=2c1be5e1
scratch=$(mktemp -d)
database="csg_comms_goldens_$$"
export RAILS_ENV=test PARALLEL_WORKERS=1 DATABASE_URL="postgresql://agent@127.0.0.1:5432/$database"
db() {
  printf 'DATABASE_URL=%s\n' "$DATABASE_URL"
  [[ "$DATABASE_URL" == "postgresql://agent@127.0.0.1:5432/$database" && "$database" =~ ^csg_comms_goldens_[0-9]+$ ]]
  "$@"
}
cleanup() {
  if [[ -f "$scratch/api/bin/rails" ]]; then
    (cd "$scratch/api" && db bin/rails db:drop) || true
  fi
  rm -rf "$scratch"
}
trap cleanup EXIT

git -C "$root" archive "$baseline" api docs | tar -x -C "$scratch"
cp "$root/api/test/integration/school_communications_legacy_parity_test.rb" "$scratch/api/test/integration/"
cd "$scratch/api"
db bin/rails db:create db:schema:load
db env CAPTURE_COMMS_GOLDENS="$scratch" bin/rails test test/integration/school_communications_legacy_parity_test.rb
ruby -EUTF-8 -rjson -e 'puts JSON.pretty_generate(ARGV.to_h { |name| [name, JSON.parse(File.read("../#{name}.json"))] })' \
  no_memberships csg_memberships > "$root/api/test/fixtures/school_communications_legacy.json"
printf 'Wrote %s from baseline %s\n' "$root/api/test/fixtures/school_communications_legacy.json" "$baseline"
