"""Server-authoritative non-local work projection for Android background registration."""

from __future__ import annotations

import asyncio
import json
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace

REPO_ROOT = Path(__file__).resolve().parents[1]
RUNTIME_PY = REPO_ROOT / "android/local-runtime-android/src/main/python"
if str(RUNTIME_PY) not in sys.path:
    sys.path.insert(0, str(RUNTIME_PY))

from ares_local_runtime.active_work import (  # noqa: E402
    SideAgentWorkTracker,
    project_background_work,
)
from ares_local_runtime.mobile_asgi import MobileHermesAsgiApp  # noqa: E402


async def _get(app: MobileHermesAsgiApp, path: str, token: str = ""):
    sent = []

    async def receive():
        return {"type": "http.request", "body": b"", "more_body": False}

    async def send(message):
        sent.append(message)

    headers = [] if not token else [(b"x-hermes-session-token", token.encode())]
    await app(
        {"type": "http", "method": "GET", "path": path, "query_string": b"profile=work", "headers": headers},
        receive,
        send,
    )
    start = next(message for message in sent if message["type"] == "http.response.start")
    body = b"".join(message.get("body", b"") for message in sent if message["type"] == "http.response.body")
    return start["status"], json.loads(body)


class BackgroundWorkProjectionTests(unittest.TestCase):
    def test_only_confirmed_non_local_agent_work_is_exported(self):
        result = project_background_work(
            cron=[
                {"job_id": "cloud", "provider": "openrouter", "agent_backed": True, "route_certain": True},
                {"job_id": "local", "provider": "ares-local", "agent_backed": True, "route_certain": True},
                {"job_id": "local-alias", "provider": "custom:ares-local", "agent_backed": True, "route_certain": True},
                {"job_id": "unknown", "provider": "", "agent_backed": True, "route_certain": True},
                {"job_id": "auto", "provider": "auto", "agent_backed": True, "route_certain": True},
                {"job_id": "fallback", "provider": "openai", "agent_backed": True, "route_certain": False},
                {"job_id": "script", "provider": "openai", "agent_backed": False, "route_certain": True},
            ],
            delegations=[
                {"delegation_id": "cloud-child", "providers": ["custom", "openai"]},
                {"delegation_id": "local-child", "providers": ["ares-local"]},
                {"delegation_id": "queued-child", "providers": []},
            ],
            side_agents=[{"task_id": "bg-cloud", "provider": "anthropic"}],
        )
        self.assertEqual(
            result,
            {
                "work": [
                    {"id": "cron:cloud", "kind": "cron"},
                    {"id": "delegation:cloud-child", "kind": "delegation"},
                    {"id": "side:bg-cloud", "kind": "side_agent"},
                ]
            },
        )
        encoded = json.dumps(result)
        self.assertNotIn("provider", encoded)
        self.assertNotIn("prompt", encoded)

    def test_side_agent_tracker_cleans_execution_and_excludes_local_route(self):
        tracker = SideAgentWorkTracker()
        bodies = []

        def spawn(_rid, _session, task_id, _parent, event, body, **_kwargs):
            self.assertEqual(event, "background.complete")
            bodies.append(body)
            return {"result": {"task_id": task_id}}

        wrapped = tracker.wrap(spawn)
        session = SimpleNamespace(
            agent=SimpleNamespace(provider="custom", requested_provider="openrouter"),
            profile_home="/profile",
        )
        def cloud_body():
            self.assertEqual(
                tracker.snapshot(),
                [{"task_id": "bg-1", "provider": "openrouter", "home": "/profile"}],
            )
            return "done"

        wrapped("rid", session, "bg-1", "parent", "background.complete", cloud_body)
        self.assertEqual(tracker.snapshot(), [])
        self.assertEqual(bodies[0](), "done")
        self.assertEqual(tracker.snapshot(), [])

        # A finally path must remove only its own execution token. Starting and
        # finishing a same-id replacement is therefore idempotent as well.
        wrapped("rid", session, "bg-1", "parent", "background.complete", lambda: "replacement")
        self.assertEqual(bodies[1](), "replacement")
        self.assertEqual(tracker.snapshot(), [])

        local = SimpleNamespace(agent=SimpleNamespace(provider="ares-local", requested_provider="auto"), profile_home="/profile")
        wrapped("rid", local, "bg-local", "parent", "background.complete", lambda: "local")
        bodies[2]()
        self.assertEqual(project_background_work(side_agents=tracker.snapshot()), {"work": []})

    def test_side_agent_body_exception_still_cleans_registration(self):
        tracker = SideAgentWorkTracker()
        bodies = []
        wrapped = tracker.wrap(lambda _r, _s, _t, _p, _e, body, **_k: bodies.append(body))
        session = SimpleNamespace(agent=SimpleNamespace(provider="openai", requested_provider=""), profile_home="/profile")
        wrapped("r", session, "bg", "p", "background.complete", lambda: (_ for _ in ()).throw(RuntimeError("stop")))
        with self.assertRaises(RuntimeError):
            bodies[0]()
        self.assertEqual(tracker.snapshot(), [])


class BackgroundWorkEndpointTests(unittest.TestCase):
    def test_endpoint_is_authenticated_profile_scoped_and_never_forwards(self):
        calls = []

        async def inner(_scope, _receive, _send):
            raise AssertionError("the local endpoint must not reach the upstream app")

        def probe(*, profile=None):
            calls.append(profile)
            return {"work": [{"id": "cron:job", "kind": "cron"}]}

        app = MobileHermesAsgiApp(inner, session_token="secret", active_work_fn=probe)
        status, _ = asyncio.run(_get(app, "/api/local-runtime/background-work"))
        self.assertEqual(status, 401)
        status, body = asyncio.run(_get(app, "/api/local-runtime/background-work", "secret"))
        self.assertEqual((status, body), (200, {"work": [{"id": "cron:job", "kind": "cron"}]}))
        self.assertEqual(calls, ["work"])

    def test_probe_failure_is_not_reported_as_an_idle_authoritative_snapshot(self):
        async def inner(_scope, _receive, _send):
            raise AssertionError("not forwarded")

        def probe(*, profile=None):
            raise RuntimeError("private details")

        app = MobileHermesAsgiApp(inner, session_token="secret", active_work_fn=probe)
        status, body = asyncio.run(_get(app, "/api/local-runtime/background-work", "secret"))
        self.assertEqual(status, 503)
        self.assertEqual(body, {"detail": "Background work probe unavailable"})
        self.assertNotIn("private", json.dumps(body))


if __name__ == "__main__":
    unittest.main()
