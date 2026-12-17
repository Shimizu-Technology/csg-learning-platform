# Hafa Class CLI (`hafa`)

Scoped command-line access for an admin's assistant to read new class items, reply to messages and help requests, and grade submissions.

## Scopes

Tokens use the `csg_ap_` prefix, are owned by an active school admin, and are pinned to that admin's school. Sending a different `X-School-Slug` is refused (`403`).

| Scope | Allowed actions |
| --- | --- |
| `read` | `GET /api/v1/grading_queue`, `GET /api/v1/submissions`, `GET /api/v1/submissions/:id`, `GET /api/v1/help_requests`, `GET /api/v1/help_requests/:id`, `GET /api/v1/support_queue`, `GET /api/v1/channels`, `GET /api/v1/channels/:id`, `GET /api/v1/direct_conversations`, `GET /api/v1/direct_conversations/:id`, `GET /api/v1/messages/:id/thread`, `GET /api/v1/messages/search` |
| `messages:write` | `POST /api/v1/agent/messages`, `POST /api/v1/help_requests/:help_request_id/replies` |
| `grading:write` | `PATCH /api/v1/submissions/:id/grade` |

- Every other endpoint refuses `csg_ap_` tokens (`401`).
- A valid token missing the required scope gets `403` with `code: "forbidden_scope"` and `scope: "<required_scope>"`.
- Read requests never mark messages or notifications as read and never update the owner's `last_seen_at`.
- Writes made with a key are traceable to that key: messages record `agent_posting_token_id` and `sent_via_label`; grades (`submission_graded`) and help replies (`help_request_replied`) record `agent_posting_token_id` on `activity_events`.
- Per-token rate limits apply (120 reads/min, 30 writes/min).

## Creating and revoking a key

- **Web UI (recommended):** open **Admin → School settings → Assistant tokens**, enter a name, expiry, and scopes, and copy the token once. Click **Revoke** on any active token to disable it immediately.
- **Rake task (local / operator shell):**
  ```bash
  bin/rails "agent_posting:tokens:create[<user_id>,CLI assistant,90,read messages:write grading:write]"
  bin/rails "agent_posting:tokens:revoke[<token_id>]"
  ```

## Environment & wrapper

`scripts/hafa` is a single Python 3 standard-library executable (no build step).

- `HAFA_API_KEY` — required for authenticated commands (never passed as a CLI argument, never printed).
- `HAFA_API_URL` — optional API base URL (default: `https://learn-api.codeschoolofguam.com`).
- `scripts/hafa-wrapper` — wrapper modeled on `mta`. It injects `HAFA_API_KEY` from `~/.config/shimizu-technology/hafa-api-key` (`0600`, Mac mini) or macOS Keychain service `hafa-class-api`, account `agent-key` (MacBook).

## Commands

Add `--json` to any command for machine-readable output.

```bash
hafa health
hafa new [--since ISO] [--cohort ID]

hafa messages list [--cohort ID] [--type all|channels|dms] [--unread]
hafa messages read (--channel ID | --dm ID | --thread MESSAGE_ID) [--limit N]
hafa messages search <query> [--limit N]
hafa messages send (--channel ID | --dm ID | --recipient ID) [--thread ID] [--file PATH] [--idempotency-key KEY] [--yes]

hafa help list [--status open|acknowledged|resolved|canceled] [--cohort ID] [--student ID] [--queue]
hafa help show <id>
hafa help reply <id> [--resolve] [--file PATH] [--client-request-id KEY] [--yes]

hafa submissions list [--cohort ID] [--module ID] [--student ID] [--ungraded] [--queue]
hafa submissions show <id>
hafa submissions grade <id> --grade GRADE [--base-updated-at ISO] [--file PATH] [--rubric-file PATH] [--yes]
```

### Dry-run safety, approvals, and retries

For `messages send`, `help reply`, and `submissions grade`, body/feedback text is read from `--file` or stdin.

- **Without `--yes` (dry run):** looks up the target so you see who receives it (channel name/cohort, DM participants, recipient name, help request student/context, or submission student/exercise/version; or an explicit `recipient unverified` notice if lookup fails), shows the GitHub issue warning when grading a Redo with `redo_posts_to_github`, generates an idempotency/request key, and prints the exact approved command to run with `--yes`. Sends nothing.
- **With `--yes`:** requires the explicit approval guard from the dry run (`--idempotency-key` for `messages send`, `--client-request-id` for `help reply`, `--base-updated-at` for `submissions grade`).
- **Retries and network safety:**
  - `messages send --yes` and `help reply --yes` retry transient network/socket errors (`OSError`, `http.client.HTTPException`, timeouts, 502/503/504) with the same key; on failure, they print the key with a note to re-run with that same key.
  - `submissions grade --yes` never retries `PATCH` automatically (so a saved grade whose response was lost will not turn into a `409`); on a lost response it reports that the outcome is unknown and to check `hafa submissions show <id>`.
  - HTTP redirects are always refused so `Authorization` headers are never forwarded across redirects.
- **`hafa new`:** reads active help requests from `GET /api/v1/support_queue`, skips superseded submission attempts (`latest_submission_id != id`), compares `--since` against `updated_at` so edited submissions are included, and prints a warning if any source reports a limit or truncation.

### Exit codes

| Exit code | Meaning |
| --- | --- |
| `0` | Success (including dry-run preview) |
| `1` | Network or unexpected HTTP error |
| `2` | Usage error, missing `HAFA_API_KEY`, or `422` validation error |
| `3` | `401 Unauthorized` (invalid, revoked, expired, or non-admin token) |
| `4` | `403 Forbidden` (including `forbidden_scope` with missing scope name) |
| `5` | `409 Conflict` (including `stale_submission` / `superseded_submission`) |
| `6` | `429 Too Many Requests` |
