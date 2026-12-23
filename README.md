# EGLO BLE test

Small, local-only Windows diagnostic page for AwoX/EGLO BLE lights.

## Run

1. Make sure Bluetooth is enabled in Windows and close AwoX Smart Control/HomeControl.
2. In File Explorer, right-click `start.ps1` and choose **Run with PowerShell**, or run it from PowerShell.
3. Microsoft Edge opens `http://127.0.0.1:8765/`.
4. Choose **Vyhledat a připojit**, then select the AwoX lamp in the browser's Bluetooth dialog.
5. Review the Device Information and AwoX GATT characteristic list. Use **Číst 1911 (stav)** only if you want to inspect the readable status characteristic.
6. Use **Odpojit** when finished. Press Ctrl+C in the PowerShell window to stop the local server.

If several lights have the same BLE name, temporarily switch off the other lights using their normal wall switches to identify one lamp. Do not reset or unpair them.

## Retrieve mesh data (optional, one-time cloud use)

### Browser page

`mesh-import.html` is a standalone mobile-friendly import page. After starting `start.ps1`,
open `http://127.0.0.1:8765/mesh-import.html` on the same computer. It sends requests directly
to the selected AwoX HTTPS endpoint only after submitting the form with explicit consent.
There is no backend forwarding, external library, persistent browser storage or third-party proxy.
Passwords are masked; mesh passwords in the result remain hidden until explicitly revealed.
Use the clear button to cancel requests and remove results. Browser password-manager behavior
is outside this page's control.

Safari/Edge must be allowed by the AwoX API's CORS policy, including its custom headers.
Failure does not prove incorrect credentials: browsers cannot distinguish CORS, redirect
rejection and some network failures. The page does not bypass network restrictions.

The existing launcher listens only on loopback. Its `127.0.0.1` URL **will not work on an
iPhone**. No public deployment has been created.

### PowerShell importer

The AwoX account password is not the Bluetooth mesh password. If you choose to retrieve the
mesh credentials from your AwoX account:

1. Open PowerShell in this folder and run:

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\get-mesh-data.ps1
   ```

2. Read the notice and type `CLOUD` to allow a one-time request to the AwoX cloud endpoints.
3. Enter your AwoX account email and password in the local PowerShell prompts. The password
   prompt is masked.
4. The script retrieves the mesh credential and registered device identifiers. It saves them
   to `mesh-data.dpapi.txt`, encrypted using Windows DPAPI for your current Windows account.

The script does not save the AwoX account password or the cloud session token. The encrypted
output is usable only under the same Windows account on the same machine. Keep it private and
do not send it, screenshots of the PowerShell window, or copied credentials in chat. If you do
not want AwoX cloud access, do not run this script.

If import fails, diagnostics distinguish invalid JSON, missing required fields, numeric API
error codes, and an empty device/credential list. JSON returned as text is parsed before use.
Missing `results` is not counted as one record. Raw responses and API error text are never printed.
Non-JSON responses include HTTP status, a coarse content-type category and content length in
diagnostics. Redirects are not followed, so account credentials are not resent to redirect targets.

## Experimental authenticated control (Windows / Edge)

Start `start.ps1`, then open `http://127.0.0.1:8765/control.html` in Microsoft Edge.
`start.ps1 -NoBrowser` starts the same localhost server without opening a browser.
The original diagnostic at `/` is still read-only.

1. Close AwoX, nRF Connect and other BLE clients, including the original diagnostic's connection.
2. For the first test, leave only the selected target lamp powered on; do not reset or unpair it.
3. Choose a target preset, or enter the MAC, mesh ID and protocol manually.
   The presets reproduce the four candidate lights from your account listing, not confirmed model identities.
4. Enter the actual mesh name and **mesh password for the selected service**:
   `mesh` for `.tlmesh.` devices, `zigbee` for `.zigbee.` devices. `(skryto)` is not a password.
   Identical mesh names do not prove identical passwords or cross-protocol relay support.
5. Confirm the target and test consent, then choose the correct lamp in Edge's BLE dialog.
   Web Bluetooth does not expose its MAC. For classic Telink, the entered MAC must belong to the
   actual connected peer because it is used in command encryption. Browser `device.id` is not a MAC.
6. After a `0x0d` login reply, use the single-light On/Off buttons and watch the lamp.
   Only an explicit button click sends a power command; connecting never changes power.
