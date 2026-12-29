# Corner

A desktop shell for niri in Zig, drawn by hand without a toolkit: bar, panels, notifications, tray, wallpaper, volume and brightness popup, power menu and lock screen.

## Run

```bash
PATH=$HOME/.zvm/0.17.0:$PATH zig build run -Doptimize=ReleaseFast
```

Debug builds draw about 10x slower. `extras/corner.service` starts it at login.

| Command | Does |
|---|---|
| `corner open PANEL` | opens or closes `calendar`, `music`, `quick`, `wifi`, `bluetooth`, `sound`, `battery`, `notes`, `system`, `tray` or `pinned` |
| `corner wallpaper FILE [OUTPUT]` | changes the wallpaper and remembers it |
| `corner lock` | locks |
| `corner sleep` | locks, then suspends |
| `zig build test` | runs the unit tests |

For the blurred wallpaper in niri's overview, add `layer-rule { match namespace="^corner-backdrop"; place-within-backdrop true; }` to its config.

## Settings

```bash
mkdir -p ~/.config/corner && cp src/platform/config.zon ~/.config/corner/
```

Theme, colours, font, icons and the bar's pieces. The file explains itself and applies when saved.

## Code

```text
src/
├── main.zig    picks what to run
├── platform/   Wayland, the bus, the event loop, programs, settings
├── draw/       shapes, text, icons, colours, movement, surfaces
├── services/   what goes on in the system; keeps state, never draws
├── ui/         buttons, sliders, rows; knows nothing of what they show
├── shell/      bar, popups, power menu, wallpaper, messages/, panels/
└── lock/       the lock screen, a process of its own
```

`build.zig` lists which folder may use which; anything else doesn't compile.

| To add | Touch |
|---|---|
| a panel | a file in `shell/panels/`, its name in `shell/panels.zig` |
| a piece of the bar | its name in `platform/config.zig`, its width and drawing in `shell/bar.zig` |
| a service | a file in `services/`, its name in `services/root.zig`, its `start` and `changed` in `shell/root.zig` |

`-Dtest-pam=DIR` makes a build that anyone can unlock, for testing the lock in a nested niri. Never install it.

## Needs

- **Build:** zig 0.17, wayland, wayland-scanner, freetype2, libxkbcommon, libsystemd, libpulse, pam
- **Run:** networkmanager, bluez-utils, upower, brightnessctl, pipewire, wireplumber, wlsunset, ffmpeg, librsvg, fontconfig, iproute2, iputils, qrencode, `noto-fonts`
- **Lock clock:** SF Pro Display in `/usr/share/fonts/apple-fonts`

Geist (OFL) is built in. The earbud commands were learned from omarchy-nothing-ear, omarchy-nothing-control and omarchy-headphones (all MIT).
