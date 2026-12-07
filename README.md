# PulseBar

A personal macOS menu bar monitor for CPU usage, CPU die temperature, memory, and network activity. Click the menu bar item for exact values and the names of the network interfaces being counted. Quit from the same menu.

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

For a single reading, use `--sample`. CPU usage and network rates need two observations, so the first reading takes two seconds.

## What the numbers mean

- **CPU** is the share of CPU time spent on work across all cores. Each bar represents one sample, with the newest on the right. A full graph covers about 48 seconds.
- **CPU die max** shows the current maximum CPU die temperature reported by the `TCMz` sensor. It refreshes every five seconds. The menu bar rounds to whole °C, and the menu gives one decimal place. A missing sensor or failed read shows a dash.
- **Memory** estimates physical memory in use from anonymous pages minus purgeable pages, plus wired pages and the physical space occupied by compressed memory. The menu shows used and total GiB. The gauge shows their ratio.
- **Upload and download** measure changes in the Mac's local 64-bit byte counters on enabled Ethernet-family `en*` interfaces, including Wi-Fi. Rates use decimal KB/s and MB/s. Loopback and VPN tunnel interfaces are excluded to avoid counting the same transfer twice. A dash means the value is unavailable or the first sample is still warming up.

CPU usage, memory, and network activity refresh every two seconds. PulseBar keeps its short history in memory. It runs as a regular user with App Sandbox enabled and both network permissions off. Its hardware exception permits opening `AppleSMCClient`. The temperature reader only queries the type and value of `TCMz`. There are no ads, analytics, update checks, or background helpers.

## Development

Start with `cpu_fraction` in [src/metrics.rs](src/metrics.rs). It converts two sets of CPU counters into the fraction of time the Mac was busy. The same file calculates memory usage and per-interface byte rates. A small C layer reads the Darwin counters, and [native/menu.m](native/menu.m) draws the native AppKit item. Both the terminal and the menu bar use the Rust sampler.

With Cargo on your PATH, run the sampler tests with `cargo test --offline --locked`.

## License

PulseBar is distributed under the [MIT License](LICENSE).
