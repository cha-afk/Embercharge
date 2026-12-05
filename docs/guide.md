# User guide

[Back to the README](../README.md)

- [Panel](#panel)
- [Dashboard](#dashboard): [Today](#today), [Sessions](#sessions), [Sleep](#sleep), [Battery health](#battery-health), [Details](#details), [Mac](#mac)
- [Settings](#settings): [Charge limit](#charge-limit), [Ready by](#ready-by), [Temperature](#temperature), [General](#general), [Alerts](#alerts)
- [Shortcuts and links](#shortcuts-and-links)
- [Why the level can be above your limit](#why-the-level-can-be-above-your-limit)
- [When something looks wrong](#when-something-looks-wrong)

## Panel

![The panel in light and dark mode](images/panel.jpg)

Click the ring in the menu bar, or press **⌥⌘E**. The panel follows your Mac's light or dark mode.

- **At the top:** a coloured label says what the battery is doing: on battery, charging, holding at your limit, drifting, calibrating or paused for heat.
- **The dial**, with the status under it.
- **Three tiles:** the power your Mac uses or the charging power, the battery temperature, and its health.
- **Quick actions:** charge to 100% once (or go back to your limit), turn the limit off or on, and start or stop a calibration.
- **Charging modes:** switches for Drift, Heat pause and Ready by. They need the charge limit on.
- When a new version is out and update checks are on, a card with a **Download** button appears at the bottom.

![The dial, with each part labelled](images/dial.png)

In light mode the battery line and the dot are black instead of white.

## Dashboard

Open it from the panel with **Dashboard**. Point at a chart to see the numbers behind it.

### Today

![The Today page](images/today.jpg)

- **The dial**, larger, with the status under it.
- **Charge control:** a bar with your level, a mark at your limit and, with Drift on, the range it drifts in. The Drift, Heat and Ready by buttons switch each mode on or off with one click.
- **Charger:** compares what your charger can deliver with what your Mac uses, so it gets better after some time on battery.
- **Coming up:** what Embercharge will do next, with times. For example when it reaches your limit, when the battery runs out, when Ready by starts charging, and when a calibration is due.
- **Last 24 hours:** one bar split into time on the charger, on battery, and asleep or with the app closed.

The **Charge limit** switch at the bottom of the sidebar is there on every page.

### Sessions

![The Sessions page](images/sessions.jpg)

A session starts when you unplug and ends when you plug in again. Sessions under 15 minutes of use aren't kept.

- **Watts** is the average power used while the Mac was awake. Lower is better.
- **Usual** is the level your earlier sessions suggest is normal for you.
- **Busiest apps** shows each app's share of processor time. That is a good hint, but not an exact measure of battery use: the screen and graphics aren't included.

### Sleep

![The Sleep page](images/sleep.jpg)

Embercharge records sleeps of 30 minutes or more. Losing up to 0.7% an hour is normal. Above that, it looks in your Mac's own power log for what kept waking it and names the most likely cause.

**Keeping your Mac awake now** lists apps that have stopped your Mac from sleeping for 10 minutes or more.

### Battery health

![The Battery health page](images/battery-health.jpg)

How much the battery holds compared with when it was new, with one averaged reading a day. Small ups and downs are normal, so look at the trend over months.

**Save battery report…** makes a one-page PDF, useful when you sell your Mac. It leaves out your name and serial number.

**Calibrate battery** keeps the percentage macOS shows accurate. It doesn't change how much the battery really holds. About once a month:

1. Embercharge lifts the limit and charges to 100%. Plug in the charger.
2. It keeps the battery full for an hour.
3. It tells you to unplug. Use your Mac on battery down to 15%.
4. Plug in again. Embercharge goes back to your usual limit.

The panel says which step you're on, and a notification tells you when to move on. **Stop calibrating**, in the panel or on this page, ends it at any time. If you plug in during step 3, the battery doesn't charge until it's done.

### Details

![The Details page](images/details.jpg)

The raw figures: the battery's voltage, current, charge in mAh, temperature, the voltage of each cell and when the battery was made. With a charger plugged in, it also shows the charger's rated power, voltage and current, where macOS reports them. The headline says when the Mac is plugged in but still using the battery, which happens with a charger that is too weak.

### Mac

![The Mac page](images/mac.jpg)

Memory, storage and the time since the last restart.

## Settings

![The settings](images/settings.jpg)

### Charge limit

| Setting | What it does |
|---|---|
| **Stop charging at a set level** | Turns the limit on or off |
| **Level** | 50% to 100%, in steps of 5. 80% is a good everyday choice. |
| **Let it drop a little before charging again** | On the charger, the battery drifts down to a lower level you choose, then charges back to your limit in one go, instead of topping up every small drop. Your Mac runs on charger power in between. Needs a level of 55% or more. |
| **Keep the limit after quitting** | Off: quitting Embercharge puts the limit back to 100%. On: the limit stays. |

The percentage macOS shows can end up a few points above your level. That is normal.

**Charge to 100%** in the panel lifts the limit once. The limit comes back when the battery is full or you unplug.

### Ready by

Your Mac stays at the limit and finishes charging before the time you set, on the days you choose. Leave the charger plugged in.

An app can't do anything while the Mac sleeps. If the time is within 12 hours when your Mac goes to sleep on the charger, Embercharge lifts the limit right then, so the battery may be full earlier than you asked.

### Temperature

**Pause charging when the battery is hot** pauses at the temperature you set and carries on once the battery has cooled to the second temperature you set.

**Don't charge when the battery is cold** pauses at the temperature you set, or colder, and carries on once the battery is 3 °C warmer. Charging a very cold battery wears it faster.

Either pause It can't pause below 50%, because that is the lowest level the helper accepts. A pause ends when the Mac goes to sleep, since a sleeping Mac cools down by itself.

### General

**Open at login** is on after you first open Embercharge from Applications. Leave it on: the charge limit only follows "Charge to 100%", Ready by and the temperature pauses while the app is running.

![Menu bar styles](images/menu-bar-styles.png)

**Open the panel with ⌥⌘E** works from any app. It's off to start with.

**Check for updates once a day** is off to start with. When it's on, Embercharge asks GitHub for the newest version number once a day. If there's a newer one, you get a notification, and the panel shows **Download**, which opens the release page. Embercharge never installs anything by itself: download the new version and drag it into Applications, as when you installed it. With Homebrew, run `brew upgrade --cask embercharge` instead.

**Menu bar** chooses what shows there: the ring and percent, the ring only, the percent only, the ring and time left, or nothing. When it's hidden, open Embercharge again from Applications or Spotlight to see the panel.

### Alerts

- **Battery alerts** turns the alerts below on or off. They also tell you when a charger can't keep up.
- **Low battery at**: 5% to 50%. 20% to start with.
- **When charging reaches the limit**: off to start with, since charging stops by itself. If the charge limit is off, you always hear when the battery reaches your level, so you can unplug.
- **When the charger goes in or out.**
- **Sound**: the default notification sound, none, or one of the Mac's own sounds. Choosing one plays it.
- **Restart reminder after 14 days**, then at most once a week.
- **Calibration reminder every 30 days**, then at most once a week until you calibrate. Off to start with.

## Shortcuts and links

Embercharge answers to links that start with `embercharge://`. In the Shortcuts app, use the **Open URLs** action with one of them. They also work from Terminal with `open`, and from launchers such as Raycast or Alfred.

| Link | What it does |
|---|---|
| `embercharge://charge-full` | Charges to 100% once, like the button in the panel |
| `embercharge://limit/80` | Turns the limit on at 80%. Any level from 50 to 100. |
| `embercharge://limit/on` and `embercharge://limit/off` | Turns the limit on or off |
| `embercharge://calibrate` | Starts a calibration |
| `embercharge://stop` | Ends "Charge to 100%" or a calibration, back to your limit |
| `embercharge://panel`, `embercharge://dashboard`, `embercharge://settings` | Opens that window |

For example, a Shortcuts automation could charge to 100% the evening before a trip.

## Why the level can be above your limit

The panel tells you which of these it is.

| What you see | Why |
|---|---|
| **1 to 3 points over**, plugged in | Normal on Intel Macs. The battery controller stops a little above the level it is given. |
| **More after a night on the charger** | The Mac tops up a little while asleep or shut down. |
| **Well above, plugged in** | It was charged higher earlier, for example with "Charge to 100%". Plugged in, the Mac runs on the charger, so the level comes down slowly. |
| **Above, on battery** | Same reason. It comes down as you use the Mac. |
| **Exactly 100%** | "Charge to 100%" or Ready by is on, or the limit is off. |

macOS's own **Optimized Battery Charging** can hold the battery at 80% for a while, too. You can leave it on.

## When something looks wrong

| What you see | What to do |
|---|---|
| **The ring isn't in the menu bar** | Open Embercharge from Applications. On a full menu bar macOS can hide icons, so quit another menu bar app and look again. A full-screen app hides the whole menu bar. |
| **Plugged in, not charging** | Normal when the battery is near your limit. If it is well below, click **Charge to 100%**. Still nothing after a minute or two? Then the limit isn't the cause: try another port, cable and socket. |
| **The battery drops while plugged in** | The charger may be too weak or badly connected. Look at the charger check on **Today**, then try another port or cable. |
| **The limit isn't applied** | Wait 20 seconds. If it stays that way, remove the helper in Settings and set it up again. |
| **Sleep or Sessions is empty** | These pages fill up as you use your Mac with Embercharge open. |
| **No alerts appear** | Allow Embercharge in **System Settings > Notifications**. |
