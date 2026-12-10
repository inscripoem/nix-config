# Remote desktop on briefcase

Hermes streams the greeter login screen and the active desktop to
Moonlight / Artemis / Hestia. Both the pre-login greeter and the logged-in
user service use niri's direct `wlr-screencopy` path. This avoids an XDG
Portal screen-share approval that cannot be clicked on a headless output and
avoids the KMS DMA-BUF import failure observed as `EGL_BAD_MATCH (0x3009)`
on this host. Tailscale provides remote connectivity.

Hermes replaced Sunshine on 2026-11-11 after a pilot verified input, video
quality, and bidirectional text clipboard sync against the existing client
fleet. The swap was direct — the Sunshine capability module was deleted, not
kept behind a runtime switch — because `~/.config/sunshine` (old state) and
`~/.config/hermes` (current state) are independent directories and Hermes
seeds its pairing certificate from the Sunshine one on first start, so a
rollback is just `git revert` + `nhs switch`.

## 1. Configuration

| Source | Responsibility |
|---|---|
| [Hermes capability](../modules/nixos/capabilities/hermes.nix) | System/user service handoff, polkit rule, firewall ports, declarative settings (`capture`, `virtual_display_backend`), greeter wrapper, watchdog, uinput + udev rules, wl-clipboard for clipboard sync |
| [Hermes package](../pkgs/hermes/default.nix) | Upstream 0.8.0 source build: mcpp workspace over a reconstructed `.toolchain`, bun for the web UI, static Boost 1.92 and the vendored ffmpeg archives; updated by `scripts/update-versions.sh --only=hermes` (the mcpp bundle has its own `mcpp` target) |
| [Display managers](../modules/nixos/desktop/display-managers.nix) | greetd + Dux Greeter (niri greeter session) and default `niri` session |
| [WiFi profiles](../modules/nixos/capabilities/wifi-profiles.nix) | NetworkManager connections available before login |
| [Tailscale capability](../modules/nixos/capabilities/tailscale.nix) | Tailnet connectivity |

