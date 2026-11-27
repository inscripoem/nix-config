# Magpie plugin browser sign-ins

Status: current decision, 2026-11-28.

## 1. Decision

No Chromium is kept in the system closure for Magpie plugin sign-ins. The two
plugins that needed one are signed in, and a later re-login is an explicit
one-off instead of a permanent 1.75 GiB dependency:

- **SenseNova** re-login: run `magpie plugin login` from a `nix shell` that
  provides Chromium, with `MAGPIE_SENSENOVA_BROWSER` pointing at it (section 6).
- **Marvis** re-login: use the provider's paste-callback method; its Linux
  browser discovery cannot work as shipped (section 3).

A declarative system Chromium was tried and reverted. Do not link Chromium
under another browser's name (section 5).

## 2. Why a controlled browser is needed

SenseNova's OAuth `redirect_uri` is `https://platform.sensenova.cn` itself, the
console origin. The console SPA consumes the authorization code as soon as it
loads, so the plugin starts its own Chromium with a temporary profile and stops
the redirect through CDP (`Fetch.requestPaused`) before the page runs. It also
needs the same process to hold the PKCE verifier and state it issued.

`xdg-open` cannot replace this: it hands the URL to an unrelated process with
no DevTools port, no temporary profile and no callback the plugin can see. It
works for plugins whose redirect lands on their own loopback server — for
example Kiro (`http://127.0.0.1/oauth/callback`), Trae (`127.0.0.1:<port>/authorize`)
and Raccoon (`127.0.0.1:<port>/auth/callback`). Those plugins only need the
default browser to open a page; SenseNova needs to own the browser process.

## 3. What each plugin looks for

| Plugin | Version checked | Linux discovery | Usable now |
|---|---|---|---|
| `@magpie-community/opencode-sensenova-auth` | 0.2.5 | fixed paths `/usr/bin/{microsoft-edge,google-chrome,chromium,chromium-browser}` | only through `MAGPIE_SENSENOVA_BROWSER` or a `/usr/bin/chromium` link |
| `magpie-marvis` | 0.2.57 | config paths under `~/.config`: `google-chrome/chrome`, `chromium/chrome`, `BraveSoftware/Brave-Browser/brave`, `vivaldi/vivaldi`, `microsoft-edge/msedge` | no; use paste-callback |

SenseNova 0.2.5 calls `browserCandidates()` without the configured `browser`
option in its availability check, so setting that option does not pass the
gate. Only the environment variable works.

Marvis's Linux candidates are configuration directories, not executables;
those paths do not exist on any distribution. It also caches the first
`findBrowser()` result in-process, so after changing anything restart the
Magpie tray. Upstream issue #4 covers Linux/Docker sign-in; the maintainer's
answer is the paste-callback method added in 0.2.24, which is the supported
route for environments without a working discovery path.

A Chromium that exists in the Nix store is not part of the system closure. The
store held Chromium 156 from a project devenv profile while the running system
had none; `/run/current-system` membership is what matters.

## 4. Why the first Vivaldi attempt showed a blank window

With a fresh Vivaldi profile, the first CDP target of type `page` is Vivaldi's
own welcome extension page
(`chrome-extension://…/welcome/welcome.html`), not the tab. That document never
answers `Page.enable`. The plugin awaited `Page.enable` before arming its
login timeout, so it never navigated, never timed out, and the window stayed
blank.

Measured on Vivaldi 8.2.4133.96: `Page.enable` timed out after 15 s; after
navigating the target to `about:blank` first, it answered in 1 ms. The local
SenseNova 0.2.6 worktree (section 7) commits `about:blank` before enabling the
Page domain, limits each handshake command to 15 s, and arms the login timer
before the handshake.

## 5. Options rejected

- **Per-plugin environment variables or options.** One variable per plugin,
  and SenseNova's `browser` option is ignored by its own availability check.
  This is the whack-a-mole the local fix was meant to avoid.
- **A PATH wrapper around Magpie.** Plugins with fixed absolute paths never
  look at `PATH`; this changes nothing for SenseNova 0.2.5.
- **Linking Chromium as `microsoft-edge` or `google-chrome`.** This
  misrepresents software identity; a program addressed as Edge should be Edge.
  Only Chromium's own names are acceptable (`chromium`, `chromium-browser`).
- **A system Chromium through tmpfiles.** A declarative rule with the truthful
  names (`L+ /usr/bin/chromium`, `L+ /usr/bin/chromium-browser` →
  `${pkgs.chromium}/bin/chromium`) did make the unmodified plugin work, but the
  measured cost was 1.75 GiB across 336 paths, with `chromium-unwrapped` alone
  adding 717.9 MiB to the system generation. With both accounts already signed
  in and Marvis unable to use it, the dependency was reverted.

`L+` tmpfiles rules rewrite links on every activation, but removing the rule
does not remove links already created. Clean them up explicitly.

## 6. Operating steps

### SenseNova re-login

The Magpie UI button will report "No Chromium browser was found" without a
`/usr/bin` link. Use the CLI with a temporary browser:

```sh
nix shell nixpkgs#chromium -c bash -lc \
  'MAGPIE_SENSENOVA_BROWSER=$(command -v chromium) magpie plugin login sensenova-token-plan 1'
```

`1` selects "Browser sign-in (creates an API key)". The one-off browser profile
is removed when the command ends.

### Marvis re-login

Use "QQ 登录（粘贴回调地址）" or "微信登录（粘贴回调地址）". Sign in in the
existing browser, then paste the full address-bar URL
(`…marvis_oauth?login_type=…&code=…&state=…`) back into Magpie.

### After reverting the system Chromium

```sh
nhs
sudo rm -f /usr/bin/chromium /usr/bin/chromium-browser
ls -l /usr/bin/chromium*          # expect no output
nix-store -qR /run/current-system | grep -i chromium   # expect none
```

Old generations still reference Chromium until they are pruned, so the store
does not shrink right away. Pruning is a separate, explicit decision.

## 7. Upstream follow-ups

A SenseNova 0.2.6 worktree is prepared at `~/dev/magpie-plugins` (not committed
or pushed): PATH discovery on Linux, `browserAvailable(browserPath)`, the
`about:blank` warm-up, per-command handshake timeouts, and tests. If it is
submitted, reference this document.

`magpie-marvis` (github.com/MYCF711/magpie-marvis) still has the incorrect
Linux candidate list. A PATH lookup there would make its isolated browser flow
work on Linux; the upstream issue already documents the Linux/Docker failure.

## 8. When to revisit

Reconsider a declarative Chromium when one of these becomes true:

- re-logins are frequent enough that the `nix shell` step is a nuisance;
- several plugins adopt PATH or `/usr/bin` discovery and would all benefit;
- a second Linux desktop needs the same plugin sign-ins.

In that case repeat the experiment only with truthful names and measure the
closure delta before keeping it.