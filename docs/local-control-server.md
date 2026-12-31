# Local control server

Curfew runs a small HTTP server on `127.0.0.1:48200` so programs on this Mac can read
its status or change its state.

| Request | What it does |
| --- | --- |
| `GET /api/status` | Reads the active app, session name and screen-time minutes |
| `POST /api/focus` | Sets focus mode and the session name, which can turn the bedtime lock off |
| `POST /api/watch-event` | Sets today's displayed minutes; it doesn't affect any limit |
| `POST /api/arbitrate` | Asks the local AI model about a request, and records it in tonight's history if the model answers |

## Protection

- It listens on `127.0.0.1` only, so other devices can't connect.
- The `Host` must be `127.0.0.1:48200` or `localhost:48200`, which stops DNS rebinding.
- Any request with an `Origin` header is refused, and no cross-site access is granted, so
  web pages and browser extensions can't use it.
- Every request, including reads, needs a random secret made for this install. It is in
  `~/Library/Application Support/Curfew/control-token`, readable only by your user.
  Curfew never logs it and doesn't accept it in a URL. Delete the file and restart Curfew
  to get a new one.
- If the secret can't be read or saved, the server stays off. The rest of Curfew still runs.

From a script, send the secret in a header without putting it on the command line:

```bash
printf 'header = "Authorization: Bearer %s"' "$(cat ~/Library/Application\ Support/Curfew/control-token)" |
  curl --config - http://127.0.0.1:48200/api/status
```

## Limits

This keeps out web pages, other devices and other users of the Mac. It can't keep out
programs already running as you: they can read the secret, and so can you. They could
also change Curfew's files or stop it directly. Curfew is a commitment tool, not a
security boundary against its owner.

## What no longer connects

- The browser extension in `search-only-youtube` used to send watch time here. Those
  requests are now refused. The extension ignores the failure and keeps its own count.
- iPhone builds from before the native Screen Time version could use this server over
  Wi-Fi. They no longer can. The current iPhone app doesn't use it.

## Checks

These run the real server on a spare port with made-up state. They never start Curfew.

```bash
swiftc -parse-as-library Sources/Curfew/LocalBridgeServer.swift Tests/LocalBridgeSecurityChecks.swift -o /tmp/curfew-bridge-checks && /tmp/curfew-bridge-checks
```