X11 was originally selected during NVIDIA/Wayland problems, when capture
ran over XShm and the greeter's X server was the only pre-login capture
target. With KMS capture the greeter backend no longer constrains capture,
and the X11 SDDM greeter has been replaced by greetd + Dux Greeter (the
DMS-native login screen inside a niri greeter session). See
`modules/nixos/desktop/display-managers.nix` for the session-enumeration
notes (XDG_DATA_DIRS via greetd's source_profile handling).

Why Hermes over the alternatives (host side): KRDP has no NixOS host path
and is Wayland-only; RustDesk has no NixOS *host* module (only the relay
server) and its unattended service needs a sudo+setuid wrapper under
NixOS; Parsec has no Linux host at all; krfb is CPU-only and too laggy for
HK<->SZ. Sunshine itself lost to its own fork lineage on the pilot's three
criteria: clipboard sync (Artemis control-stream extension, host side via
wl-copy/wl-paste), image quality at equal codec/bitrate (VBR with
single-frame VBV, zero-copy GBM/dmabuf capture), and the reference-client
roadmap (Artemis/Hestia).

## 2. Service handoff

1. greetd starts the Dux Greeter session on VT1 (a niri compositor running
   the greeter UI). System service `hermes-greeter` runs as root after
   `display-manager.service`, waits for the greeter user's Wayland socket
   (deadline 180 s), then waits until the compositor's IPC reports at
   least one output (niri binds its socket before the DRM scan finishes,
   and Hermes initializes its wlr capture once per process — starting
   against an output-less socket streamed "no display" until handoff,
   observed 2026-11-12), and captures the greeter through `capture=wlr`.
2. Artemis/Moonlight connects and displays the greeter. The user logs in
   through Dux Greeter; PAM (`greetd` service) can unlock the desktop
   keyring normally.
3. greetd starts the chosen graphical session (niri, or Plasma Wayland),
   which brings up user service `hermes`. Its `ExecStartPre` stops
   `hermes-greeter`, then the user service takes over streaming and
   audio.
4. On logout, the user service's `ExecStopPost` starts `hermes-greeter`
   again.

Both services use the same user's Hermes configuration directory, sharing
pairing identity and web-UI credentials. Expect a short disconnect during
handoff; reconnect behavior depends on the client. A polkit rule allows
members of `users` to manage the specific system service.

### Auto-login (disabled since 5a0ea52)

`services.displayManager.autoLogin` was enabled from 2026-11-17 until
5a0ea52, when it was turned off so greetd's PAM stack receives the login
password and unlocks the keyring (see
`modules/nixos/desktop/display-managers.nix`). With auto-login on, greetd
writes the `niri.desktop` `Exec=` into `settings.initial_session` and never
starts the greeter: steps 1, 3 and 4 above do not apply, `hermes-greeter` is
not defined (`lib.mkIf` on the same option), and the user-level `hermes`
service is the only stream host.

The trade-off is the login keyring: greetd's PAM stack runs without an
authtok, so gnome-keyring starts locked and the first libsecret consumer
raises the GCR prompt (`org.gnome.keyring.SystemPrompter` →
`gcr-prompter`, D-Bus activated from the gcr closure). The keyring password
is deliberately unchanged, so removing the auto-login block restores
PAM-based unlocking without any migration.

The greeter wrapper probes the first connected DRM connector (mirroring
niri's alphabetically-first placement of the greeter UI) and passes it as
`output_name`; an unmatched probe degrades to Hermes' first-monitor
default. The greeter unit sets `RestartPreventExitStatus = 1`: the wrapper
exits 1 when the greeter session has no Wayland socket (user-session
handoff/logout), and restarting that state every five seconds caused a
DRM/capture restart storm — the unit stays failed until the handoff
explicitly starts it again.

`virtual_display_backend = none` streams the session's own output.

Upstream's `--prelogin` pre-login streaming is available behind
`modules.capabilities.hermes.prelogin`: the user unit binds
`default.target` (linger) instead of the graphical session and the
greeter/user handoff is not defined, so one client connection carries from
the login screen into the desktop. The boot service reaches the Hermes-KMS
render node through the capability's udev rule (`GROUP="render"`), so the
upstream session-pool broker is not needed on this host. Virtual gamepads
need `/dev/uhid` as well: the capability loads `uhid` at boot and gives the
static node `GROUP="uinput"` (the stream user is a member), because a
prelogin process has no seat uaccess ACL and the unloaded module otherwise
leaves the node root-only. Tested here on
greetd + dms-greeter (niri): the login screen streams and the connection
carries through login; the greeter renders at its own niri scale (1 on the
4K virtual output), and the user session's DMS scale applies afterwards.
A Hermes started before the session has no `WAYLAND_DISPLAY`; after the
last client disconnects, the session watcher re-execs it into the user
manager's environment (upstream's design). Until that happens Hermes' own
app list and clipboard are unavailable, and the absolute-input geometry is
refreshed from the session once its display becomes visible. At the
greeter itself it cannot see the greeter compositor's layout (different
user/socket), so absolute input uses output-local coordinates; with the
virtual output as a second monitor the pointer is offset until login
(observed 2026-11-28: "Could not resolve compositor geometry" at 21:59:53,
resolved to 1920,0 in 3840x1080 at 22:00:07). This tree publishes that
geometry: a dms-greeter helper spawned by the greeter niri writes the
Virtual-1 offset/envelope to `/run/hermes/greeter-geometry`, and
`greeter-geometry-fallback.patch` uses it when compositor geometry is
unavailable. If the helper fails, use the client's relative-mouse mode at
the greeter. Rollback:
`prelogin = false`, then `nhs switch`.

The streaming CLI is installed as `hermes-stream`, not `hermes`: the Nous
Research AI agent in the user profile installs a binary of the same name
and looks itself up with `which("hermes")`, so it keeps the bare name.
Upstream's readiness text ("Run `hermes --prelogin enable`") refers to the
FHS name; here the command is `hermes-stream --prelogin status`, and the
NixOS option replaces what `enable` would set up.

## 3. Virtual display (hermes-kms) — a second 4K monitor under niri

The out-of-tree DRM/KMS virtual-display driver is packaged
([pkgs/hermes-kms](../pkgs/hermes-kms/default.nix), v0.4.1, builds against
the host kernel) and wired behind
`modules.capabilities.hermes.virtualDisplay.enable` — **on since the
A380 swap (2026-11-27)**.

