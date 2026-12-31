# Curfew

Curfew locks your Mac at bedtime on weeknights. If something can't wait, you ask for a few more minutes and an AI model on your Mac decides.

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0+-black?style=flat&logo=apple&logoColor=white" alt="macOS 14.0+">
  <img src="https://img.shields.io/badge/Swift-6.0-orange?style=flat&logo=swift&logoColor=white" alt="Swift 6.0">
  <img src="https://img.shields.io/badge/Ollama-llama3.1%3A8b-purple?style=flat" alt="Ollama llama3.1:8b">
  <img src="https://img.shields.io/badge/License-MIT-blue?style=flat" alt="License MIT">
</p>

---

### What it does

* **Locks at bedtime.** The default is 10 PM to 5 AM on weeknights, on any network. You get a warning 15, 5 and 1 minutes before. Weekends are off, and **Vacation…** in the menu turns it off for a trip.
* **Lets you ask for more time.** Say what you need to finish and what happens if it's not done tonight. The model can give you the time, offer less, or say no. You can answer back once.
* **Remembers the night.** It sees your earlier requests, tomorrow morning's calendar and last night's sleep, so asking again for the same thing doesn't work.
* **Saves it for tomorrow.** One button puts the task in Apple Reminders for 6 PM the next day.
* **Shows the time left.** A small timer stays on top, even over full-screen apps, until the time runs out or you choose Done.
* **Has an emergency unlock.** It unlocks at once and texts someone you've chosen. You see the exact text first.
* **Works from the keyboard.** Tab, arrow keys, 1 to 4 for minutes, Return and Esc.
* **Keeps requests on your Mac.** The model runs locally through [Ollama](https://ollama.ai). Settings live in `~/.config/curfew/config.json`.

---

### Prerequisites

* macOS Sonoma (14.0) or later
* Xcode Command Line Tools (`xcode-select --install`)
* For asking for more time: [Ollama](https://ollama.ai) installed with `llama3.1:8b`:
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

Everything has a default. To customize your schedule, emergency contact, or allowed apps, create a configuration file at `~/.config/curfew/config.json`:

```json
{
  "weeknightBedtimeStartHour": 22,
  "weeknightBedtimeStartMinute": 0,
  "weeknightBedtimeEndHour": 5,
  "targetSleepHours": 8.0,
  "minimumAcceptableSleepHours": 7.0,
  "girlfriendContact": "+14255550199",
  "testContact": "+14255550100",
  "chimeIntervalSeconds": 60.0,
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

#### Vacation

Choose **Vacation…** in the menu and pick your first night off and the day you're back.
Bedtime returns that night. A vacation can start tomorrow at the earliest, so it can't
be used to skip tonight. Website and open limits stay on.

```bash
swiftc -parse-as-library Sources/Curfew/Config.swift Sources/Curfew/OpenLimitPolicy.swift Sources/Curfew/WebsitePolicy.swift Sources/Curfew/StorageManager.swift Sources/Curfew/Vacation.swift Tests/VacationChecks.swift -o /tmp/curfew-vacation-checks && /tmp/curfew-vacation-checks
```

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
swiftc -parse-as-library Sources/Curfew/Config.swift Sources/Curfew/OpenLimitPolicy.swift Sources/Curfew/WebsitePolicy.swift Sources/Curfew/HealthContextBridge.swift Tests/HealthContextChecks.swift -o /tmp/curfew-health-checks && /tmp/curfew-health-checks
```

---

### Testing

The **Test** menu shows the lock screen without locking you out. Esc ends the test. Tests never text your emergency contact.

To run automated macOS click-through tests against an isolated preview window and fake config (without touching live Curfew or sending any texts):

```bash
./Tests/uitest.sh
```

To take a picture of every screen, and to check the keyboard and retries, using made-up data:

```bash
mkdir -p /tmp/curfew-home/.config/curfew /tmp/curfew-pictures
echo '{"girlfriendContact":"(555) 010-0123"}' > /tmp/curfew-home/.config/curfew/config.json
for t in ScreenPictures LockCardChecks ReviewRetryChecks; do
  swiftc -parse-as-library $(ls Sources/Curfew/*.swift | grep -v main.swift) Tests/$t.swift -o /tmp/curfew-$t \
    && CFFIXED_USER_HOME=/tmp/curfew-home /tmp/curfew-$t /tmp/curfew-pictures
done
```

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
