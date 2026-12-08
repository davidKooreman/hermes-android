#!/bin/sh
# Install the Ares push relay on a macOS Hermes host.
#   1. copy this plugin to $HERMES_ROOT/plugins/ares-push-relay (dashboard routes)
#   2. create a private venv for the relay (independent of Hermes runtime updates)
#   3. install + start the launchd agent ai.hermes.ares-push-relay on 127.0.0.1:8651
# Re-runnable. Never touches the connector's pairing or keys.
set -eu

HERMES_ROOT="${HERMES_ROOT:-$HOME/.hermes}"
SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$HERMES_ROOT/plugins/ares-push-relay"
DATA="$HERMES_ROOT/plugin-data/ares-push-relay"
VENV="$DATA/venv"
LABEL="ai.hermes.ares-push-relay"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HERMES_ROOT/logs/ares-push-relay.log"
PY="${PYTHON:-$(command -v python3.14 || command -v python3)}"

mkdir -p "$DEST" "$DATA" "$(dirname "$LOG")" "$(dirname "$PLIST")"
chmod 700 "$DATA"
rsync -a --delete --exclude tests --exclude __pycache__ --exclude install.sh "$SRC/" "$DEST/"

if [ ! -x "$VENV/bin/python" ]; then
  env -u PYTHONPATH "$PY" -m venv "$VENV"
fi
env -u PYTHONPATH "$VENV/bin/python" -m pip install --quiet --disable-pip-version-check \
  'pywebpush>=2.0.3,<3' 'cryptography>=44,<51'

# Create the VAPID key now so /status works before the first notification.
env -u PYTHONPATH HERMES_HOME="$HERMES_ROOT" "$VENV/bin/python" -c \
  "import sys; sys.path.insert(0, '$DEST'); from ares_push_relay.store import vapid_public_key; print('VAPID', vapid_public_key())"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$VENV/bin/python</string>
    <string>-m</string>
    <string>ares_push_relay.relay</string>
    <string>--port</string>
    <string>8651</string>
  </array>
  <key>WorkingDirectory</key><string>$DEST</string>
  <key>EnvironmentVariables</key>
  <dict><key>HERMES_HOME</key><string>$HERMES_ROOT</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
sleep 1
curl -fsS -m 3 http://127.0.0.1:8651/health && echo
echo "Installed. Enable the dashboard routes with: hermes plugins enable ares-push-relay"
