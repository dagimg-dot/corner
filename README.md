<div align="center">

<p>
<picture>
<source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg">
<img src="assets/logo-light.svg" height="60" alt="Corner">
</picture>
</p>

<p><img src="assets/screenshot.webp" alt="Four of Corner's panels below its bar: the calendar with Gregorian and Ethiopian dates, the quick panel with switches, volume and brightness, the music panel, and the activity panel" width="880"></p>

<p><strong>A small, fast desktop shell for niri.</strong><br>
Everything on screen is drawn in Zig, without Qt or GTK.</p>

</div>

## Features

| | |
|---|---|
| **Bar** | Time, music, workspaces, background apps and system icons, in the order you like. |
| **Quick panel** | Wi-Fi, Bluetooth, sound, battery, night light and more. Cards grow into their details. |
| **Wi-Fi** | Shows whether the router or the internet is slow, and shares your network as a QR code. |
| **Bluetooth** | Charge, noise control and low delay for Nothing and CMF earbuds. |
| **Sound** | Volume, mute and output for each app. |
| **Battery** | The last 24 hours, health, and a charge limit where the laptop allows it. |
| **Notifications** | Grouped by person and stacked by app. Never written to disk. |
| **Calendar** | Gregorian and Ethiopian, side by side. |
| **Activity** | Every core, memory, network, disk, fans and power. |
| **Lock screen** | A process of its own, so a crash leaves the screen locked. |
| **Login screen** | The lock screen, with sleep, restart and shut down. Follows your wallpaper. Optional. |
| **Looks** | Two themes, light and dark, your own colours, font and icons. |

It also draws the wallpaper, the volume and brightness popup, and the power menu.

## Install

It needs niri and Zig 0.17.

```sh
zig build install -Doptimize=ReleaseFast --prefix ~/.local
install -Dm644 extras/corner.service -t ~/.config/systemd/user/
systemctl --user enable --now corner
```

<details>
<summary>Packages it uses</summary>

- **To build:** wayland, wayland-scanner, freetype2, libxkbcommon, libsystemd, libpulse, pam
- **To run:** networkmanager, bluez-utils, upower, brightnessctl, pipewire, wireplumber, wlsunset, ffmpeg, librsvg, fontconfig, iproute2, iputils, qrencode, noto-fonts
- **Lock clock:** SF Pro Display in `/usr/share/fonts/apple-fonts`
- **Login screen:** greetd, only if you want it; the rest works without

</details>

<details>
<summary>Use it as the login screen</summary>

On Arch Linux and what's based on it. Install greetd, then run this and restart:

```sh
sudo ~/.local/bin/corner login setup
```

It takes the place of SDDM or whatever you have, which stays installed. After updating Corner, run it again: the login screen has its own copy.

To go back, or if the screen ever stays black (press Ctrl+Alt+F2 and log in there):

```sh
sudo /usr/local/lib/corner/corner login undo
```

</details>

## Use

| Command | Does |
|---|---|
| `corner open PANEL` | opens or closes `calendar`, `music`, `quick`, `wifi`, `bluetooth`, `sound`, `battery`, `notes`, `system`, `tray` or `pinned` |
| `corner music WHAT` | `play-pause`, `next`, `previous` or `stop`, for the player in the bar |
| `corner wallpaper FILE [OUTPUT]` | changes the wallpaper |
| `corner lock` | locks |
| `corner sleep` | locks, then suspends |

For settings, copy [`config.zon`](src/platform/config.zon) to `~/.config/corner/`. It explains itself and applies when saved.

For the blurred wallpaper in niri's overview, add this to niri's config:

```kdl
layer-rule { match namespace="^corner-backdrop"; place-within-backdrop true; }
```

## Development

```text
src/
├── platform/   Wayland, the bus, the event loop, settings
├── draw/       shapes, text, icons, colours, movement
├── services/   what goes on in the system; never draws
├── ui/         buttons, sliders, rows, cards
├── shell/      bar, panels, messages, popups, wallpaper
├── lock/       the lock screen and the login screen
└── setup/      what makes Corner the login screen
```

`build.zig` lists which folder may use which; anything else doesn't compile. `zig build test` runs the tests.

## Credits

[Geist](https://github.com/vercel/geist-font) (OFL) is built in. The earbud commands were learned from omarchy-nothing-ear, omarchy-nothing-control and omarchy-headphones (all MIT). The wallpaper in the screenshot is by Sebastian Svenson on Unsplash.

## License

[MIT](LICENSE), for Corner's own code. Geist is under the [SIL Open Font License](src/draw/geist-license.txt), and each file in `protocols/` carries its own.
