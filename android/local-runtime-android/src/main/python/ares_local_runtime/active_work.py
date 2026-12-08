"""Authoritative, non-secret active-work projection for the embedded Android runtime.

Ares owns this adapter, not the parent Hermes fork.  It reads the same live
registries Hermes uses for shutdown drains and adds a small wrapper for the
standalone dashboard's ``prompt.background`` side-agent body.  Only work whose
route is known not to be the on-device llama.cpp provider is exported.
"""

from __future__ import annotations

import functools
import threading
from pathlib import Path
from typing import Any, Callable, Iterable, Optional

_LOCAL_PROVIDERS = frozenset({"ares-local", "custom:ares-local", "custom-ares-local"})
_LIVE_DELEGATION_STATES = frozenset({"running", "stalling", "finalizing"})
_WORK_KIND_ORDER = {"cron": 0, "delegation": 1, "side_agent": 2}


def is_on_device_provider(provider: Any) -> bool:
    return str(provider or "").strip().lower() in _LOCAL_PROVIDERS


def _confirmed_cloud_provider(provider: Any) -> bool:
    # Unknown/auto is deliberately not cloud: a local-model-only job must never
    # pin the service merely because its route could not be inspected.
    slug = str(provider or "").strip().lower()
    return bool(slug and slug != "auto" and not is_on_device_provider(slug))


def project_background_work(
    *,
    cron: Iterable[dict[str, Any]] = (),
    delegations: Iterable[dict[str, Any]] = (),
    side_agents: Iterable[dict[str, Any]] = (),
) -> dict[str, list[dict[str, str]]]:
    """Project confirmed cloud work to stable IDs, discarding routes and prompts.

    ``route_certain=False`` denotes a cron job with a fallback chain.  The
    pinned fork does not expose the route selected inside an executing cron
    agent, so claiming its configured primary could misclassify local work.
    """

    projected: dict[str, dict[str, str]] = {}
    for row in cron:
        job_id = str(row.get("job_id") or "").strip()
        if (
            job_id
            and row.get("agent_backed") is True
            and row.get("route_certain") is True
            and _confirmed_cloud_provider(row.get("provider"))
        ):
            projected[f"cron:{job_id}"] = {"id": f"cron:{job_id}", "kind": "cron"}
    for row in delegations:
        delegation_id = str(row.get("delegation_id") or "").strip()
        providers = row.get("providers")
        if delegation_id and isinstance(providers, (list, tuple, set, frozenset)):
            if any(_confirmed_cloud_provider(provider) for provider in providers):
                work_id = f"delegation:{delegation_id}"
                projected[work_id] = {"id": work_id, "kind": "delegation"}
    for row in side_agents:
        task_id = str(row.get("task_id") or "").strip()
        if task_id and _confirmed_cloud_provider(row.get("provider")):
            work_id = f"side:{task_id}"
            projected[work_id] = {"id": work_id, "kind": "side_agent"}
    return {
        "work": sorted(
            projected.values(),
            key=lambda row: (_WORK_KIND_ORDER.get(row["kind"], 99), row["id"]),
        )
    }


def _agent_provider(agent: Any) -> str:
    requested = str(getattr(agent, "requested_provider", "") or "").strip()
    configured = str(getattr(agent, "provider", "") or "").strip()
    # Prefer the actual local runtime over a stale/generic request marker. For
    # cloud named endpoints, requested_provider preserves the endpoint name;
    # bare auto/custom must not hide a concrete configured route.
    if is_on_device_provider(configured):
        return configured
    if is_on_device_provider(requested):
        return requested
    if requested.lower() not in {"", "auto", "custom"}:
        return requested
    return configured or requested


def _session_provider(session: Any) -> str:
    agent = getattr(session, "agent", None)
    if agent is None and isinstance(session, dict):
        agent = session.get("agent")
    return _agent_provider(agent)


def _session_home(session: Any) -> str:
    value = session.get("profile_home") if isinstance(session, dict) else getattr(session, "profile_home", None)
    if value:
        return str(Path(value).expanduser().resolve(strict=False))
    from hermes_constants import get_hermes_home

    return str(Path(get_hermes_home()).expanduser().resolve(strict=False))


