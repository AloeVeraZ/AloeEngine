# Aloe Engine

A local-only macOS live wallpaper in the style of Wallpaper Engine, with one wallpaper, "Aloe Eye". It is a native Swift + Metal port of the High FX eye from the user's site aloeveraz.github.io (`~/Github/AloeVeraZ.github.io`: `ego.js` and parts of `portfolio.js`).

- Published at github.com/AloeVeraZ/AloeEngine (public, `main` only, pushed as the user, with no Claude co-author trailers). Releases follow the Torque pattern: "Aloe Engine V1 (v1.0.0)", tag `v1.0.0`, one asset `AloeEngine-<version>-macOS.dmg` from `./build.sh release` (universal, ad-hoc signed, not notarized: there is only a free Apple Development certificate). The DMG window is styled by Finder AppleScript (a Finder window flashes during a release build): light background from `art/MakeDMGArt.swift` with the drag arrow and a "can't verify" help panel, plus an `Open Security Settings` alias to Security.prefPane (a .webloc can't open System Settings). The volume icon is added after the AppleScript, which otherwise clears it. `install.sh` is the curl one-line installer (curl downloads aren't quarantined). The library clears its own bundle's quarantine on first open so the helper isn't blocked separately. The version is `version=` in build.sh.
- **Never change the site.** The app is self-contained and does not read the site at runtime. Read the site only as a reference when porting.

## Layout

Swift files compiled straight with `swiftc` (no Xcode project, no SwiftPM):

