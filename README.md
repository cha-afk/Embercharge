<a href="#install"><img src="docs/images/hero.jpg" alt="Embercharge: your battery's whole day, on one dial. Stop charging where you choose. See where it went, and what comes next."></a>

<div align="center">

# Embercharge

**The free menu bar battery app for Intel MacBooks.**<br>
Set a charge limit, see what your battery will do next, and find out where the charge went.

[![Latest release](https://img.shields.io/github/v/release/cha-afk/Embercharge?color=e9a23b&label=release)](https://github.com/cha-afk/Embercharge/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/cha-afk/Embercharge/total?color=5b9bf0)](https://github.com/cha-afk/Embercharge/releases)
[![macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-5bc274)](#will-it-work-on-my-mac)
[![MIT license](https://img.shields.io/badge/license-MIT-a987ee)](LICENSE)

[Features](#features) &nbsp;·&nbsp; [Read the dial](#read-the-dial) &nbsp;·&nbsp; [Install](#install) &nbsp;·&nbsp; [User guide](docs/guide.md) &nbsp;·&nbsp; [How it works](docs/how-it-works.md)

<sub>No account &nbsp;·&nbsp; No tracking &nbsp;·&nbsp; Offline unless you turn on update checks &nbsp;·&nbsp; Free and open source</sub>

</div>

<br>

<img src="docs/images/dashboard.jpg" alt="The Embercharge dashboard: the 24-hour dial, charge control with Drift, Heat and Ready by, power, temperature and health, the charger check, what's coming up, and the last 24 hours">

<br>

## Features

### Charge with care

<table>
<tr>
<td width="50%" valign="top">
<img src="docs/images/card-limit.jpg" alt="Charge control at 58%, with the limit at 80%, and Drift, Heat and Ready by switched on">
<h4>Charge limit, one click away</h4>
Stop anywhere from 50% to 100%. <b>Drift</b> lets it fall to a lower level before charging again, so it isn't topped up for every small drop. <b>Heat pause</b> waits while the battery is too hot or too cold. <b>Ready by</b> reaches 100% before you leave. Need a full battery now? One click.
</td>
<td width="50%" valign="top">
<img src="docs/images/card-coming.jpg" alt="Coming up: runs out around 23:52, charges to 80% when you plug in, charges to 100% before 07:30, pauses charging above 38 °C">
<h4>Coming up</h4>
Embercharge tells you what it will do next, in plain words and with times: when it reaches your limit, when the battery runs out, when Ready by starts, and when a calibration is due.
</td>
</tr>
</table>

### Know your battery

<table>
<tr>
<td width="50%" valign="top">
<img src="docs/images/card-health.jpg" alt="A chart of battery health over three months, at 89%">
<h4>Battery health</h4>
Follow your battery's capacity over the months, calibrate it once a month, and save a one-page PDF report when you sell your Mac.
</td>
<td width="50%" valign="top">
<img src="docs/images/card-details.jpg" alt="Battery voltage, current and capacity, the charger's power, and the voltage of each cell">
<h4>Details</h4>
Voltage, current, capacity, cycles and age, the charger's real figures, and every cell, with a warning when they drift out of balance.
</td>
</tr>
</table>

### Find out where it went

<table>
<tr>
<td width="50%" valign="top">
<img src="docs/images/card-sessions.jpg" alt="A chart comparing power use across the last five times on battery">
<h4>Sessions</h4>
What each stretch on battery cost, how it compares with your usual, and which apps were busiest.
</td>
<td width="50%" valign="top">
<img src="docs/images/card-sleep.jpg" alt="A chart of battery lost in each sleep, with one night far above normal">
<h4>Sleep</h4>
How much each night cost, and what probably kept waking your Mac.
</td>
</tr>
</table>

### Everything from the menu bar

<img src="docs/images/panel.jpg" alt="The menu bar panel in light and dark: the dial, power, temperature and health, quick actions, and switches for Drift, Heat pause and Ready by">

Click the ring in the menu bar, or press <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>E</kbd>. The dial, your figures, quick actions and every charging mode are right there, in light or dark.

**Also inside:** a charger check that warns you when your charger can't keep up, alerts with your own levels and sound, `embercharge://` links for Shortcuts, a menu bar that shows what you choose, an optional check for new versions, and a quick look at memory, storage and your last restart.

<br>

## Read the dial

The last 24 hours as a clock, with midnight at the top. The further out the line, the fuller the battery. Point anywhere on it to see the level at that time. Faint parts are times the Mac was asleep or the app was closed.

<img src="docs/images/dial.png" alt="The dial with labels. Amber line: on the charger. White line: on battery. Faint part: asleep, or app closed. White dot: now. Dotted circle: your charge limit. Amber mark: ready by this time.">

In the menu bar, the ring is your battery level and the middle is what charging is doing:

<img src="docs/images/menu-bar.png" alt="Empty ring: on battery. Bolt: charging. Dot: plugged in, not charging. Two bars: paused, too warm.">

You choose what shows next to it in **Settings > General**:

<img src="docs/images/menu-bar-styles.png" width="420" alt="Menu bar styles: ring and percent, ring only, percent only, ring and time left">

<br>

## Install

**1.** Download the **Embercharge .dmg** from the [latest release](https://github.com/cha-afk/Embercharge/releases/latest), open it and drag Embercharge into Applications.

**2.** Open Embercharge from Applications. The first time, macOS says it can't check the app, because it isn't signed with a paid Apple developer account yet. Open **System Settings > Privacy & Security**, scroll down and click **Open Anyway**. You only do this once.

**3.** Click the ring in the menu bar, then **Set up charge limit…**. macOS asks for your password once, to install [a small helper](docs/how-it-works.md#the-helper).

Embercharge opens at login from then on. You can turn that off in **Settings > General**.

<details>
<summary><b>Install with Homebrew</b></summary>
<br>

```bash
brew install --cask cha-afk/tap/embercharge
```

Then follow steps 2 and 3 above. Update with `brew upgrade --cask embercharge`. `brew uninstall --zap embercharge` removes it along with its helper and puts the limit back to 100%.

</details>

<details>
<summary><b>Build it yourself instead</b></summary>
<br>

If you'd rather not run a downloaded app, build it from the source on your own Mac. It takes about two minutes and needs Apple's Command Line Tools, not Xcode.

```bash
xcode-select --install
git clone https://github.com/cha-afk/Embercharge.git
cd Embercharge
./build.sh install
```

`./dmg.sh` packs a built app into the same installer as the release.

</details>

<a id="will-it-work-on-my-mac"></a>
<details>
<summary><b>Will it work on my Mac?</b></summary>
<br>

| Your Mac | Readings and charts | Charge limit, Ready by, temperature pauses |
|---|---|---|
| 15-inch MacBook Pro, 2019 | Works | Works |
| Other Intel MacBooks | Should work, untested | Should work, untested |
| Apple silicon | Should work, untested | Use macOS's own limit instead |

Apple silicon Macs don't have the battery control these three features use. On macOS 26.4 or later they have a built-in limit in **System Settings > Battery**, and Embercharge points you there. The app itself runs natively on both chip types.

</details>

<details>
<summary><b>Update</b></summary>
<br>

Turn on **Check for updates once a day** in **Settings > General** and Embercharge tells you when a new version is out. Download the newest DMG from [Releases](https://github.com/cha-afk/Embercharge/releases/latest), quit Embercharge, and drag the new one into Applications, replacing the old one. With Homebrew, run `brew upgrade --cask embercharge`. If you built it yourself:

```bash
git pull && ./build.sh install
```

Your settings and history are kept either way.

</details>

<details>
<summary><b>Remove</b></summary>
<br>

1. In **Settings**, next to **Charge limit helper**, click **Remove…**. Do this first: it puts the limit back to 100%, and a limit left behind stays in your Mac.
2. Quit Embercharge and delete it from Applications.
3. To delete your history too, remove the `Embercharge` folder in `~/Library/Application Support`.

</details>

<br>

## Your data stays yours

Embercharge doesn't go online, unless you turn on **Check for updates once a day** in Settings. Then it asks GitHub for the newest version number once a day and sends nothing about you or your Mac. Your history is a few small files on your Mac, and the battery report leaves out your name and serial number. The helper that sets the limit accepts one thing only: a number from 50 to 100. [See exactly how it works](docs/how-it-works.md), or read the [security note](SECURITY.md).

## License

[MIT](LICENSE)
