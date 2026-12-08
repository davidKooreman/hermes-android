# On-device background-work registration (cron and autonomous jobs)

This change closes the integration gap in which only visible cloud-model chat turns called
`setBackgroundWork`. It is source/test evidence only: no APK, emulator or physical-device cron run
is claimed by this document.

## Signal and aggregation

- `ares_local_runtime.active_work` is Ares-owned, so the parent-owned Hermes fork is unchanged.
  Its authenticated `GET /api/local-runtime/background-work` endpoint returns only stable work IDs
  and kinds. It never returns prompts, goals, provider credentials or notification labels.
- Cron reads `cron.scheduler`'s live running-job ledger, checks the exact profile home, and exports
  an agent-backed job only when its configured route is certainly non-local. Local `ares-local`
  routes, unknown routes, no-agent scripts and jobs with fallback chains are not claimed.
- Async delegations read Hermes's live delegation and child-agent registries. A unit is exported
  only when a live child exposes a non-local provider; local or route-unknown units are excluded.
- Standalone `/bg` (`prompt.background`) work is tracked by a small wrapper around the actual
  worker body. It registers when the body starts and clears in `finally`, not merely when the RPC
  is admitted. `/btw` and preview-restart helpers are not treated as background jobs.
- Dart polls the endpoint every two seconds with the gateway's authenticated `DashboardClient`,
  scoped to its explicit server profile. Reads do not overlap. Generation, exact gateway owner and
  exact socket checks fence late responses, including account A→B→A replacement. A current-socket
  probe failure clears the autonomous observation rather than leaving it stuck true.
- `LocalBackgroundWorkSync` keeps cloud-turn and autonomous desired sets separate and reconciles
  their union into the existing reference-counted native work IDs. Removing a chat cannot clear a
  cron job, and vice versa. Native calls are serialized, idempotent, retried on refusal, and all
  desired IDs are cleared on root disposal. Existing native policy clears IDs on runtime stop and
  expires abandoned IDs after six hours.
- The existing native `BackgroundWorkPolicy` is unchanged: at least one accepted ID holds the FGS
  while background operation is enabled; zero IDs permits trim/finish/background stop. Local model
  unload/reload remains independent. Notification copy remains generic **“Hermes is working.”**

## RED → GREEN and verification

Genuine initial RED at base `d6e96a2dabac00370753a278be9dd8972f674b60` plus the new tests:

- Python `python_tests.test_mobile_background_work`: import error,
  `ModuleNotFoundError: ares_local_runtime.active_work`, exit 1.
- Flutter `test/local_background_work_test.dart`: compile failure for the missing monitor,
  autonomous-source and cleanup APIs, exit 1. An initial missing `.dart_tool` setup error was not
  counted as product RED; `flutter pub get --offline --enforce-lockfile` established dependencies
  before the compile RED above.
- Review added two behavioral REDs before their fixes: a held replacement-account read left the old
  account's work active (expected `false`, observed `true`), and the runtime-stop widget test left a
  cloud turn registered. Each focused test exited 1 before its fix and exited 0 afterward.

GREEN (all commands used real exits; Flutter used
`env -u PYTHONPATH python3 /Users/sam.russell/.hermes/cache/scratch/ares-flutter-slots.py -- …`):

- New Python suite: **5/5 OK**, exit 0. Projection/local-route exclusion, side-body cleanup and
  exception cleanup, authenticated profile-scoped endpoint, and non-200 probe failure contract.
- New Dart suite: **10/10**, exit 0. Exact-profile authenticated reader, cloud+cron aggregation,
  owner replacement, disposal cleanup, refused-call retry, policy-off cleanup, socket replacement,
  in-flight account replacement, immediate old-account cleanup before a held replacement read, and
  probe-failure cleanup.
- Existing ASGI + new Python suites: **11/11 OK**, exit 0.
- Four-file Flutter selection (`local_background_work`, `local_full_integration`,
  `local_runtime_resume_recovery`, `nextgen_push_and_routing_parity`): **30/30 visible**, four
  hidden loading pseudo-tests, zero skips/errors/unfinished, terminal `done.success=true`, exit 0.
  This includes the widget regression proving a native runtime stop clears a registered cloud turn.
- The local-runtime-enabled selection (new suite + recovery + routing) with
  `--dart-define=ARES_LOCAL_RUNTIME=true`: **21/21 visible**, three hidden loading pseudo-tests,
  zero skips/errors/unfinished, terminal `done.success=true`, exit 0.
- Whole-project `flutter analyze --no-pub --fatal-infos`: **No issues found**, exit 0.
- Full default-environment `python3.14 -m unittest discover -s python_tests -t . -v`:
  **101 run, OK**, **18 environment-dependent skips**, exit 0. A final isolated `env -u PYTHONPATH`
  discovery also exited 0 with 101 run and 32 dependency/environment skips. Skips are not passes.
- An attempted full run with `ARES_HERMES_SOURCE=/tmp/integ-fork-src` and the older
  `ares-mobile-native-wheels/.../hermes-test-venv` was **not green**: 101 run, **17 failures**,
  14 skips, exit 1. Its real-Web fixtures fail during import because that venv lacks
  `python-multipart`; this is retained as an environment/fixture failure, not a passing gate.
- Independent real-Hermes ledger smoke with that venv (no web fixture): idle projection returned
  no work; registering `cloud-job` in the actual cron scheduler exported `cron:cloud-job`, and
  releasing it returned to no work. Both commands exited 0.

## Limits / uncovered cases

1. **No autonomous wake guarantee.** Polling observes work after Hermes starts it. Android 12+
   can reject starting an FGS if the first observation occurs only after Ares is already hidden.
   There is no exact-alarm, push, JobScheduler or autonomous scheduler wake in this change. A cron
   job that starts after the runtime/process was already stopped cannot be resurrected by polling.
2. **Polling latency.** Observation can take up to roughly two seconds plus HTTP time. Very short
   jobs can settle before registration. Completion polling lets an already-held FGS stop after the
   last job settles; native lifecycle restrictions still apply.
3. **Cron fallback/unknown routes.** The pinned fork does not expose the actual route selected
   inside a running cron agent. Jobs with fallback chains are deliberately not claimed, even when
   their primary is cloud, because a local fallback must not hold the FGS. Unknown providers and
   no-agent script jobs are also excluded. Covering these exactly needs a parent-fork route signal.
4. **Delegation transitions and other task systems.** A queued/finalizing delegation without a
   live child route, plugin-specific jobs, Kanban workers, terminal processes, hosted-room jobs,
   `/btw`, and preview-restart work are not covered. Ordinary visible cloud chat turns retain their
   existing registration and are unaffected by these autonomous-probe limits.
5. **Probe/native failure.** A failed current-socket probe drops autonomous registration (fail
   open to no FGS rather than stuck true). If native unregistration itself repeatedly fails, Dart
   cannot force cleanup; native runtime-stop clearing and the six-hour ID expiry are the backstop.
6. The active-work adapter intentionally uses the pinned fork's live registry internals and `/bg`
   spawn seam. A future fork refresh must rerun these tests and audit those seams. No real-cloud
   credential, notification-permission flow, background completion, APK packaging or device FGS
   behavior was exercised here.
