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
- These endpoints accept `csg_ap_` tokens only while school scoping is on (`ACTIVE_SCHOOL_SLUGS` is set). With it off, only `POST /api/v1/agent/messages` works, and only for CSG keys.
- A valid token missing the required scope gets `403` with `code: "forbidden_scope"` and `scope: "<required_scope>"`.
- Read requests never mark messages or notifications as read and never update the owner's `last_seen_at`.
- Write-only tokens (keys without `read` scope) receive minimal write responses so they cannot read existing data:
  - `POST /api/v1/agent/messages` echoes only the message just posted (`id`, `channel_id`, `direct_conversation_id`, `thread_root_id`, `body`, `sent_via_label`, `created_at`).
  - `POST /api/v1/help_requests/:help_request_id/replies` returns only `{ help_request: { id, status, updated_at }, reply: { id }, replayed }`.
  - `PATCH /api/v1/submissions/:id/grade` returns only `{ submission: { id, grade, updated_at } }`.
  - Keys with `read` and normal Clerk sessions keep the full responses.
- Writes made with a key are traceable to that key: messages record `agent_posting_token_id` and `sent_via_label`; grades (`submission_graded`) and help replies (`help_request_replied`) record `agent_posting_token_id` on `activity_events`.
- Per-token rate limits apply (120 reads/min, and 30 writes/min for messages plus a separate 30 for help replies and grades).

## Creating and revoking a key

- **Web UI (recommended):** open **Admin → School settings → Assistant tokens**, enter a name, expiry, and scopes, and copy the token once. Click **Revoke** on any active token to disable it immediately.
- **Rake task (local / operator shell):**
  ```bash
  bin/rails "agent_posting:tokens:create[<user_id>,CLI assistant,90,read messages:write grading:write]"
  bin/rails "agent_posting:tokens:revoke[<token_id>]"
  ```

The rake task works for an admin of one school. If you are an admin of more than one, create the key in that school's own settings page.

## Environment & wrapper

`scripts/hafa` is a single Python 3 standard-library executable (no build step).

- `HAFA_API_KEY` — required for authenticated commands (never passed as a CLI argument, never printed).
- `HAFA_API_URL` — optional API base URL (default: `https://learn-api.codeschoolofguam.com`). It must use `https` unless it points at this computer.
- `scripts/hafa-wrapper` — bash wrapper (compatible with macOS bash 3.2 and Linux bash) modeled on `mta`. It injects `HAFA_API_KEY` from `~/.config/shimizu-technology/hafa-api-key` (`0600`, Mac mini) or macOS Keychain service `hafa-class-api`, account `agent-key` (MacBook).

## Commands

Add `--json` to any command for machine-readable output.

```bash
hafa health
hafa new [--since ISO] [--cohort ID]

hafa messages list [--cohort ID] [--type all|channels|dms] [--unread]
hafa messages read (--channel ID | --dm ID | --thread MESSAGE_ID) [--limit N]
hafa messages search <query> [--limit N]
hafa messages send (--channel ID | --dm ID | --recipient ID) [--thread ID] [--workspace ID] [--file PATH] [--idempotency-key KEY] [--approved-sha256 SHA] [--yes]

hafa help list [--status open|acknowledged|resolved|canceled] [--cohort ID] [--student ID] [--queue]
hafa help show <id>
hafa help reply <id> [--resolve] [--file PATH] [--client-request-id KEY] [--approved-sha256 SHA] [--yes]

hafa submissions list [--cohort ID] [--module ID] [--student ID] [--ungraded] [--queue [--filter NAME] [--page N]]
hafa submissions show <id>
hafa submissions grade <id> --grade GRADE [--base-updated-at ISO] [--file PATH] [--rubric-file PATH] [--approved-sha256 SHA] [--yes]
```

### Dry-run safety, approvals, and retries

For `messages send`, `help reply`, and `submissions grade`, body/feedback text is read from `--file` or stdin.

- **Without `--yes` (dry run):** looks up the target so you see who receives it (channel name/cohort, DM participants, 1:1 2-user DM for `--recipient`, help request student/cohort/context, or submission student/exercise/version; if the lookup fails there is no approved command), names the GitHub repository or issue when a Redo will post there, notes that a passing grade can close an earlier Redo issue and post the grade there, generates an idempotency/request key, shows which server it will use, computes a SHA-256 over the server, key, action, destination details, and full payload (`--approved-sha256`), and prints the exact approved command to run with `--yes` (using absolute paths for `--file` / `--rubric-file`, and noting when the same text must be piped into stdin). Sends nothing.
- **With `--yes`:** requires both the approval guard (`--idempotency-key` for `messages send`, `--client-request-id` for `help reply` (it comes from the preview, which makes a new one each time), `--base-updated-at` for `submissions grade`) and `--approved-sha256`. Before sending, the CLI looks the destination up again, recomputes the SHA-256, and exits with code `2` if content is missing, a file was edited, or the server (`HAFA_API_URL`), key, destination (for example a channel's visibility, whether students can see it, or the GitHub repository a Redo posts to), or any flag changed. Sending and grading therefore also need the `read` scope in the CLI. `--rubric-file` accepts only `rubric_criterion_id`, `rating`, and `feedback` in each entry.
- **Retries and network safety:**
  - `messages send --yes` and `help reply --yes` retry transient network/socket errors (`OSError`, `http.client.HTTPException`, timeouts, 502/503/504, non-JSON 200 responses, and truncated error bodies) with the same key; on failure, they print the key with a note to re-run with that same key.
  - `submissions grade --yes` never retries `PATCH` automatically (so a saved grade whose response was lost will not turn into a `409`); on a lost response, non-JSON 200, truncated body, or any `5xx` status it reports that the outcome is unknown and to check `hafa submissions show <id>`.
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
