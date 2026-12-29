# iPhone requests

When an app's daily opens run out on your iPhone, Curfew there can ask this Mac's local AI model for one more, because Apple's own models need an iPhone 15 Pro or newer.

Choose **Pair iPhone…** in the Curfew menu and scan the code with the iPhone's Camera. Curfew has to be running, and both have to be on the same network.

## Protection

- It's off until you pair. After that, Curfew listens on your local network whenever it runs. This is separate from the [local control server](local-control-server.md), which still accepts connections only from this Mac.
- The code holds a random secret for this install. It encrypts every connection (TLS with a pre-shared key), and anything without it can't connect.
- The only thing a connection can do is ask for one review and get back yes or no with a reason. It can't read or change anything in Curfew on this Mac.
- Requests are limited to 4 KB, one at a time, and a connection that sends nothing is dropped after 10 seconds.
- The name announced on the network is derived from the secret but doesn't reveal it.
- The secret is in `~/Library/Application Support/Curfew/phone-pairing`, readable only by your user. **Forget iPhone** deletes it and stops listening.

The iPhone enforces its own limits: 3 requests a day, one minute apart, and no answer means no extra open.

## Checks

These run the real server with a made-up reviewer. They never start Curfew or the AI model.

```bash
swiftc -parse-as-library Sources/Curfew/PhoneRequestServer.swift Tests/PhoneRequestServerChecks.swift -o /tmp/curfew-phone-checks && /tmp/curfew-phone-checks
```

To review Simulator requests without the installed app, run `.build/release/Curfew --demo-phone-server /tmp/curfew-demo` and paste the link it prints into the iPhone app.
