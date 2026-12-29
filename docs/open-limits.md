# Daily open limits

Limit how many times a day you open a site or app. Set them in `~/.config/curfew/config.json`, then restart Curfew:

```json
{
  "siteOpenLimits": { "youtube.com": 5, "instagram.com": 2, "facebook.com/marketplace": 1 },
  "appOpenLimits": { "Discord": 3, "com.tinyspeck.slackmacgap": 10 }
}
```

Sites include their subdomains and can name a path. Apps go by name or bundle identifier. Anything not listed is unlimited, and there are no limits by default.

## What counts as an open

- Bringing the site or app to the front uses one open. It lasts as long as you stay.
- Coming back within 30 seconds continues the same open. The **Done** button ends it at once.
- An attempt that gets blocked, by this or any other limit, uses nothing.
- Counts reset at midnight and survive a restart. An open in progress at midnight carries on without using one of the new day's.

The floating timer and the **Opens Left Today** menu show what's left. When none are left, a site's tab is swapped for the pause page and an app is hidden. The window says how many opens you used and when they reset.

YouTube, Instagram and Marketplace keep their shared time budget too. Whichever runs out first blocks the site, and time isn't charged for a visit the open limit blocks.

## Asking for one more

Describe the task, and the local AI model approves or denies exactly one more open. These requests share the website limits' caps: three requests and two approvals a day, a minute apart, and none during bedtime. If the model can't answer, nothing is granted.

If you're granted more *time* on a site that is also out of opens, one open is added so you can use it.

## Limits

- Curfew checks once a second, so a blocked site or app can appear briefly first. Sites need the same browser Automation permission as website limits.
- Counts on the Mac and iPhone are separate.
- The model is a judge, not a rule. It can occasionally refuse a fair request or be talked into a poor one, which is why the caps are in code.

State: `~/.config/curfew/open_limits_state.json`.

## Checks

```bash
swiftc -parse-as-library Sources/Curfew/OpenLimitPolicy.swift Sources/Curfew/WebsitePolicy.swift Tests/OpenLimitChecks.swift -o /tmp/curfew-open-checks && /tmp/curfew-open-checks

# Asks the real model 22 made-up requests. Needs Ollama running, and takes about a minute.
swiftc -parse-as-library $(ls Sources/Curfew/*.swift | grep -v main.swift) Tests/ExtraOpenReviewerChecks.swift -o /tmp/curfew-reviewer-checks && /tmp/curfew-reviewer-checks
```

To try it on one real app, or one site in Safari, without touching your counts or the installed Curfew:

```bash
.build/release/Curfew --demo-open-limit /tmp/curfew-demo Calculator 2
.build/release/Curfew --demo-open-limit /tmp/curfew-demo example.com 2
```
