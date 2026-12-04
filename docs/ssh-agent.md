# SSH and Git signing with 1Password

SSH authentication and Git signing use 1Password, but have separate entry
points. The shared configuration selects the provider; platform and host
modules supply its integration.

The original problem was having to run `ssh-add` after each reboot. Since
1Password was already in use, its agent provided encrypted key storage, device
sync, and request approval without adding another key-management system.
Importing the existing key also preserved its fingerprint. This choice depends
on access to the desktop app and vault; keep the recovery path below available.

## 1. Configuration sources

| Source | Responsibility |
|---|---|
| [home/core/ssh.nix](../home/core/ssh.nix) | SSH settings and GitHub over port 443 |
| [home/core/git.nix](../home/core/git.nix) | Signing key, default `op-ssh-sign`, and allowed signers |
| [1Password capability](../modules/nixos/capabilities/1password.nix) | NixOS CLI/GUI, polkit, and browser bridge |
| [Desktop integration](../home/desktop/1password.nix) | Desktop-only 1P pieces: GCR masks, vault allowlist, GUI autostart |
| [Darwin integration](../home/darwin/default.nix) | Native app signer and Group Containers socket |
| [SSH identity pack](../home/packs/ssh-identity.nix) | `provider` choice and the agent/signing wiring for both profiles |
| [SSH identity capability](../modules/nixos/capabilities/ssh-identity.nix) | SOPS declaration for the headless identity |

Host selection lives in [outputs/default.nix](../outputs/default.nix).
`briefcase` enables the 1Password system capability, and both desktop hosts
enable `packs.ssh-identity` with `provider = "onepassword"`. `vm` imports the
desktop HM group but does not enable the 1Password capability; the pack still
provides the desktop socket path. `nutshell` uses the TUI/WSL entry and enables
no agent profile. `picobox` is headless: it enables
`modules.capabilities.ssh-identity` and `packs.ssh-identity` with
`provider = "sops"`, so its identity comes from
`secrets/ssh-identity.yaml`, not the 1Password app.

## 2. Agent selection

`IdentityAgent` directs OpenSSH to the chosen socket; `SSH_AUTH_SOCK` supports
other agent clients, including `ssh-add`.

- Linux desktop: `packs.ssh-identity` with `provider = "onepassword"` exports
  `SSH_AUTH_SOCK` as `~/.1password/agent.sock` and pins it with `Match host *
  exec "test -z $SSH_TTY"`. The guard keeps an inbound forwarded agent usable
  from a shell reached over SSH.
- Darwin: the native app's Group Containers socket, set in the Darwin module.
  Its path contains spaces and is quoted in the generated SSH configuration.
