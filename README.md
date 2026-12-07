# Icicle

A macOS menu bar manager with Windows 11-style window snapping and a customizable lock screen. Inspired by [Ice](https://github.com/jordanbaird/Ice). The lock screen was a separate app, Glass Lock, and is now built in.

## Features

- **Hide menu bar icons** — pick Visible, Hidden or Always Hidden for each icon in Settings → Menu Bar Layout (or ⌘-drag them past the divider line shown while you edit), then click ❄ to hide or show them. One switch, **Hide all non-Apple icons**, moves every app's icon into the hidden section at once. Works with the macOS 27 menu bar, where hidden icons go into the system's overflow.
- **Always-hidden section** — a second divider for icons you almost never need (⌥-click ❄ to reveal).
- **Show on click or hover** over empty menu bar space, with automatic rehiding.
- **Snap Layouts** — drag a window into the menu bar to pick from 8 layouts; drag to edges or corners for halves and quarters.
- **Hot corners** — give each corner of the screen its own action: open the lock screen, lock the Mac, show or hide menu bar icons, clipboard history, Mission Control, application windows, show desktop, screen saver, display sleep, or open any app. Optionally only while holding a key, with an adjustable wait.
- **Clipboard history** — ⌘⇧V opens your last 50 copies (text and images); search, pick, and it pastes. Kept in memory only.
- **Window switcher** — hold ⌥ and tap Tab to pick any window, minimized ones included (off by default).
- **Saved workspaces** — save every app's window positions under a name; restore from the ❄ menu or ⌃⌥1–9 (off by default).
- **Menu bar tint** — a solid colour, a gradient, or colours picked from your wallpaper, with separate light and dark mode colours (off by default).
- **Menu bar shape** — keep it full width, float it as a rounded pill, or split it into two pills (app menus and status icons) that resize as you switch apps; frosted glass when there's no tint. Optional border and shadow.
- **Hide the notch** — a black menu bar on notched displays so the notch disappears (off by default).
- **Rounded screen corners** — soft corners on every display, over everything (off by default).
- **Dim background windows** — fades everything except the window you're using (off by default).
- **Focus border** — an optional coloured outline around the window you're working in.
- **Focus timer** — Pomodoro-style sessions with short and long breaks, started from the ❄ menu or ⌃⌥⌘F. The countdown sits beside ❄, other windows dim while you focus, and a chime marks each change (off by default).
- **Next meeting** — your next calendar event beside ❄ ("Bio in 12m", then the time left), a reminder before it starts, and one click to join Zoom, Meet, Teams or FaceTime calls (off by default).
- **Global hotkeys** — ⌃⌥⌘I toggles hidden icons; ⌃⌥← / ⌃⌥→ / ⌃⌥↩ snap the front window. Function keys work as shortcuts on their own.
- **Updates itself** — checks this repository's releases, then downloads, verifies and installs the new version.
- **Setup Assistant and status checklist** — every permission Icicle needs, each with one button and a live check mark.

### Lock screen (off by default)

Formerly the Glass Lock app. Turn it on in Settings → Lock Screen; if Glass Lock was installed, its designs, timers and shortcut are brought over automatically.

- **Clock and date** in the macOS lock screen style, plus battery level.
- **Now Playing** for Music and Spotify: artwork, play/pause, previous/next, seek and volume.
- **Timers and stopwatches** — start them from the ❄ menu; a running timer counts down beside the ❄ icon.
- **Claude Code** — whether a session is working, how long it has run, and today's sessions and tokens, read from `~/.claude/projects`. Nothing leaves your Mac.
- **Notifications** from your other apps (needs Full Disk Access), as a count, stack or list.
- **Widgets** — Weather, Calendar, Reminders, Batteries, World Clock, Sunrise, Moon and Claude Code.
- **Customize** it like an iPhone lock screen: clock font and colour, widgets, layout and wallpaper. Keep several designs and switch from the ❄ menu.
- **Open it over your desktop** with a hot corner or a shortcut, without locking.
- **On the real lock screen** — Icicle installs a screen saver (named Glass Lock) that macOS shows when your Mac locks or goes idle. ⌃⌥⌘L locks straight into it. Apple doesn't let apps replace the password screen itself; press any key to get the prompt.

## Download

Grab the latest **Icicle-vX.Y.Z.dmg** from [Releases](https://github.com/sternmanagement/icicle/releases/latest), open it and drag Icicle onto the Applications folder. It isn't notarized by Apple, so the first launch needs System Settings → Privacy & Security → **Open Anyway**.

## Build

Requires macOS 14+ and the Xcode command line tools.

```bash
./build.sh            # builds build/Icicle.app
./build.sh --install  # also copies it to /Applications
./make_dmg.sh         # packages build/Icicle.dmg (installs dmgbuild on first run)
```

macOS opens Mission Control when a window is dragged to the top of the screen, and its own tiling reacts to edge drags. Turn on **Settings → Window Snapping → Let Icicle handle window dragging** to switch both off (this restarts the Dock; turn it off again to restore them).

Window snapping, the icon list and hover-to-show need Accessibility access (Settings → Window Snapping → Grant Access). The lock screen asks for what its widgets use: Full Disk Access for notifications, Calendar, Reminders, Location, and control of Music or Spotify. `build.sh` signs with a local self-signed identity (kept in `~/Library/Application Support/Icicle Build`), so the permission survives rebuilds.

## Releasing

```bash
./release.sh          # bump the patch version, build, tag and publish a GitHub Release
./release.sh minor    # or major, or an exact version like 1.4.0
```
