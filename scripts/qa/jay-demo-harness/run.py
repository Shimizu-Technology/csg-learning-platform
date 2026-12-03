"""Own the loopback demo processes, database and transient files on this Mac."""
import argparse
import fcntl
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import subprocess
import sys
import time
import urllib.request
from datetime import datetime
from zoneinfo import ZoneInfo

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1] / "wt-jay-harness"
STATE = REPO / ".qa-local" / "jay"
RUN = STATE / "run.json"
CLERK = STATE / "clerk.json"
MANIFEST = STATE / "fixture.json"
PG = Path("/opt/homebrew/opt/postgresql@17/bin")
PG_PORT, API_PORT, WEB_PORT = 55437, 3317, 5177
API, WEB = (f"http://127.0.0.1:{port}" for port in (API_PORT, WEB_PORT))
DEV = Path.home() / "Shared-Guidance/skills/local-dev-lifecycle/scripts/dev-lifecycle"
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("qa_run", str(REPO / "scripts/qa/run"))
qa = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(qa)


def save(state):
    temp = RUN.with_suffix(".tmp")
    temp.write_text(json.dumps(state, indent=2))
    temp.replace(RUN)


def db_env(state):
    database = state["database"]
    if not re.fullmatch(r"csg_qa_demo_\d{8}", database):
        raise RuntimeError("Invalid demo database name")
    url = f"postgresql://127.0.0.1:{PG_PORT}/{database}"
    # Permit toolchain paths and OS settings only. No app keys, Rails settings,
    # libpq routing, proxy environment, database aliases or dotenv files.
    env = {key: os.environ[key] for key in ("HOME", "PATH", "TMPDIR", "USER", "LANG", "LC_ALL") if key in os.environ}
    if shutil.which("mise"):
        bins = [Path(subprocess.check_output(["mise", "which", name], cwd=REPO, text=True).strip()).parent
                for name in ("ruby", "node")]
        env["PATH"] = os.pathsep.join([*(str(path) for path in bins), env["PATH"]])
    env.update(RAILS_ENV="test", RAILS_LOG_LEVEL="info", DATABASE_URL=url, PRIMARY_DATABASE_URL=url,
               JAY_STATE=str(STATE), JAY_REPO=str(REPO), NATIVE_QA_STATE=str(CLERK),
               QA_API_PORT=str(API_PORT), QA_WEB_PORT=str(WEB_PORT),
               QA_DEMO_SCHOOL="synthetic-actualize-demo", QA_DEMO_USE_PROVISIONED_SCHOOL="1",
               QA_LESSON_RECORDINGS="1", DEMO_SCHOOL_BRAND_DIR=str(HERE.parent / "brand-assets"),
               DEMO_SCHOOL_LOGO_FILE="actualize-logo.png", DEMO_SCHOOL_ACCENT="#0b98d8",
               FRONTEND_URL=WEB, PRODUCT_NAME="Hafa Class",
               SUPPORT_EMAIL="support@example.com", SCHOOL_SITE_URL="https://example.invalid",
               SCHOOL_APP_URL="https://example.invalid", PLATFORM_SUPPORT_EMAIL="support@example.com",
               VITE_SUPPORT_EMAIL="support@example.com", VITE_SCHOOL_SITE_URL="https://example.invalid",
               VITE_SCHOOL_APP_URL="https://example.invalid")
    if env["DATABASE_URL"] != url or env["PRIMARY_DATABASE_URL"] != url or any(key.startswith("PG") for key in env):
        raise RuntimeError("Database guard failed")
    return env


def env_file_value(paths, name):
    """Read one KEY=VALUE from private env files without echoing anything."""
    for path in paths:
        for line in Path(path).read_text().splitlines():
            key, sep, value = line.strip().removeprefix("export ").partition("=")
            if sep and key.strip() == name:
                return value.strip().strip("'\"")
    return None


def run(argv, env, *, cwd=REPO, log=None):
    if log:
        with (STATE / f"{log}.log").open("w") as out:
            subprocess.run(argv, env=env, cwd=cwd, stdout=out, stderr=subprocess.STDOUT, check=True)
    else:
        subprocess.run(argv, env=env, cwd=cwd, check=True)


