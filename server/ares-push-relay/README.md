# Ares push relay

Delivers notifications from Nous's official
[`hermes-mobile-app-connector`](https://github.com/NousResearch/hermes-official-plugins/tree/main/hermes-mobile-app-connector)
to Ares over UnifiedPush / Web Push, so replies, approvals, questions and cron deliveries arrive
even while Ares is closed.

```
connector (Hermes)  --POST /notify-->  relay 127.0.0.1:8651  --Web Push (VAPID)-->  distributor  -->  Ares
   seals preview                         forwards sealed           RFC 8291 aes128gcm               opens preview
   AES-256-GCM                           envelope unchanged                                         (Keystore key)
```

The relay never sees notification text. The connector seals each preview with its preview key
(AAD `hermes-preview-v1:<install_id>`); only the paired phone holds that key, wrapped by an
Android Keystore key. The relay authenticates the connector by hashing its bearer install key and
matching a phone-registered `install_id`; it stores no install keys.

## Install (macOS host running Hermes)

```sh
hermes plugins install hermes-mobile-app-connector && hermes plugins enable hermes-mobile-app-connector
server/ares-push-relay/install.sh          # plugin copy, private venv, launchd agent on 127.0.0.1:8651
hermes plugins enable ares-push-relay      # authenticated dashboard routes for phone registration
```

Then in Ares: **Settings → Notifications → Hermes Mobile connector → Pair this phone**.

The relay runs from its own venv under `~/.hermes/plugin-data/ares-push-relay/venv`, so Hermes
runtime updates do not break it. Log: `~/.hermes/logs/ares-push-relay.log`.
Health: `curl http://127.0.0.1:8651/health`.

## Endpoints

| Where | Route | Purpose |
|---|---|---|
| relay (loopback) | `POST /notify` | sealed connector envelope → Web Push |
| relay (loopback) | `POST /devices/{id}/wake` | Device Access wake → Web Push (`t: wake`) |
| relay (loopback) | `POST /activity` | iOS Live Activity; accepted and ignored |
| relay (loopback) | `GET /health` | status probe |
| dashboard (authenticated) | `GET /api/plugins/ares-push-relay/status` | relay running, VAPID public key |
| dashboard (authenticated) | `PUT/DELETE /api/plugins/ares-push-relay/devices/{id}` | phone endpoint registration |

## Tests

```sh
cd server/ares-push-relay
~/.hermes/plugin-data/ares-push-relay/venv/bin/python -m unittest discover -s tests   # offline
# Live, over the internet via a real ntfy.sh UnifiedPush topic (registers and removes a test device):
HERMES_HOME=$(mktemp -d) ~/.hermes/plugin-data/ares-push-relay/venv/bin/python tests/live_e2e.py
```

## Pitfalls

- `HTTPServer.server_bind()` calls `getfqdn()`, which hangs indefinitely on macOS mDNS under
  launchd; the relay overrides `server_bind` so the socket reaches `listen()`.
- ntfy refuses UnifiedPush publishes (HTTP 507) unless a subscriber holds the topic with a
  `Rate-Topics` header and the topic has ntfy's `up` + 12 character shape. A real distributor does
  this; the live test imitates it.