- Headless hosts: `packs.ssh-identity` with `provider = "sops"` decrypts
  `secrets/ssh-identity.yaml` at activation and serves it from a local
  ssh-agent. See [Headless hosts](#10-headless-hosts).

1Password must be running, signed in, and configured to use its SSH agent.
The Linux allowlist selects the vault named `加密密钥`; this is a literal vault
name, not a translated label. Other accounts need their own selection.

## 3. GCR conflict on Linux

The desktop module masks `gcr-ssh-agent.socket` and `gcr-ssh-agent.service`
with empty user unit files. GCR can start through systemd socket activation,
so disabling an old XDG autostart entry is insufficient. GNOME Keyring stays
enabled for the Secret Service API used by applications.

After activating a mask change, log out and back in to discard any previously
running agent. Check with:

```sh
systemctl --user status gcr-ssh-agent.socket gcr-ssh-agent.service
printf '%s\n' "$SSH_AUTH_SOCK"
ssh-add -l
```

The GCR units should report masked, and the listed keys should match 1Password.

## 4. SSH configuration

Edit `programs.ssh.settings` in the appropriate host module. For example:

```nix
programs.ssh.settings."example" = {
  HostName = "example.net";
  User = "deploy";
};
```

OpenSSH uses the first obtained value for most options. Inspect generated order
and effective settings when adding overlapping host patterns:

```sh
ssh -G github.com | rg '^(hostname|port|user|identityagent) '
```

GitHub should resolve to `ssh.github.com`, port 443, user `git`. Evaluation
checks Nix option types; it cannot confirm a socket path exists or a server
accepts the key.

On `air`, OrbStack owns its included configuration and private hosts live in
`~/.ssh/config.local`. See [Darwin Home Manager](darwin-home-manager.md).

## 5. First setup

Before activation, preserve existing SSH configuration and GUI-generated
`agent.toml` files, checking that backup names are unused. Keep private host
settings outside the public repository.

After the user runs `nhs`, sign in to 1Password and enable its SSH agent in
Settings → Developer. Import the existing SSH key if its fingerprint must
remain unchanged, and make sure the configured vault exposes it.

Test `ssh-add -l` and `ssh -T git@github.com`. GitHub's successful authentication
message still exits with status 1 because it provides no shell. Retain recovery
material until authentication and signing both work.

## 6. Git signing

Desktop hosts invoke `op-ssh-sign` directly using the public key in
[keys/ssh-ed25519.pub](../keys/ssh-ed25519.pub). It does not discover its
signing key through `ssh-add`. Darwin selects the helper inside the native app.

Headless hosts override `gpg.ssh.program` with the `ssh-keygen` wrapper from
[the SSH identity pack](../home/packs/ssh-identity.nix). The wrapper uses the
local agent socket; the key is the same public key, so `allowedSignersFile`
and GitHub verification do not change.

```sh
git config --show-origin --get gpg.ssh.program
git config --get user.signingkey
git log -1 --show-signature
```

The last command checks an existing commit, not whether a new signature can be
created. Test creation during the next intended signed commit. The matching
private key must be available to the selected agent: the 1Password app on
desktops, or the sops-provisioned local agent on headless hosts.

## 7. Temporary recovery

Temporary recovery needs the private half of the key whose public half is
[keys/ssh-ed25519.pub](../keys/ssh-ed25519.pub). That key still signs Git
commits, but SOPS no longer uses it for decryption: SOPS recovery uses the
standalone age recovery key described in [Secrets](secrets.md#1-key-roles).
Recovering the SSH key restores SSH authentication and Git signing only.

A filename proves nothing: verify a candidate copy against the tracked public
key before trusting it. Compare the two fingerprints and stop if they differ.

```sh
ssh-keygen -lf "$candidate"            # private key or its .pub
ssh-keygen -lf keys/ssh-ed25519.pub    # expected identity
```

A key that sits at a conventional path such as `~/.ssh/id_ed25519` is not
necessarily this key, because another purpose can write a different key to the
same name.

Keep the trusted copy offline or on encrypted media at mode 0600. A plaintext
copy in a workstation home directory is one more place the key can leak, not a
backup. With a verified copy in place, bypass agent selection for one SSH
command:

```sh
key=~/.ssh/recovery_id_ed25519   # wherever the verified copy lives
chmod 600 "$key"
ssh -o IdentityAgent=none -o IdentitiesOnly=yes -i "$key" example
```

This retains host routing from SSH configuration. It does not repair Git
signing: a local signing fallback also needs an OpenSSH signer and the local
key path. Do not assume another agent starts automatically when 1Password is
unavailable. To export the key from 1Password in the first place, see
[Recovering a lost editor key](secrets.md#recovering-a-lost-editor-key).

## 8. Troubleshooting

| Symptom | Check |
|---|---|
| Socket missing | App running, account signed in, SSH agent enabled |
| Cannot connect to agent | Effective `SSH_AUTH_SOCK`; start a fresh login shell |
| Unexpected keys | Socket selection and stale GCR process on Linux |
| No identities | Configured vault/items and account access |
| Recovery key rejected | Fingerprint differs from `keys/ssh-ed25519.pub`; agent not running or vault locked |
| Too many authentication failures | Select a specific public key with `IdentityFile` and `IdentitiesOnly` |
| Signing fails | Effective `gpg.ssh.program`, public signing key, app access to its private half |
| Browser stays locked | Native app integration and browser allowlist |
| Local agent not used on picobox | `ssh-agent-load`, effective `SSH_AUTH_SOCK`, and the local `IdentityAgent` |

## 9. Linux app integration

The system capability installs the browser helper and polkit policy.
`/etc/1password/custom_allowed_browsers` includes `vivaldi-bin`; add other
browser process names there when needed, then restart the browser after
activation. Sandboxed browser packages may need a different integration path.

System-authentication unlock is enabled in the app's Security settings;
fingerprint unlock also requires working hardware and fprintd. The desktop
module starts the GUI with `--silent` and manages the SSH vault allowlist.

## 10. Headless hosts

1Password's SSH agent is part of the desktop app. There is no headless agent:
the CLI (`op`) can sign in and read items on a server, but it does not create
`~/.1password/agent.sock` or serve the agent protocol. Installing the Linux
GUI package does not help either, because the socket exists only while an
unlocked GUI process runs in a graphical session.

`picobox` is the headless host. It does not run 1Password and does not depend on
a desktop being online. Its SSH identity is stored in SOPS. The NixOS side is
`modules.capabilities.ssh-identity`; the user side is `packs.ssh-identity` with
`provider = "sops"`:

```nix
# outputs/default.nix (host declaration)
modules.capabilities.ssh-identity.enable = true;

# home/hosts/picobox.nix
packs.ssh-identity = { enable = true; provider = "sops"; };
```

The identity flows through SOPS:

- `secrets/ssh-identity.yaml` contains the personal Ed25519 private key whose
  public half is [keys/ssh-ed25519.pub](../keys/ssh-ed25519.pub). It has a
  dedicated creation rule in [.sops.yaml](../.sops.yaml): editor key, recovery
  key, and picobox's host key. The SSH key itself is the encrypted content, not
  a recipient.
- sops-nix decrypts it at activation to `/run/secrets/ssh_identity` with mode
  `0400` for the login user. A home-manager `services.ssh-agent` instance and a
  `ssh-agent-load` user unit add the key after the secret exists.
- `IdentityAgent` and `SSH_AUTH_SOCK` point at the local agent. Do not pin the
  1Password socket on a headless host: it does not exist there.
- Git signing uses `ssh-keygen` against the same agent; `op-ssh-sign` cannot
  use the sops-provisioned key.

After rotating `secrets/ssh-identity.yaml`, restart the user agent so it
reloads the new key; sops-nix does not restart user units:

```sh
systemctl --user restart ssh-agent
systemctl --user restart ssh-agent-load
```

Security boundary: picobox's disks are not encrypted. The sops host key and the
encrypted file are on the same machine, so this protects against repository and
backup disclosure, not against someone taking the disk or booting the machine.
Any process running as the login user can use the agent; the sops secret is
readable by that user as well. A TPM-sealed credential would improve the
at-rest boundary but does not change runtime exposure.

Adding another headless host: add its host age key to the
`secrets/ssh-identity.yaml` rule, run `sops updatekeys`, and enable
`modules.capabilities.ssh-identity` plus `packs.ssh-identity` with
`provider = "sops"` on that host. Do not add it to the generic rule unless it
also needs the other secrets, and do not enable the sops profile on desktops;
desktops use `provider = "onepassword"`.
