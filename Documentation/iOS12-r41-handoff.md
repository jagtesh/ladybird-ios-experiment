# Ladybird iOS 12 handoff for Sol 6.2

25 November 2026. The immediate priority is a physical iPad freeze after rapid interactions on Google. The second issue is the upper-left hamburger button sometimes opening a settings panel on the right. The nine-dot products launcher is a separate control. The user confirmed it works in release 41.

## Starting state

- Checkout on this Mac is `/Users/jagtesh/code/ladybird-ios`, branch `ios12`. The conversation can start in the adjacent Orchard checkout. Release 41's behavior is in `399fe7f807b`. The subsequent commit `4b1f5444fcb` adds tests. The untracked `vcpkg_installed/` predates this investigation.
- Hardware is a USB-connected iPad mini 2, iPad4,4, running iOS 12.5.4. The active native arm64 bundle is `/Applications/Ladybird.app`, identifier `org.ladybird.Ladybird`. Earlier release 39 is retained at `/Applications/.ladybird-r40.T23JOS/previous`. Confirm identifiers before using any rollback. The user authorized native installs once ready. Use the existing app location and increment the visible release.
- The automated UI target is the **Monterey guest's** iOS 12.4 Intel simulator, UDID `BC38345F-B361-457C-9141-C1C6AF8DD6A6`. Use the guest for iteration and the physical iPad for acceptance. The host iOS 27 simulator previously hid real compatibility problems.
- Device startup, simulator setup, and signing are documented in [iOS12.md](iOS12.md). The incremental trees are `Build/ios-release` and `Build/ios-simulator-x64/browser`. The existing paired USB SSH wrapper is `/tmp/lb34/usb`; `/tmp/lb34/vm` runs a command in Monterey. These temporary helpers can disappear. Check disk space before building, keep the active incremental trees, and remove superseded investigation outputs after verification.

## What we saw during the freeze

At **16:47 local time** the native browser was alive. One process sample showed LadybirdBrowser at 68.2% CPU and Compositor at 14.4%. Both WebContent processes were present, sleeping at 0% in that sample. A second thread listing showed approximately 56% CPU on the browser main thread. No fresh browser or compositor crash report appeared at the top of CrashReporter. These snapshots leave several explanations open, including a busy UI event loop or a renderer waiting on IPC. The cause is unconfirmed.

The interaction log continued recording taps. It recorded `url about:newtab` twice, including once near the end without a corresponding `load finish about:newtab`. A URL notification alone does not establish that a new frame reached the screen. This particular browser process had been launched with `--devtools=39847` for the prior launcher test. Compare against an ordinary Home Screen launch after capturing the stuck session. The device was left alone following the read-only checks.

## First investigation

1. If the app is still stuck, take a bounded, process-targeted stack sample of the **current** browser PID. Correlate it with a short WebContent/compositor sample. The device has `/usr/sbin/spindump`; check the supported options and select only the relevant process. The PIDs above can change. Save a small symbolicated excerpt and a screenshot before restarting. For initial read-only checks on this Mac:

   ```sh
   timeout -k 2 15 /tmp/lb34/usb 'timeout 10 ps -Ao pid,ppid,state,pcpu,rss,comm' | grep /Applications/Ladybird.app
   timeout -k 2 15 /tmp/lb34/usb 'timeout 10 tail -40 /tmp/ladybird-interaction.log'
   ```

2. If the user is blocked, recover by quitting and relaunching **Ladybird only** through its normal icon or `uiopen --bundleid org.ladybird.Ladybird` after the existing app exits. Verify a newly rendered start page and a working link. Preserve browser data. No device reboot or reinstall is needed to attempt recovery.
3. Reproduce the hamburger independently on a fresh Google page. Compare with Safari on the same iPad in the same orientation and sign-in state. Record the tapped element's accessible label, bounding rectangle, event target, expanded state, and resulting visible panel. Google can serve different layouts. The expected left drawer is the user's observation to investigate; the right-side panel's ownership has not been identified.
4. Reproduce the freeze separately by opening and dismissing the two controls and invoking Home between interactions. Track a single gesture from UIKit coordinates through DOM dispatch, navigation commit, accepted backing store, and UIKit submission. Add narrowly scoped timing or counters where that sequence first stops. The browser main thread is the first sampling target. In `UI/iOS/AppDelegate.mm`, a repeating 5 ms timer pumps Core events on UIKit's main thread. `UI/iOS/IOSApplication.cpp` calls `pump(PollForEvents)`. Home in `UI/iOS/BrowserViewController.mm` navigates the existing web view. Measure these paths before changing the timer or replacing the view.
5. Write a failing local regression for the identified failure. Verify the fix via a real UIKit gesture in Monterey, then on the physical iPad with the inspector disabled. Acceptance is that the intended menu opens and closes repeatedly, Home visibly renders its start page after rapid taps, the next link works, and CPU settles after interaction ends. Commit the fix separately from instrumentation.

## Existing evidence and deferred work

- `Build/ipad-tests/r41-native/` contains the physical launcher screenshot, VM tap screenshot, installed hashes, and profile comparison. r40's default identification repeatedly produced a Google launcher with missing configuration. With the mobile Safari compatibility profile, the same VM opened Google's actual products iframe. r41 makes that profile the iOS default and retains explicit overrides.
- `5056e6baaee` connects recognized UIKit taps to Ladybird's primary touch path. `777d13ee9ba` adds Home and night mode. The touch-only menu, checkbox, iframe button, Home, and website color-scheme tests passed in the VM. A separate legacy XCTest keyboard run was inconclusive: the DOM showed focus, but XCTest sent key taps into the page. Keep that separate from the new freeze.
- Aquarium performance is deferred. Safari on this physical iPad displayed 55–57 FPS at 500 fish and 1024 × 1024 after two JavaScript syntax substitutions for Safari 12. Ladybird r39 submitted 54 frames in 16 seconds at only 256 × 256. Evidence lives in `Build/ipad-tests/r39-native/hardware-reference/`. Resume performance work after interaction and navigation recover reliably.
