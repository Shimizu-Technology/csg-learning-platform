#!/usr/bin/env bash
set -euo pipefail
set +x
umask 077

step='validate configuration'
dump_file=''

cleanup() {
  if [[ -n "$dump_file" ]]; then
    rm -f -- "$dump_file"
  fi
}

fail() {
  trap - ERR
  set +e
  printf 'CSG DB backup failed at step: %s\n' "$step" >&2

  # Use only the fixed step label. Provider and subprocess output can contain secrets.
  if [[ -n "${RESEND_API_KEY:-}" && -n "${OPS_ALERT_EMAILS:-}" ]]; then
    if jq -en \
      --arg from "${ALERT_FROM:-noreply@shimizu-technology.com}" \
      --arg emails "$OPS_ALERT_EMAILS" --arg step "$step" '
        ($emails | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0)) | unique) as $to
        | select($to | length > 0)
        | {from: $from, to: $to, subject: "CSG DB backup FAILED", text: ("Failed step: " + $step)}
      ' 2>/dev/null | curl --disable --fail --silent --max-time 30 --output /dev/null \
        --header "Authorization: Bearer $RESEND_API_KEY" \
        --header 'Content-Type: application/json' --data-binary @- \
        https://api.resend.com/emails 2>/dev/null; then
      :
    else
      printf 'CSG DB backup failure email could not be sent\n' >&2
    fi
  fi
  exit 1
}

trap cleanup EXIT
trap fail ERR

for input in BACKUP_DATABASE_URL AGE_RECIPIENT AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_REGION BACKUP_BUCKET RESEND_API_KEY OPS_ALERT_EMAILS; do
  [[ -n "${!input:-}" ]]
done

step='prepare temporary file and object key'
dump_file=$(mktemp)
stamp=$(date -u +%Y%m%dT%H%M%SZ)
prefix=${BACKUP_PREFIX:-db-backups/neon-production/}
key="${prefix%/}/${stamp:0:4}/${stamp:4:2}/${stamp:6:2}/csg-$stamp.dump.age"

step='dump and encrypt'
pg_dump -w -Fc --no-owner --no-acl --dbname="$BACKUP_DATABASE_URL" 2>/dev/null |
  age -r "$AGE_RECIPIENT" >"$dump_file" 2>/dev/null

step='verify encrypted dump size and checksum'
size=$(wc -c <"$dump_file")
(( size > 10240 ))
checksum=$(sha256sum <"$dump_file")

step='upload encrypted dump'
aws --no-cli-pager --region "$AWS_REGION" s3api put-object \
  --bucket "$BACKUP_BUCKET" --key "$key" --body "$dump_file" \
  --server-side-encryption AES256 >/dev/null 2>&1

printf 'key=%s size=%d sha256=%s\n' "$key" "$((size))" "${checksum%% *}"
