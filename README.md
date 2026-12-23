# Weekly Reset

A native macOS menu bar app for seeing how much weekly and 5-hour quota remains across **Codex** and **Antigravity**, when your next reset happens, and whether a banked Codex reset is about to expire.

![Weekly Reset website showing the app preview and download button](website/assets/weekly-reset-website.png)

With a single source active, the menu bar shows your remaining weekly capacity as a nine-cell grid, a percentage, or both. With both Antigravity and Codex active, it shows a compact two-row grid and a flat two-row overview popover—click either row (or press `⌘1` / `⌘2`) to open its full weekly and 5-hour detail view, including banked Codex reset deadlines and credit usage.

In Settings, choose which sources to track, reorder them, pick your menu bar style, and configure alerts for low, critical, exhausted, or restored weekly capacity, as well as new and expiring banked Codex resets.

The app reads your limits locally from the Codex app server and the Antigravity CLI (`agy usage --json`) and tells you when a read fails. It checks for signed Sparkle updates in the background, or on demand from Settings.

This is an independent utility. It is not affiliated with, endorsed by, or supported by OpenAI or Google.

## Download

[**Download Weekly Reset 0.2.0**](https://macintog.github.io/weekly-reset/downloads/WeeklyReset.zip)

Requires macOS 14 or later. The release app is Developer ID signed, Apple-notarized, and stapled. See the [0.2.0 release notes](https://github.com/macintog/weekly-reset/releases/tag/v0.2.0).

## What’s New

- **0.2.0:** Codex Weekly Reset is now Weekly Reset. Track Antigravity weekly and 5-hour limits on their own or alongside Codex in the menu bar and popover.

## Run

```bash
./script/build_and_run.sh
```

Useful modes:

```bash
./script/build_and_run.sh --build
./script/build_and_run.sh --build-release
./script/build_and_run.sh --verify
./script/build_and_run.sh --logs
./script/build_and_run.sh --telemetry
./script/build_and_run.sh --developer-id
```

`--build` assembles an ad-hoc signed test app without launching it or stopping the running app. Every build includes a source fingerprint for exact-build promotion.

`--build-release` stages an optimized test app without launching it. It removes debug information and checks for local build paths before signing.

`--developer-id` stages the app without launching it and signs it with the configured Developer ID identity. Override with `WEEKLY_RESET_APPLE_TEAM_ID` or `WEEKLY_RESET_DEVELOPER_ID_APPLICATION_IDENTITY` when needed.

## Test

```bash
swift test
```

Fixture mode is available for deterministic UI checks:

```bash
WEEKLY_RESET_FIXTURE=/path/to/rate-limits.json ./script/build_and_run.sh --verify
```