Two compositor-side fixes were required to make the virtual card usable
under niri, shipped as
[pkgs/niri-hermes-fallback.patch](../pkgs/niri-hermes-fallback.patch) and
a per-profile primary render node pin
(`modules.hardware.primaryRenderDevice`, set by each GPU profile in
`hosts/briefcase/gpu/`, consumed by the shared niri config via osConfig):

1. Smithay's multigpu model needs a per-device EGL/GLES renderer on every
   secondary DRM device with an enabled output, and Mesa has no DRI driver
   for the virtual card — the connector used to be dropped outright. The
   patch degrades such devices to display-only (primary allocator, direct
   PRIME scanout) when plane format negotiation fails.
2. radeonsi's EGL does not list Linear among its dmabuf render formats
   (iris does), so the display-only path's linear restriction filtered to
   an empty set on AMD. The patch synthesizes 8-bit linear entries for
   display-only devices.

Verified end-to-end on the A380 (2026-11-27): HERMES-1 created at the
client's resolution as a real niri output, scanout working, and
**Hermes-KMS zero-copy capture at 1920x1080@60 captured, converted and
encoded by VAAPI (iHD)** — no CPU-copy needed on Intel.

On radeonsi (WX 5100 era, 2026-11-12) the same stack stopped one layer
short: the display-only path worked up to scanout, but both capture paths
failed on the re-exported linear scanout buffer — zero-copy failed
radeonsi EGL import (`EGL_BAD_ALLOC 0x3003`), CPU-copy failed
`mmap EPERM`. That is a radeonsi/Mesa-side limitation (iris lists Linear,
radeonsi does not; the hermes-kms driver ships a dedicated test,
`hermes-imported-scanout-test`, for this exact flow), documented here for
anyone on AMD hardware: keep `virtualDisplay.enable` off there, and an
Intel render GPU unlocks the whole feature.

### Electron/Chromium and the virtual-output hotplug (known issue)

