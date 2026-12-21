# AGENTS.md

## Project Overview

CSG Learning Platform — the all-in-one learning hub for Code School of Guam.

Monorepo: `api/` (Rails 8.1 API-only) + `web/` (React 19 + Vite + Tailwind v4)

## Conventions

- **Auth:** Clerk (JWT verification on backend, ClerkProvider on frontend)
- **Icons:** Lucide React only. NO emojis in UI.
- **CSS:** Tailwind v4 only. No CSS modules or styled-components.
- **API:** RESTful JSON. All endpoints namespaced under `/api/v1/`
- **CORS:** Allow frontend origin only (`FRONTEND_URL` env var)
- **Deploy:** Render Singapore (API) + Netlify (frontend) + Neon (DB). Render deploys the API from `main`. A merge to `main` does **not** publish the web app: Netlify Git builds are stopped (since Dec 8, 2026), and the merge owner publishes deliberately, at most once a day, with the pinned CLI. Workers never publish. Steps: `docs/DEPLOYMENT.md` → Deploy Process.
- **Region:** Always Singapore on Render (closest to Guam)
- **Tests:** Minitest for Rails. TypeScript strict mode (`tsc --noEmit`) for frontend.
- **Linting:** RuboCop (rails-omakase) for Ruby. ESLint for TypeScript.
- **Security:** Brakeman + bundler-audit in CI. DOMPurify for any HTML rendering.

## Design System

- Colors: slate for neutrals, ruby/red for primary accents, green for success
- Rounded corners: `rounded-2xl` for cards and `rounded-xl` for buttons and primary controls
- Touch targets: interactive controls should be at least 44px on mobile
- Font: Manrope Variable with system-ui fallbacks
- Public pages deliberately use Newsreader (`font-display`) for editorial headings and `rounded-md` brand controls. Signed-in learning pages retain the app typography and corner sizes above.
- Read support addresses from `brand.supportEmail` (or its `SUPPORT_EMAIL` alias), never a page-local literal.
- Spacing: consistent `py-24 lg:py-32` for sections
- Layout: mobile-first, collapsible sidebar, max-width containers

## Local database

- Default local PostgreSQL database names are `csg_learning_development` (override with `DEVELOPMENT_DATABASE_NAME`) and `csg_learning_test` (override with `TEST_DATABASE_NAME`).
- Keep local database names unique per repository so `db:` tasks cannot collide with other apps on the same Postgres server.
- `DATABASE_URL` takes precedence over `database.yml` defaults in every environment. Quote env values (`env DATABASE_URL='...' <cmd>`) rather than sourcing unquoted env files.
- Agents running database commands, seeds, imports, or tests must set `DATABASE_URL` to a task-unique local database (for example, `DATABASE_URL=postgresql://localhost/csg_<task>_test`) and confirm the target database before any `db:*`, seed, or import command. Run the check with the **same** `RAILS_ENV` and database variables as the command it guards. It reads the configuration without connecting, so it also works before `db:create`:
  ```bash
  RAILS_ENV=<env> DATABASE_URL=<url> bin/rails runner 'puts ActiveRecord::Base.connection_db_config.database'
  ```
  Never run `db:drop`, `db:reset`, or `db:schema:load` without confirming the target database first. Drop only the task-created database when finished.

## Production database and merge gates

- **Migration approval gate:** Before merging any PR that carries a database migration (`db/migrate`), list the migration (file and what it does) and get Leon's explicit `"OK A"` approval first. This holds even for additive migrations with zero rows.
- **Neon transaction pooler:** Production `DATABASE_URL` uses Neon's `-pooler` endpoint in PgBouncer transaction mode. CI runs the full API suite three times on full runs: directly (`test`), and through a transaction-mode PgBouncer with prepared statements off and on (`API / transaction pooler (false)` and `(true)`, gated by `API / transaction pooler`). Local tests usually hit Postgres directly, so a pooler-only bug can pass locally. Do not rely on session state (`pg_advisory_lock`, `SET` without `LOCAL`, prepared statements across transactions, `pg_backend_pid` continuity, or session temp tables); use transaction-scoped equivalents instead.
- **Merge authority:** The lead (or the named merge owner) merges ready PRs under Leon's standing preference unless he says hold. Workers never merge.
- **Hafa production programme (Dec 2026):** While the Hafa production programme is running, setup and other leads do not merge in this repo; hand PRs to the Hafa build lead (thread `mcp:launch:49e026d9fa997f2218b7489719f7f9b6a1477eb847b5085b86d7de00bb18f755`).

## Roles

| Role | Value | Access |
|------|-------|--------|
| `student` | 0 | Own content, progress, submissions |
| `instructor` | 1 | Staff views: students, grading, cohorts |
| `admin` | 2 | Everything: content management, team, settings |

## Key Documentation

- `docs/PRODUCT_VISION.md` — Product direction and philosophy
- `docs/ROADMAP.md` — Execution plan (phases, priorities)
- `docs/DEPLOYMENT.md` — Deployment runbook (Render + Netlify)
- `docs/API_REFERENCE.md` — All API endpoints
- `docs/BUILD_PLAN.md` — Original architecture design
- `api/README.md` — Backend setup, models, env vars
- `web/README.md` — Frontend setup, routes, components
