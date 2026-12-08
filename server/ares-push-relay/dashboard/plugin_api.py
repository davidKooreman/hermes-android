"""Authenticated dashboard routes for the Ares push relay.

Served under /api/plugins/ares-push-relay/ behind the dashboard's own auth, so
only a signed-in Ares can register where its notifications go.

    GET    /status               relay reachability, VAPID public key, device count
    PUT    /devices/{device_id}  register this phone's UnifiedPush endpoint
    DELETE /devices/{device_id}  forget it
"""
from __future__ import annotations

import importlib.util
import json
import sys
import urllib.request
from pathlib import Path

from fastapi import APIRouter, HTTPException, Request
from starlette.concurrency import run_in_threadpool


def _load_store():
    name = f"{__name__}_store"
    path = Path(__file__).resolve().parents[1] / "ares_push_relay" / "store.py"
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


_store = _load_store()
RELAY_PORT = 8651
RELAY_URL = f"http://127.0.0.1:{RELAY_PORT}"

router = APIRouter()


def _relay_health() -> dict | None:
    try:
        with urllib.request.urlopen(f"{RELAY_URL}/health", timeout=2) as response:
            return json.loads(response.read(4096))
    except Exception:
        return None


@router.get("/status")
async def status():
    health = await run_in_threadpool(_relay_health)
    try:
        vapid = await run_in_threadpool(_store.vapid_public_key)
    except Exception:
        raise HTTPException(503, "The relay's VAPID key could not be read or created.") from None
    return {
        "relay_url": RELAY_URL,
        "relay_running": bool(health and health.get("ok")),
        "vapid_public_key": vapid,
        "devices": len(_store.DeviceStore().load()),
    }


@router.put("/devices/{device_id}")
async def register(device_id: str, request: Request):
    try:
        body = json.loads(await request.body() or b"null")
    except ValueError:
        body = None
    try:
        entry = await run_in_threadpool(_store.DeviceStore().put, device_id, body)
    except _store.StoreError as error:
        # Name the field only; never echo the endpoint or keys back.
        raise HTTPException(400, f"Invalid {error}.") from None
    return {"status": "registered", "install_id": entry["install_id"]}


@router.delete("/devices/{device_id}")
async def unregister(device_id: str):
    removed = await run_in_threadpool(_store.DeviceStore().delete, device_id)
    return {"status": "removed" if removed else "absent"}
