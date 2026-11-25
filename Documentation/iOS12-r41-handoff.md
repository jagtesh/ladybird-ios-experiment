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


## Follow-through on physical iPad performance

25 November 2026. Release r56 was verified and left on the device. Heavy
WebGL and peak memory remain open. The acceptance device is the iPad mini 2
(`iPad4,4`, iOS 12.5.4, 1 GB RAM). Safari is a smoothness reference only on
pages its version can render. Ladybird also needs to remain smooth on pages
that use newer web features, without spending the device's RAM to do so.

- The r41 frozen browser spent 91 of 150 main-thread samples in the old
  `displayTick:` path at `CATransaction commit`. The iOS CPU diagnostic
  independently reported that stack. The installed renderer now hands IOSurfaces
  directly to Core Animation and no longer takes that path by default. A
  native hardware replay followed Google’s menu, Home and the next link. The
  original intermittent freeze has not recurred in the replay, but the old
  stack alone does not establish its unique cause.
- The hamburger dispatched real touch and click events to Google's `Main
  menu`. Google served an `ogs.google.com` iframe and the panel eventually
  contained Search Settings. The nine-dot products launcher is separate.
- Reopening Aquarium exposed a second stall under the development launcher.
  All 134 sampled WebContent main-thread stacks blocked while echoing page
  console output to stderr. The iOS renderer now delivers console entries to
  the inspector without mirroring them to that pipe. The physical replay
  reopened Aquarium and the inspector received the completion marker after
  128 large entries.
- A wedged renderer previously left WebContent and RequestServer alive after
  the browser was killed. The parent watcher now exits the remaining helpers even
  if JavaScript has blocked their event loop. The initial unused renderer is
  no longer prelaunched. A third Retina backing store is now allocated only
  when needed.
- The iOS 12.4 Intel simulator again passes the five-cycle displayed-pixel
  Home test, touch menu, touch controls, night mode, toolbar and redirects.
  The old keyboard-focus XCTest remains unresolved. Skia must be rebuilt for
  the iOS 12 deployment target on both device and simulator. Reusing an old
  Intel archive that strongly imports `MTLCommandBufferDescriptor` fails at
  launch even when the simulator runs the CPU renderer.

In the same local scrolling fixture, the r52 build and old Safari each made
1,245 observed viewport updates. The device-wide Core Animation sample was
about 58 versus 57 displayed FPS, respectively. The heavy 500-fish,
1024 × 1024 Aquarium sample went from about 7 to 33–35 submitted frames per
second. Safari's historical reference was 55–57 FPS, so heavy WebGL is not at
parity. Standalone WebGL 1 texture and depth correctness probes pass at about
59–60 callbacks per second on the physical device. Initial physical footprint
across Ladybird processes was 95 MiB with two initial stores versus 103 MiB
with three. The heavy scene still takes roughly 350 MiB. These measurements
do not establish a browser-wide memory advantage over Safari.

The deeper WebGL queue, depth discard, native EAGL, private render target
and shared-Metal-event handoff were slower than the retained path. EGL display
teardown was also dropped. The slower return visit occurs without it. A physical
r55 repeat visit created a new context and a 1024 × 1024 shared texture, not a
CPU readback surface. In a 151-sample stackshot, 46 compositor main-thread
samples waited on the previous frame's ANGLE fence. The return visit can still
fall into the 8–20 submission range. The next substantial graphics target is to
coordinate producer pacing with asynchronous GPU completion without growing the
surface pool or blocking the compositor in the present IPC handler.

With idle-only retirement, a cold start page used about 79 MiB in r54. In a
same-build r55 comparison, the page used 118 MiB after scrolling and settling,
versus 130 MiB with two idle buffers. Both submitted about 60 frames per second
while scrolling. Device-wide Core Animation sampling varied across runs. MDN's
Grid guide rendered and scrolled on hardware with roughly 57 displayed FPS during
the steady portion of its r54 replay. The performance gap and peak memory on
heavy WebGL still need work. An immediately printed site FPS overlay is not a
substitute for compositor submissions or displayed-frame measurements.

The clean **r56** release is installed and was left showing a newly rendered
start page with no inspector or benchmark flags. It passed the physical
texture and depth checks again. A fresh start page used 81 MiB across its
processes. The supported scrolling fixture measured 57 displayed FPS in
Ladybird and 59 in Safari in the same testing session. On MDN's Grid guide,
r56 rendered the page and scrolled, with 43 displayed FPS in the sampled
steady portion compared with 58 on the prior r54 replay. On the live Aquarium
r56 submitted 27 and displayed 26 FPS using 358 MiB. A local replay without the
inspector showed both a slow first visit (8 submissions per second) and a faster
return visit (34). The slowdown does not require the inspector and is not
specific to returning to the page. The site overlay reported 32 FPS during the
slow first visit, which did not mean the screen was receiving 32 frames. The
latest simulator suite was still 6/7 with only the known keyboard test failing.

Local artifacts and exact figures are in
`Build/ipad-tests/performance-20261125/r56-performance-summary.json` and its
sibling files. The signed r56 package is at
`Build/ipad-tests/r56-9r4bm_xy/ladybird-r56.deb`. r48 and r54 are retained as
rollback packages. Superseded packages and owned scratch build trees were
removed after archiving their evidence.
