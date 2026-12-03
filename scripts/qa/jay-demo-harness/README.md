# Actualize demo harness (Jay), source mirror

This folder mirrors the source of the Mac mini demo harness in
`/Users/agent/work/hafa-demo-jay/harness/`, so the harness and seed changes can be reviewed on the
demo branch. Run it from that folder, not from here: `run.py` finds this worktree at
`../../wt-jay-harness` and the brand assets and evidence next to it. Evidence, brand assets and the
development Clerk key file stay outside the repository.

Everything here is harness-only. Nothing under `api/app` or `web/src` changes.

| File | Purpose |
|---|---|
| `run.py`, `up.sh`, `down.sh`, `dump.sh` | Own the loopback PostgreSQL 17, API and web processes and the demo database |
| `seed.rb` | Scene data on top of `scripts/qa/demo-school-fixtures.rb` |
| `server.rb`, `guard.rb` | API entry point and database guard |
| `invite_stub.rb` | Scene 4.1 invite modes: offline stub, or real **development** Clerk invitations with `--clerk-invites`. Only the invite mail send is stubbed (the harness has no Resend key) |
| `clerk.mjs`, `copy-password.sh`, `revoke-invites.mjs` | Development Clerk test users, the run password, and revoking proof invitations |
| `invite-proof.cjs`, `dec3-checks.cjs`, `verify.cjs`, `rewalk.cjs` | Playwright walkthroughs and checks |
| `make-steps-clips.sh` | Synthetic silent lesson clips |

Dec 3 changes: the 4.1 invite stub and its development-Clerk proof, the 3.1 seed fix (both meeting
slots in the current course week 5, five meeting weeks, so My meetings shows one card), and the
`--observer-accepted` flag (off by default, so 4.5 shows the #498 gate).