Hermes creates and removes the Hermes-KMS virtual output per client
session (and can retain a paused session's output after a client quits).
Each change is a DRM hotplug. A running Electron app (1Password,
2026-11-28) was left on its Crash Reporter singleton; because that dialog
opens on another output, the symptom reads as "the launcher does nothing".
Controlled tests on 2026-11-28 held Virtual-1 with hermes-kmsctl and ran
a disposable Chromium 157 Wayland window and a disposable Electron 43.8.3
app; removing the wl_output global with `niri msg output Virtual-1 off`
did not kill either process (they moved to DP-3), so fatal global removal
is not generic to Chromium/Electron. The retained 1Password minidump from
00:39 is SIGTRAP on the main thread at a 1Password/Electron frame called
from GLib's main-context dispatch; no Wayland/Ozone frame was resolved
(1Password ships no symbols), so the hotplug attribution is unconfirmed.
The X11 mitigation is conservative. As of 2026-11-28 1Password runs Wayland again
(`--ozone-platform=wayland`) on the 1080p profile; the X11 flag was
removed after the old crash report was moved and no new SIGTRAP occurred
at login or stream start/end. Restore `--ozone-platform=x11` if the crash
recurs. A stable connector was investigated on 2026-11-28. The DRM connector is
already persistent; the hotplug is the compositor's `wl_output`. niri's
`off` and wlr-output-management `DisableHead` remove the output and destroy
the global, so `initial_enabled=1` plus an `off` block does not keep it.
Hermes also disconnects boot-enabled unowned outputs and closes its owner fd
on the prelogin re-exec, and the driver has no "disabled but connected"
mode. A stable global therefore needs either an always-enabled Virtual-1
(a permanent second monitor) with Hermes/driver owner-fd retention and a
DMS filter for the Hermes KMS head, or a niri patch that retains a disabled
output. The per-session hotplug plus the XWayland mitigation above remains
the working setup; a 1080p virtual profile is the no-4K compromise for X11
scaling.

### Second-monitor model

The virtual output is used as an ordinary second monitor, not a
whole-desktop takeover: niri keeps the physical output enabled, the
virtual output sits beside it, and the desktop configuration owns its
mode, position and scale (a 4K surface at 2x gives the 1920x1080 logical
desktop used here). The client streams that output. Window placement
follows niri's focus; set "Focus at startup" for the virtual output so
session autostart lands there, and use an
`open-on-output "Virtual-1"` window rule for apps that must always appear
on the remote screen. Existing windows can be moved once with
`niri msg action move-workspace-to-monitor Virtual-1`.

`capture = "wlr"` in hermes.conf is the fallback for streaming an output
the session already has; a virtual output is matched by name and always
captured through KMS (zero-copy DMA-BUF on the A380, encoded by VAAPI).
The absolute-input geometry is read through wlr-output-management (kscreen
and Mutter were the only supported backends) and refreshed every two
seconds while streaming, so a scale or position change — or the user
session appearing after Hermes started — republishes the touch port
instead of leaving the pointer on stale coordinates.

## 4. Clipboard sync

Text-only, bidirectional, through the Apollo control-stream extension
between Hermes and Artemis-family clients. The host side shells out to
`wl-copy` / `wl-paste` (wl-clipboard, installed system-wide by the
capability module); niri provides the wlr data-control protocol they talk
to. The 64 KiB cap and `text/plain` type mean images and file transfers do
not sync — copy text, or use a real file-transfer channel.

The helpers are runtime PATH lookups, and NixOS gives every systemd unit a
fixed default PATH that excludes the system profile. The capability module
therefore appends `wl-clipboard` and `xclip` to both Hermes unit paths.
Hermes prefers `wl-copy` / `wl-paste` whenever `WAYLAND_DISPLAY` is set
(XWayland included) and falls back to `xclip` only in a real X11 session.
Without the helpers on the unit PATH, `clipboard_available()` is false and
both directions fail silently; `/api/hestia/v1/capabilities` reports
`"clipboard_sync": false`.

On the client side, clipboard sync requires an Artemis-family client:
Artemis (Android), Artemis Desktop (Windows/macOS/Linux, wjbeckett's
moonlight-qt fork), or Hestia (Linux). Generic Moonlight streams video,
audio, and input but has no Apollo extensions — no clipboard, no
permissions UI.

## 5. Client permissions (read this before "the stream is broken")

The FIRST client ever paired receives full permissions; every later
pairing defaults to View Streams + List Apps only — no mouse, keyboard,
launch, or clipboard permission. The symptom looks like a broken stream:
the picture freezes (no input → no desktop damage → damage-driven capture
emits no frames) and input is dead, while a full-permission client on the
same host works fine.

Fix per client: web UI (`https://HOST:47990`) → Clients → grant; or patch
the `perm` field in `~/.config/hermes/hermes_state.json` while Hermes is
stopped (the running process rewrites that file on exit). Full-permission
value used by this fleet's clients: `119480064`; a fresh pairing gets
`50331648`.

## 6. Network and pairing

WiFi credentials are supplied by SOPS to NetworkManager system connections,
so the network does not wait for a user keyring unlock. See [secrets](secrets.md)
for the current fields and recipient setup.

After the user activates the configuration:

1. Confirm Ethernet or WiFi and Tailscale are available before login.
2. Open Hermes' management UI at `https://HOST:47990` and set its
   credentials (first start migrated Sunshine's web-UI credentials).
3. Add the host's Tailscale address in the client and approve its pairing
   PIN through Hermes' UI.
4. Connect to the greeter, log in, and reconnect after handoff if
   necessary. Then check §4 — a freshly paired client is view-only.

Hermes UI credentials manage the server; clients use pairing, and the
greeter still requires the operating-system login password. Note the
greeter session has no fcitx5, so the password must be typeable on a plain
US keyboard layout.

Firewall ports (module-managed): TCP 47984 (HTTPS pairing/API), 47989
(HTTP/RTSP), 47990 (HTTPS web UI), 48010 (RTSP); UDP 47998/47999/48000
(video, control, audio). mDNS discovery rides the lan class's avahi
instance.

Settings are declarative (`hermesSettings` in the capability module); the
generated file is passed explicitly to both services. Review both command
lines after changing capture or output settings.

## 7. Troubleshooting and validation

**Startup hang**: either service can hang mid-init without exiting (port
47984 never binds), so `Restart=on-failure` never fires. A timer-driven
watchdog (`hermes-watchdog.timer`, every 2 min) restarts whichever
service — user or greeter — is active, unready, and older than 120 s.
"Ready" means a TLS handshake with 47984 completes: the pairing port
requires a client certificate, so the probe looks for OpenSSL's
`CONNECTION ESTABLISHED` rather than a successful request. A bare TCP
connect is not sufficient — see the accept-loop wedge below. Recovery is
automatic within ~4 min; the journal line to look for is
`watchdog: ... unready past 120s (47984 TLS handshake failed), restarting`.
Manual recovery: `systemctl --user restart hermes`. A service that is
*inactive* is left alone by design — auto-restarting cannot fix a broken
unit; check the unit file and the last evaluation instead. After the
greeter wrapper exits 1 (no Wayland socket), `hermes-greeter` stays
*failed* by design (`RestartPreventExitStatus = 1`) until the handoff
starts it.

**Tray "Open Hermes" does nothing**: the tray menu item and the PIN pairing
notification run `xdg-open` (`misc.cpp`), so the unit's restricted PATH must
carry `pkgs.xdg-utils`. The user unit appends it; the greeter unit does not
(root, no session bus, no tray). If a click still does nothing, check
`journalctl --user -u hermes`: no `Opening UI from system tray` means the
tray event never reached Hermes; the event followed by
`Couldn't open url [https://localhost:47990]: ... No such file or directory`
means the running process still lacks xdg-open in its PATH (restart the unit
after switching).

**Port conflict at the greeter handoff** (observed 2026-11-26 19:19): the
user service can start while 47984/47989 are still held. Hermes treats the
bind failure as fatal — `Couldn't start http server on ports [47989,
47984]: bind: Address already in use` — raises its shutdown event, and
then stays alive with only 47990 serving. `systemctl --user is-active`
still says `running`, while Artemis and Moonlight see the host as
unreachable; the fatal line is in `~/.config/hermes/hermes.log`, and
`ss -ltnp` shows which ports are missing. A fixed pause after stopping
the greeter is not enough (the failure above happened 6 s after the
greeter had been deactivated). The user unit's `ExecStartPre` therefore
waits up to 30 s for 47984/47989/47990/48010 to stop listening, then
starts Hermes; if a holder remains, it prints the listener list and fails
the unit instead of leaving a half-dead process. Manual recovery is
`systemctl --user restart hermes`; `Restart=always` also recovers this
shape once the process is torn down, and the watchdog covers the
still-alive wedge below.

**Port conflict after the prelogin session re-exec** (observed 2026-11-28
14:23): the session watcher's `execve` into the user manager's environment
can reach the HTTP bind before the old image's listening sockets are
released. The new image logs the same `Address already in use` fatal, but
this path exits 0; the user unit's old `Restart=on-failure` then left it
inactive and the host unreachable until a manual start. The user unit now
uses `Restart=always`: the fresh process binds once the inherited sockets
are gone, about five seconds later. The underlying cause — listening
descriptors surviving the exec because they are not `CLOEXEC` — is still
open; a source-level fix would close or mark them `CLOEXEC` in the restart
path.

**HTTPS accept-loop wedge** (observed 2026-11-17 21:59–22:18): the 47984
listener stays bound but stops accepting, so TLS handshakes get no
reply while 47989 (HTTP) and 47990 (web UI) keep working. Clients report
the pairing port as blocked; the host is unreachable until the service
is restarted. `ss -ltn` shows the 47984 listen socket's Recv-Q growing
(279 pending connections at diagnosis, many in `CLOSE-WAIT`). A TCP
connect still succeeds in this state — the kernel completes the
handshake into the listen backlog — so the original `/dev/tcp` probe
passed on every watchdog run during the outage (21:59–22:17). The
watchdog now performs the TLS handshake itself. If the wedge recurs,
check upstream Hermes releases and the tail of `~/.config/hermes/hermes.log`
for the teardown path that preceded it (the instance above followed a
client `client_quit` at 21:59).

At the greeter, inspect the system service; inside the desktop, inspect
the user service:

```sh
systemctl status hermes-greeter
journalctl -b -u hermes-greeter
systemctl --user status hermes
journalctl --user -b -u hermes
```

Greeter-side problems go to `journalctl -b -u greetd` and, with
`logs.save` enabled, `/tmp/dms-greeter.log` (greeter compositor + UI).
Check the display backend, port conflicts, and polkit handoff if capture
fails. Check NetworkManager/Tailscale separately if SSH is also
unreachable. Hermes' own log lives at `~/.config/hermes/hermes.log`; the
encoder probe lines ("Trying encoder [nvenc]" → CUDA errors on this
AMD-only host) are expected noise. `GET /api/clipboard/status` reports
whether the clipboard helper is reachable.

After changing GPU, display manager, or capture mode, test the complete
sequence: boot → remote greeter → login → desktop/audio → logout → remote
greeter. Also test reconnect after reboot. Avoid assuming a desktop-only
test covers it.

References: [Hermes](https://github.com/MrOz59/Hermes),
[Hermes compatibility matrix](https://github.com/MrOz59/Hermes/blob/main/docs/compatibility.md),
[niri verified to adopt the Apollo-lineage virtual-display path](https://github.com/MrOz59/Hermes/blob/main/docs/compatibility.md)
(Hermes classifies niri as a wlroots compositor; wlr-output-management v4
matches niri's advertised version), [Artemis Desktop](https://github.com/wjbeckett/artemis).

## 8. UU Remote on niri

The official Linux client is provided by
[the uuyc capability](../modules/nixos/capabilities/uuyc.nix) and remains the
controller for other computers. Its receiving side expects Mutter's
`org.gnome.Mutter.RemoteDesktop` API, which the current niri revision does
not implement. Packaging the official binaries therefore does not resolve
the receiving-side "正在传输画面" state. The official controller's
intermittent exit-confirmation problem is also still unresolved.

[The uu-remote-linux capability](../modules/nixos/capabilities/uu-remote-linux.nix)
adds the unofficial receiving host on briefcase. It consumes upstream's
Nix package and module from the source input pinned to v0.2.83, commit
`b12b36487953998fbbf2ab739baddee758293965`. The upstream viewer and portal
backend are excluded; capture uses native Wayland. The desktop host runs
in the user's `uuremote-native.service` with the graphical session.
`ConditionUser` excludes other users' service managers.

`modules.capabilities.uu-remote-linux.greeter.enable` adds pre-login access
and is enabled on briefcase. The system-managed `uuremote-greeter.service`
runs the same UU binary as the desktop user, not root. Both stages use the
same `UU_CONFIG` and device identity, so the controller connects to the
same UU device before and after login. Login and logout replace the host
process: expect a disconnect during handoff. Automatic reconnection and
recovery time still need a real client test; reconnect to the same device
if the client does not recover automatically.

On boot, the greeter service waits for the Wayland compositor and verifies
that the host user can capture a frame. On desktop startup, the user
service stops the greeter host before starting its own process. On logout,
it asynchronously queues the greeter host again; waiting synchronously
would block the graphical target's own stop operation. Both processes
hold the same per-user lock, preventing simultaneous hosts from evicting
each other from the cloud room. A desktop service restart does not start
a greeter host while the graphical session remains active. Display-manager
restarts also restart the greeter host. Failed starts retry after five
seconds; normal handoffs are not subject to a start-count limit.

[The permission helper](../modules/nixos/capabilities/uu-remote-linux-greeter.py)
runs as root only for preparation and cleanup. It checks socket ownership,
uses inode-bound file descriptors for ACL changes, and grants the host
user directory traversal plus access to the selected Wayland socket.
It does not grant directory listing or access to other private sockets.
Niri output queries run as the greeter user; capture probes run as the
desktop user. Command output is bounded and the helper uses isolated
Python startup. The ACL ledger and session environment file are root-only
and contain session metadata, not account credentials. Cleanup restores
the previous ACL and mask. If another process edits an ACL during access,
unrelated entries are preserved but the temporary mask is reverted; new
permissions requiring a larger mask must be reapplied afterwards.

The greeter uses `uinput` for input and disables audio. Only the host user's
access to the greeter Wayland socket is delegated; UU itself never runs
with root privileges. Account credentials stay in the existing private
user configuration and are not copied into the greeter account. Normal
greetd/PAM password login still creates the desktop session.

The service disables guest assistance, port mapping, wallpaper upload,
the wake-on-LAN helper, and environment proxies. It does not enable the
optional passwordless unlock fallback. Keyboard and mouse input use
`/dev/uinput`; this permission can inject into the entire seat, including
the lock screen. An account-authorized remote controller also has the
host user's terminal and file-management permissions, including before
Linux login when greeter access is enabled. The greeter password does not
separately restrict those tools. This release has
no server-side switch to disable those two tools, so this configuration
must not be treated as a screen-sharing-only account boundary.

A static review by one `gpt-6-luna` subagent found two transport policies
that needed tightening before use: the cloud-provided signaling address
could use plain WebSocket, and REST requests inherited automatic redirect
handling. The [local TLS patch](../modules/nixos/capabilities/uu-remote-linux-tls.patch)
rejects non-WSS signaling before opening a connection when
`UU_REQUIRE_WSS=1`, which the managed service always sets, and disables
REST API redirects. The patch includes regression tests using synthetic
credentials and loopback servers. Normal TLS certificate and hostname
verification are retained. Manual host processes must also set
`UU_REQUIRE_WSS=1` to receive the signaling restriction. Do not set a
custom HTTP API address: upstream allows one, and it would send account
credentials without TLS.

The review did not establish an anonymous access or privilege-escalation
path. It does not constitute a complete audit of the C engines, vendored
dependencies, cryptography, or cloud-side authorization. Account and room
authorization still depend on NetEase's cloud service. No existing login
configuration is read or migrated by this Nix module; credentials belong
in the user's private runtime configuration, never in Nix expressions.

Local validation on briefcase passed the patched package's 477 tests
(16 skipped), NixOS evaluation, native niri capture at 1920x1080, and
two-frame H.264 encode probes with CPU and VAAPI. The runtime probes used
temporary configuration in a network namespace without external network
access; they did not sign in or start the receiving service. `/dev/uinput`
was writable, but remote input and complete client connections remain to
be tested after sign-in.

The isolated `checks.x86_64-linux.uu-remote-greeter` NixOS VM test exercises
the real host binary with separate greeter and desktop Wayland sessions,
without any account credentials. It checks both host UIDs, captures both
sessions, verifies mutual exclusion, desktop restart, repeated login/logout
handoffs, display-manager restart, and permission revocation. Additional
helper tests exercise ACL masks, symlink and ownership rejection, socket
replacement, environment injection rejection, and command-output bounds.
Run it with `nix build .#checks.x86_64-linux.uu-remote-greeter --no-link`.
This validates local capture and service orchestration; it does not replace
a real UU client test across a reboot and password login.

After applying the configuration with `nhs`, open **UU 远程 Linux 被控端登录**
or run the following in the graphical session and scan the QR code with
the official UU Remote app:

```sh
uuremote-server login
systemctl --user status uuremote-native.service
uuremote-server doctor
```

The upstream main window is part of its assistance UI. With assistance
disabled, the desktop entry deliberately opens `login` instead of `show`.
The background service waits for credentials without opening a login
window automatically; an active unit alone does not prove the host is
signed in or reachable. This host has a separate device identity from
the official Linux installation. Do not copy a configuration from another
device.

With greeter access enabled, `systemctl status uuremote-greeter.service`
is normally inactive while the user's graphical session is active; the
user service should be running instead. During pre-login the system
greeter service should be running. After applying the configuration, test
from one UU controller: connect at the greeter, enter the Linux password,
reconnect to the same device if necessary, verify desktop picture and
input, then log out and reconnect at the greeter. Trigger the real logout
or reboot only when the current desktop work can be interrupted.

For a release update, review the candidate revision, change the commit in
`flake.nix`, refresh only `uu-remote-linux` in the lock file, and verify
that the TLS patch and its regression tests still pass. Rebuild the
package and evaluate briefcase before applying the update. niri support
is experimental upstream; a successful local capture and encode probe
does not verify remote keyboard input, audio, or reconnect behavior.

To remove only pre-login access, set
`modules.capabilities.uu-remote-linux.greeter.enable = false` and apply
with `nhs`; this restores the original desktop-only user service. To
remove UU hosting entirely, stop `uuremote-native.service`, set
`modules.capabilities.uu-remote-linux.enable = false`, and apply with
`nhs`. The official client and Hermes have independent configuration and
device identities.

References: [upstream project](https://github.com/VallierDev/uu-remote-linux),
[reviewed release](https://github.com/VallierDev/uu-remote-linux/releases/tag/v0.2.83),
[maintainer's plan after the official Linux release](https://github.com/VallierDev/uu-remote-linux/issues/246#issuecomment-7473774964).