7. Disconnect to discard credentials/session data. Reloading requires entering the password again.

The page uses no cloud requests, browser storage, external scripts or third-party services.
Password input is cleared at connection start; byte buffers are overwritten after use and the session
key is overwritten on disconnect. JavaScript strings and browser password-manager memory cannot be
guaranteed zeroed. Never paste passwords or session keys into chat or diagnostic logs.

The control test implements power on/off and experimental brightness, white temperature and RGB for both
protocol variants. Classic Telink (`mesh`) uses white brightness (1–100%, mapped to 1–127), relative white
temperature (0–100%, mapped to 0–127), RGB colour (`#RRGGBB`, RGB selector 0x04), and separate colour
brightness (10–100%, native 10–100). Connect.Z (`zigbee`) maps both brightness buttons to the same overall
brightness (2–254), white temperature to 153–454 mired, and RGB to hue and saturation using HSL.
RGB colour selection does not change brightness on Connect.Z; use a brightness button separately.
Only Apply buttons send settings; dragging a slider or selecting a colour sends nothing.
Each action sends a single command and does not automatically power on the lamp or change another setting.
Turn it on first. An RGB white colour is not the tunable-white LEDs. Actual temperature endpoints and
device support remain unverified, so the UI labels a relative position.

It sends a 17-byte authentication frame on UUID 1914 and commands only on UUID 1912
(20-byte classic Telink or 17-byte non-Telink Connect.Z).
No OTA, credential changes, clock/schedule writes, broadcast control, group configuration or notification
subscription is attempted. This avoids the missing-CCCD problem described for some Connect.Z firmware.
Rejected or failed operations explicitly invalidate the session; there are no automatic command retries.
Concurrent commands are rejected rather than queued; completed writes have at least a 340ms gap.

A successful GATT write is **not** confirmation that a lamp obeyed. The visual-confirmation button only
records your observation. The user physically verified login and manual classic Telink on/off on
**LED u Domika**, and confirmed on/off on **Tollos**. Brightness, white temperature and RGB still
require a physical test on Tollos.
Other lights, group reliability, relaying, automatic state confirmation and exact firmware compatibility
outside that observed power test remain unverified.

### Local tests and protocol provenance

Open `http://127.0.0.1:8765/control.tests.html`. The tests automatically replace BLE access with mocks,
use only synthetic credentials, and check complete authentication/power vectors, UTF-8 byte limits,
classic brightness/temperature/RGB packets and boundaries, invalid input handling,
Connect.Z setting packets, the exact minimum command interval, rejection/cancellation, and session cleanup
after disconnect or timeout.
AES is provided by Web Crypto: encrypting one CBC block with a zero IV yields the ECB block used by
the protocol; its padding block is discarded. No custom AES implementation or dependency is installed.
The NIST AES-128 vector and independently computed .NET AES-ECB protocol vectors verify this behavior.

