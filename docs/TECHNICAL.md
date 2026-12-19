# Brim: technical notes

How Brim works and what its limits are. For what it does, see the [README](../README.md).

A native SwiftUI + AppKit menu-bar utility, built with Swift Package Manager. No web view, backend, account, database, or third-party dependencies. Local development uses the free Command Line Tools and a local signing identity; Xcode’s GUI and a paid developer account are unnecessary.

## Run

```sh
./dev.sh          # Build debug .app and open Settings
./build.sh        # Build and locally sign release .app
./build.sh debug  # Build debug .app without launching
./test.sh         # Run Swift Testing tests
./scripts/release.sh --check  # Check Developer ID and access to Apple’s notary service
./scripts/release.sh  # Sign, notarize and staple the app and its disk image
open dist/Brim.app
```

Building needs Swift 6.2 or later with the macOS 26 SDK (Xcode 26 or its Command Line Tools); the app runs on macOS 14 or later (developed for Apple Silicon and macOS 26+). Install the tools with `xcode-select --install` if Swift is unavailable. The installed SDK must be compatible with the installed Swift compiler. Caches are placed under `.build` so restricted workspaces do not need writes to the global module cache. Scripts use SwiftPM’s native build system and disable the nested package sandbox; this does not change macOS privacy permissions.

The app lives at `dist/Brim.app`. A persistent island icon in the top-right menu bar opens the island, Settings, the scale, Lock Mac, and Quit. This AppKit status item stays present independently of Settings windows. Hold Command and drag the icon to reposition it like other macOS menu-bar apps. Closing Settings leaves Brim running. Reopening the app opens Settings. VS Code build/test tasks are included.

For login items, first copy the release app to a stable location such as `/Applications`, launch that copy, then enable **Launch at login**. macOS may ask you to approve it under General → Login Items. Do not register a disposable build and then move it. Running the raw Swift executable is useful for debugging but is not the supported launch-at-login workflow.

## What is implemented

| Feature | Implementation | Limits |
| --- | --- | --- |
| Island | Actual transparent AppKit panel around the notched display, activity-only compact artwork/playback wings, opaque black expansion on hover/click, outside-click and fast pointer-leave collapse, temporary file shelf, power feedback, system Now Playing metadata and transport controls, Music/Spotify artwork fallbacks | Broader media support uses an undocumented MediaRemote compatibility bridge and can change with macOS. Apps must publish a Now Playing session; artwork and commands vary. Arbitrary system notifications have no public feed and are omitted. |
| Window Switcher | Individual Accessibility windows, app icons/titles, live ScreenCaptureKit snapshots, Command-Tab or Option-Tab, Shift/reverse, arrows, Escape, release-to-activate, minimized-window restore; a click in another app closes it | Opt-in and off initially. Accessibility is required; Screen Recording is optional for previews. Protected, minimized or ambiguous windows show their app's icon. Space switching follows macOS settings. |
| Trackpad Scale | Native built-in Force Touch sensor, tare, live/held grams and optional known-mass calibration | Experimental private macOS interface. Keep one fingertip in contact while placing an object beside it. Objects alone may not register. No fabricated weight is shown. |
| Lock Mac | Opt-in (General → Lock Mac in Menu). Locks at once from the menu bar, as Control–Command–Q does | Uses a private macOS function and is hidden if it's unavailable. macOS handles the password and Touch ID; Brim never sees them. |

Every feature can be disabled independently. Settings and calibration use UserDefaults. Light, dark and system appearances are supported. The active compact island stays black to blend with the hardware camera cutout. On a notched display the entire island body remains opaque black throughout expansion and collapse, so the physical cutout never shows through glass. Native Liquid Glass is reserved for controls. The surface is pure opaque sRGB black on every display, with no material tint or gray rim. The hidden hardware state contracts exactly to the camera footprint rather than fading a translucent rectangle over it.

### The island

The app prefers a notched display and calculates the camera cutout using `safeAreaInsets` and the auxiliary menu-bar regions. The island uses status-bar window level so its activity indicators remain visible against the menu bar. Its compact width reserves the physical camera area plus narrow activity wings. A fixed-size transparent panel mounts SwiftUI content on demand. SwiftUI animates the surface and its contents together. Empty activity wings and the inactive split canvas skip their drawing work. A settled hover can prepare the music or overview pane during the final 130 ms of the dwell. Leaving cancels that work. The panel itself never resizes. Pointer tracking lets input pass through outside the visible surface. The idle island adds no visible interface beyond the physical camera footprint and passes all mouse input through; it appears for actual playback or temporary feedback, or when explicitly opened from the menu bar. No idle battery badge, placeholder track, or disabled playback controls are shown. Like the iPhone, Now Playing steps aside while the app playing it is in front, and the bare notch opens the player on hover or click until you leave that app. A browser is one app to macOS, so this applies to all of its tabs. If a status icon or the front app's menu sits under the compact island, reaching for it makes the island step aside until the pointer leaves; menus are only known when Accessibility is already allowed, and Brim never asks for it just for this. On a display without a notch, opt into **Show on displays without a notch** in Island settings. The island follows display-layout changes and joins Spaces, including full-screen Spaces where macOS permits auxiliary windows.

Battery and sound output use power and Core Audio notifications. AudioDeviceObservation registers the selected properties off the main thread, delivers a baseline, and buffers at most one outstanding change. Removing a subscription cancels that task and unregisters its listener. The media helper also starts on a worker queue. The startup marker measures the app accepting input with these operations scheduled, and does not wait for a media snapshot or device discovery. Opening the island does not synchronously query hardware during its animation. There is no idle screenshot loop.

The controller delegates panel placement and visibility to `IslandWindowHost`, mouse tracking and menu clearance to `IslandPointer`, and activity state and observation to `IslandActivityLifecycle` and `NotchController+Activities`. The expanded surface and pointer hit area share the same fitted size. One ongoing transfer with no history uses a narrower pane. Queues get the full width. The list reserves room for the tabs and Clear button, leaving 114 points when both are present. Notices measure their text once on arrival and stay within the camera and expanded widths.

Each Downloads watch owns a `DownloadScanner` actor. It lists the folder on startup and on directory events. During a download, progress ticks inspect just the tracked partial files. A recent Safari package timestamp is enough to rule out a stall. Older packages also get their child timestamps checked because the payload can grow without changing the directory timestamp. A missing partial triggers reconciliation immediately. Concurrent events coalesce into one pending listing. Results from a stopped or replaced watch cannot publish. Transfer IDs survive progress and completion and are unique per run, even for repeated AirDrops. The island observes the ID lists independently from byte and percentage changes.

### Portable tests and benchmarks

On Linux with Swift 6.2 or newer, run `swift test` and `swift test -c release`. The Linux package builds only `Sources/Brim/Core` and the matching tests. These exercise the same Swift code the Mac app uses for island state, pointer geometry, window matching, media messages, calendar selection, shelf references and Downloads reconciliation. An echo process exercises concurrent media requests and restarts through real pipes without accessing a media session. Synthetic display frames include negative origins, detached bubbles and displays without a notch. Linux opens test directories read-only and has no macOS quarantine metadata. On a Mac, `./test.sh` includes the core tests in the full app suite.

