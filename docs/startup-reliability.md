# October 28 missed-curfew incident and recovery

Completed October 29, 2026. All times below are America/Los_Angeles.

## What actually failed

The old Curfew process (PID 694) started at 2:01:25 p.m. on October 28, at login.
Its persistent tracking state last changed at 2:01:29 p.m. A live process sample
at 10:09 p.m. showed its main thread waiting indefinitely on the NSLock inside
WiFiTracker.refresh, called from AppTracker's tick through updateMenuState.
The status endpoint also timed out because its response needed that main thread.
Thus having a process running did not mean bedtime checks were running.

The original network refresh held its lock across CoreWLAN and a synchronous
ipconfig process wait. The captured stack establishes the deadlock location;
it does not establish which earlier callback acquired the lock.
The sample was kept locally and is not stored in the repository.

## Repairs

- Since then, bedtime applies on every network and nothing calls WiFiTracker. It is kept for later.
- Network I/O now runs on a serial background queue. Main-thread callers read a
  cached snapshot and hold locks only for short state reads/updates. The ipconfig
  fallback has a two-second timeout. Unknown/stale network state enforces curfew.
- Enforcement checks run on every awake heartbeat, independently of input idle
  time. The recurring System Events query for the login toggle is gone.
- A fixed per-user LaunchAgent, com.jakedarrow.curfew, uses RunAtLoad and KeepAlive.
  It starts the installed app at GUI login and relaunches it after normal exits
  and crashes. Logs live in ~/Library/Logs/Curfew/.
- Opening Curfew ensures that the managed instance is running instead of creating
  another instance. The app's login toggle and Quit menu have been removed.
- A separate background watchdog probes the main queue. If it stops acknowledging
  probes for 90 seconds, the process exits and launchd recovers it. Long process
  suspensions/sleep receive a new grace period rather than an immediate restart.
- The bundle installer stages the same login service on future installations and
  uses SwiftPM's reported output path rather than assuming .build/release.
- Existing emergency unlock controls and the 9:30 p.m.–5 a.m. weeknight schedule
  remain available/unchanged.

## Deployment and verification

The repaired app and LaunchAgent were staged October 28 without activating them,
respecting the user's warning that activation after bedtime would lock the Mac.
Activation completed October 29 around 7:30 a.m., outside the curfew window.
The frozen PID 694 was terminated and the fixed app started under launchd.

- Release build completed and the installed app's code signature verified.
- 43 checks passed for the startup configuration, idempotent installation,
  watchdog timing/sleep handling, and nonblocking network reads.
- 45 existing website-policy checks passed.
- 8 checks passed around the installed bedtime, midnight, end time, and weekday
  boundaries, including October 29 at 7:30 a.m. being outside curfew.
- An isolated /bin/sleep LaunchAgent verified start, crash recovery and normal-exit
  recovery without launching Curfew during the late-night testing period.
- The real managed Curfew process was then terminated during the morning check;
  launchd relaunched it (21978 -> 22123) and the main-thread status endpoint
  responded normally. A repeat activation kept the same managed instance.
- No logout, reboot or full-screen lock was triggered for testing.

Commands for repeatable safe checks:

```sh
swiftc Sources/Curfew/Config.swift Sources/Curfew/OpenLimitPolicy.swift Sources/Curfew/WebsitePolicy.swift Sources/Curfew/StartupService.swift Sources/Curfew/MainLoopWatchdog.swift Sources/Curfew/WiFiTracker.swift Tests/StartupReliabilityChecks.swift -o /tmp/curfew-startup-checks
/tmp/curfew-startup-checks
python3 Tests/launchd-recovery-check.py
swiftc Sources/Curfew/Config.swift Sources/Curfew/OpenLimitPolicy.swift Sources/Curfew/WebsitePolicy.swift Tests/CurfewScheduleChecks.swift -o /tmp/curfew-schedule-checks
/tmp/curfew-schedule-checks
```

The LaunchAgent is ~/Library/LaunchAgents/com.jakedarrow.curfew.plist. Administrator
or macOS-level changes can still disable a user agent; this is automatic startup
and recovery within the user session, not an administrator-resistant daemon.