- `Shared.swift`: used by both apps. `IDs` (bundle IDs, DistributedNotification names), `Action` (keep / pause / stop=freeze), `Prefs` (the shared `io.github.aloeveraz.engine` defaults domain: running, selected, sleepSeconds, wakeOnClick, followPointer, performance = adaptive|full|lowest, onBattery), `Wallpaper` (reads `wallpaper.json` folders from the bundle's `Contents/Resources/Wallpapers` and the user's `~/Library/Application Support/Aloe Engine/Wallpapers`; kinds native|image|video|shader; `add()` copies a file or folder in, `newShader()` makes the starter).
- `AloeEngine.swift`: the **library** app (SwiftUI). `Installer` offers to move the app to /Applications when it is opened from anywhere else (the DMG, Downloads, App Translocation). Library grid, Settings tab (open at login, battery rule, effects mode), sidebar with a `LivePreview` (an `EyeView` at level 1 that re-rouses itself) and properties. It starts the helper and sets the login item. Closing the window quits it. `AloeEngine --login` re-registers the login item and exits (used by build.sh).
- `Helper.swift`: the **wallpaper helper**, `Aloe Engine Wallpaper.app` (AppKit + Metal only: no SwiftUI, no WebKit, `LSUIElement`, accessory policy, no Dock or menu bar icon). It always runs under the launch agent `io.github.aloeveraz.engine.agent` (`Contents/Library/LaunchAgents/`, `BundleProgram` = the helper's path, `RunAtLoad`, `KeepAlive` unless it exits 0), registered by the library with `SMAppService.agent` (`LoginItem` in AloeEngine.swift). Never start it any other way: macOS kills an embedded helper not started by launchd ("Launch Constraint Violation") once the library quits, and the old bundle-ID login item picked up stray copies of the app. The agent is re-registered whenever the build changes (`registeredBuild`), and the library retries if it hasn't started within 2 s. Open at login off (`loginOn`) makes the helper `exit(0)` at a login the library wasn't opened in (`openedInSession` vs the loginwindow pid). `AloeEngine --no-login` unregisters it entirely (uninstall).
  - `Load`: other apps' CPU (host_statistics) and GPU (IOAccelerator "Device Utilization %"), less 2× (CPU) / 2.5× (GPU) the wallpaper's own, because the window server composites its frames. Also thermal state and Low Power Mode.
  - `Governor`: picks one of the 5 `EyeQuality.levels`. All are 60 fps and differ only in scale and detail. It has an 8% ceiling on its own CPU and GPU, learns each level's cost per visible screen, drops after 2 s over the ceiling, and otherwise changes at most every 10 s. Battery caps it at 2, Low Power at 1, thermal serious at 1, critical at 0.
  - `WallWindow` / `Wall`: one borderless window per display at the desktop window level. It can never become key or main, is on all Spaces, stationary, ignores cycle, and ignores the mouse. Occlusion sets `offScreen`. Freezing waits 4 s.
  - `Helper`: workspace, lock and screen notifications; global mouse monitors (a click on the bare desktop goes to `press`, moves are throttled to 30/s and go to `pointer`). Visible-region detection runs on a background `probe` queue 4×/s: a 48×30 grid of what no layer-0, alpha>0.5 window covers, merged into rects. The menu bar and Dock count as see-through. `evaluate()` applies the rules, and `govern()` runs 1×/s.
- `Eye.swift`:
  - `Glyphs`: a CoreText character strip ranked by ink, 24 steps.
  - `Effects`: a CPU grid for the ripple and the swirl into the iris.
  - `EyeModel`: ego.js's behaviour.
  - `EyeGPU`: a shared device, queue and pipelines.
  - `EyeQuality`: the levels.
  - `EyeView`: a CAMetalLayer and a display link. It renders only `visibleRects` (scissored) and draws the whole frame twice a second, or when something newly comes into view. The light is drawn at ≤30/s. It also carries the pacing counters.
- `Surfaces.swift`: the `Surface` protocol the helper draws through (EyeView conforms), plus `ImageSurface` (a layer's contents), `VideoSurface` (muted `AVPlayerLooper`) and `ShaderSurface` (the user's `.metal` wrapped with a prelude and postlude, 60 fps, scissored to `visibleRects`, whole frames twice in a row so both drawables refresh). `Surfaces.make` picks one.
- `WALLPAPERS.md`: the user-facing guide to making wallpapers; build.sh copies it into Resources (Add ▸ How to Make a Wallpaper). `examples/purple-tide`: a sample shader wallpaper.
- The library's Add menu, drop target and `AloeEngine --add <paths>` add user wallpapers. The helper rebuilds its walls when `Wallpaper.current().signature` changes (checked on settings changes and every 1.5 s), which is how a saved shader reloads live.
- `EyeShaders.swift`: Metal source string (flow, eye, restCells, cells, glow, down, light, screen), translated line for line from the WebGL shaders (gl_FragCoord flip, `gmod`, `sstep`, `sq`).
- `art/`: `eye.mov` (recording, ~450 MB), `preview.png`, `icon-1024.png`, `MakeArt.swift` (makes preview and icon from a frame of the recording; only run if the icon is missing).

### Eye behaviour (EyeModel)
Asleep as a thin line that strains and slams → click rouses it (ripple, lids lift, 2 s) → built from the bones (5 s) → swirl into the iris (600 ms) → wakes (pop, frenzy of darts) → looks about, blinks. A single click on the open eye gives a small ripple, a shock and a glance at the click. A double click on the eye makes it follow the pointer until another app (anything but Finder) comes forward or the Mac locks; the sleep timer is held off while it follows and restarts when it stops. A sleep timer (`sleepSeconds`, default 20 s) starts at waking and is reset by clicks. It keeps running while the wallpaper is held still. If it ran out meanwhile, the eye shuts in front of you on return (`catchUp`).

## Build and install

```bash
./build.sh
```

- It kills the running helper (`pkill -f` by path), asks an open library to quit via AppleScript (without activating it), and rebuilds `~/Applications/Aloe Engine.app` from scratch. The helper goes in at `Contents/Library/LoginItems/Aloe Engine Wallpaper.app`. It writes `wallpaper.json`, the icns and the plists, then ad-hoc codesigns both.
- macOS ties the login item to the build's ad-hoc signature, so the script re-registers it (`AloeEngine --login`), waits 3 s, runs `launchctl kickstart -k gui/$UID/io.github.aloeveraz.engine.agent` (or falls back to `open -g`), and retries once if no PID shows.
- It never opens the library or brings anything to the front. Keep it that way.
- Under launchd the process is named `io.github.aloeveraz.engine.wallpaper` (its job label is `io.github.aloeveraz.engine.agent`), so `pgrep -x AloeEngineWallpaper` won't find it. Check with:

```bash
launchctl list | grep aloeveraz
```

## The user's rules (in priority order)

1. Whatever part of the wallpaper is visible must be fluid at 60 fps and never choppy. Only covered parts may update slowly.
2. Stay under about 8% CPU and 8% GPU. When other apps need the Mac, lower quality, not frame rate.
3. Never interfere with macOS: Cmd-Tab, focus, Spaces, other apps. Never steal focus, and never open the library on build.
4. Desktop only. No lock screen and no screen saver (both were removed). Pause or freeze only when nothing is visible, the Mac is locked, the user paused it, or the battery rule applies.
5. Starts at login. Closing the library quits it; the wallpaper keeps running in the background with nothing in the menu bar.
6. From the site's CLAUDE.md: every eye drawn in characters, purple only, no lettering in backdrops.

## Measuring

- **Live:** the library's status line (the helper answers `.ping` with `.state`) shows the level, % in view, the helper's own CPU % and GPU %, and late frames per second. To ask from a script, post `io.github.aloeveraz.engine.ping` and listen for `io.github.aloeveraz.engine.state` (`userInfo["state"]`).
- **Harness:** a scratch harness puts an `EyeView` in a window at desktop level −1, so the display link runs. It reads `gpuTotalMs`, `framesDrawn`, `lateFrames` (frames more than 1.5 frames late), `stepMsMax` / `stepMsTotal` / `steps` and `getrusage`. Build it with the same `swiftc` line as the helper, plus your harness file instead of `Helper.swift`. Keep harnesses in the scratchpad, not in this folder.
- **Baseline at handoff:** steady 60 fps, 0 late frames, about 6.5% CPU and 5.5% GPU with 60% of the wallpaper in view.
- After any change to drawing or the helper, re-measure and compare with the baseline. Check that the visible parts still run at 60 fps with no late frames.

## Working with the user

- They write casually and quickly. They want things done and verified, not explained at length; keep replies short.
- They care most about smoothness, low usage, and nothing breaking on their Mac.
- After changing code, run `./build.sh`, confirm the helper is running (`launchctl list`), and check the status numbers before reporting.
