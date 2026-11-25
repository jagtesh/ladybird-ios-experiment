# Building Ladybird for jailbroken iOS 12

This downstream target builds an arm64 application for an iPad mini 2 on
iOS 12.5.4. It is installed as a rootful jailbreak package under
`/Applications`; it is not an App Store or normally signed iOS application.

The packaging tools do not connect to or modify a device. They copy the input
app into a temporary staging tree, sign that copy, validate it, and atomically
replace the requested output package.

## Host prerequisites

### Monterey VM and iOS 12.4

On an Apple-silicon Mac, download `Xcode_14.2.xip` (build 14C18) using
your signed-in [Apple Developer downloads](https://developer.apple.com/download/all/?q=Xcode%2014.2).
Save the archive in `~/Downloads` or pass its path to the setup script. A
fresh VM import downloads about 18 GB and temporarily caches the expanded base.
Allow about 60 GiB of free host space for provisioning plus space for the host
Ladybird build. The guest uses an 80 GB sparse disk.

From the Ladybird checkout, in zsh:

```sh
read -rs 'LADYBIRD_VM_PASSWORD?Monterey guest password: '; echo
export LADYBIRD_VM_PASSWORD
Meta/iOS/setup_monterey.sh ~/Downloads/Xcode_14.2.xip
export PATH="$PATH:$HOME/.local/bin"
Meta/iOS/test_monterey.py
unset LADYBIRD_VM_PASSWORD
```

The published Cirrus Labs base uses guest account `admin` with password
`admin`. The scripts also support configured SSH key authentication when
`LADYBIRD_VM_PASSWORD` is unset. Setup installs the signed Tart app in
`~/Applications` and links the CLI in `~/.local/bin` if Tart is absent. It
imports the pinned Monterey 12.5.1 image with Tart 2.20, grows the new disk,
starts the guest, and uses SSH to install Xcode, accept its license and finish
first launch. It then installs Rosetta with its license accepted, installs
Apple's signed iOS 12.4 simulator runtime, and creates and boots an iPad Air 2
named `Ladybird iPad 12.4`. A rerun reuses existing components and verifies
the booted runtime. A differently versioned Xcode in the guest requires the
operator to resolve the conflict. `LADYBIRD_VM_NAME` selects the provisioned
VM when a second named environment is needed.

The host test command builds an x86_64 simulator bundle, uploads it to the VM,
installs and launches the actual browser, then runs XCUITest. Separate tests
cover CSS state, JavaScript clicks and an iframe, keyboard submission, and a
real HTTP redirect served by the guest. Inspect `result.json` for per-test
verdicts. Any failed assertion makes the overall command exit nonzero.

The host build requires the pinned Rust toolchain's `x86_64-apple-ios`
standard library, a configured vcpkg checkout and the host simulator SDK.
For an existing simulator build, pass `--app /path/to/LadybirdBrowser.app`.
Use `--vm`, `--user`, or `--udid` to select another configured guest or
simulator. Each invocation creates a directory under `Build/monterey-tests/`
with its host log and exit status. Runs that reach XCTest also retrieve the
guest result JSON, build log, XCTest result bundle and available failure
diagnostics. Open `Interaction.xcresult` with Xcode to inspect the test.
The runner keeps incremental CMake, transfer and XCTest build caches.

### VM display and side-by-side simulator windows

Run `Meta/iOS/vm_display.sh fit` on the host for a custom VM window using
half the desktop width and its available height. The setting takes effect at
the next full stop and start of the VM. `--help` lists three fixed portrait
sizes. To select the guest's 2× mode, run the first command below. To fit two
existing portrait simulators side by side, open Simulator once at that desktop
size, quit it, and run the remaining commands from the checkout on the host.
Replace the two IDs with those reported by the guest. Then reopen the devices
in Simulator. The layout scales both device views and hides their bezels.

```sh
guest="admin@$(tart ip ladybird-monterey)"
ssh "$guest" 'xcrun swift -' < Meta/iOS/vm_hidpi.swift
ssh "$guest" 'xcrun simctl list devices available'
ssh "$guest" 'xcrun swift - LEFT_UDID RIGHT_UDID' < Meta/iOS/vm_simulator_layout.swift
```

### Local interaction regression

With the device build configured and an iPad simulator installed, run
`Meta/iOS/test_interaction.sh SIMULATOR_UDID` from the checkout. Use
`xcrun simctl list devices available` to find the simulator. Pass `--runs 5` to
measure repeated runs. The launcher uses stock CoreSimulator with SIP enabled.

The runner builds the app and helpers, fingerprints the source bundle, reuses
the matching simulator installation, and drives the interaction fixture with
XCUITest. Each run writes timing, build provenance, XCTest results and available
engine traces under `Build/ios-release/interaction-results/`. The first
assertion inspects module initialization before the first tap. Subsequent
assertions use native coordinates and keyboard input.

For an eventual device comparison, preserve the original device bundle used
as the conversion input and its provenance with the results. Compare the same
fixture bytes, build revision and control sequence. Record the iPad model and
OS version alongside the simulator result. The A7 runtime, physical keyboard
interaction, memory pressure and graphics backend need their own device results.

The build and package host needs:

- Xcode's current iPhoneOS SDK, with the deployment target fixed at iOS 12.0;
- the optional iPhoneOS 12.4 SDK for the isolated comparison build below;
- Rust's `aarch64-apple-ios` standard library;
- `ldid`, `dpkg-deb`, `otool`, `lipo`, and `/usr/bin/file`;
- `iproxy`, `scp`, and `ssh` only for an authorized device install.

Install the two packaging tools on this Mac with Homebrew if they are absent:

```sh
brew install ldid dpkg
```

## WebGL 1 readback and frame cadence

From the checkout, run the bounded server and open the printed URL in the
browser under test. Use a distinct run label for each build and trial.

```sh
python3 Meta/iOS/webgl_probe.py --duration 300 > webgl-results.jsonl
```

The server listens on loopback by default. For a physical iPad on the same
network, pass `--bind MAC_LAN_IP` and use that address on the iPad. Keep the
tab visible until the report appears and shows `Upload HTTP 204`. The server
prints newline-delimited JSON for both passes and failures. A connection or
script failure before reporting is not a pass.

Example query for an attached depth renderbuffer at a larger, non-square size:

```text
?run=ipad-depth-01&width=768&height=512&attachment=depth
```

Width and height default to 256 and accept 64–2048. `attachment=texture`
renders into an offscreen RGBA texture and samples it back onto the canvas.
`attachment=depth` also verifies that a later, farther triangle fails the
depth test in a DEPTH_COMPONENT16 attachment. Use `default-context=1` to
test the browser's default context attributes instead of the minimal context.
All modes check asymmetric triangle samples, odd-width padded pixel readback,
and GL errors before timing 120 animation-frame intervals after 30 warm-up
frames. The callback cadence is not a GPU throughput or presented-frame
measurement. Record the build, iPad model, and OS alongside the run label.

## Comparing SDKs on the same iPad

Place iPhoneOS12.4.sdk in `Build/Toolchain/`. Run
`Meta/iOS/build_sdk12.sh probe` to compile and link an A7 device executable
with those SDK declarations and current libc++ headers. The probe checks the
header version at compile time and, when executed, checks that sending to a
closed socket returns EPIPE with SIGPIPE set to its default disposition. Its
device-to-simulator conversion passed on iOS 27.0; hardware validation is pending.
The current linker records SDK 12.0 for this SDK, so inspect the compiler
command's sysroot and the checked header version when verifying provenance.

`Meta/iOS/build_sdk12.sh build` uses a dedicated target triplet and keeps
vcpkg targets, dependency work, CMake objects and Cargo output in
`Build/ios-sdk12/`. The working comparison build lives in `Build/ios-release/`.
Keep the source commit, fixtures and package features matched for a device A/B.

Both configurations use ANGLE `chromium_7258#2` with Metal and minimum iOS
12.0. The pinned upstream source requires SDK 17. The isolated 12.4 triplet
applies a backport that queries Apple families 1 through 5 via each family's
first Metal feature set on the device. Unknown families return false.
`sdk12-metal-probe` verifies the mapping and the responses with a test double.

The strict 12.4 build now reaches the texture implementation. The SDK lacks
`MTLTextureSwizzleChannels` and `MTLTextureSwizzle` used in
`mtl_resources.h` and `mtl_utils.h`. The backend also creates texture views
with a swizzle descriptor. A further port needs to preserve sampled channel
ordering, exercise ANGLE's fallback format paths and verify the resulting
pixels on the A7. A narrower experiment can keep the existing ANGLE archive identical
in both variants, vary the SDK of one suspect component, and compare the same
interaction trace on the iPad. Label that experiment mixed-SDK and record the
reused archive and its build provenance. The strict build stops on the first
incompatible dependency so these experiments stay distinguishable.

## Standard development sideload

To try a regular sandboxed install, use an existing Apple Development identity
and an iOS development provisioning profile that includes the target iPad's
UDID, that identity's certificate and the chosen development bundle ID. See
[Apple's guide to creating a development provisioning profile](https://developer.apple.com/help/account/provisioning-profiles/create-a-development-provisioning-profile/).
The distinct bundle ID keeps the test install separate from an existing
jailbreak installation and its data.

```sh
security find-identity -v -p codesigning
Meta/iOS/run_ipad.sh device \
    --app Build/ios-release/bin/LadybirdBrowser.app \
    --profile /path/to/development.mobileprovision \
    --udid "$IPAD_UDID" --identity "$CERTIFICATE_SHA1" \
    --release 31 --output Build/LadybirdDev-r31.ipa
```

The default bundle ID is `org.ladybird.Ladybird.Dev`. Supply `--bundle-id`
if your profile authorizes a different development ID. The command packages
without modifying the source app, then performs one authorized USB install
through the device's ordinary installation service. Use
`python3 Meta/iOS/package_sideload.py` with the same arguments to package
without contacting the iPad. To install an already packaged IPA once:

```sh
python3 Meta/iOS/run_with_timeout.py 180 -- \
    ideviceinstaller -u "$IPAD_UDID" install Build/LadybirdDev-r31.ipa
```

With `--release 31`, the Home Screen label is **Ladybird r31** and the
bundle version is `31`. Omit the flag to leave the source bundle version
unchanged and use the **Ladybird Dev** label. Open the app to test startup. A valid signature or
successful install does not mean the browser works in the normal iOS sandbox.
This build still needs to start embedded services such as WebContent as child
processes. The development IPA neither grants jailbreak entitlements nor
changes that process model. A successful smoke test must actually render a
page, not just display an icon or open the browser UI.

## Validate and package for a rootful jailbreak

After the iOS build has produced `LadybirdBrowser.app`, create a package without
modifying that build output:

```sh
python3 Meta/iOS/package_deb.py \
    --app /absolute/path/to/LadybirdBrowser.app \
    --output /absolute/path/to/ladybird-ios12.deb \
    --version 0.1.0~ios12.1 \
    --source-date-epoch COMMIT_TIMESTAMP
```

Use the pinned Ladybird commit's Unix timestamp for `COMMIT_TIMESTAMP`. The
same app contents, version, and timestamp produce the same package bytes. The
`SOURCE_DATE_EPOCH` environment variable is accepted instead of the option.

The packager signs every helper before the main executable. Only the helpers
that host JavaScript or Wasm receive executable-memory entitlements. It checks
every Mach-O for an arm64-only iOS deployment target no newer than 12.0 and
rejects links to AppKit, Carbon, WebKit, Sparkle, or desktop Qt. `--no-sign`
exists for packaging diagnostics only and must not be used for a device
package.

Xcode's current CoreMedia stub links targets older than iOS 12.2 to Apple's
Swift 5 compatibility overlays. The iOS build uses `swift-stdlib-tool` to copy
their exact dependency closure into `Ladybird.app/Frameworks`; the validator
rejects any `@rpath` dependency that is absent from that directory.
Each executable searches `/usr/lib/swift` before that embedded fallback: iOS
12.2 and later must use the OS Swift core from the dyld shared cache, while
iOS 12.0 and 12.1 need the bundled core and iOS 12.5 still needs the bundled
CoreMedia overlay.

The iPad icon sizes in `UI/iOS/Icons` are generated from Ladybird's canonical
1024 px artwork in `UI/Icons/macos/app_icon.iconset` and are declared through
the legacy iPad icon keys supported by iOS 12.

Both Ladybird and all vcpkg C/C++ dependencies compile with
`-mcpu=apple-a7`. The A7 implements ARMv8.0, so release validation also scans
the final executables for ARMv8.1 LSE atomic instructions that would otherwise
raise `SIGILL` during allocator startup.

The package contains:

```text
/Applications/Ladybird.app
/DEBIAN/control
/DEBIAN/postinst
/DEBIAN/prerm
```

Inspect it before deployment:

```sh
dpkg-deb --info /absolute/path/to/ladybird-ios12.deb
dpkg-deb --contents /absolute/path/to/ladybird-ios12.deb
shasum -a 256 /absolute/path/to/ladybird-ios12.deb
```

## One authorized Chimera install

Only one session may hold the iPad. Announce that the iPad is being taken for
one install, confirm that no other session owns it, and obtain the person's go
for that attempt. Do not reboot, re-jailbreak, flash, or retry automatically.
If the iPad needs to be unlocked, replugged, or re-jailbroken, ring the DFU bell
once, state the physical action needed in one line, and wait.

The commands below assume OpenSSH is already enabled by the Chimera bootstrap
and its password has been changed from the bootstrap default. Keep credentials
out of shell history, source files, and logs.

Record the connected device and start a USB tunnel in its own terminal. The
wrapper stops `iproxy` after 15 minutes even if it is forgotten:

```sh
idevice_id -l
python3 Meta/iOS/run_with_timeout.py 900 -- \
    iproxy 2222 22 -u DEVICE_UDID
```

In another terminal, copy the package with bounded SSH connection and liveness
timeouts. This is the first command that writes to the device:

```sh
scp -P 2222 \
    -o ConnectTimeout=10 \
    -o ServerAliveInterval=5 \
    -o ServerAliveCountMax=3 \
    /absolute/path/to/ladybird-ios12.deb \
    root@127.0.0.1:/tmp/ladybird-ios12.deb
```

Install exactly once. The outer timeout bounds the host session; the inner
timeout bounds `dpkg` on the device. Read the complete output before deciding
what happened.

```sh
python3 Meta/iOS/run_with_timeout.py 180 -- \
    ssh -p 2222 \
    -o ConnectTimeout=10 \
    -o ServerAliveInterval=5 \
    -o ServerAliveCountMax=3 \
    root@127.0.0.1 \
    '/usr/bin/timeout -k 5 120 /usr/bin/dpkg -i /tmp/ladybird-ios12.deb'
```

Stop the `iproxy` terminal and release the device after the attempt. The
package stays in `/tmp` until its result is understood. Once its logs and
checksum are preserved, remove only that exact file with one bounded SSH
command:

```sh
python3 Meta/iOS/run_with_timeout.py 30 -- \
    ssh -p 2222 -o ConnectTimeout=10 root@127.0.0.1 \
    '/usr/bin/timeout -k 5 15 /bin/rm -f /tmp/ladybird-ios12.deb'
```

## Bounded diagnostics

Capture the launch log before forming a diagnosis:

```sh
python3 Meta/iOS/run_with_timeout.py 120 -- idevicesyslog \
    -u DEVICE_UDID --match Ladybird
```

Also inspect the newest Ladybird crash or jetsam report and list the Ladybird
processes through one bounded SSH command. Do not restart helpers in a loop.

```sh
python3 Meta/iOS/run_with_timeout.py 30 -- \
    ssh -p 2222 -o ConnectTimeout=10 root@127.0.0.1 \
    '/usr/bin/timeout -k 5 15 /bin/ps aux | /usr/bin/grep -i Ladybird'
```

If installation or launch fails, preserve the `.deb` checksum, command output,
syslog, crash report, and the exact Ladybird commit before changing the build.

### One-command iPad runs

Run `Meta/iOS/run_ipad.sh simulator` to provision or reuse the Monterey VM,
build the x86_64 app on the host, install and launch it in the iOS 12.4
simulator, and copy the XCTest results back. The first setup uses Apple's
Xcode 14.2 archive. Set `LADYBIRD_XCODE_XIP` to override the default path in
Downloads. Use the VM authentication described above.

For the separate rootful jailbreak flow on an iOS 12 iPad, use an already
configured arm64 build and select the USB identifier, existing root SSH
identity and a new release number:

```sh
idevice_id -l
Meta/iOS/run_ipad.sh jailbreak-deb --udid "$IPAD_UDID" --identity "$IPAD_SSH_KEY" --release "$RELEASE"
```

The jailbreak run builds the browser and helpers, signs and validates a package,
compares SHA-256 after transfer, installs once, checks the installed version
and opens the app by bundle ID. Its launch smoke test requires a fresh
`about:newtab` load, an accepted frame, and live browser and renderer
processes. Each release has a host directory in `Build/ipad-tests/` containing
the package, build manifest, deployment log, trace and JSON verdict.