def lifecycle(state, action, pid):
    if state.get("lifecycle"):
        if action == "claim":
            args = ["claim", "--session", state["lifecycle"], "--reason", "Actualize demo harness", "process", str(pid)]
        else:
            args = ["release", "--session", state["lifecycle"], "process", str(pid)]
        subprocess.run([DEV, *args], check=True)


def launch(state, name, argv, env, cwd, probe):
    with (STATE / f"{name}.log").open("w") as log:
        proc = subprocess.Popen(argv, env=env, cwd=cwd, start_new_session=True, stdout=log, stderr=subprocess.STDOUT)
    row = {"name": name, "pid": proc.pid, "started": qa.identity(proc.pid, ready=False)}
    state["processes"].append(row)
    save(state)
    for _ in range(120):
        if proc.poll() is not None:
            break
        if probe():
            row["identity"] = qa.identity(proc.pid)
            save(state)
            lifecycle(state, "claim", proc.pid)
            row["claimed"] = bool(state.get("lifecycle"))
            save(state)
            return
        time.sleep(0.5)
    raise RuntimeError(f"{name} failed to start; see {STATE / (name + '.log')}")


def http_up(url):
    try:
        with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(url, timeout=1):
            return True
    except OSError:
        return False


def status(pid, *, ready=True):
    try:
        identity = qa.identity(pid, ready=ready)
    except subprocess.CalledProcessError:
        return None
    return identity or None


def stop(row):
    pid = row["pid"]
    if status(pid, ready=False) is None:
        return
    if status(pid, ready=False) != row["started"] or (row.get("identity") and status(pid) != row["identity"]):
        raise RuntimeError(f"PID {pid} changed, refusing teardown")
    os.killpg(pid, signal.SIGTERM)
    for _ in range(100):
        try:
            os.waitpid(pid, os.WNOHANG)
        except ChildProcessError:
            pass
        if status(pid, ready=False) is None:
            return
        time.sleep(0.1)
    raise RuntimeError(f"{row['name']} PID {pid} did not stop")


def boot_time():
    out = subprocess.run(["sysctl", "-n", "kern.boottime"], capture_output=True, text=True, check=True).stdout
    return int(re.search(r"sec = (\d+)", out).group(1))


def stale(state):
    """True when the recorded run died with the machine (a reboot or power cut)."""
    if state.get("boot") is not None:
        return state["boot"] != boot_time()
    # Runs recorded before the boot stamp: stale only if no recorded process is still the one we started.
    return all(status(row["pid"], ready=False) != row["started"] for row in state["processes"])


def forget_stale(state):
    # The processes and the cluster's postmaster are gone; only claims and files remain.
    for row in state["processes"]:
        if row.get("claimed", bool(row.get("identity"))):
            try:
                lifecycle(state, "release", row["pid"])
            except (subprocess.CalledProcessError, OSError):
                pass
    for name in ("pgdata", "storage"):
        path = STATE / name
        if path.exists():
            shutil.rmtree(path)
    CLERK.unlink(missing_ok=True)
    MANIFEST.unlink(missing_ok=True)
    RUN.unlink()
    print(f"Cleared a stale run from before the last boot ({state['database']}); nothing was running.")


def down():
    if not RUN.exists():
        if (STATE / "pgdata").exists() or (STATE / "storage").exists():
            for name in ("pgdata", "storage"):
                shutil.rmtree(STATE / name, ignore_errors=True)
            print("Removed leftover transient files; no owned demo stack was running.")
            return
        print("No owned demo stack is running.")
        return
    state = json.loads(RUN.read_text())
    if stale(state):
        forget_stale(state)
        return
    env = db_env(state)
    for row in reversed(state["processes"]):
        if row["name"] == "postgres" and state["created"]:
            current = status(row["pid"])
            if current and current != row.get("identity"):
                raise RuntimeError("PostgreSQL identity changed, refusing to drop the database")
            if current:
                run([PG / "dropdb", "--if-exists", "-h", "127.0.0.1", "-p", str(PG_PORT), state["database"]], env)
            state["created"] = False
            save(state)
        stop(row)
        if row.get("claimed", bool(row.get("identity"))):
            lifecycle(state, "release", row["pid"])
        state["processes"].pop()
        save(state)
    for name in ("pgdata", "storage"):
        path = STATE / name
        if path.exists():
            shutil.rmtree(path)
    CLERK.unlink(missing_ok=True)
    MANIFEST.unlink(missing_ok=True)
    (STATE / "invite-mail-stub.jsonl").unlink(missing_ok=True)
    RUN.unlink()
    pending = STATE / "clerk-invitations.jsonl"
    if pending.exists() and pending.read_text().strip():
        print(f"Development Clerk invitations not yet revoked are listed in {pending}; run revoke-invites.mjs.")
    print(f"Stopped the owned web, API and PostgreSQL processes. Removed {state['database']} and transient files.")


