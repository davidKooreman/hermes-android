"""Live E2E: real connector send code -> real launchd relay -> real Web Push service (ntfy
UnifiedPush) -> decrypt with receiver keys (what the phone's UnifiedPush connector does) ->
open the sealed preview with the preview key (what ConnectorPush.kt does).

Uses a scratch HERMES_HOME for the connector side (no real keys touched). Registers a
throwaway device in the real relay store and always removes it.
"""
import base64, hashlib, importlib.util, json, os, secrets, sys, time, urllib.request
from pathlib import Path

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

CONNECTOR = Path.home() / ".hermes/plugins/hermes-mobile-app-connector"
RELAY_PLUGIN = Path.home() / ".hermes/plugins/ares-push-relay"
sys.path.insert(0, str(RELAY_PLUGIN))
import http_ece  # relay venv dependency (pywebpush)
from ares_push_relay.store import DeviceStore  # real store, real ~/.hermes


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


def b64u(b):
    return base64.urlsafe_b64encode(b).decode().rstrip("=")


# Receiver keys (the phone's UnifiedPush keyset) and a fresh ntfy UnifiedPush topic.
receiver = ec.generate_private_key(ec.SECP256R1())
p256dh = receiver.public_key().public_bytes(serialization.Encoding.X962,
                                            serialization.PublicFormat.UncompressedPoint)
auth = os.urandom(16)
topic = "up" + secrets.token_hex(6)  # ntfy UnifiedPush topic shape
endpoint = f"https://ntfy.sh/{topic}?up=1"

# Connector side in a scratch home: its preview key + a test install key.
scratch = Path(os.environ["HERMES_HOME"])
privacy = load("connprivacy", CONNECTOR / "push/privacy.py")
preview_key = privacy.load_key(create=True)
install_key = secrets.token_urlsafe(32)
install_id = hashlib.sha256(install_key.encode()).hexdigest()

# Like a phone's distributor: hold a live subscription before anything is published
# (ntfy refuses UnifiedPush publishes to a topic with no prior subscriber).
import threading
received = []
import requests
def _subscribe():
    with requests.get(f"https://ntfy.sh/{topic}/json", stream=True, timeout=60,
                      headers={"Rate-Topics": topic}) as r:  # as ntfy's distributor subscribes
        for line in r.iter_lines():
            if not line:
                continue
            ev = json.loads(line)
            if ev.get("event") == "message":
                received.append(ev)
                return
threading.Thread(target=_subscribe, daemon=True).start()
time.sleep(7)

store = DeviceStore(Path.home() / ".hermes")
device_id = "e2e-" + secrets.token_hex(6)
store.put(device_id, {"install_id": install_id, "endpoint": endpoint, "p256dh": b64u(p256dh),
                      "auth": b64u(auth), "name": "E2E"})
try:
    # The connector's own sealing + POST to /notify (adapter._post_notify -> privacy.protect).
    sys.path.insert(0, str(CONNECTOR))
    payload = {"title": "Relay E2E", "subtitle": "Ares", "body": "Sealed reply from the real connector code.",
               "kind": "reply", "thread_id": "sess-e2e",
               "hermes": {"session_id": "sess-e2e", "profile": "default", "source": "desktop"}}
    sealed = privacy.protect(payload, install_key)
    req = urllib.request.Request("http://127.0.0.1:8651/notify", data=json.dumps(sealed).encode(), method="POST",
                                 headers={"Authorization": f"Bearer {install_key}", "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=20) as r:
        relay_reply = json.loads(r.read())
    print("relay ->", relay_reply)
    assert relay_reply["status"] == "sent", relay_reply

    # Fetch what the push service stored for the topic (ntfy keeps UP messages base64).
    for _ in range(30):
        if received:
            break
        time.sleep(0.5)
    msg = received[-1] if received else None
    if msg is None:  # streaming chunk not flushed yet: read ntfy's message cache instead
        r = requests.get(f"https://ntfy.sh/{topic}/json?poll=1&since=all", timeout=15,
                         headers={"Rate-Topics": topic})
        cached = [json.loads(l) for l in r.text.splitlines() if l.strip()]
        cached = [m for m in cached if m.get("event") == "message"]
        msg = cached[-1] if cached else None
    assert msg, "no message reached the push service"
    body = base64.b64decode(msg["message"]) if msg.get("encoding") == "base64" else msg["message"].encode("latin-1")
    print("push service stored", len(body), "bytes (ciphertext)")

    # Phone step 1: UnifiedPush/Web Push decrypt with the receiver keys.
    wire = json.loads(http_ece.decrypt(body, private_key=receiver, auth_secret=auth, version="aes128gcm"))
    assert wire["t"] == "notify" and wire["i"] == install_id, wire
    env = wire["e"]
    assert env["body"] == "New activity. Open Hermes Agent to view.", "relay must not see plaintext"
    # Phone step 2: open the sealed preview (ConnectorPush.decryptPreview).
    raw = base64.b64decode(env["hermes"]["sealed"]["data"])
    preview = json.loads(AESGCM(preview_key).decrypt(raw[:12], raw[12:], f"hermes-preview-v1:{install_id}".encode()))
    print("phone opens ->", {k: preview[k] for k in ("title", "subtitle", "body", "thread_id")})
    assert preview["body"] == payload["body"]
    print("E2E OK")
finally:
    store.delete(device_id)
    print("test device removed:", device_id not in store.load())