class SideAgentWorkTracker:
    """Tracks the actual execution body of standalone ``prompt.background``.

    Registration happens in the worker, not at RPC admission, and is removed in
    ``finally``.  Each invocation has its own token so same-ID cleanup cannot
    remove a replacement execution.
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._active: dict[object, dict[str, str]] = {}

    def wrap(self, spawn: Callable[..., Any]) -> Callable[..., Any]:
        @functools.wraps(spawn)
        def tracked(rid, session, task_id, parent, event, body, **kwargs):
            if event != "background.complete":
                return spawn(rid, session, task_id, parent, event, body, **kwargs)
            provider = _session_provider(session)
            home = _session_home(session)

            @functools.wraps(body)
            def tracked_body():
                token = object()
                record = {"task_id": str(task_id), "provider": provider, "home": home}
                with self._lock:
                    self._active[token] = record
                try:
                    return body()
                finally:
                    with self._lock:
                        self._active.pop(token, None)

            return spawn(rid, session, task_id, parent, event, tracked_body, **kwargs)

        setattr(tracked, "_ares_background_work_tracking", True)
        return tracked

    def snapshot(self, *, home: Optional[str] = None) -> list[dict[str, str]]:
        with self._lock:
            rows = [dict(row) for row in self._active.values() if home is None or row.get("home") == home]
        rows.sort(key=lambda row: row["task_id"])
        return rows

    def clear(self) -> None:
        with self._lock:
            self._active.clear()


_SIDE_AGENTS = SideAgentWorkTracker()


def install_side_agent_tracking() -> None:
    """Wrap the standalone dashboard spawn seam once; safe on runtime restart."""

    import tui_gateway.server as server

    current = server._spawn_side_agent
    if getattr(current, "_ares_background_work_tracking", False):
        return
    server._spawn_side_agent = _SIDE_AGENTS.wrap(current)


def clear_side_agent_work() -> None:
    _SIDE_AGENTS.clear()


def _profile_home(profile: Optional[str]) -> Path:
    from hermes_constants import get_hermes_home

    name = str(profile or "").strip()
    if not name:
        return Path(get_hermes_home()).expanduser().resolve(strict=False)
    from hermes_cli.profiles import get_profile_dir

    return Path(get_profile_dir(name)).expanduser().resolve(strict=False)


def _configured_cron_provider(job: dict[str, Any], config: dict[str, Any]) -> str:
    pinned = str(job.get("provider") or "").strip()
    if pinned:
        return pinned
    cron = config.get("cron")
    if isinstance(cron, dict):
        default = str(cron.get("model_provider") or "").strip()
        if default:
            return default
    model = config.get("model")
    if isinstance(model, dict):
        return str(model.get("provider") or "").strip()
    return ""


def _cron_snapshot(home: Path) -> list[dict[str, Any]]:
    from cron import jobs as cron_jobs
    from cron import scheduler
    from hermes_cli.config_effective import load_user_config_effective

    running_ids = scheduler.get_running_job_ids()
    if not running_ids:
        return []
    config = load_user_config_effective(home / "config.yaml")
    if not isinstance(config, dict):
        return []
    rows: list[dict[str, Any]] = []
    with cron_jobs.use_cron_store(home):
        for job_id in sorted(running_ids):
            # get_running_job_ids is host-wide under profile multiplexing.  This
            # exact-home check prevents one profile's job pinning another's FGS.
            if not scheduler.is_job_running(job_id, home=home):
                continue
            job = cron_jobs.get_job(job_id)
            if not isinstance(job, dict):
                continue
            try:
                route_certain = not bool(scheduler._job_fallback_chain(job, config))
            except Exception:
                route_certain = False
            rows.append(
                {
                    "job_id": job_id,
                    "provider": _configured_cron_provider(job, config),
                    "agent_backed": not bool(job.get("no_agent")),
                    "route_certain": route_certain,
                }
            )
    return rows


def _delegation_snapshot(home: Path) -> list[dict[str, Any]]:
    from agent.subagents import background
    from agent.subagents import registry
    from hermes_constants import hermes_home_key

    wanted_home = hermes_home_key(home)
    with background._records_lock:
        units = [
            str(record.get("delegation_id") or delegation_id)
            for delegation_id, record in background._records.items()
            if record.get("status") in _LIVE_DELEGATION_STATES and record.get("_home") == wanted_home
        ]
    providers_by_unit: dict[str, list[str]] = {delegation_id: [] for delegation_id in units}
    with registry._active_subagents_lock:
        for record in registry._active_subagents.values():
            delegation_id = str(record.get("delegation_id") or "")
            if delegation_id not in providers_by_unit:
                continue
            agent = record.get("agent")
            provider = _agent_provider(agent)
            if provider:
                providers_by_unit[delegation_id].append(provider)
    return [
        {"delegation_id": delegation_id, "providers": providers_by_unit[delegation_id]}
        for delegation_id in sorted(providers_by_unit)
    ]


def active_background_work(*, profile: Optional[str] = None) -> dict[str, list[dict[str, str]]]:
    """Read authoritative live work for one profile; never return credentials."""

    home = _profile_home(profile)
    home_key = str(home)
    # Independent best-effort reads prevent a broken optional delegation probe
    # from hiding a healthy cron ledger.  A failed category exports no work,
    # so its previous client observation expires instead of sticking true.
    try:
        cron = _cron_snapshot(home)
    except Exception:
        cron = []
    try:
        delegations = _delegation_snapshot(home)
    except Exception:
        delegations = []
    return project_background_work(
        cron=cron,
        delegations=delegations,
        side_agents=_SIDE_AGENTS.snapshot(home=home_key),
    )
