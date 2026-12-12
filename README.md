# Wirehelm

Wirehelm combines SSH and remote device tools with optional customization for rooted Pixel phones. Earlier builds used the name Node Cockpit.

## Find your way around

Use the bottom bar to switch between **Home**, **Devices**, and **Peripherals**. Open **Devices** and choose a saved host. A saved device has **Tools** for remote access and files, **Controls** for power and device settings, and **Commands** for saved commands. On a Raspberry Pi, open **Network & Pi health** and select a PC to see wake and desktop actions above the diagnostics.

## Features

- SSH terminal, SFTP file transfers, saved commands, and remote desktop tools. For KDE keyboard access, Pi-assisted wake and display controls, see the [CachyOS desktop guide](docs/CACHYOS_DESKTOP.md).
- [Infrastructure](docs/INFRASTRUCTURE.md) shows Linux system health, recorder history, processes and services. Pi workflows can wake a PC, connect, sign in and open its desktop.
- [Workflows](docs/INFRASTRUCTURE.md#workflows) runs saved Linux diagnostics manually, on a schedule, or in response to flight recorder events.
- [Firefox tabs](docs/FIREFOX_PRIVATE_TABS.md) manages encrypted backups of regular and private windows. Private window lists show tab counts only.
- **Peripherals** reads and writes Redmi Buds 6 Active gestures with verification.
- [Remote downloads](docs/REMOTE_DOWNLOADS.md) save URLs on a connected computer with persistent progress, pause/resume, and optional SHA-256 verification.
- [Rooted OTA preparation](docs/OTA_PREPARATION.md) patches each full OTA with KernelSU and signs/verifies a new ZIP on the PC or Pixel using existing keys, then prepares a verified Custota bundle.
- An embedded Tailscale client and an authenticated, temporary [Remote ADB relay](docs/REMOTE_ADB.md).
- Optional Pixel customization, including a network speed indicator, a glass edge launcher with app-specific shortcuts, a camera notification ring, and Notification Undo.
- A [root file explorer](docs/ROOT_FILE_EXPLORER.md) with read-only browsing by default and time-limited, folder-specific writes.
- An [app manager](docs/APP_NETWORK.md) with live per-app network blocking on supported rooted Pixels.
- An opt-in [clipboard shelf](docs/CLIPBOARD_SHELF.md) for copied text/images, searchable history, pins and per-app exclusions.
- [Battery usage](docs/BATTERY_USAGE.md) records unplugged-session history and reported customization activity.
- **What changed?** compares Android builds, launchable app versions, root module state, and the reported SystemUI hook against a private on-device baseline. Module inventory is optional and requires root.

SSH and SFTP work without root. Pixel customization depends on the supported SystemUI build and its module framework. The glass integration styles Wirehelm's edge panel and handle. Android owns notification, Quick Settings, brightness, and volume rendering.

## Build and development

Start with [Build and deployment](docs/BUILD_AND_DEPLOY.md) for the Android toolchain and fresh-checkout steps. See the [code map](docs/CODE_MAP.md), [behavior guide](docs/BEHAVIOR_GUIDE.md), and [debugging guide](docs/DEBUGGING.md) for implementation details. The [handoff](docs/CODEX_HANDOFF.md) records the last verified device build separately from the current source.

## Project layout

- `lib/`: Flutter UI, device/session models, SSH tools and transport adapters.
- `android/app/`: Android platform bridges and app-owned services.
- `android/customization/`: app-side configuration/recovery and injected SystemUI rendering.
- `native/tsnet/`: embedded Tailscale transport and temporary ADB relay.
- `android/termux-terminal/`: terminal component; see its upstream/license notes.
- `third_party/dartssh2/`: SSH dependency fork; see NODE_COCKPIT_PATCH.md before changing it.
- `scripts/`: backend packaging, native binding builds and APK verification/publication.

## Reusable Liquid Glass engine

The [Liquid Glass engine](android/liquid-glass-engine/README.md) supplies the edge panel's materials. [Glass Lab](glass-lab/README.md) builds the engine and a standalone Android demo.

## Third-party components

See the vendored notices for the [Termux terminal](android/termux-terminal/UPSTREAM.md), [dartssh2](third_party/dartssh2/LICENSE), and [Liquid Glass optics](android/liquid-glass-engine/src/main/assets/licenses/liquid-glass-views.txt).