def up(args):
    if RUN.exists() and stale(json.loads(RUN.read_text())):
        forget_stale(json.loads(RUN.read_text()))
    elif not RUN.exists() and ((STATE / "pgdata").exists() or (STATE / "storage").exists()):
        down()
    if RUN.exists() or (STATE / "pgdata").exists() or (STATE / "storage").exists():
        raise RuntimeError("An owned run already exists; use down.sh first")
    for port in (PG_PORT, API_PORT, WEB_PORT):
        with socket.socket() as listener:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind(("127.0.0.1", port))
    for directory in (REPO, REPO / "api"):
        for name in (".env", ".env.test", ".env.local", ".env.test.local", ".env.development", ".env.development.local"):
            path = directory / name
            if path.exists():
                raise RuntimeError(f"Move {path} out of the isolated worktree before starting")
    if not (REPO / "web/node_modules/vite").is_dir():
        raise RuntimeError(f"Run npm ci in {REPO / 'web'} first")
    state = dict(database=f"csg_qa_demo_{datetime.now(ZoneInfo('America/Chicago')):%Y%m%d}",
                 created=False, processes=[], mode="offline" if args.offline else "clerk", lifecycle=args.lifecycle,
                 observer_accepted=args.observer_accepted,
                 invite_mode="clerk" if args.clerk_invites else ("offline" if args.offline else None),
                 invite_mail="off" if args.no_invite_mail_stub else "stub",
                 live_cohort=args.live_cohort, attendance=args.attendance,
                 boot=boot_time())
    if args.clerk_invites and args.offline:
        raise RuntimeError("--clerk-invites needs Clerk mode, not --offline")
    api_extra = {}
    env = db_env(state)
    if state["mode"] == "clerk":
        keys = {key: value for key, value in os.environ.items() if key in (
            "NATIVE_QA_CLERK_SECRET_KEY", "NATIVE_QA_CLERK_PUBLISHABLE_KEY",
            "CLERK_DEVELOPMENT_SECRET_KEY", "CLERK_SECRET_KEY", "VITE_CLERK_PUBLISHABLE_KEY",
            "CLERK_PUBLISHABLE_KEY", "EXPO_PUBLIC_CLERK_PUBLISHABLE_KEY")}
        if args.secret_file:
            keys["NATIVE_QA_CLERK_SECRET_KEY"] = args.secret_file.read_text().strip()
        if args.publishable_file:
            keys["NATIVE_QA_CLERK_PUBLISHABLE_KEY"] = args.publishable_file.read_text().strip()
        run(["node", HERE / "clerk.mjs", *args.clerk_env_file], env | keys)
        clerk = json.loads(CLERK.read_text())
        env.update(QA_CLERK_PUBLISHABLE_KEY=clerk["publishableKey"], CLERK_DEVELOPMENT_ISSUER=clerk["issuer"])
        if args.clerk_invites:
            # Scene 4.1 proof only: the API gets the DEVELOPMENT secret so ClerkInvitationService
            # can create a real dev invitation. clerk.mjs has already checked the instance type.
            secret = keys.get("NATIVE_QA_CLERK_SECRET_KEY") or keys.get("CLERK_DEVELOPMENT_SECRET_KEY") or \
                env_file_value(args.clerk_env_file, "NATIVE_QA_CLERK_SECRET_KEY")
            if not secret or not secret.startswith("sk_test_"):
                raise RuntimeError("--clerk-invites needs a development (sk_test_) Clerk secret key")
            api_extra = {"CLERK_DEVELOPMENT_SECRET_KEY": secret, "JAY_INVITE_MODE": "clerk"}
    else:
        env["CLERK_DEVELOPMENT_ISSUER"] = "https://test.clerk.invalid"
    env["CLERK_PRIMARY_ENVIRONMENT"] = "development"
    if args.queue_only:
        env["JAY_QUEUE_ONLY"] = "1"
    if args.section3_start is not None:
        if not 21 <= args.section3_start <= 59:
            raise RuntimeError("--section3-start must be between 21 and 59 seconds")
        env["JAY_SECTION3_START"] = str(args.section3_start)
    if args.observer_accepted:
        env["JAY_OBSERVER_ACCEPTED"] = "1"
    if args.live_cohort:
        env["JAY_LIVE_COHORT"] = "1"
    if args.attendance:
        if not args.live_cohort:
            raise RuntimeError("--attendance needs --live-cohort")
        env["JAY_ATTENDANCE"] = "1"
    if args.offline:
        # Scene 4.1: replay the development proof's invitation result with no network (invite_stub.rb).
        api_extra["JAY_INVITE_MODE"] = "offline"
    if args.no_invite_mail_stub:
        api_extra["JAY_INVITE_MAIL"] = "off"

    save(state)
    try:
        clip = REPO / ".qa-local/synthetic.mp4"
        if not clip.exists() or not clip.stat().st_size:
            run([HERE.parent / "qa-evidence/rerun-181c0eb4/make-sample-clip.sh", clip], env)
        run([HERE / "make-steps-clips.sh", REPO / ".qa-local"], env)
        (STATE / "storage").mkdir()
        data = STATE / "pgdata"
        run([PG / "initdb", "-D", data, "--auth-local=trust", "--auth-host=trust", "--no-locale", "-E", "UTF8"], env, log="initdb")
        def pg_ready():
            return subprocess.run([PG / "pg_isready", "-q", "-h", "127.0.0.1", "-p", str(PG_PORT)], env=env).returncode == 0
        launch(state, "postgres", [PG / "postgres", "-D", data, "-h", "127.0.0.1", "-p", str(PG_PORT),
                                   "-c", "unix_socket_directories="], env, REPO, pg_ready)
        print(f"Started owned PostgreSQL 17 on 127.0.0.1:{PG_PORT}. DATABASE_URL={env['DATABASE_URL']}", flush=True)
        run([PG / "createdb", "-h", "127.0.0.1", "-p", str(PG_PORT), state["database"]], env)
        state["created"] = True
        save(state)
        api = REPO / "api"
        env["RUBYOPT"] = f"-r{HERE / 'guard.rb'}"
        run(["bundle", "exec", "rails", "db:schema:load"], env, cwd=api, log="schema")
        # Provisioning refuses an active slug, so activate it only after this task.
        run(["bundle", "exec", "rails", "schools:bootstrap_csg"], env | {"APPLY": "1", "CONFIRM": "csg-school-1"}, cwd=api, log="bootstrap")
        run(["bundle", "exec", "rails", "schools:provision"], env | {
            "APPLY": "1", "CONFIRM": "provision-actualize-demo", "SLUG": "actualize-demo",
            "NAME": "Actualize", "SHORT_NAME": "Actualize", "TIME_ZONE": "America/Chicago",
            "SUPPORT_EMAIL": "support@example.com", "ACCENT_COLOR": "#0b98d8", "ADMIN_EMAIL": "admin1@example.com",
            "POLICY_VERSION": "jay-demo", "PRIVACY_URL": "https://example.invalid/privacy",
            "TERMS_URL": "https://example.invalid/terms", "DELETION_URL": "https://example.invalid/deletion",
        }, cwd=api, log="provision")
        env["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize-demo"
        run(["bundle", "exec", "ruby", HERE / "seed.rb"], env, cwd=api, log="seed")
        launch(state, "api", ["bundle", "exec", "ruby", HERE / "server.rb"], env | api_extra, api, lambda: http_up(f"{API}/up"))
        launch(state, "web", ["node", REPO / "scripts/qa/vite.mjs"], env, REPO, lambda: http_up(WEB))
        print(f"Web {WEB}   API {API}   School actualize-demo")
        people = json.loads(MANIFEST.read_text())["personas"]
        for person, details in people.items():
            print(f"  {person}: " + (f"{WEB}/dashboard?qa_user={details['id']}" if args.offline else details["email"]))
        if state["invite_mode"]:
            print(f"Invites: {state['invite_mode']} Clerk invitation, invite mail send {state['invite_mail']}.")
        if not args.offline:
            print(f"Use email/password and the run password copied with {HERE / 'copy-password.sh'}. Clerk test verification code: 424242.")
        else:
            print("Offline QA sign-in is active. No Clerk session or credentials are used.")
    except BaseException:
        down()
        raise


def reseed_attendance():
    if not RUN.exists():
        raise RuntimeError("Start the owned stack with --live-cohort --attendance first")
    state = json.loads(RUN.read_text())
    if not state.get("attendance"):
        raise RuntimeError("This run was started without --attendance")
    env = db_env(state) | {"RUBYOPT": f"-r{HERE / 'guard.rb'}", "ACTIVE_SCHOOL_SLUGS": "csg,actualize-demo",
                           "CLERK_DEVELOPMENT_ISSUER": "https://test.clerk.invalid", "CLERK_PRIMARY_ENVIRONMENT": "development"}
    print(f"Resetting the filmed class in {state['database']} on 127.0.0.1:{PG_PORT}", flush=True)
    run(["bundle", "exec", "ruby", HERE / "reset_attendance.rb"], env, cwd=REPO / "api")


def dump(out):
    if not RUN.exists():
        raise RuntimeError("Start the owned stack before taking a privacy scan dump")
    state = json.loads(RUN.read_text())
    env = db_env(state)
    postgres = next(row for row in state["processes"] if row["name"] == "postgres")
    if not state["created"] or not status(postgres["pid"]) == postgres["identity"]:
        raise RuntimeError("Owned database is not running")
    with out.open("xb") as file:
        subprocess.run([PG / "pg_dump", "--data-only", "--exclude-table-data=schools", env["DATABASE_URL"]],
                       env=env, stdout=file, check=True)
    print(out.resolve())


def interrupt(_signal, _frame):
    raise SystemExit("Demo harness interrupted")


def main():
    signal.signal(signal.SIGTERM, interrupt)
    os.umask(0o077)
    STATE.mkdir(parents=True, exist_ok=True)
    parser = argparse.ArgumentParser(description=__doc__)
    subs = parser.add_subparsers(dest="action", required=True)
    start = subs.add_parser("up")
    start.add_argument("--offline", action="store_true")
    start.add_argument("--queue-only", action="store_true", help="Hold the learner ZIP job in the test queue for Act 5.3")
    start.add_argument("--section3-start", type=int,
                       help="Start of video B section 3 in seconds (default 53); tune so the 2.2 stop lands on its word")
    start.add_argument("--observer-accepted", action="store_true",
                       help="Seed Observer 1 as having accepted the student records acknowledgement (skips the #498 gate in 4.5)")
    start.add_argument("--live-cohort", action="store_true",
                       help="v3: add the live Spring Cohort (Instructor 2, Mira, Jonah, Priya, Teo), class schedule, recordings and messages")
    start.add_argument("--attendance", action="store_true",
                       help="v4: with --live-cohort, turn attendance on and record four past classes (Jonah and Priya at 2 absences)")
    start.add_argument("--clerk-env-file", action="append", default=[])
    start.add_argument("--clerk-invites", action="store_true",
                       help="Clerk mode only: let the API create real DEVELOPMENT Clerk invitations (4.1 proof)")
    start.add_argument("--no-invite-mail-stub", action="store_true",
                       help="Leave the unconfigured invite mail service in place (shows why the invite fails without Resend)")
    start.add_argument("--secret-file", type=Path)
    start.add_argument("--publishable-file", type=Path)
    start.add_argument("--lifecycle")
    subs.add_parser("down")
    subs.add_parser("reseed-attendance", help="v4 retakes: the filmed class back to untaken, Jonah back to 2")
    subs.add_parser("dump").add_argument("output", type=Path)
    args = parser.parse_args()
    with (STATE / "lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if args.action == "up":
            up(args)
        elif args.action == "down":
            down()
        elif args.action == "reseed-attendance":
            reseed_attendance()
        else:
            dump(args.output)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(f"{Path(error.cmd[0]).name} exited {error.returncode}. See {STATE} for local logs.")
    except (OSError, RuntimeError) as error:
        sys.exit(str(error))