Run `scripts/benchmark.sh` on either platform to compile with optimization and report the median of 21 samples after a warm-up. It uses synthetic helper messages, window ordering, search and preview workloads, calendar events and temporary files. Message framing and decoding through JSON are timed separately. Window search covers titles with both hyphens and em dashes. Shelf timings cover fresh drops, additions to a populated shelf, repeat drops and cached bookmark snapshots. They exclude creating macOS bookmarks. Safari progress reads use synthetic packages with both recent and old directory timestamps. Each workload checks the result. Compare revisions on the same host. The timings have no pass threshold and exclude macOS rendering, permissions, actual captures and battery use.

### Measuring performance on a Mac

Run `BRIM_PROFILE_TRANSFERS=1 ./test.sh` to compare directory and progress reads in a temporary directory with 2,000 other files and one active partial. The diagnostic reports median times for 21 warm runs of each path. The test checks equivalent results without a machine-specific time threshold.

For an idle baseline, build with `./build.sh release`, launch the app normally, close Settings and let startup settle. Run `python3 scripts/profile-brim.py --seconds 60`. Repeat during playback, with a large download and after repeatedly opening and closing the island. Compare the same hardware, OS, power source and preferences. CPU is expressed as a percentage of one core. Memory samples are in MiB. Use the median physical footprint for memory charged to Brim by macOS. A missing footprint is reported as null. The sampler reports Brim alone and with direct child processes, including its Now Playing helper. Short-lived helpers between samples can be missed, and summed resident memory includes shared pages. Its battery readings are whole-system percentages on battery power and null otherwise.

Use Instruments Time Profiler and Allocations for sustained changes. Check Energy Impact including helper processes in Activity Monitor. Compare longer battery sessions at fixed brightness and workload. A short hosted runner sample cannot establish MacBook battery life. Check trackpad intent, full-screen Spaces, external display removal and Reduce Motion on hardware before release.

Use `BRIM_TEST_MEDIA_HELPER=1 ./test.sh` to exercise the actual scripting helper, including concurrent reads, stop and restart, without sending playback commands.

For the optional artwork integration check, open Spotify on a track, allow the test process to read the player and run `BRIM_TEST_SPOTIFY_ART=1 ./test.sh`. This calls the existing Spotify adapter twice to verify decoding and cover reuse without changing playback. The first call can fetch the artwork over HTTPS.

**Now Playing** is on by default and uses the active macOS media session, so compatible browser audio/video, podcasts and other players can appear alongside Music and Spotify. It does not enumerate browser tabs, inspect page contents, inject JavaScript into websites or request browser Automation access. The Now Playing tab shows one session at a time, with the player menu below the track details. The sleep timer and AirPlay picker flank the playback controls. Automatic follows macOS, with iPhone's rules when two things play at once: a media app outranks a browser, the newest wins among equals, and pausing never swaps what's showing. Choosing an app in the player menu pins it, even when browser videos become active. Choose Automatic to unpin. The pin is saved locally and follows that app on relaunch. A closed or nonpublishing pinned app shows an unavailable state instead of switching to someone else. It reads only the session an app publishes to macOS. Apps that do not publish a session are unavailable.

Apple’s public Now Playing APIs publish an app’s own media; they do not expose this global feed to third-party utilities. Brim therefore isolates an **undocumented MediaRemote compatibility bridge** in a JavaScript for Automation script run by Apple's `/usr/bin/osascript`. A Swift monitor watches MediaRemote notifications and Core Audio device activity. It reads device running flags only, without tapping audio. While a session is playing, paused or pinned, one helper handles complete metadata, commands and seeks over stdin and stdout. It stays available during reads and commands, while a device is running, or if native monitoring is unavailable. After two seconds of confirmed inactivity, the helper exits. Playback events, device activity, wake, or opening the empty overview can trigger a fresh read. A running device alone never creates a media card. Every request has a four-second timeout and a hung helper is replaced. After ten minutes of uptime, the next real read is compared with a fresh one-shot read, at most once per ten minutes. If the helper repeats one state and two successful fresh reads agree on a different state, Brim replaces the helper and uses one-shot reads for 30 minutes. The replacement still announces changes. Rapid skips, a changing route or failed verification reads alone cannot trigger that fallback. A command whose reply is lost counts as failed and is never repeated, because the first attempt may have worked. It uses the runtime’s local Now Playing request and controller, without linking or shipping a private framework, impersonating another app, adding entitlements, or changing system files. Compatibility is not guaranteed after macOS updates. Music and Spotify can also be read through public AppleScript adapters, but only after you allow them (**Show Artwork** in the player, **Use Music & Spotify** if the bridge is unavailable, or Permissions → Music & Spotify), because macOS asks for Automation access. This local build is not an App Store compatibility claim.

The Swift player picker also uses the current session when macOS returns an incomplete client list. A session must have a bundle identifier, positive process ID and bound player path. This entry disappears with the session and does not trigger a scan of other players. If a saved pin is absent from discovery, Brim can resolve a single running instance of that bundle through AppKit. A targeted media read must still succeed. The pin never falls back to a different app.

The helper receives newline-delimited UTF-8 JSON. It scans incoming bytes for whole messages before asking Foundation to decode them, so adjacent replies stay in order and a pipe read can split an emoji. It buffers only partial requests. On the return path, Brim keeps snapshot replies as bytes through JSON decoding and converts only short command replies to text. A read checks the native list for a matching cover key without copying the entire cache into JavaScript. Keep the 600-request recycling guard for the scripting runtime. It runs on demand and adds no idle wake-ups.

There is no periodic playback poll. The helper subscribes to playback, metadata and active player changes and sleeps indefinitely between requests and notifications. The app advances elapsed time locally. Music, Spotify and wake notifications share a single 220 ms fallback that is cancelled if the system notification arrives first. An active end-of-track sleep timer has its own deadline checks. A change announced while a read or command is under way is read the moment that's done, once however many arrived; nothing waits on a timer for it. Between tracks, or while a stream catches up, a player can publish nothing for a moment: the track showing stays and is read again a second later, and only a read that still finds nothing lets it go, so a track change never folds the island away and back. A pause settles the bars into dots and folds the island away three seconds later. A helper that quits or hangs is started again by itself (sooner the first time, up to a minute apart if it keeps quitting), and its first announcement after recovery triggers a catch-up read. Starting normally uses just the initial read. Request timeouts are cancelled on reply. Pipe writes are serialized separately so a stuck writer cannot block the timeout or shutdown lock. A real playback rate, position and duration drive the playback scrubber, including nonstandard playback speeds; missing or invalid timeline values hide the strip. Click or drag the bar to seek when the player advertises an enabled absolute-seek command. Dragging previews locally; release sends one bounded seek. A source or track change during a drag cancels it, and live streams without a usable duration have no scrubber. Unsupported players show a disabled bar. Playback is not assumed to change after a command; the thumb returns to the player’s published position. Commands capture the displayed app, track identity and full macOS player path (including the client process and player session). They recheck that identity, then use a controller bound to that captured player rather than the global media route. Play and Pause are explicit actions, and further transport clicks are disabled during dispatch. A failed or stale system command is never retried through a different adapter; native Music/Spotify automation is used only when its own snapshot supplied the card. Reads begun before a click are discarded. The user can open the source app from the media header. Some players may ignore transport commands; use their own controls in that case.

