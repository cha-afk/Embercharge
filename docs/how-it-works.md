# How it works

[Back to the README](../README.md)

Embercharge is a SwiftUI app with a small C helper. It has no dependencies beyond macOS.

```mermaid
flowchart LR
    App["Embercharge.app<br>runs as you"] -- "writes a number, 50 to 100" --> File["limit file"]
    File -- "launchd notices the change" --> Helper["helper<br>runs as root for a moment"]
    Helper -- "sets BCLM" --> SMC["battery controller (SMC)"]
    SMC -- "reads the level back" --> App
```

## The files

| File | What is in it |
|---|---|
| `Embercharge.swift` | Readings, charge rules, history, the report, self-tests and the command-line modes |
| `DayDial.swift` | Colors, the 24-hour dial, the panel and Settings |
| `Dashboard.swift` | The dashboard window, its charts and the menu bar icon |
| `smc.c`, `smc.h` | Read and set the maximum charge level (SMC key `BCLM`) |
| `helper.c` | The root helper |
| `helper-setup.sh` | Installs and removes the helper |
| `build.sh` | Builds the app, its icon and its signature |
| `icon/` | The icon art. `small.png` has no hour marks and is used up to 64 pixels. |

## The helper

Only root can change the charge level, so a separate helper does that one thing.

- **It doesn't stay running.** launchd starts it when the limit file changes and every 2 minutes, and it exits right away.
- **Its only input is one number.** It reads `/Library/Application Support/Embercharge/limit` and ignores anything but a whole number from 50 to 100. It also refuses links and anything that isn't a regular file.
- **You own the file, but root owns its folder.** The app can change the number, but can't replace the file with something else. Any program running as you can change that number too. The most it can do is move your charge limit between 50 and 100.
- **It checks its work.** After writing the level it reads it back.
- **Removing it resets the level to 100** before any file is deleted.

Installed files:

```
/Library/PrivilegedHelperTools/local.embercharge.helper
/Library/LaunchDaemons/local.embercharge.helper.plist
/Library/Application Support/Embercharge/limit
```

## Which level wins

The app asks for one level at a time, picked in this order:

1. A temperature pause, hot or cold: **50**
2. A calibration: **100** while filling and holding, **50** while running down, so plugging in doesn't top it up
3. "Charge to 100%" or "Ready by" is active: **100**
4. Sailing is on and the battery is above the lower level: **the lower level**. The Mac doesn't drain the battery down to it, it only stops charging, so the level drifts down slowly as you use it. Once it reaches the lower level, the app asks for your level until the battery is back there.
5. The limit is on: **your level**
6. Otherwise: **100**

## Security

The helper is the only part that runs as root. Read the [security note](../SECURITY.md) for what it trusts and what it doesn't.

## What it saves

All of it is in `~/Library/Application Support/Embercharge/`:

| File | Contents | Kept |
|---|---|---|
| `history.csv` | Time, level and charger, every 2 minutes | 24 hours |
| `health.csv` | Average capacity and cycles, one row a day | Always |
| `sessions.json` | Time on battery, power used and busiest apps | Last 100 |
| `sleeps.json` | Charge lost and what woke the Mac | Last 60 |

Settings are in the `local.embercharge` preferences. The first sessions, sleeps and health rows appear as they happen, so a file can be missing at first.

## Build and test

```bash
./build.sh
```

Builds `Embercharge.app` in this folder, for both Intel and Apple silicon. It takes about two minutes. Add `install` to replace the copy in Applications and reopen it.

```bash
Embercharge.app/Contents/MacOS/Embercharge --test
```

Runs the self-tests. Run them after every change. They use made-up readings and don't touch the charge limit.

Other modes, run the same way:

| Mode | What it does |
|---|---|
| `--print` | Prints the current readings |
| `--apps` | Measures processor time per app for 10 seconds |
| `--report file.pdf` | Saves a battery report. Add `--demo` for a made-up chart. |
| `--snapshot file.png` | Draws the panel to a picture, without opening a window |

`--snapshot` also takes:

- a page: `--today`, `--sessions`, `--sleep`, `--battery-health`, `--details`, `--mac`, `--settings` or `--menu-bar`
- `--demo` for made-up history, which is how the pictures in these docs were made. The battery's temperature, capacity and cycle count are still your Mac's own.
- `--large` for twice the resolution, and `--at 02:35` to fix the clock so pictures come out the same
- `--light`, `--hot`, `--update` or `--uninstalled` to see other states

## Good to know before sharing the app

- The app is signed only for the Mac that builds it. To give others a ready-made copy you need an Apple Developer account to sign and notarize it. Building from source avoids that.
- The helper can be tested without changing anything: `embercharge-helper --parse <file>` prints the level it would accept, or `-1`.
- Not yet confirmed in everyday use: the sleep report after a real night, "Ready by" across a real sleep the temperature pauses on a really hot or cold battery, sailing over a full day, and the charger figures on the Details page on other chargers. Their rules are covered by the self-tests.
