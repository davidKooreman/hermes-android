# How to set up phone use on a remote Hermes server

Phone use lets Hermes read your Android phone's screen and act on it (tap, type, swipe, open apps), and use your calendar, contacts, SMS/call drafts, alarms, location, notifications and clipboard, all through the Ares app.

**Hermes running on this phone (Ares → Local Hermes) needs no install: the on-device runtime already includes both the client-toolsets patch and the `ares_phone` plugin.** Follow this guide only when Ares talks to a remote Hermes server on another computer, which needs both the client-toolsets patch and the `ares_phone` plugin installed.

All phone actions run on the phone, inside Ares. The server only asks; Ares checks your switches and asks you to approve before anything changes. Nothing new is opened on the server's network.

## What you need

- Ares for Android with **Settings → Phone use** switched on (and the categories you want).
- **The client-toolsets patch** (`docs/patches/hermes-client-toolsets.patch` in the Ares repository), which adds the `agent.client_tools` module and `client.tool` gateway support to Hermes. Check whether your remote Hermes already includes it using the Python that runs your Hermes (for example `~/.hermes/hermes-agent/venv/bin/python`):

```sh
~/.hermes/hermes-agent/venv/bin/python -c "import agent.client_tools" && echo supported
```

If it prints an error, update Hermes or apply `docs/patches/hermes-client-toolsets.patch` first.

- **The `ares_phone` Hermes plugin** (the `hermes_plugins/ares_phone` folder of the Ares repository), installed and enabled on the remote Hermes server.

## 1. Install the plugin

Copy the plugin folder into the Hermes plugins directory of the profile you use:

```sh
mkdir -p ~/.hermes/plugins
cp -R ares/hermes_plugins/ares_phone ~/.hermes/plugins/ares_phone
```

Or from a git checkout of Ares:

```sh
git clone https://github.com/rusty4444/ares.git
cp -R ares/hermes_plugins/ares_phone ~/.hermes/plugins/ares_phone
```

For another profile use that profile's home, e.g. `~/.hermes/profiles/work/plugins/ares_phone`.

## 2. Enable the plugin

```sh
hermes plugins enable ares_phone
```

Or add it to `~/.hermes/config.yaml` yourself:

```yaml
plugins:
  enabled:
    - ares_phone
```

Do **not** add `phone` to `platform_toolsets`. Hermes adds the phone tools by itself, and only to chats opened from an Ares app that offers them.

## 3. Restart Hermes

Restart whatever serves Ares. For the dashboard, stop it and start it again the way you normally do:

```sh
hermes dashboard --stop
hermes dashboard --host 0.0.0.0 --no-open   # use your usual options
```

If you run Hermes as a service, restart that service instead.

Then reconnect Ares (pull to refresh the connection, or close and reopen Ares).

## 4. Verify

The Google Play version of Ares has no **Read the screen** or **Control the screen**
(Google Play does not accept them). There, skip the accessibility part of step 1 and
enable **Open apps and links** instead; steps 2 to 4 are the same.

1. In Ares open **Settings → Phone use**, switch phone use on, enable **Read the screen**, and turn on the Ares accessibility service when asked.
2. Start a **new chat** on the remote server (chats opened before you switched phone use on do not get the tools).
3. Ask: *"Use phone_status and tell me what you find."* Hermes should answer with your phone's phone-use state.
4. Ask it to open the Clock app. Ares shows an **Allow this phone action?** card; tap **Allow once**.

On the server you can also check that the plugin loaded:

```sh
hermes plugins list | grep ares_phone
```

The `phone` toolset does not appear in `hermes tools` for TUI, desktop or messaging chats. That is intended.

## Troubleshooting

- **Hermes says it has no phone tools.** Start a new chat after switching phone use on. Check the plugin is enabled and that your Hermes has `agent.client_tools`.
- **"phone_unavailable" / "did not answer".** Ares was closed, in the background, or the approval timed out (about 2 minutes). Open the chat in Ares and try again.
- **"accessibility_not_enabled".** Turn on *Ares phone use* in Android Settings → Accessibility (Ares → Settings → Phone use has a button).
- **"self_app_blocked".** Hermes tried to read or tap Ares itself. That is never allowed; it should open the target app first.
- **"permission_missing".** Grant Calendar, Contacts or Location in Ares → Settings → Phone use.
- **Server using the session-authority gateway** (`hermes gateway` serving the dashboard): this Ares/Hermes version enables the phone tools on the standalone dashboard path (`hermes dashboard`). Gateway-authority sessions are not yet wired; the tools stay hidden there.

## Safety model

- Off by default. One master switch plus a switch per category; nothing works until you turn it on.
- Every state-changing action (tap, type, swipe, open app/link, calendar, SMS/call draft, alarm, clipboard write) asks you in Ares, unless you chose "allow without asking" for that category. If you don't answer, it is denied after a timeout, and it is denied immediately when Ares goes to the background.
- SMS and calls are **drafts only**: Ares opens your messaging app or dialer, and you press Send or Call. Calendar events open in your calendar app for you to save. Alarms always show the Clock app.
- Ares never reads or types in password fields, never reads or taps inside Ares itself (including its approval cards), and never operates the system permission screens.
- Every action, allowed or refused, is listed in **Settings → Phone use → Activity**. Typed text, message bodies and clipboard contents are never logged.
- Only chats from an Ares app that switched phone use on get the tools. Other Hermes clients (terminal, desktop, Telegram, …) never see them.
