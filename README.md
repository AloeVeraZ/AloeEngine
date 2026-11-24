# Aloe Engine

![The eye](art/preview.png)

I wanted something like Wallpaper Engine on my Mac, just to run one live wallpaper I made: the eye from my site, [aloeveraz.github.io](https://aloeveraz.github.io). So I built a small one. It's a native Mac app (Swift and Metal), not a web page, and it stays light: about 8% CPU and 8% GPU at most, and it drops its quality, not its frame rate, when other apps need the Mac.

**The eye** sleeps as a thin line of light. Click the desktop and it wakes, builds itself out of characters, and looks around. Click it and it glances at you. Double-click it and it follows your cursor until you switch to another app. Leave it alone and it falls back asleep.

## Install

**Easiest:** paste this into Terminal. It downloads the latest version, puts it in Applications and opens it, with no security warning:

```bash
curl -fsSL https://raw.githubusercontent.com/AloeVeraZ/AloeEngine/main/install.sh | bash
```

**Or download it:**

1. Download the `.dmg` from [Releases](../../releases/latest) and open it.
2. Drag **Aloe Engine** onto the **Applications** arrow.
3. Open Aloe Engine from Applications.

The app isn't notarized by Apple, so the first time you open a downloaded copy macOS says it can't verify it. The install window walks you through it: click **Done**, double-click **Open Security Settings** in that window, scroll down and click **Open Anyway**, then open Aloe Engine again. You only do this once.

If you open it straight from the disk image, it offers to move itself to Applications.

Needs macOS 14 or later. Runs on Apple Silicon and Intel.

## How it works

- Opening **Aloe Engine** shows the library. Double-click a wallpaper (or click **Apply**) to put it on your desktop.
- The wallpaper is just your wallpaper: it runs on its own, behind everything, and starts at login. Quit or close the library and it stays, animated, with nothing in your menu bar or Dock. If it ever crashes, macOS starts it again.
- It only draws the parts of the desktop you can see. When windows cover all of it, or the Mac is locked, it stops.
- **Settings** has the battery rule, the effects level and Open at login.

## Add your own

Drag a **GIF** onto the library window, or click **Add your own**. It's copied in and plays as an animated wallpaper. Double-click it to use it.

It also takes looping videos and Metal shaders you write yourself. [WALLPAPERS.md](WALLPAPERS.md) explains how.

## Uninstall

Run this in Terminal to stop the wallpaper and remove it from login, then move Aloe Engine to the Trash:

```bash
"/Applications/Aloe Engine.app/Contents/MacOS/AloeEngine" --no-login
```

Your added wallpapers are in `~/Library/Application Support/Aloe Engine`.

## Build from source

```bash
./build.sh            # build and install to ~/Applications
./build.sh release    # build dist/AloeEngine-<version>-macOS.dmg
```

Only needs the Xcode command line tools.
