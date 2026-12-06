# fanny

A native macOS Control Center for real-time fan speed control and thermal monitoring on **Apple Silicon (M1–M4)** and **Intel** Macs.

[https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple]
[https://img.shields.io/badge/Swift-5.9-F05138?style=flat-square&logo=swift&logoColor=white]
[https://img.shields.io/badge/Architecture-Apple%20Silicon%20%26%20Intel-blue?style=flat-square]
[https://img.shields.io/badge/Driver-IOKit%20AppleSMC-34C759?style=flat-square]

---

## Overview

**Fanny** gives you full control over your Mac's cooling system from a modern frosted-glass Control Center window and a compact menu bar popover. Whether you want to tame overheating under heavy workloads on a MacBook Pro or quiet noisy fans after an iMac drive replacement, Fanny talks directly to `AppleSMC` via `IOKit` with zero third-party dependencies.

## Features

- **Modern Control Center UI & Menu Bar Popover**: Frosted-glass macOS Control Center window with live circular RPM gauges, plus a `MenuBarExtra` popover showing live fan RPM and CPU temperature right in your menu bar.
- **Per-Fan Custom RPM Control**: Set an exact constant RPM for each fan individually using the inline slider, `-100` / `+100` steppers, or numeric RPM input.
- **Sensor-Based Dynamic Fan Curves**: Link any fan to a specific temperature sensor (CPU, GPU, Battery, or Drive Bay/SSD) with configurable start-ramp and maximum temperatures.
- **Built-in & Custom Presets**: Switch instantly between **Automatic**, **Silent (Min RPM)**, **Balanced**, and **Full Blast**, or save and manage your own custom presets.
- **Full Thermal Sensor Suite**: Real-time monitoring of all CPU Efficiency/Performance cores, GPU clusters, Battery, Power Manager, Trackpad, Ambient, and SSD/HDD temperatures in `°C` or `°F` with search filtering.
- **Apple Silicon M3/M4 Unlock Support**: Automatically handles the `Ftst` thermal-manager unlock sequence on M3/M4 Macs (`thermalmonitord` yield) and periodically re-asserts manual targets.
- **Autostart with System**: Optional **Launch at Login** toggle in Preferences (`~/Library/LaunchAgents/com.fanny.controlcenter.plist`).
- **Safe Auto-Restore on Exit**: Automatically returns all fans to macOS **Automatic** control whenever you quit the app.

## How It Works

1. **Direct `AppleSMC` IOKit Communication**: Both `Fanny` and `fanny-smc` use an exact 80-byte C-layout buffer for `IOConnectCallStructMethod` (`handleYPCEvent`) to read and write `FNum`, `F*Ac`, `F*Mn`, `F*Mx`, `F*Tg`, `F*Md`/`F*md`, `FS! `, `Ftst`, and thermal sensor keys (`flt `, `fpe2`, `sp78`).
2. **Privileged `fanny-smc` Helper**: Writing fan speeds on macOS requires root privileges. Clicking **Enable Full Control** inside the app installs the lightweight `fanny-smc` binary to `~/Library/Application Support/Fanny/fanny-smc` with `setuid` root permissions via a single admin prompt—keeping the SwiftUI app running cleanly in your normal user session.

## Requirements

- macOS 14.0 (Sonoma) or later
- Swift 5.9+ / Xcode Command Line Tools

## Quick Start

```bash
git clone [https://github.com/goat095/fanny.git](https://github.com/goat095/fanny.git)
cd fanny
swift build
swift run Fanny
