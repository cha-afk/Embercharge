# Security

Embercharge changes one setting in your Mac's battery controller, and needs root for that. This note says exactly what runs with which rights, so you can judge it yourself.

## What runs as root

Only the helper: `helper.c` and `smc.c`, about 100 lines of C.

- **When it runs:** launchd starts it when the limit file changes and every 2 minutes. It applies the level, then exits.
- **What it reads:** one file, `/Library/Application Support/Embercharge/limit`.
- **What it accepts:** a whole number from 50 to 100. Anything else is ignored. It refuses links and anything that isn't a regular file.
- **What it changes:** one battery controller key, `BCLM`, the maximum charge level. It reads it back to check.
- **Removing it** sets the level back to 100 before any file is deleted.

The app itself runs as you, with no special rights. It makes no network connections, unless you turn on **Check for updates once a day**. Then, once a day, it sends one request to `api.github.com` for the latest release of Embercharge, with no cookies and nothing about you or your Mac. GitHub sees your IP address, as with any website. It only shows a link to GitHub's release page and never downloads or installs anything by itself.

## What a program on your Mac could do

You own the limit file, so the app can change it without a password. That also means **any program running as you can change your charge limit**, within 50 to 100%.

The same goes for the `embercharge://` links: any app, or a web page you allow to open Embercharge, can use them to change the limit, charge to 100% or start a calibration. They can't do anything else, and the level stays within 50 to 100%.

It cannot do anything else through the helper: no other values, files or commands. The worst case is a battery that stops charging at 50%, or charges to 100%. If a harmful program runs as you, it can already do far more than that.

Two other battery apps had serious bugs in 2025 (CVE-2025-1078 in AlDente and CVE-2025-9815 in batteryKid) because their root helpers accepted commands from any app. Embercharge's helper takes no commands, only the one number.

## What's planned

- Move the helper to Apple's `SMAppService` and only accept requests from Embercharge's own signature. This needs a Developer ID.
- Signed and notarized releases.

## Reporting a problem

Please report security problems privately through **Security > Report a vulnerability** on this repository's GitHub page, not in a public issue.