Brim keeps up to 24 thumbnails through pauses, track changes and temporary gaps. It releases that cache when the media session clears. A ready replacement cover and playback timeline each update in a single assignment so observers do not see a temporary empty value.

Artwork uses session-provided image data when present. Some players publish an artwork identifier separately from the image. For those, Brim requests a 128-pixel thumbnail for the current queue item on the same player path, checks the title and item and artwork identifiers, then releases the controller. If the image is unavailable, the helper permits one more attempt on a subsequent read for that item. No background artwork timer is added. Sleep-timer checks skip artwork entirely. Each helper read lists the covers Brim already has (the one showing and the ones it remembers), and the helper leaves those out, so a cover crosses over once rather than with every answer, up to 2 MB of image data per cover. Covers are decoded at the size the island draws them (up to 128 pixels for a 60-point cover at 2×), not the size the player sent, so a large cover costs kilobytes in memory rather than megabytes. Once allowed, Music and Spotify can supply artwork through the Automation integration, queried once per source/track change. Artwork results are applied only while the source and track still match; otherwise the source app’s actual icon is used. Spotify artwork uses its supplied HTTPS URL. Software updates use separate GitHub requests described below. No playback metadata is stored or transmitted by Brim. Disabling Now Playing stops reading, cancels updates and clears media state.

