# Curfew

A strict, ambient bedtime enforcement and AI-arbitrated sleep recovery agent for macOS.

Curfew eliminates late-night doomscrolling and midnight rabbit holes by locking your screen when bedtime arrives. When you genuinely need an extension for an urgent task, Curfew doesn't rely on willpower—it uses a local LLM to arbitrate your intent, negotiate a minimal scope, or automatically defer the task to Apple Reminders for tomorrow.

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0+-black?style=flat&logo=apple&logoColor=white" alt="macOS 14.0+">
  <img src="https://img.shields.io/badge/Swift-6.0-orange?style=flat&logo=swift&logoColor=white" alt="Swift 6.0">
  <img src="https://img.shields.io/badge/Ollama-llama3.1%3A8b-purple?style=flat" alt="Ollama llama3.1:8b">
  <img src="https://img.shields.io/badge/License-MIT-blue?style=flat" alt="License MIT">
</p>

---

### What it does

* **Enforced Bedtime Lock:** When your curfew window starts (default 10:00 PM on weeknights while on your designated home Wi-Fi network, such as `ExampleHomeWiFi`), Curfew renders a full-screen, system-level lock screen with progressive warning pulses (15 min, 5 min, 1 min) before engagement. Outside of these bounds (away networks or weekends), limiting is automatically disabled.
* **Smart AI Task Arbitrator:** Need to request a late-night extension? Curfew queries a local LLM via [Ollama](https://ollama.ai) (`llama3.1:8b`) with Chain-of-Thought reasoning to evaluate deliverable clarity, urgency, and bedtime procrastination.
* **Persistent Multi-Turn Session Memory:** Retains tonight's requests, counter-offers, and concessions in `~/.config/curfew/session_ledger.json` like a continuous conversation. The agent remembers all previous interactions throughout the night and prevents badgering naturally without artificial state machines.
* **Static GPU Prefix Caching:** Uses a 100% static system prompt allowing Ollama to reuse GPU KV attention caches across requests, dropping prompt evaluation times to <80ms.
* **Calendar & Biological Sleep Awareness:** Queries tomorrow morning's schedule via native EventKit (checking wake-up constraints before 1:00 PM) and reads live sleep from the PersonalTrainer Neon database and uses it only when the night that just ended has synced, so an older night is never reported as last night.
* **Two-Round Scope Negotiation:** If your request is potentially valid, the arbitrator negotiates a tightly scoped, minimal sub-task and grants a bounded time window (e.g. 10–20 minutes).
* **Seamless Apple Reminders Deferral:** When a request is declined, click **Save Reminder (6 PM)** to immediately schedule a high-priority task in Apple Reminders for tomorrow at 6:00 PM—clearing your head so you can sleep.
* **Floating Scope HUD:** During an approved extension window, a non-intrusive floating pill hovers over full-screen apps displaying your countdown timer alongside the agreed task deliverable (`[14:22] • Task Scope`), accompanied by gentle ambient audio chimes.
* **Keyboard-First Glassmorphic Interface:** Complete mouse-free navigation (`Tab` / `Shift+Tab` / arrow keys / `1-4` / `Return` / `Esc`) with custom in-shape glowing focus halos and 24px continuous rounded corners.
* **Social Accountability Lifeline:** Bypassing curfew in a true emergency requires entering a reason, which dispatches an automated alert SMS/iMessage to your designated accountability partner.
* **Interactive Dry Run / Test Mode:** Full-featured developer test mode (`--test-mode`) with configurable or untimed auto-dismiss options, allowing you to test lock screen interactions and task negotiations safely during the day.
* **100% Local & Private:** Built with native Swift and AppKit. All AI inference runs locally on your Mac; personal preferences and contacts live securely in `~/.config/curfew/config.json`.

---

### Prerequisites

* macOS Sonoma (14.0) or later
* Xcode Command Line Tools (`xcode-select --install`)
* *(Optional, for AI arbitration)* [Ollama](https://ollama.ai) installed with `llama3.1:8b`:
  ```bash
  ollama pull llama3.1:8b
  ```

---

### Quick Start & Installation

Clone this repository and run the automated bundler:

```bash
git clone https://github.com/jakedarrow/curfew.git
cd curfew
./bundle_app.sh
```

`bundle_app.sh` compiles the release binary, generates the high-resolution app icon, packages `/Applications/Curfew.app`, and registers it cleanly with LaunchServices.

Curfew always starts at login. The installer creates a per-user launchd service
with automatic recovery after exits or crashes; a main-loop watchdog recovers
from hangs. There is no in-app login toggle or Quit menu. Opening the app ensures
the managed service is running. Emergency unlock controls remain available.

For maintenance, `Curfew --install-startup` stages the login service without
starting it; `Curfew --activate-startup` explicitly activates it. If you are
already past bedtime, activation may immediately show the curfew lock.

---

### Configuration

Set your home Wi-Fi name to turn on the bedtime lock at home; everything else has a default. To set it, or to customize your schedule, emergency contact, or allowed apps, create a configuration file at `~/.config/curfew/config.json`:

```json
{
  "weeknightBedtimeStartHour": 22,
  "weeknightBedtimeStartMinute": 0,
  "weeknightBedtimeEndHour": 5,
  "curfewWifiSSIDs": ["ExampleHomeWiFi"],
  "targetSleepHours": 8.0,
  "minimumAcceptableSleepHours": 7.0,
  "girlfriendContact": "+14255550199",
  "testContact": "+14255550100",
  "chimeIntervalSeconds": 60.0,
  "homeWifiSSIDs": ["ExampleHomeWiFi"],
  "workWifiSSIDs": ["OfficeWiFi"],
  "girlfriendWifiSSIDs": ["PartnerWiFi"],
  "weekendAllowedApps": [
    "Logic Pro",
    "Xcode",
    "Visual Studio Code",
    "Terminal",
    "Finder"
  ],
  "weekendAlwaysBlockedDomains": [
    "youtube.com",
    "instagram.com",
    "reddit.com",
    "twitter.com",
    "x.com"
  ],
  "hotCornerBypassEnabled": true,
  "healthAthleteId": "jake"
}
```

#### Home Wi-Fi

Replace `ExampleHomeWiFi` with your own network name. `curfewWifiSSIDs` lists the
networks where the bedtime lock applies; if you leave it out, Curfew uses
`homeWifiSSIDs`. If neither is set, no network counts as home, so the lock stays off
on any Wi-Fi network Curfew can identify. It still applies when Wi-Fi is off or the
network name can't be read, so turning off Wi-Fi isn't a way around it.

#### Sleep data

Curfew reads nightly sleep live from the PersonalTrainer Neon database
(`daily_metrics`, filtered by `healthAthleteId`). It sends SQL to Neon's HTTPS
endpoint, so it needs no Postgres driver. It refreshes in the background at launch,
every 10 minutes, and before each AI decision. The lock screen never waits on the
network.

* `healthAthleteId`: required for Neon. Without it, Curfew uses only the local file.
* `healthDatabaseUrl`: an optional connection string. If it is not set, Curfew reads
  `DATABASE_URL` from `healthEnvFilePath` (default `~/Developer/PersonalTrainer/.env`),
  so the secret stays in one file.
* `healthDbPath`: the offline fallback, a SQLite export with a `nightly_sleep`
  table, used only when Neon has not answered since launch.

Checks (add `CURFEW_LIVE_NEON=1` to also query Neon):

```bash
swiftc -parse-as-library Sources/Curfew/Config.swift Sources/Curfew/HealthContextBridge.swift Tests/HealthContextChecks.swift -o /tmp/curfew-health-checks && /tmp/curfew-health-checks
```

---

### Testing & Dry Run

Curfew includes built-in commands to test the lock UI safely without getting locked out:

```bash
# Launch interactive dry run with 20-second safety timeout
/Applications/Curfew.app/Contents/MacOS/Curfew --test-mode

# Launch interactive dry run without auto-dismiss timeout (test full flows)
/Applications/Curfew.app/Contents/MacOS/Curfew --test-mode --untimed
```

Or click **Curfew** in the macOS menu bar and choose **Dry Run Bedtime Lock**.

---

### Support

If Curfew saved your sleep or helped you reclaim your evenings, feel free to support the project:

[![Support on Ko-fi](https://img.shields.io/badge/Ko--fi-Support%20the%20Project-29abe0?style=flat&logo=kofi&logoColor=white)](https://ko-fi.com/jakedarrow)

---

### License

[MIT](LICENSE) © 2026 Jake Darrow

### Website limits

YouTube, Instagram and Facebook Marketplace now share a 20-minute daily budget
and a five-minute balance that refills while you're away (full after 30 minutes).
Each visit costs at least one minute. Website-only task exceptions use
separate timers and cannot unlock bedtime curfew. See [the audit and operating
notes](docs/website-limits.md) for behavior, tests, and practical limits.

### Open limits

Limit how many times a day you open a site or app, such as YouTube 5 and Instagram 2.
When they run out, you can ask the local AI model for one more. See
[open limits](docs/open-limits.md).

Curfew can also review the same requests from [Curfew for iOS](https://github.com/jakedarrow/curfew-ios).
Choose **Pair iPhone…** in the menu. See [iPhone requests](docs/phone-requests.md).
