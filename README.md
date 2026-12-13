# PulseBar

A personal macOS monitor with three separate menu bar widgets. Command-drag each widget into place or click it for details.

| Widget | Menu bar refresh | What opens on click |
| --- | --- | --- |
| CPU graph | Overall CPU usage every 5 seconds | Overall usage and the top 10 apps or process groups by CPU |
| Memory gauge | Memory usage every 5 seconds | Used and total memory, current memory pressure, and the top 10 apps or process groups by resident memory |
| Temperature and network | CPU die temperature every 10 seconds, upload and download rates every 5 seconds | Exact temperature, transfer rates, and counted interfaces. Each section heading shows the time of its last successful reading. |

Menu bar readings update even with all menus closed. Only the open top-10 list refreshes, at most once every 10 seconds across both widgets. Reopening either list shows its cached ranking, with the last sample time in the heading. You can quit PulseBar from any widget.

Choose **Open Performance…** in any widget or reopen the running app from Finder to see the last two minutes. Hover over a chart to inspect all four metrics at the same time. As new readings arrive, the guide follows the sample nearest the pointer. Use the left and right arrow keys to select a timestamp and keep it selected until it leaves the chart. Press **Esc** to return to live readings or **Command-W** to close the window.

Temperature shows its actual measurement time. The Memory chart shades the area nearest each warning (▲) or critical (◆) pressure reading. VoiceOver users can interact with each chart to read its peak, time range, and individual samples. The temperature range covers only the times PulseBar checked the sensor.

History accumulates in RAM while Performance is closed, starts fresh after wake, and shows gaps for unavailable readings. The window draws while visible using the widgets’ existing samples. Login launch remains quiet.

## Supported Macs

PulseBar targets Apple M-series Macs (arm64). The app declares macOS 11.0 as its minimum deployment target. Runtime testing so far covers macOS 27.2.1.

| Hardware | CPU, memory, and network | CPU die max |
| --- | --- | --- |
| M4 Max (Mac16,5) | Verified on macOS 27.2.1 | Verified on the same Mac |
| Other M-series Macs, including Pro, Max, and Ultra variants | Expected to work with the same macOS counters. Hardware testing is pending. | Model-dependent. Requires a readable `TCMz` sensor. |
| Intel Macs | Outside the current support range | Outside the current support range |

If the temperature sensor is unavailable, the menu bar shows `—°C`. CPU, memory, and network continue updating.

## Build and run

Building requires the macOS Command Line Tools and Rust 1.88 or newer with Cargo. PulseBar has no third-party package dependencies. Run these commands from the repository folder.

```sh
./build-app.sh
open dist/PulseBar.app
```

The script builds offline, signs the app locally, and writes it to `dist/PulseBar.app`. Quit the running copy before rebuilding. To see the same readings in Terminal, run the following command and press Control-C to stop.

```sh
./dist/PulseBar.app/Contents/MacOS/pulsebar --watch
```

For a single reading, use `--sample`. CPU usage and network rates need two observations, so the first reading takes five seconds.

## Build a DMG

Run this command from the repository folder on an Apple Silicon Mac with the build tools above.

```sh
./build-dmg.sh
```

The script builds the Apple Silicon executable from the current source, packages it in a separate, locally signed app bundle, and includes the MIT license. You can leave PulseBar running while you package it. The script verifies the compressed image before replacing the previous DMG for the same version and architecture. For version 0.1.3, the output is `dist/PulseBar-0.1.3-arm64.dmg`.

To install on another M-series Mac, open the DMG, drag **PulseBar** onto **Applications**, eject the image, and open PulseBar from Applications. Only the build Mac needs Rust or Xcode Command Line Tools. This local test build is ad-hoc signed and unnotarized. If macOS blocks the first launch of your trusted copy, follow [Apple’s instructions for opening an app from an unidentified developer](https://support.apple.com/en-us/102445).

## What the numbers mean

- **CPU** is the share of CPU time spent on work across all cores. Each bar represents one sample, with the newest on the right. A full graph covers about two minutes.
- **CPU die max** shows the current maximum CPU die temperature reported by the `TCMz` sensor. It refreshes every ten seconds. The menu bar rounds to whole °C, and the menu gives one decimal place. A missing sensor or failed read shows a dash.
- **Memory** estimates physical memory in use from anonymous pages minus purgeable pages, plus wired pages and the physical space occupied by compressed memory. The menu shows used and total GiB. The gauge shows their ratio and displays a dash if the reading fails.
- **Memory pressure** updates every five seconds in the Memory menu and its tooltip. At 80% usage, **Normal** means macOS is handling the current workload. **Warning** means memory is getting tight, and **Critical** means the system is under severe memory pressure. If macOS cannot provide a recognized level, PulseBar shows **Unavailable**.
- **Grouped rankings** add up your account’s processes before choosing the top ten. Helpers inside the same app bundle and child processes with an identifiable app parent contribute to the app’s total. Other processes with the same reported executable name share a row. Open a group’s submenu to see each member’s name, PID, and usage, highest first. The list stays in place while you inspect it and shows the latest sample when you leave the submenu.
- **Process CPU** uses 100% for one fully busy core. The first ranking needs two comparable readings, usually about 10 seconds apart. The heading estimates the wait. A recent Memory scan can supply the first reading, so switching widgets keeps the same schedule. Each group includes processes measured in both samples, so a newly launched helper can appear in Memory one interval before it appears in CPU. If two samples have no comparable process readings, the menu keeps the last ranking and its timestamp while it measures a fresh interval. It reports “No measurable CPU activity” when comparable processes used zero CPU time.
- **Process memory** sums resident sizes and shows each group’s share of physical RAM. Shared pages can count toward multiple members, so a group total can include the same memory more than once.
- **Upload and download** measure changes in the Mac's local 64-bit byte counters on enabled Ethernet-family `en*` interfaces, including Wi-Fi. Rates use decimal KB/s and MB/s. Loopback and VPN tunnel interfaces are excluded to avoid counting the same transfer twice. A dash means the value is unavailable or the first sample is still warming up.

PulseBar keeps its short history and cached rankings in memory until it quits. It runs as a regular user with App Sandbox enabled and both network permissions off. Its hardware exception permits opening `AppleSMCClient`. The temperature reader only queries the type and value of `TCMz`. There are no ads, analytics, update checks, or background helpers.

## Development

Start with `cpu_fraction` in [src/metrics.rs](src/metrics.rs). It converts two sets of CPU counters into the fraction of time the Mac was busy. The same file calculates memory usage and per-interface byte rates. A small C layer reads the Darwin counters, and [native/menu.m](native/menu.m) draws the native AppKit item. Both the terminal and the menu bar use the Rust sampler.

With Cargo on your PATH, run the sampler tests with `cargo test --offline --locked`.

Run the following commands in a logged-in Mac session to test the Performance charts, keyboard and pointer interaction, accessibility, memory gauge and menu scheduling.

```sh
mkdir -p target
xcrun clang -fobjc-arc -I native tests/performance.m native/performance.m -framework AppKit -o target/performance-test
./target/performance-test
xcrun clang -fobjc-arc -I native tests/menu.m native/performance.m -framework AppKit -o target/menu-test
./target/menu-test
```

## License

PulseBar is distributed under the [MIT License](LICENSE).