Reference for compatibility behavior only: [MRNowPlayingRequest / controller research](https://gist.github.com/SKaplanOfficial/f9f5bdd6455436203d0d318c078358de). No third-party runtime library or helper binary is bundled. Apple’s own supported publishing APIs are documented in [Now Playing](https://developer.apple.com/documentation/nowplaying).


### Window Switcher and permissions

1. Open **Permissions** and allow Accessibility.
2. Allow Screen Recording if you want window thumbnails. macOS may require a restart.
3. Enable Window Switcher. Choose Command-Tab or Option-Tab.
4. Hold the modifier and press Tab; use Shift-Tab or arrows to move. Release the modifier to focus the window. Escape cancels.

Brim uses an event tap only while the switcher is enabled and Accessibility is granted. The tap runs on a thread of its own: while the switcher is closed, every key but its Tab chord passes straight through without waiting for Brim's main thread. It intercepts the configured Tab chord and navigation while the switcher is visible, rather than consuming every system shortcut. Stopping/disabling the feature removes the tap. If the tap cannot be created, Settings reports the failure; some configurations also require Input Monitoring. Secure Input, protected sessions, and system-reserved contexts may prevent interception. The panel appears on the display containing the pointer, and enumerates windows from running regular applications across displays.

Window discovery reads five Accessibility attributes per window in one request, with individual reads for providers that reject batching. Discovery and ordering run off the main actor. Previews start with the selection and its neighbors. Up to four captures can run concurrently, and each completion frees a slot immediately. Dismissing the panel cancels the group and discards late results. The benchmark models uneven capture times with sleeps. Actual capture latency depends on ScreenCaptureKit and the source apps.


Thumbnails are matched to windows by their window-server number (read with `_AXUIElementGetWindow`, loaded at runtime), falling back to the same app's window with matching bounds; uncertain matches are omitted. Without Screen Recording, cards say so instead of showing a preview. A live snapshot is not guaranteed for a minimized or protected window. AX failures (closed windows, apps refusing focus) are left to macOS; the system has final authority over activation and Spaces.

### Native trackpad weighing

Open Scale from the menu bar. Rest one fingertip lightly on a built-in Force Touch trackpad, press **T** or **Set Zero**, then place a small object beside your finger without lifting or pressing harder. The display shows the sensor’s native gram estimate relative to that zero. Lift your finger to hold the last real reading. A new or changed contact invalidates zero; tare again. Optional known-mass calibration corrects the conversion and can be reset.

This follows the sensor approach demonstrated by [TrackWeight](https://github.com/KrishKrosh/TrackWeight) and its [OpenMultitouchSupport fork](https://github.com/KrishKrosh/OpenMultitouchSupport). Brim dynamically binds the optional private MultitouchSupport interface without adding a package dependency. The shared device session also handles Space-gesture suppression; closing Scale removes only the weighing subscriber. Force fields are decoded only while Scale is open and only for a built-in device advertising force support. Touch coordinates are never read or retained. See [third-party acknowledgments](../THIRD_PARTY_NOTICES.md).

Objects alone may not produce capacitive contact. This is experimental: macOS can change the private interface, and fingertip pressure affects accuracy. Hardware availability and frame delivery do not prove calibration or accuracy. Validate with a known mass. Use only small, cool, dry, smooth objects; this is not a precision or safety-critical scale.

### Lock Mac

**Lock Mac** in the menu bar (off until you add it in General) locks at once and needs no permission. macOS performs the lock and authentication.

## Releasing

Run `scripts/package.sh` for a local test image, `dist/Brim-<version>-local.dmg`. Keep that file local. Public downloads use the following steps.

1. Install a Developer ID Application certificate with its private key. Set `BRIM_SIGN_IDENTITY` to its exact name if you have more than one. Store a notarytool profile with `xcrun notarytool store-credentials brim-notary` or set `NOTARY_PROFILE` to an existing profile name.
2. Run `scripts/release.sh --check` to confirm access. Set a new three-part release version and increment the build in `Resources/Info.plist`. Run `./test.sh` and `scripts/check-localization.sh`.
3. Run `scripts/release.sh`. This signs with the hardened runtime, submits the zipped app and then the signed disk image to Apple, staples and validates each ticket and checks Gatekeeper. Only a successful run replaces the distribution image. Check the printed SHA-256 before uploading `dist/Brim-X.Y.Z.dmg` to the stable GitHub release tagged `vX.Y.Z`. Publishing remains a separate step.
4. Test on a clean Mac. A switch from local signing to Developer ID may require approving Accessibility and Screen Recording again.

### Software updates

Checks are manual by default. Enabling Check Automatically in General schedules one ephemeral HTTPS request to the public GitHub latest-release endpoint daily while Brim runs. Existing explicit preferences are preserved. The menu supports manual checks. Brim sends no user files or playback details. A successful response caches the release version, asset metadata and check date. Failed checks leave the last successful date intact. Automatic retries wait at least an hour even across relaunches. Check Now bypasses that delay. Use `BRIM_TEST_GITHUB=1 ./test.sh` to include the live feed test.

Only stable, newer versions with a matching disk image and SHA-256 digest are offered. The menu icon changes to a download arrow. Local installations open the release page. For a Developer ID application at `/Applications/Brim.app`, **Update and Restart** downloads the expected asset from the fixed repository, verifies the digest, assesses the disk image, mounts it read-only and checks the staged app against the installed signing requirement, bundle ID, expected version, minimum OS and Gatekeeper. A same-volume atomic exchange preserves the installation path and the command symlink. If verification or replacement fails, use the release page. The updater never elevates privileges.

## Local signing

For an existing installation signed from another checkout, use `BRIM_LOCAL_SIGNING_DIR=/path/to/old/checkout/.sense-signing ./build.sh`. This reuses the existing identity without copying private material. Check that `codesign -d -r- dist/Brim.app` and the installed copy show the same designated requirement before replacing it.

`build.sh` signs with one stable local identity (`scripts/sign-local.sh`), so macOS privacy approvals survive rebuilds. The certificate and its own keychain live in `.sense-signing/`, which is never committed; don't rotate it. No entitlement, sandbox exception, or developer membership is needed for this local unsandboxed app. This is not a notarized distribution build. Keep the bundle ID and path stable; if macOS still loses an approval, remove and re-add Brim in Privacy & Security and restart it.

To sign with an identity of your own instead, use:

```sh
BRIM_SIGN_IDENTITY='your existing identity' ./build.sh
```

`sign-local.sh` creates its keychain on first use and adds it to the search list only while signing; it imports nothing into the login keychain and changes no trust settings. Neither script enables login items or grants permissions.

## Structure

```text
Sources/Brim/
  App/                      App lifecycle, menu, preferences, brim:// commands, environment and logging
  DesignSystem/             Native reusable settings components
  Features/Notch/           Panel geometry and island UI
  Features/WindowSwitcher/  Event tap, AX windows, ScreenCaptureKit previews
  Features/LidEffect/       Hinge sensor and lid fold
  Features/Timer/           Timer, stopwatch, alarm and focus sessions
  Features/TrackpadScale/   Actual pressure input and calibration
  Features/LockScreen/      System lock handoff and visual feedback
  Services/                 Permissions, media, battery, sound output, transfers and calendar
  Settings/                 System Settings–style window
Resources/                  Bundle metadata and app icon
Tests/BrimTests/           Calibration, selection, persistence and input-state tests
scripts/                    Signing, packaging, translation checks and the icon renderer
```

## Compare release apps on one Mac

A manual CI run also starts `compare-on-one-mac`. Run `python3 scripts/comparison/compare-mac.py` from a full checkout to reproduce it on a Mac with a desktop session. Close other copies of Brim first. The script builds ad hoc signed temporary copies of the original 520da36, the previous optimized revision fa0d51a and the current commit. The original gets the explicit accessibility slider setter from 39c6a92 because Swift 6.3.3 crashes compiling the old spelling. All three builds run the same measurement code inside the app with smoke preferences and the island enabled on the test display. The harness and temporary builds stay outside shipping sources. The Settings marker includes the first login-item status read. Earlier revisions read it synchronously. When a build starts that query alongside first layout, the harness waits until Open at Login has a known state before requesting display and recording the time.

After a warm-up per version the script runs all six launch orders. Each action gets one warm-up and nine timed repetitions per launch. The output shows medians across the six per-launch medians. Startup runs from spawning the process through the first Settings display request. Layout forces AppKit layout without waiting for animations. The suite includes startup, a fixed half-second settling delay, synthetic data and temporary file creation, all repeated actions and shutdown. Process CPU and peak resident memory come from macOS wait4. The mix deliberately stresses large shelves, so the aggregate ratio depends on the workload. Check individual tasks and raw BRIM_RUN lines for variation. This does not measure typical daily usage or battery life.

A separate background comparison runs all six launch orders in quick succession (BRIM_START_RUN), then uses the same three bundles in three rotating orders for the longer idle measurements. Each launch keeps Settings closed until after the first idle sample. The parent records elapsed time through app setup and the first main actor task. After four seconds to settle, the app measures its own user and system CPU time over eight seconds using `getrusage` (100% equals one logical core). The parent samples RSS with `ps` at the end of each interval. Direct child RSS is listed separately because shared pages can be counted more than once. Child CPU and system services are outside the process CPU measurement. The next eight seconds measure settled background CPU and RSS. Settings opens for one second, closes for a second, reopens and closes again. After another 18 seconds, a third eight-second interval measures post-close idle costs. The app times reopening Settings after this interval, then measures the first explicit island expansion through synchronous layout. Another six orders of fresh processes open the island 500 ms after background launch without opening Settings first (`BRIM_ISLAND_RUN`). Both expansion metrics end at synchronous layout, before animation completes.

In another six orders (`BRIM_HOVER_RUN`), each fresh app handles 1,000 synthetic mouse releases away from the hidden island. This measures the cost of the event handler during desktop use, separately from idle CPU with no events. Then the simulated pointer enters the island. Elapsed time includes the normal 300 ms dwell and first layout, with the expanded state sampled every 5 ms. No system events are posted. The dwell starts at entry so the first view can be prepared during this time. Look for `BRIM_IDLE_RUN` in the workflow log. Near-zero idle CPU and small differences on shared runners need cautious interpretation.

The app compares service settings after a preference change and only reconfigures affected groups. A closed Settings window stays warm for one minute, unless memory pressure causes earlier eviction. Opening Settings no longer mounts the island. Hidden island content is released after 15 seconds. The native panel and pointer routing remain available. The smoke checks exercise the same discard action, reopening on the saved page, and cancellation of that action when the window is open. The native status menu keeps its commands and key equivalents on launch and loads symbols during its pre-display rebuild.

### Paired release regression checks

Run `caffeinate -di python3 scripts/comparison/regression.py --base 27ec116 --rounds 4` on a quiet Mac with Brim closed. Use `--lid` on a compatible laptop with Screen Recording available and Reduce Motion disabled. The lid run checks that a real sensor reading and permission are present. No desktop animation is triggered. Set the base to another compatible commit to compare it to HEAD. The script builds committed snapshots, uses a dedicated performance preferences suite and forces the Everything preset with Lid Fold off except for the separate lid measurement.

The opening checks use a fixed empty media session or a paused test player. No playback commands are sent. The direct cases cover an untouched island, opening after closing Settings, and a paused player. `island_first_ms` ends after synchronous layout. `displayed_ms` includes the display request and Core Animation flush. It excludes waiting for the physical screen refresh and animation completion. The hover time includes the normal 300 ms intent delay. The memory check measures before the first opening and again 25 seconds after closing, and verifies that the panel released the view. Idle and Lid Fold checks use live media events, so check helper counts before interpreting large memory differences.

Order alternates for each pair. The short paths run at least six times per build. The idle paths run the requested even number of times. CPU uses Brim process time over elapsed time, expressed as a percentage of one core. Physical memory is the sum of macOS physical footprints for the app and its immediate children at each sampling point. The output in `dist/performance.json` includes the individual observations. A regression requires a median increase beyond both the relative and absolute tolerances in `scripts/comparison/regression.py`. Check the samples for desktop activity and repeat unexpected results. The manual CI workflow runs the same comparison without a lid.

To exercise device listener delivery on a quiet audio output, run `BRIM_TEST_AUDIO_ACTIVITY=1 ./test.sh`. This opens a muted stream of zero samples and checks that Core Audio reports idle, active and idle again. It does not adjust the system volume.

### Reproducing idle CPU readings

The comparison uses the Everything island preset, which leaves Labs switches alone. The debug UI smoke test enables Lid Fold in the persistent smoke suite. Record `defaults read dk.jonasgandrup.Sense.SmokeTest lidEffectEnabled` before comparing builds on a Mac. For a normal launch, check the Labs switch in Brim and run `python3 scripts/profile-brim.py --seconds 60` with Settings closed. Compare CPU as a percentage of one core and keep the helper-inclusive result separate. A short sample can round down to zero.

With Lid Fold enabled and desktop access available, a serial dispatch timer checks the hinge every 125 ms at rest and decodes each report in place. The first changed angle or failed read returns immediately. After eight identical readings the app rechecks permissions and Reduce Motion. A partial fold still needs calibration, capture retries and animation updates. The active loop targets 60 Hz while moving. Lock, display sleep and shutdown cancel the pending read. With Lid Fold off, Brim never opens the hinge sensor.

## Verify locally

```sh
./test.sh
./build.sh debug
BRIM_SMOKE_OUTPUT="$PWD/dist/smoke" dist/Brim.app/Contents/MacOS/Brim --smoke-test
```

Manually starting CI on GitHub Actions also runs the debug app on the hosted Mac. On Macs without a notch the smoke test enables the external display option in its isolated preferences. The final step runs `scripts/check-smoke.py` against a fresh output directory. It checks settings previews in both appearances, island and shelf previews, and the reported interactions. Only the results go into the log. The captures stay on the temporary runner.

The smoke test opens and renders all six settings sections in both appearances and the scale, captures the idle/active and expanded island plus empty/populated file shelves, checks prompt pointer-exit closure, and exercises rapid direction changes without resizing the panel, writes PNG previews (using the same content without the scrolling wrapper, since AppKit omits scroll layers from bitmap capture) and a JSON capability report, then exits. Native island screenshots use ScreenCaptureKit’s current-process content API, which only exposes capturable windows without requesting Screen Recording permission; other previews use AppKit rendering. It uses a separate preferences suite and does not ask for permissions or intentionally lock the computer. It does not prove private-permission flows, hardware readings, media control, secure lock behavior, or window activation on your Mac. Those require the manual checks below.

Manual acceptance: expand/collapse on the physical notch; move between displays and Spaces; drag files from Finder to the island, switch apps or Spaces, then drag them out into a destination; grant permissions and switch two windows of one app; cancel the switcher and disable it to confirm normal Command-Tab; restore a minimized window; play Music/Spotify and check artwork/controls; press the scale pad and calibrate against a known mass; explicitly lock and unlock using macOS; test login after installing in a stable location. Do not infer these results from passing unit tests.

Public API references: [AppKit pressure](https://developer.apple.com/documentation/appkit/nsevent/pressure), [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager), [CGEvent taps](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:)), [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice).

Liquid Glass reference: [Applying Liquid Glass to custom views](https://developer.apple.com/documentation/SwiftUI/Applying-Liquid-Glass-to-custom-views).

## Lid fold

Enable **Labs → Lid Fold**. Brim opens only the dedicated Apple hinge HID device (vendor `0x05AC`, product `0x8104`, usage page `0x20`, usage `0x8A`). It reads feature report 1 through public IOKit calls; the report format is community-documented, not an Apple-supported lid-angle API. A missing/denied sensor produces an unavailable state, never a simulated angle. The sensor was found and a real 99° reading was verified on the development Mac.

The open position is learned automatically from the lid's resting angle, and re-learned if you rest the screen at a new one. Six degrees of movement are ignored before the effect begins. With Screen Recording granted, a snapshot of the desktop closes with the lid in the chosen style: Duo (the default) tips the screen back from the bottom edge, softening and darkening toward its edges; Fold brings top and bottom panels together at a recessed hinge, each with its own depth shading; Doors swings left and right panels shut; Shrink lets the desktop recede and dim. Capture prewarms after two degrees of movement; the visible motion begins after six degrees. Without Screen Recording, the desktop effect stays off; **Labs → Lid Fold** shows what's missing. The snapshot stays in memory, is never saved or transmitted, and is discarded when the lid returns to its neutral angle. External displays are untouched. Sleep, wake, display-layout changes and screen lock clear the overlay. There are no private WindowServer APIs or secure-lock-screen overlays; macOS still owns sleep and authentication. Reduce Motion disables the effect.

The sensor polls at 8 Hz at rest and 60 Hz briefly during movement. HID reads run on a separate actor. Nothing is captured in an idle loop. Smoke tests read the sensor but suppress the full-screen effect; actual physical closing and the permitted desktop depth effect require manual testing on the Mac.

Research references (protocol/behavior only; no source copied): [LidAngleSensor](https://github.com/samhenrigold/LidAngleSensor), [hinge-report notes](https://gist.github.com/alessaba/098f83c587e1372d30dea36a7c18b7cc), [Duo-style reference](https://github.com/lqSky7/iphone-duo-macos-animation).

## Temporary file shelf

Drag files or folders toward the island to reveal the Files shelf, or choose **Open File Shelf** from Brim’s menu-bar icon. Drop them there, switch windows, tabs or Spaces, and drag an item into its destination. With **Keep the shelf** on (the default) the references are remembered across relaunches; otherwise they last until Brim quits. Clear and Remove from Shelf only remove references; they never delete or move the original files. A source moved or deleted elsewhere can leave a stale reference.

Hover normally opens after 300 ms at rest. Movement over 10 points restarts the wait. Above 900 points per second, Brim waits 390 ms to avoid opening during a fast pass, then uses a shorter spring if the pointer settles. A held button, an open system menu or a changed activity target cancels the open. After closing, it stays closed until the pointer leaves and comes back. A click opens it at any time; pointer-leave closes after 60 ms. The playback indicator keeps the same five bars through pause/play, animating between quiet dots and moving bars over 300 ms. Transparent rounded corners count as outside the island. The panel keeps a fixed size through every transition, and the camera region remains opaque black throughout.

The island uses AppKit’s [transient window behavior](https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct/transient), so macOS excludes it from Mission Control. Space slides are covered under **Desktop motion** below; shelf references stay intact through them.

Smoke previews named `duo-fold-*.png` render Brim’s own settings image at fixed fold poses to inspect geometry. They are rendering checks, not captured desktop motion or synthetic hardware readings.

Trackpad Scale opens directly in grams. Before a valid native sensor contact and zero it shows a dash; a held reading is labelled explicitly.

The island body is pure black through expansion and collapse, with no outline; native glass is reserved for controls. The hardware camera area stays opaque black. It stays hidden while Brim's own window switcher is open and returns after that settles.

After the opaque retraction finishes, an idle island is ordered out entirely; there is no software camera cover left for desktop animations to carry around. Active playback, retained files or an explicit open bring it back. To verify the real system overlay after rendering checks, append `--check-mission-control` to `--smoke-test`; it briefly opens/closes Mission Control with an active shelf and reports both hiding and restoration.

Idle hover uses an invisible window exactly the size of the hardware camera housing, so nearby browser tabs and menus don't open it and moving the mouse anywhere else doesn't wake Brim. While the island shows, the same window lies under it. Hovering opens the island without needing media playback or a retained file.

Open the app's **Labs** page from Settings. Turning on **Lid Fold** shows what's still needed: enable **Brim** in macOS **Privacy & Security → Screen & System Audio Recording**, then return to Brim (or restart it if macOS asks). The setup status distinguishes a disabled feature, missing permission, Reduce Motion, an unavailable sensor and a ready fold. Screen Recording access is always granted by the user through macOS.

## Island tools

The expanded island has **Now Playing**, **Files**, **Clipboard** and **Clock** sections, plus **Downloads & AirDrop** while that's on or a transfer is running. These tools are also available from Brim’s menu-bar icon.

- **Timer:** choose a duration or preset, then start, pause, resume or cancel. The compact island shows the remaining time. Completion produces a brief island message and a sound. The countdown uses an end date, so sleep does not extend it; a timer that expires during sleep finishes when Brim runs again. A running or paused timer picks up where it was after a relaunch.
- **Clipboard:** choose **Pin Clipboard** to save copied text, a web link or an image. Copied Finder files go to Files. You can also drop text, links and images onto the island. Copy a pin again, drag it into another app, or remove it from its context menu. Up to 20 pins. Copies a password manager marks as concealed are never pinned, and with Clipboard or Files off, `brim://` links don't keep anything in them either. With **Keep the shelf** on, pins are saved in `~/Library/Application Support/Sense/Clipboard Pins` and come back after a relaunch; turning it off deletes them.
- **Files:** Command-click to select multiple files, then drag them together. Press **Space** or the eye button for native Quick Look, with arrows or Previous/Next for the selected files and Space/Escape to close. The share button opens the macOS sharing picker; you choose the destination and complete the share. Clear and Remove only forget references. Originals stay untouched.
- **Charging feedback:** connecting power briefly displays the real battery percentage. Reaching the chosen target while connected displays a one-time reminder. Configure the toggle and target (50–100%) in **island** settings. This is a reminder, not a charging limit. Starting Brim, changing the target or polling an unavailable battery does not generate a charging event. Feedback does not interrupt an already expanded tool.

To exercise the window switcher against live windows, append `--check-switcher` to a signed debug smoke run launched through `open`. The shortcut handler receives events in-process. The test checks cancellation, cycling, search, dismissal and previews if permitted. It does not send keys to other apps, save titles or previews, or verify physical shortcut delivery.

For additional native verification, append `--check-file-actions` to `--smoke-test`. It selects two files from Brim’s own bundle, exercises the collection’s Space key handler, opens/closes Quick Look, and opens/cancels the sharing picker without selecting a service. Smoke output also includes empty/populated clipboard views, timer states and an explicitly labelled charging-feedback preview. The test uses isolated temporary pasteboards; it does not inspect your clipboard. Physical multi-file dragging into another app and actual power connection still require manual checks.

Append `--check-media` to `--smoke-test` for a read-only compatibility check against the current real media session. It reports bridge/session availability and timeline support and captures `now-playing-live.png` when media is present. A command with an intentionally mismatched source verifies rejection before dispatch; it does not alter current playback. Seeking checks validate the current player, item identity, capability, time bounds and options without dispatching a seek. Manual acceptance should include browser media, app-to-app source changes, play/pause/skip, missing artwork, stream durations and idle clearing on the specific apps you use.

### Desktop motion

macOS says nothing until a Space slide is over, so the start of one is the system gesture's fingers on the trackpad. Brim reads how many fingers touch through the optional, dynamically loaded MultitouchSupport interface (three, or four when three-finger drag takes three), never where they are, and never intercepts or changes a gesture. When they land, the island retracts into the camera and its window leaves; it grows back out about a tenth of a second after the Space change, or 0.7 seconds after the fingers lift when nothing changed. While Mission Control is open (the Dock's layer-18 window) it stays tucked away; the window list is read only once the timing says a slide is over, then about three times a second while Mission Control stays open. Nothing runs between gestures, and the trackpad is felt only while something shows in the notch (and for five seconds after): with an empty notch there's nothing to tuck away, so Brim hears no touches at all. Ordinary scrolling and swiping inside apps never moves the island. A missing framework or device leaves the island in place during slides, as macOS draws them. While Scale is open, the same interface also supplies force from the built-in Force Touch trackpad.

Contact callback ABI reference only: [MultitouchSupport contact callback research](https://gist.github.com/rmhsilva/61cc45587ed34707da34818a76476e11). No third-party gesture implementation or touch-buffer structure is copied or bundled.

### Clock and camera alignment

The Clock tab contains Timer, Stopwatch (pause/resume, reset, latest lap) and an Alarm (once, daily or weekdays) with a native time picker and five-minute snooze. Stopwatch timing uses a monotonic clock that keeps counting while the Mac sleeps; alarm scheduling uses the next local calendar occurrence, including daylight-saving transitions. Alarms persist their date and request macOS notification permission only when explicitly set. Granted notifications provide a system alert if Brim is closed; keep Brim running for its repeating sound. A repeating alarm that came due while Brim wasn't running carries on with its next occurrence. An alarm nobody answers stops after 15 minutes. Alarms do not wake a sleeping Mac; the running app rings on wake. The stopwatch stops when Brim quits; timers pick up again on relaunch.

On a notched display the compact island adds width only: its height equals the physical menu-bar/camera region. Ordinary application changes no longer hide and recreate the island. Space/switcher transitions still suppress the native panel; the compact shape is prepared with animations disabled while hidden before the panel returns at its fixed camera position. Hardware three-finger swipe timing still needs physical verification; automated full-screen transitions are complementary evidence.

Tab changes use an ordered fade: outgoing content fades before the selected pane is replaced. Shared artwork no longer travels between tab layouts. Desktop-transition restoration prepares compact geometry while hidden, then grows the opaque island sideways from the physical camera region. Normal opening and closing expand and retract the shape from its top anchor; controls move upward behind the shrinking clip, without fading or blurring the camera cover. Reduce Motion skips the motion. Rapid tab changes cancel pending transitions so stale panes cannot reappear.

Media routing regression checks cover two simultaneously playing model players, a handoff during Pause, repeated clicks, failed-command isolation, same-app browser-session changes, and stale-command refresh. Native `--check-media` validates construction of a player-bound Pause controller and rejects another session in the same app without sending playback commands. Actual simultaneous playback in specific third-party apps still needs a hands-on check; some apps expose grouped tabs as one system session.

### Player picker, artwork and media sleep timer

The native player menu lists real macOS-published clients. A pin reads the chosen client’s own playback queue and sends commands to that exact resolved player, independently of the global media route. Apps that combine tabs into one system session remain one player; Brim does not inspect browser pages. Compatibility access is optional and private.

Click the playback bars beside the track title to choose a player or open Island settings. Click the cover or title to open the current player. The progress bar supports clicking, dragging, and five-second arrow key adjustments when focused, if the player supports seeking.

The same cover and playback bars move from the compact island to the expanded player. The cover grows from 22 to 60 points. The controls and tabs fade in as the cover moves clear of them. The background stays black, and only the playback bars pick up the artwork color.

When a player sends the next title before its artwork, Brim keeps the previous cover on screen for up to 300 ms. That frame belongs only to the outgoing track. Changing players clears it immediately. A music note fills a longer gap, and the app icon can appear if the player has no cover. Brim retains up to 24 covers in memory and evicts the oldest entry when a new one arrives.

The moon menu starts a 15/30/45/60/90-minute sleep timer for the currently shown player. It retains that target when you switch cards or pins, reads its latest track at expiry, and sends an explicit Pause to that player only. Already-paused players need no command. If the app quits or its process is replaced, the timer does not redirect to another app. Cancellation and quitting/disabling Now Playing stop the timer. Keep Brim running; a sleeping Mac pauses on wake rather than being woken.

Scale remains an optional experimental feature. No error margin has been measured for this Mac, and the displayed decimal is not a precision guarantee. Compare repeated readings of known masses before relying on estimates; fingertip pressure and object placement affect results.

### Native design conventions

Settings follows System Settings: a sidebar on the system sidebar material with colored icon tiles, grouped forms with a large icon and title at the top of each page, and title-plus-explanation rows. Island sections use a symbol strip with one sliding highlight, colors are semantic system colors, and controls give a small press response. The island stays pure opaque black to merge with the physical camera; glass is reserved for appropriate controls. Secondary text uses stronger contrast, and artwork remains distinct from app identity. These choices follow [Apple’s material guidance](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass), without presenting Brim as an Apple system component.


### Direct tool shortcuts and end-of-track sleep

With the island enabled, press **Control–Option–Command–0** to open the island. Turn on **Section Shortcuts** in island → Keyboard & Shortcuts for **1** Now Playing, **2** Files, **3** Clipboard, **4** Clock and **5** Downloads & AirDrop. These global shortcuts use native macOS registration and need no Accessibility permission. Turn them off in Island settings; conflicts with another app are reported there. If a desktop transition is in progress, Brim waits for it to settle before opening the requested tool.

The moon menu also offers **End of Current Track** when the player publishes a finite duration, position, and stable track identity. It follows pauses, resumes and seeking, and stays with the original player even when you change pins. Skipping to another track before the end cancels it. Keep Brim running and the Mac awake for track-end timing. Brim reads the player's position every 15 seconds and closely over the last two, so the next track may begin briefly before Pause reaches the player; it cannot guarantee sample-accurate or gapless stopping. Unsupported/live sessions disable the option rather than guessing a deadline.


### Two activities, batch file actions and presentations

When a media session and countdown are active together, the compact island puts the album cover to the left of the camera and the countdown to the right. Click the cover for Now Playing or the countdown for Clock controls. Paused timers stay accessible. The camera clearance, compact height and top anchor stay fixed.

In Files, Command-click to select a group, then use the **•••** menu or right-click selection for **AirDrop**, **Compress…** or **Copy Files**. Command-C also copies selected files for pasting into Finder. AirDrop uses the native macOS sharing service and is disabled when unavailable. Compress asks where to save a ZIP, runs in the background, then adds the archive to the shelf. Duplicate names from different folders receive numbered names inside the ZIP. Original files remain untouched; removing references from the shelf does not delete files.

Choose **Hide Island** in Brim’s menu-bar menu to hide the island immediately. Hover, tool shortcuts, file drops, feedback and desktop changes cannot reveal it while this mode is on. Music and timers continue. Choose **Show Island** to restore it. This is a manual, session-only toggle; it resets when Brim quits.


Lid-fold troubleshooting: if no fold appears, open **Labs** and check **Lid Fold**. A working hinge sensor alone is insufficient: Screen Recording must also be allowed for this Brim build, and Reduce Motion must be off. **Try Again** repeats the capture check and reports what's blocking it. Calibration follows the lid as it opens after startup/wake, then holds that open angle during closing. Failed screenshot requests retry at most once every three seconds while closing. Brim does not change login authentication; launch at login starts the menu-bar app.


## More features

- **Battery**: the level lives where macOS already shows it, in the menu bar and Control Center, so the island has no battery tab. It shows the moments instead, as on iPhone: plugging in shows a battery glyph in the island, colored like the system's (green charging, yellow Low Power Mode, red nearly empty). Missing readings are left out, never invented.
- **Screenshot shelf** (opt-in): new screenshots appear in the island with a draggable preview and land on the file shelf. It learns about them through Spotlight, so Brim never watches a folder, and screenshots taken before launch are ignored.
- **Menu bar status** (opt-in): shows the battery level or the running timer or stopwatch beside the icon.
- **Lid fold styles**: Duo (the default: the screen tips back from the hinge and softens toward its edges), Fold, Doors or Shrink. Settings → Labs → Closing Style. Open position is learned automatically, and re-learned if you rest the screen at a new angle.
- **Window order**: windows are listed front to back across all apps, so one Tab reaches the window you last used, even in the same app.
- **Window Switcher extras**: the panel is as wide as its windows and names only the selected one; the keys are listed in Settings rather than on the panel. While the switcher is open, `/` or F searches window titles and apps (release the modifier freely, press Return to switch); Q quits the selected app, W closes the window, H hides the app. ⌃Tab is also available.
- **Island tool shortcuts**: ⌃⌥⌘0 opens the island at whatever is happening; with Section Shortcuts on, ⌃⌥⌘1–5 open a section. Opened from the keyboard, ← and → switch sections, Return or Space plays or pauses, and Escape closes; those keys are borrowed only while the island is open, and released when it closes, when you click into it or another Brim window, or 8 seconds after the last arrow, so typing on elsewhere never feeds them for long. Choose the modifier combination (⌃⌥⌘, ⌃⌥, ⌃⌘ or ⌥⌘) in island → Keyboard & Shortcuts.
- **Context-first island**: opening the island (hover, click, menu or ⌃⌥⌘0) shows what's happening now rather than the last tab. With nothing going on it shows the time, the next event and the battery. When media and a timer run together, the timer moves to a small bubble beside the island.
- **AirPlay**: the Now Playing card has the system AirPlay picker (the same list as Control Center) for sending audio to a HomePod, Apple TV or AirPlay speaker. Screen mirroring has no public interface and isn't offered.
- **`brim run <command>`** (`scripts/brim`, bundled at `Brim.app/Contents/Resources/brim`): shows a terminal command as an activity with `brim://activity` links sent through `open -g`, so the app in front keeps the front. The command keeps its terminal, output and exit code, and still runs if Brim isn't there. It re-sends the activity every five minutes so a long command isn't removed as silent. Success ends with a checkmark and failure with a cross; exit codes 130 and 143 mean it was stopped on purpose and end quietly.
- **Live activities from Shortcuts and scripts**: `brim://activity?id=export&title=Exporting&progress=0.4&symbol=film` shows a progress ring in the compact island and a row in the Activity tab; repeat it with new progress, then `brim://activity/end?id=export` for a brief checkmark (or `activity/cancel` to remove it quietly). Progress is shown only when the caller reports it (`progress` 0–1 or `percent`); otherwise a spinner. Up to four at once; one silent for 15 minutes is removed.
- **Force Click** (Island settings, off in Essentials): a firm press on the compact island opens it, like a long press on iPhone. At every level, swiping two fingers sideways hides what's on the island until something new arrives, or you open it from the notch, and clicking the activity goes to the app that's playing (with Hover to Expand off, a click opens the island instead). Over a notice the same gesture dismisses just the notice. Across the open tab strip it moves one section per gesture, following keyboard navigation. Vertical gestures and momentum never change tabs. Each transfer and script run has its own identity, preserved across progress updates. The combined ring averages the progress of all running jobs and becomes indeterminate when any job has unknown progress.
- **AirDrop drop zone**: dragging files over the island splits it into Shelf and AirDrop halves. Files dropped on AirDrop wait on the shelf too, then open the AirDrop picker.
- **System changes** (opt-in, Notices): a brief card when sound moves to another output ("Playing on Living Room"; Bluetooth headphones get the accessory card instead), and compact notices for Low Power Mode and for going offline or coming back. Going offline is announced only after a few seconds, and network names are never read.
- **Accessory card**: AirPods and other accessories show a card with a ring per part (left, right, case) when they connect, using System Information's real levels.
- **Clock**: repeating alarms (daily or weekdays; a Mac that is asleep rings on wake). A calendar line shows your next timed event; opt in under Island settings. Events are read locally with EventKit and never stored. They're read again when the calendar, the clock or the day changes, on wake, five minutes before the next event, when it ends, and hourly as the next day's window moves on.
- **File shelf tools**: Rename, Copy to Folder, convert images to PNG, JPEG or HEIC, and remove image metadata. New files are written beside the originals; sources are never modified (except Rename, which is an explicit rename on disk).
- **Downloads & AirDrop** (opt-in): files still arriving in your Downloads folder (Safari, Chrome, Firefox and similar) and AirDrops you send from the shelf show as a progress ring in the island, with a tab listing them and recent finishes (Reveal, add to shelf). Safari reports real percentages; browsers that don't show a spinner and the size so far, never a guessed percentage. AirDrops received into Downloads are announced when they finish, recognised by the app that quarantined them. A partial nobody has written to for two minutes counts as stopped and leaves the island until it moves again. macOS asks once to let Brim read Downloads.
- **Focus sessions** (Clock → Focus Session, or `brim://focus/start`): 25 minutes of focus, 5-minute breaks and a 15-minute break after every fourth session. Phases roll into each other on their own; skip or end from the island.
- **Timers survive relaunch**: a running or paused countdown (and its focus phase) picks up where it was after Brim quits or the Mac restarts.
- **Keep the shelf** (on by default): shelf files are remembered across relaunches as bookmarks that follow moved or renamed files, and clipboard pins are saved on this Mac. Files are never copied. Turning it off forgets both.
- **More shelf tools**: Copy Path (one POSIX path per line), Reveal in Finder, and Resize images to a longest side or half size, written beside the original.
- **Next meeting**: when the next calendar event has a Zoom, Meet, Teams, Webex, FaceTime or similar link, the Clock tab and the five-minute alert show a **Join** button. Only known video-call hosts count.
- **Accessory batteries** (on by default): AirPods (each bud and the case) and other headphones show a card with each part's level when they connect, as on iPhone; a speaker with no battery shows where sound is playing. Levels come from System Information's report, read only when an audio accessory connects, so no Bluetooth permission is requested. Keyboards, mice and trackpads aren't announced, since nothing reads the report when they connect.
- **Low battery warning** (20% by default; Off, 10, 15, 20 or 30): one reminder per discharge, on battery power.
- **Follow the active display** (with "Show on displays without a notch"): on multi-display setups the island moves to the display holding the frontmost window. Only window bounds are read, which needs no Screen Recording permission.
- **Shortcuts and automation**: `brim://` links work from Shortcuts' Open URLs action, scripts (`open "brim://…"`) and other apps:
  - `brim://open?tool=music|files|clipboard|clock|transfers|island`
  - `brim://timer/start?minutes=10`, `brim://timer/cancel`, `brim://focus/start`
  - `brim://clipboard/pin`, `brim://shelf/add?path=~/Desktop/file.pdf`
  - `brim://message?text=Build%20finished&symbol=hammer.fill` (80 characters at most)
  - `brim://presentation?enabled=on|off|toggle`, `brim://settings`

  App Intents would make these native Shortcuts actions, but registering them needs Xcode's metadata processor, which the Command Line Tools build doesn't include.
- **Logging**: `log stream --predicate 'subsystem == "dk.jonasgandrup.Sense"'` shows media, island, calendar, shelf and system events. Titles and file names are never logged.
- **Levels**: Settings → Island offers Essentials (the default: what iPhone does, so what's playing, charging and AirPods, with nothing on the pointer when idle), More (adds Files, Clipboard, Clock and Force Click; pointing at the camera opens the island when idle, and short notices open it) and Everything (adds system notices, section shortcuts and Lock Mac). Nothing that macOS already shows, like the battery, volume and brightness, or the camera and microphone dots, gets a copy in the island. The level is read back from the switches, so any switch can be changed on its own, which shows as your own mix. Anything that reads personal data or needs a permission stays a separate switch.
- **Fewer tabs**: with one section there is no tab strip. The Downloads & AirDrop tab appears only while that feature is on or a transfer is running, and a script's live activity shows as Activity.
- **Haptic feedback** (on by default): a soft trackpad tap when a file is dragged over or dropped, a screenshot lands, a timer or alarm ends, or a transfer finishes. Force Touch trackpads only play it while a finger rests on them.
- **Welcome**: the first launch opens a single page to choose a level, the Window Switcher and Open at Login, then the setup checklist if the switcher needs it. Open it again from General → Welcome Tour.
- **Setup & diagnostics**: Settings → Permissions starts with a checklist of everything the features you've turned on need, each with a one-click fix, and a Copy Diagnostics button for bug reports.

### Not included

Several timers at once and windows from other Spaces in the switcher are unavailable. The notarized installation path needs verification with two real Developer ID releases before distribution.
