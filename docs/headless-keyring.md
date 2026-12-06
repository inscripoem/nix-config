# Headless GNOME Keyring

Picobox runs `orca serve` from a lingering systemd user manager without a
desktop session. Orca's Antigravity account vault uses Electron `safeStorage`;
on Linux that must select the `gnome-libsecret` backend, and the login keyring
must already be unlocked. Picobox has no PAM login password to unlock it, so a
user service starts `gnome-keyring-daemon` and feeds it a SOPS-managed
password at boot.

The service is a normal freedesktop Secret Service
(`org.freedesktop.secrets`). Every libsecret client in the same user session
can use the unlocked collection; the password is not per application.

## Components

| Piece | Location |
|---|---|
| SOPS secret | `secrets/keyring/<host>.yaml` → `/run/secrets/keyring_pass` |
| NixOS capability | [headless-keyring.nix](../modules/nixos/capabilities/headless-keyring.nix) |
| Home Manager pack | [headless-keyring.nix](../home/packs/headless-keyring.nix) |
| Service | `headless-keyring.service` (systemd user) |
| Orca ordering | `orca-serve.service` `Wants` / `After` in [orca.nix](../home/packs/ai/orca.nix) |
| Enablement | `modules.capabilities.headless-keyring.enable` and `packs.headless-keyring.enable` on picobox |

Each `secrets/keyring/<host>.yaml` has its own creation rule in `.sops.yaml`
with the editor, recovery, and that host's key as recipients. One file per
host: the password is host-local, so sharing a rule would let any recipient
decrypt every host's credential and couple their rotations.

## Runtime

`headless-keyring.service` is a `Type=dbus` user unit that owns
`org.freedesktop.secrets`. Its start sequence is:

1. Wait up to 60 seconds for `/run/secrets/keyring_pass`, because a lingering
   user manager can start before sops-nix finishes activation on a cold boot.
2. Run `gnome-keyring-daemon --foreground --replace --unlock
   --components=secrets` with the password on stdin. The service strips the
   YAML line's trailing newline.
3. Poll `/org/freedesktop/secrets/collection/login` until its `Locked`
   property is `false`.

The unit starts through `default.target`, so linger brings it up at boot.
`Restart=on-failure` handles transient failures; `StartLimitBurst=5` over
five minutes stops a persistent missing-secret failure from looping.

Orca's main process probes the keyring and appends
`--password-store=gnome-libsecret` itself when the login collection is
unlocked (`FXe()` in `app.asar`). `orca-serve` therefore only needs ordering
after the keyring unit; no Orca wrapper or asar change is required.

Antigravity CLI credentials may currently live in
`~/.gemini/antigravity-cli/antigravity-oauth-token` as a keyring fallback.
This change does not delete that file. If `agy` starts preferring the now
available keyring and reports a signed-out state, sign in once more; the old
file remains available for recovery.

## Enabling another host

1. Add a creation rule for `secrets/keyring/<host>.yaml` carrying the
   editor, recovery, and that host's age public key, then create the file
   with `sops secrets/keyring/<host>.yaml` and add `keyring_pass` generated
   with `openssl rand -base64 32`.
2. Enable `modules.capabilities.headless-keyring` in the host's NixOS
   configuration and `packs.headless-keyring` in its Home Manager entry.
   The capability defaults `sopsFile` to
   `secrets/keyring/<networking.hostName>.yaml`; override it if the names
   differ.
3. Deploy, then verify the unit and collection as below.

Do not add the new host to another host's keyring rule. `sops updatekeys` is
only needed when recipients change on an existing file, not when creating a
new per-host file.

The pack refuses to build when the host already enables
`services.gnome.gnome-keyring` (the desktop PAM keyring); enable only one
Secret Service provider. The service uses `--replace`, so a second daemon
would steal `org.freedesktop.secrets` from the desktop session.

The keyring is per user, not system-wide. Root services, other users, and
processes outside the user manager's D-Bus session cannot use it.

## Password handling

The SOPS value must match the password that encrypted
`~/.local/share/keyrings/login.keyring`. Do not change one without the other.

To rotate the password on an existing keyring, change the keyring password
first with a keyring tool while the daemon is running, then update
`secrets/keyring/<host>.yaml` and restart `headless-keyring.service`.
Changing the SOPS value first makes the existing keyring impossible to
unlock.

If the password is lost, delete `~/.local/share/keyrings` and restart the
service; the daemon creates a fresh keyring with the current SOPS password.
This discards saved Orca account entries, which must be added again.

## Security boundary

Picobox's disks are not encrypted. The SOPS host key and the encrypted secret
share the machine, so this protects against repository and backup disclosure,
not against someone taking the disk or booting the machine. This is the same
boundary as the SOPS-hosted SSH identity; see
[SSH agent](ssh-agent.md#10-headless-hosts). A TPM2-sealed credential would
improve the at-rest boundary but is not implemented.

After unlock, any process running as the login user can ask the Secret Service
for stored items. GNOME Keyring does not isolate applications from each other;
this is the normal desktop-keyring model, not a sandbox.

## Verification

```sh
systemctl --user status headless-keyring.service
gdbus call --session --dest org.freedesktop.secrets \
  --object-path /org/freedesktop/secrets/collection/login \
  --method org.freedesktop.DBus.Properties.Get \
  org.freedesktop.Secret.Collection Locked
journalctl --user -u orca-serve | grep '\[secrets\]'
```

The `Locked` call must return `<false>`, and the Orca journal should contain
`[secrets] selected --password-store=gnome-libsecret`.

## Rollback

Disable `packs.headless-keyring` and
`modules.capabilities.headless-keyring`, remove the Secret Service ordering
from `orca-serve`, then deploy. Orca returns to refusing Antigravity account
changes without writing plaintext. Remove the host's
`secrets/keyring/<host>.yaml` and its creation rule only after any saved Orca
accounts have been deleted; deleting the keyring file alone makes that vault
unrecoverable.
