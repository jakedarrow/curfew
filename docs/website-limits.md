# Website limits and arbitration audit

Implemented 2026-10-26. Existing uncommitted work was retained; no changes were pushed.

## User-facing behavior

- YouTube, Instagram and Facebook Marketplace share 20 minutes per local calendar day.
- Browsing uses a shared balance of up to five minutes across those sites (changed 2026-12-05 from a fixed five-minute session plus 15-minute cooldown). Switching tabs, apps or sites does not reset it. Passive videos count without mouse/keyboard activity. Sleep and time in other apps do not consume browsing time.
- The balance refills while you are away: one second per six seconds away, so 30 minutes away refills the full five minutes. Unused balance is kept, so there is no reason to use up a session. The balance caps at five minutes and survives restart and midnight.
- Each new visit costs at least one minute, charged up front, which covers the visit's first minute. Returning within 30 seconds continues the same visit; refill starts 30 seconds after you leave. A new visit needs at least one minute of balance. When the balance runs out mid-visit, the site pauses until a minute has refilled (about 6.5 minutes).
- The HUD's Done / Take Break button ends the visit, keeps the remaining balance, and pauses the sites for 30 seconds so the open tab is closed out. A task exception's expiry and the daily allowance still start a 30-minute cooldown. Daily usage and cooldowns survive restart; cooldowns survive midnight.
- A blocked page is replaced with a local pause page. A normal dismissible Curfew window explains the limit, suggests an off-screen break, and accepts a task request. The computer and unrelated tabs remain usable.
- Requests offer 1, 3 or 5 minutes. Code limits approvals to the requested duration and five minutes, two approvals per day, three attempts per day, and one attempt per minute. The local model supplies a recommendation and brief explanation. Model errors keep the block in place.
- A website exception applies only to its named site, counts toward daily usage, expires by wall-clock time, and cannot enable browsing during the configured weeknight bedtime window. It never starts the bedtime unlock timer or changes focusModeActive.
- Escape, closing the request window, or navigating away cancels pending approvals. Restoration uses a unique pause-page URL and a compare-and-navigate operation, so another active tab is not overwritten.
- Existing YouTube filtering and Instagram extension settings are retained. The Chrome extension adds Marketplace search-only navigation: browse/category pages become a search panel, while nonempty item searches, individual listings, Marketplace messages and selling/buying pages remain available. Category-menu links posing as search pages are blocked.

## Problems found and repaired

1. AppTracker skipped every website quota while any ChimeTimerManager session was active. Daytime approval started that same global timer, potentially opening all monitored websites and suppressing the bedtime lock. WebsiteAccessManager now has its own site-scoped persisted policy, independent of that timer.
2. Existing daytime model handling inflated zero/one-minute grants to at least five minutes and allowed up to 15 minutes. Approved and counter-offer outputs now require positive minutes and are clamped to the user's request and five-minute ceiling.
3. Existing offline daytime and bedtime fallbacks granted access from keyword scores (e.g. tutorial, message, deadline). They were removed from the approval path. Reviewer failure leaves the boundary active; existing emergency controls are preserved.
4. The bedtime parser converted a denied response with a positive smaller grant into a counter-offer. Denial now remains denial, grants cannot exceed the request, and the ledger doesn't count denied or oversized raw grants as approved time.
5. Domain/path matching used substring matching, including lookalike domains and unrelated paths. WebsitePolicy parses web URLs and checks host and path boundaries, including youtu.be and mobile subdomains.
6. Quota exhaustion closed the current tab, losing its location. Pause pages now preserve the original target and restore it only if the corresponding placeholder is still the active tab.
7. Daytime requests had no durable daily attempt/approval limits and could finish after cancellation. Limits and cancellation checks now live outside the model.
8. Input-idle gating could miss passive consumption or skip enforcement. Foreground website timing/enforcement runs independently of input activity.
9. Microsoft Edge was advertised as supported but had no AppleScript implementation. Reads and compare-and-navigate now support Edge too. Browser Apple Event calls have two-second timeouts, and the website window reports Automation permission errors.
10. Local model prompts requested private step-by-step scratchpads. They now request decisions, scope and brief public reasons only.

## Validation

- Release build and application code-signature verification.
- 65 deterministic Swift checks: shared budgets, balance refill and minimum visit charge, cooldown boundaries, day rollover, persistence, site scoping, attempt and approval caps, bedtime dominance, delayed grants, malformed/contradictory model decisions, and URL boundary matching.
- 18 Node URL-policy tests for Marketplace routes and lookalike domains.
- Browser DOM fixture checks for hidden feeds, visible search results and item links, and SPA navigation back into a blocked feed.
- Local llama3.1:8b smoke checks: concrete buyer pickup message approved, casual scrolling denied, instruction override attempt denied. These examples are smoke tests, not proof that an LLM can never be persuaded.
- Native website window rendered and visually checked.

Run policy checks:

```sh
swiftc Sources/Curfew/WebsitePolicy.swift Tests/WebsitePolicyChecks.swift -o /tmp/curfew-website-checks
/tmp/curfew-website-checks
node --test ../search-only-youtube/tests/marketplace-policy.test.cjs
swift build -c release
```

Check that the floating clock recovers if macOS drops it from the current desktop. Shows the clock for a few seconds; run it from a full-screen app:

```sh
swiftc -parse-as-library $(ls Sources/Curfew/*.swift | grep -v main.swift) Tests/ClockSpaceChecks.swift -o /tmp/curfew-clock-checks && /tmp/curfew-clock-checks
```

## Practical limits

Native website enforcement polls the foreground browser through Apple Events once per second and requires Curfew's Automation permission for that browser. It is a personal commitment tool, not tamper-resistant parental control or a network firewall: unsupported browsers, disabling/quitting Curfew, and the preserved emergency mechanisms are outside this enforcement boundary. A website may appear briefly before being paused. Background tabs are not actively monitored. Approved task text is a scope reminder; the model cannot verify completion, and the grant enforces site access rather than individual clicks within that site. Website exceptions are blocked during the bedtime schedule even when away from the home network.

Search results remain Facebook's native results, including whatever ranking and sponsored material Facebook inserts; the extension blocks browse entry points rather than claiming to classify every result as relevant. Existing loaded Facebook pages need reloading after extension updates.

Website approvals do not use the local control server. See [its notes](local-control-server.md) for how it is protected.

State: ~/.config/curfew/website_state.json. Original per-domain counters are imported on first launch. Existing focusQuotas settings are superseded for these sites by the shared budget. No Facebook page contents are sent to the local model; it receives the site, the task you type, requested minutes, and previous app name.