Protocol descriptions consulted (hardware compatibility is not inferred from these):
- [Classic Telink framing](https://github.com/Leiaz/python-awox-mesh-light/blob/491bf8414f493ee6b1221dec20d03c0984bc0048/awoxmeshlight/packetutils.py)
- [Non-Telink handshake and frames](https://github.com/paul-schoettl/awox-mesh/blob/cc685e701aa24ebd93c3e90fc9a57012d5637544/docs/protocol.md)
- [Connect.Z hardware limitations and pacing](https://github.com/paul-schoettl/awox-mesh/blob/cc685e701aa24ebd93c3e90fc9a57012d5637544/docs/hardware.md)

## Safety and scope

- The original diagnostic page is served only from the local computer and contains no cloud requests.
- The diagnostic page does not request, store, or transmit AwoX account or mesh credentials.
- It does not write to any BLE characteristic or send light-control commands.
- It remains a read-only GATT diagnostic. The separate experimental control page requires explicit consent,
  mesh credentials and the correct target address; exact firmware compatibility still needs a physical test.

The page uses Web Bluetooth and requires a Chromium-based browser with Web Bluetooth enabled. No Python, Node.js, .NET SDK, or package installation is needed.

## iOS application and GitHub Actions build

The native project is `ios/EGLO.xcodeproj`. Its app icon is in
`ios/EGLO/Assets.xcassets/AppIcon.appiconset`; the iOS build workflow checks that the
compiled app includes it. The app opens on a Home screen with tiles for
paired lights and groups. Each tile has separate circular On and Off icon buttons rather
than a toggle, so they also work when the current state is unknown; opening a tile
shows brightness, white temperature and colour controls. Groups have matching Home tiles
and controls. Use **Importovat světla** to open the imported AwoX list and library tools.
Select the correct AwoX Smart Control or HomeControl endpoint, and submit your account email and
password to import lights and mesh credentials directly from AwoX over HTTPS. The request
is explicit, redirects are rejected, and the account password and cloud session token
are not saved. Mesh credentials, imported device data, groups and BLE associations are
stored together in the iOS Keychain with `AfterFirstUnlockThisDeviceOnly` protection (readable by
automations while the phone is locked, but only after the first unlock following a restart): they
are not migrated to another device through a backup. Import is not repeated on launch;
use **Aktualizovat z AwoX cloudu** to refresh the list. A failed import leaves the old
library intact. Refresh removes group members no longer present in the returned list.

The app declares a launch screen so iOS uses the device's native screen size rather than
the legacy compatibility viewport. The library, import and pairing screens use full-screen
presentations, while controls still respect the notch and home-indicator safe areas.
The Home, light and group controls, and library use a light grey background, white cards
and a shared teal accent. Their layouts adapt to screen size and accessibility text settings;
the example colours and values in design previews do not represent actual light state.
The build workflow checks the generated launch-screen entry. Verify the resulting build
on the iPhone, including rotation and larger accessibility text.

On iOS 18 and later, add **Otevřít EGLO** to Control Center by opening Control Center,
touching and holding an empty area, choosing **Add a Control**, and selecting EGLO.
The control only opens the app; it does not connect to or control lights in the
background. The app itself remains compatible with iOS 16 and later.

iOS does not expose a peripheral's MAC, and BLE names need not be unique. The imported list
marks paired lights. Selecting an unpaired light opens Bluetooth pairing; the scan list is
started automatically and includes nearby BLE devices even when their names or advertised
services do not identify them as AwoX; identifiers already assigned to other lights are
excluded. The list can therefore include unrelated devices. If nothing is found, the screen
shows a message and Bluetooth status. Confirm the intended
physical light before pairing; leave only that light powered on for the first mapping and
do not reset it. After successful authentication the app remembers the iOS peripheral
identifier. Use **Odpárovat** next to a paired light (or swipe it) to remove its association
from this app and disconnect it. This does not reset the light, remove it from its AwoX
network or delete it from groups; it can be paired again.

On launch, the app opens persistent BLE sessions for associated lights. If a lamp is
temporarily unavailable, the app keeps scanning for its remembered peripheral and retries
when it becomes visible while the app is active. When the app moves to the background, it
stops scanning, cancels pending operations and releases its BLE connections, including an
in-progress pairing. This allows other apps to connect after iOS and the lamp complete the
disconnect. On returning to the foreground it reconnects remembered lights; a pairing in
progress must be started again. A competing app may still hold a lamp's connection, so
reconnection is not guaranteed until that app releases it.

Experimental status readback requests a fresh snapshot after authentication (including
launch and reconnection) and once after the complete command queue has drained followed by one second of inactivity.
Multi-setting scenes and white-mode changes finish before that inactivity interval begins.
There is no periodic polling. New commands cancel the pending snapshot and suppress
incoming reports from the time they are queued until the inactivity interval ends, so
delayed replies cannot overwrite settings being adjusted.
Outside that interval, unsolicited status notifications are applied without sending any
query. Reports also update the session's known colour mode when another controller changes it.
Like the Telink iOS SDK, the app subscribes to characteristic `1911` as soon as it is
discovered (when it advertises notifications). After login and before every status query it
writes `0x01` to `1911`, as the Telink SDK and the Connect.Z reference client do. Telink
then sends a broadcast `0xDA` query; `0xDB` and `0xDC` replies are decrypted, checked and
matched to the light's mesh address. Connect.Z sends a broadcast `0x0A` query and decodes
`0x80`/`0x82` notifications. Reports from other mesh devices are ignored. If no notification
arrives within three seconds and `1911` is readable, the app reads it directly once.
Commands can be sent while the app waits for a reply.
If a status operation is already in progress, a new command cancels its remaining steps
and any direct-read wait. Only an already submitted GATT write must finish before the
command can reuse the write continuation; the normal 340 ms write gap still applies.
The readings are applied to the power controls and light settings automatically. Connect.Z responses provide
power/mode, brightness and either white temperature or colour; the app maps those values
into the same controls used by Telink. Group settings are prefilled only when all members
have matching readings. A read failure or disconnection makes the power state unknown; no
successful write is treated as confirmation. Notifications can update a snapshot without
polling; controls retain their last values if readback is unavailable.
Changes from another controller are visible only if the lamp
reports them; otherwise refresh manually. Failed snapshots are reported and do not start
a repeating retry loop.
Some Connect.Z models lack the standard notification descriptor; Core Bluetooth does not expose the
low-level notification registration used by Linux gatttool. For those models the app reports
readback as unavailable rather than treating a write or an unrelated read as confirmation.
Even on other models, readback must be verified on the intended iPhone and firmware.

Each light screen has a collapsible **Diagnostika stavu** section listing the last 40
status events: `1911` properties, CCCD presence, notification subscription result, sent
queries, received status packets and reports ignored during adjustment. Undecodable packets
include their raw bytes and the decrypted payload (light state only; no session key or credentials). Use
**Kopírovat diagnostiku** to share the log when readback fails.

Readback behavior is based on [AwoX Telink status handling](https://github.com/fsaris/home-assistant-awox/blob/main/custom_components/awox/awoxmeshlight/__init__.py),
the [ESPHome Telink implementation](https://github.com/fsaris/EspHome-AwoX-BLE-mesh-hub/blob/main/components/awox_mesh/mesh_connection.cpp),
and [Connect.Z observations of the vendor app](https://github.com/paul-schoettl/awox-mesh/blob/main/docs/protocol.md).
The original app itself is not included in this repository.

Create and edit groups under **Importovat světla**. Groups appear in their own Home section.
Group commands are sent concurrently to currently connected members without waiting for
unavailable or unpaired members. Reconnection continues independently, and newly reconnected
members receive subsequent commands; missed commands are not replayed. The app reports
partial failures, but Bluetooth scheduling and device firmware prevent guaranteeing
simultaneous reaction or successful delivery. Check the lights after a group action. The
group screen fills shared power/settings controls
only when the members agree. It does not average differing values. The light and group screens
have no status text rows, so changing readbacks never move the layout.

The bottom of each **Bílé** and **Barevné** tab lists shared scenes for that mode. Set or
read the brightness and white temperature / RGB colour, then use **Uložit aktuální nastavení
jako scénu** and enter a name. Scenes are stored in the same local Keychain library and
remain available after restarting the app and refreshing the cloud import. They are shared
across every light and group, not tied to the light on which they were created.
Tap a scene to send its brightness and temperature / colour to the selected light or
connected group members; this does not automatically turn lights on. Use the trash button
to remove a scene everywhere. A failed setting stops the remaining scene commands for
that member and is reported using the existing single-light/group error handling.

### Widgets, Siri and automations

- **Widget** (small/medium): touch and hold the Home Screen, add EGLO **Scéna světel**, edit it and choose a
  light/group and a scene. Tapping runs the scene without opening the app (power on, then the scene). The
  background follows the scene colour (RGB colour, or cool-to-warm for white scenes). The widget's choices come from
  a non-secret snapshot (names and scene colours) in the App Group `group.cz.eglo.lights`. The widget briefly shows
  the delivery result, including partially available groups. Credentials stay in the
  Keychain and BLE runs in the app process. Sideloading tools must support App Groups, otherwise the extension
  may not install or the pickers stay empty (the widget then says so). With a free Apple ID in Sideloadly, keep
  app extensions enabled in the advanced options; a paid developer account or AltStore/SideStore is more reliable.
  iOS requires an unlocked device for widget buttons.
- **Siri/Shortcuts**: the action **Spustit scénu** takes a light/group and a scene; "Run <scene> with EGLO" works out
  of the box. For your own command, add the action in the Shortcuts app and name the shortcut; its name is the
  phrase. Siri does not accept Czech phrases for App Shortcuts. The intents are compiled only into the app (not
  the widget extension), so iOS runs them in the app process, launching it in the background when needed, also
  with the phone locked. The library is stored with `AfterFirstUnlockThisDeviceOnly`; items saved by older
  builds are migrated on the next unlocked launch. After a restart the phone must be unlocked once. Unlike in the
  app, the lights are not connected yet when Siri runs, so a run connects only the targeted lights (in parallel,
  retrying a hung connection after 5 s and giving up on an unreachable one after 20 s). To make a group light up
  at once, lights that become ready within 0.5 s of the first one all receive the scene together. Lights still
  connecting then get 4 more seconds and receive the scene as soon as they connect; after that the run ends.
  If the last lights are unreachable, Siri reports them as unavailable. The intent succeeds (fully or partly)
  when at least one light was reached.
- **Automation plans** (**Moje světla → Automatizace**): stages with a start time, target brightness and either a
  white temperature or an RGB colour (switch **Bílé/Barevné** per stage) and a smooth transition length. A stage
  ramps from the light's current values (read over BLE) to the
  targets; a later wake-up resumes the ramp using elapsed time. If the light is currently in another mode
  than the stage, the stage is applied directly. The app requests a follow-up wake-up (background refresh and
  processing tasks) during an
  unfinished ramp and checks reachability periodically otherwise. It queues a BLE connection only for lights
  not known to be reachable and releases the connection after each run. Once it detects a light return after an
  outage, it restarts the active transition. A quick power cycle between checks can go unnoticed.
  iOS does not guarantee the timing or delivery of background wake-ups: a ramp may pause or jump ahead.
  A Shortcuts personal automation (Time of Day, *Run Immediately*) with **Použít plány světel** is the only
  way to run a plan at an exact time while the app is not running; create one for each stage start.

On/Off, brightness, relative white temperature and RGB use the classic Telink and Connect.Z
packet formats. The single brightness slider uses the selected **Bílé** or **Barevné**
tab. On iOS, Connect.Z white temperature maps 0–100% to 153–370 mired (approximately
6500–2700 K) in both commands and readback, rather than using the unsupported 454-mired
endpoint that made the warmest setting read back as 72%.
Selecting a tab alone sends nothing. Changing white brightness sends brightness first alongside
the other group members. When switching from colour, Telink and Connect.Z also receive the
selected white temperature; if it is unknown, the midpoint (50%) is used. Telink also receives
temperature on the first white adjustment when its mode is unknown, but not when it is already
known to be white. For Connect.Z, the first white adjustment and selecting the white tab
reassert white mode; subsequent brightness gestures avoid repeating the temperature command
while the session's last commanded mode is white.
Connect.Z readback is best-effort, so changes from another controller may not be detected;
tap **Bílé** before adjusting brightness to reassert white if state is unavailable. For groups, the selected brightness
mode applies to all members. The slider supports white brightness from 1–100% and colour
brightness from 10–100%; readback below those limits is shown, but setting such a value
is rejected. Connect.Z uses the same brightness command for both modes after that
white-mode adjustment.
The colour wheel displays the read RGB colour and selects a fully saturated colour when
changed. Brightness, white temperature and colour settings are sent when their controls
are released, not while dragging. The existing minimum 340 ms per-light write interval
is preserved.
Settings do not automatically power on the
light. A successful GATT write is not confirmation that a light
reacted. These settings, cloud import, persistence and concurrent group operation still
need an iOS build and physical verification on the intended devices.

The GitHub Actions workflow runs fixed protocol-vector tests in an iOS Simulator before
uploading the IPA. These tests cover login/session-key derivation, both power packet
variants, setting and synthetic Telink status packet vectors, cloud mapping, input validation, BLE pairing filtering
and dispatch to available members when a group member fails; they do not simulate BLE
hardware, Keychain persistence or prove that a particular lamp responds.

The workflow at `.github/workflows/ios-build.yml` runs on GitHub's `macos-latest` runner
when code is pushed to `main` or when manually started from the Actions tab. It builds
the iOS app without signing and uploads `EGLO-unsigned.ipa` as the
`eglo-ios-unsigned-ipa` workflow artifact for seven days. Download the artifact from the
completed workflow run on GitHub. App and Control Center extension versions are set
together in the project build settings; the workflow checks that the generated bundle
versions match.

The IPA is unsigned and is not directly installable from the artifact as-is. For personal
testing, use a sideloading tool on Windows to sign and install it with an Apple account;
free-account provisioning may expire after seven days. TestFlight and App Store releases
require an Apple Developer Program membership, valid signing credentials, and a production
review/release workflow. Replace the sample bundle identifiers `cz.eglo.lights` and
`cz.eglo.lights.control` before publishing; the extension identifier must use the app
identifier as its prefix.
