# Nightly database backup

Render runs the Docker job in Singapore at **17:47 UTC** daily (`47 17 * * *`, 03:47 ChST the next day). PostgreSQL 17's `pg_dump` streams a custom-format dump through age. The job checks the encrypted file's size, uploads it with SSE-S3, and logs the object key, byte count, and SHA-256. A failure sends one Resend alert when alert credentials are available.

## Job configuration

| Variable | Value |
| --- | --- |
| `BACKUP_DATABASE_URL` | Neon direct endpoint with TLS (`sslmode=require`) and the read-only backup role |
| `AGE_RECIPIENT` | Classic X25519 age public key (62 characters, starting with `age1`) |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_REGION` | Backup writer credentials and bucket region |
| `BACKUP_BUCKET` | Private backup bucket, with a 30-day expiration policy |
| `BACKUP_PREFIX` | Defaults to `db-backups/neon-production/` |
| `RESEND_API_KEY` | Resend sending key |
| `ALERT_FROM` | Verified sender, defaults to `noreply@shimizu-technology.com` |
| `OPS_ALERT_EMAILS` | Comma-separated operations recipients |

Build with `ops/db-backup` as the Docker context. The writer needs only `s3:PutObject` on the backup prefix. The encryption exit status determines success, so an age warning on stderr does not fail the job. Keys follow `<prefix>YYYY/MM/DD/csg-YYYYMMDDTHHMMSSZ.dump.age` in UTC.

On Rails, set `DB_BACKUP_BUCKET` to enable the hourly `db_backup_freshness` task. Set `DB_BACKUP_PREFIX` if the job uses a custom prefix, and optionally set `DB_BACKUP_MAX_AGE_HOURS` (default 26). Give the app's existing AWS identity prefix-scoped `s3:ListBucket` access to the backup bucket. The task checks today's and yesterday's UTC folders, alerts through the app's existing ops email setup, and waits at least six hours between alert attempts. Check `scheduled:status` and the scheduled tick logs for results.

## Restore and verify

Use authorized reader credentials to download the chosen `.dump.age` object. Keep the identity file on the restore machine. Install age and PostgreSQL 17 client tools. The target server must also be PostgreSQL 17.

For a recovery, provision a fresh PostgreSQL 17 database and verify the target before restoring. Use Bash to stream the archive as SQL and remove the Neon-specific column version statements before loading into vanilla PostgreSQL.

```bash
set -o pipefail
age -d -i /path/to/identity.txt -- /path/to/backup.dump.age |
  pg_restore --no-owner --no-acl -f - |
  grep -v -E '^ALTER TABLE ONLY .* ALTER COLUMN .* SET \(pg_attver=[0-9]+\);$' |
  psql -X -q -v ON_ERROR_STOP=1 -d recovery_database
```

Use the verified recovery connection settings when running the command. Reapply target-specific ownership and access grants before putting the restored database into service.

For a drill, run from the repository root against local PostgreSQL on 127.0.0.1, using port 5432 by default.

```bash
ops/db-backup/restore-test.sh /path/to/backup.dump.age /path/to/identity.txt csg_qa_restore_20261203
```

Use a local role with database creation privileges. Add `--port PORT` to select a local PostgreSQL 17 instance on a different port. The script allows `PGUSER` and `PGPASSWORD` and rejects all other `PG*` overrides. It requires a new database, prints aggregate verification results, and drops the database on completion. Append `--keep` to retain a successful restore. Run the drill after the first live backup and monthly thereafter. Compare the schema version and counts with the expected snapshot, and check the constraint and orphan counts.

**Losing the age private key makes the backups unreadable.** Keep copies in Keychain and 1Password and confirm access during the restore drill.
