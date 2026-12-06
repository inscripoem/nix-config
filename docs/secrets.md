# Secrets with SOPS and age

[.sops.yaml](../.sops.yaml) defines recipients for encrypted YAML files in
[secrets](../secrets). NixOS uses sops-nix to decrypt declared secrets at
activation. Plaintext is read through runtime paths, not embedded in Nix store
files. The module's `owner`, `mode`, and optional `path` control access.

## 1. Key roles

- **Editor key:** a local age key at `~/.config/sops/age/keys.txt` for routine
  editing.
- **Recovery key:** a standalone age key generated with `age-keygen` and stored
  in 1Password as a separate item. It is not derived from any SSH key and is
  not used for SSH authentication. Use it only if the editor key is lost.
- **Host keys:** each registered machine decrypts using its SSH Ed25519 host
  key. Preserve that key across reinstalls or update the SOPS recipients.

There are five creation rules today. `secrets/ssh-identity.yaml`,
`secrets/wifi.yaml`, `secrets/nixbuild.yaml`, and
`secrets/keyring/picobox.yaml` each have a dedicated rule; the generic rule
covers the remaining `secrets/*.yaml` files (currently
`secrets/builder.yaml`). Each additional headless host gets its own
`secrets/keyring/<host>.yaml` rule; never share a keyring rule between
hosts. Adding a recipient to a rule grants access to every file that rule
matches. Picobox is deliberately not a recipient of the generic rule.

## 2. Editor setup

For a new editor key, create the directory and generate the key only if the
key file does not already exist:

```sh
install -d -m 700 ~/.config/sops/age
age-keygen -o ~/.config/sops/age/keys.txt
chmod 600 ~/.config/sops/age/keys.txt
```

Use `nix shell nixpkgs#age nixpkgs#sops` if the tools are unavailable. Add the
public `age1...` recipient to `.sops.yaml`. The shared shell configuration
already exports `SOPS_AGE_KEY_FILE`; in an unmanaged shell use:

```sh
export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt"
```

An existing recipient must rewrap each affected encrypted file:

```sh
for f in secrets/builder.yaml secrets/nixbuild.yaml secrets/wifi.yaml \
         secrets/keyring/*.yaml \
         secrets/ssh-identity.yaml; do
  [ -f "$f" ] || continue
  sops updatekeys "$f"
done
```

A newly generated key cannot decrypt old files until this is done. Back up the
editor key privately. If it is lost, use a surviving recipient or the recovery
key to grant access to its replacement.

### Recovering a lost editor key

Use `nix shell nixpkgs#age nixpkgs#sops` if needed. Create a private directory
outside the checkout:

```sh
sops_recovery_dir=$(mktemp -d "$HOME/sops-recovery.XXXXXX")
```

Export the recovery age key from 1Password to
`$sops_recovery_dir/recovery.agekey`, then restrict it and confirm its public
recipient:

```sh
chmod 700 "$sops_recovery_dir"
chmod 600 "$sops_recovery_dir/recovery.agekey"
age-keygen -y "$sops_recovery_dir/recovery.agekey"
```

The printed recipient must match the recovery entry in `.sops.yaml`. Generate a
replacement editor key using the setup above (preserve any existing key file
first), and add its recipient to every matching creation rule. Use the recovery
key to rewrap every encrypted file:

```sh
for f in secrets/builder.yaml secrets/nixbuild.yaml secrets/wifi.yaml \
         secrets/keyring/*.yaml \
         secrets/ssh-identity.yaml; do
  [ -f "$f" ] || continue
  SOPS_AGE_KEY_FILE="$sops_recovery_dir/recovery.agekey" sops updatekeys "$f"
done
```

Verify each file with the replacement editor key without printing plaintext:

```sh
for f in secrets/builder.yaml secrets/nixbuild.yaml secrets/wifi.yaml \
         secrets/keyring/*.yaml \
         secrets/ssh-identity.yaml; do
  [ -f "$f" ] || continue
  SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt" sops --decrypt "$f" > /dev/null
done
```

After the replacement key has a private backup, remove the lost editor
recipient from `.sops.yaml` and run `sops updatekeys` for each file again.
Removing a recipient does not rotate the data key: run `sops rotate -i` for
each file if the removed key must not decrypt future versions. Old Git history
remains decryptable with the removed key; rotate the underlying secret values
as well if the key is considered compromised. Finally, shred the temporary
recovery identity and keep the recovery item in 1Password for future use.

## 3. Registering a host

Obtain the host's age public key over a trusted connection:

```sh
ssh root@HOST 'ssh-to-age -i /etc/ssh/ssh_host_ed25519_key.pub'
```

Add it under the rule for the files it must decrypt, then run
`sops updatekeys` for those files using an existing recipient. A host added
only for `secrets/ssh-identity.yaml` belongs under that dedicated rule, not the
generic one. On a new installation, either deploy a baseline that does not
require undecryptable secrets, or provision the registered host key with
`nixos-anywhere --extra-files`. Wired networking alone does not fix a SOPS
activation failure.

## 4. Editing and adding secrets

```sh
sops secrets/wifi.yaml
```

SOPS re-encrypts on save. Add a new key in the encrypted editor, declare it in
the consuming module, and reference `config.sops.secrets.<name>.path` at
runtime. Use `sops.templates` when a service needs a generated configuration
containing several secrets.

For example, after adding `MY_API_KEY` with SOPS to `secrets/example.yaml`, a
module under `modules/nixos/capabilities/` can declare:

```nix
{ ... }:
{
  sops.secrets.MY_API_KEY = {
    sopsFile = ../../../secrets/example.yaml;
    owner = "root";
    mode = "0400";
  };
}
```

The consumer uses `config.sops.secrets.MY_API_KEY.path` at runtime. Adjust the
owner for the consuming service and the relative source path for the module's
location. Add the new encrypted file to Git before evaluating the flake. Do
not use `builtins.readFile` to put plaintext into an evaluated Nix string.
The [WiFi module](../modules/nixos/capabilities/wifi-profiles.nix) is a complete
example of a `sops.templates` environment file consumed by a service.

## 5. Current consumers

| File | Keys | Consumer |
|---|---|---|
| `secrets/wifi.yaml` | `wifi_HKHomeNet_5G_ssid`, `wifi_HKHomeNet_5G_psk`, `wifi_HKHomeNet_ssid`, `wifi_HKHomeNet_psk` | [WiFi profiles capability](../modules/nixos/capabilities/wifi-profiles.nix) |
| `secrets/nixbuild.yaml` | `nixbuildnet_builder_ed25519` | [nixbuild.net capability](../modules/nixos/capabilities/nixbuild-net.nix) |
| `secrets/keyring/<host>.yaml` | `keyring_pass` | Headless Secret Service on that host (see [headless keyring](headless-keyring.md)) |
| `secrets/ssh-identity.yaml` | `ssh_identity` | Persistent ssh-agent on picobox (see [SSH agent](ssh-agent.md#10-headless-hosts)) |

`secrets/ssh-identity.yaml` stores the personal Ed25519 identity (public half
`keys/ssh-ed25519.pub`) for picobox's 24/7 ssh-agent. The key is the encrypted
content, not a recipient; picobox's host key is a recipient of this file.
Picobox is also a recipient of the dedicated WiFi, nixbuild, and keyring rules,
but not the generic rule.

The consumer pair is `modules/nixos/capabilities/ssh-identity.nix` and
`home/packs/ssh-identity.nix` with `provider = "sops"`. Adding another headless
host means adding its host key to the dedicated rule, running `sops
updatekeys`, and enabling that pair on the host. Desktops use the 1Password
provider and are not recipients of this file.

`secrets/builder.yaml` is kept as an archive. Its `wyse3040_builder_ed25519`
key lost its consumer when the wyse3040 host left the flake on 2026-10-29;
the orphan entry is harmless and no module reads the file anymore.

`secrets/nixbuild.yaml` holds the passwordless SSH key whose public half is
registered with the nixbuild.net account. It is the first secret consumed by
a system daemon rather than by an activation-stage service: sops-nix writes it
to `/run/secrets` with `root:root` and mode `0400`, and rotating it restarts
nix-daemon.

`secrets/keyring/picobox.yaml` holds `keyring_pass`, the password that
unlocks picobox's login keyring at boot. The NixOS capability declares it and
the `packs.headless-keyring` user service feeds it to `gnome-keyring-daemon
--unlock`; see [headless keyring](headless-keyring.md). Each headless host
gets its own file and password; sharing one file would let any recipient
decrypt every host's credential. Changing the SOPS value without changing the
keyring password prevents the existing keyring from unlocking.

WiFi profiles are opt-in through `modules.capabilities.wifi-profiles.enable`.
They use a root-only environment template with NetworkManager system
connections, so networking does not depend on a desktop keyring unlock.
`briefcase` and `picobox` enable them; picobox uses the wireless link as a
backup path for a pulled cable, not as its primary route.

A remote-build client's public key belongs in `keys/` and
`vars.builderClientKeys`; its private half belongs in the encrypted builder
file. Deploy both the client secret and builder authorization.

SOPS is used here because grouped YAML keys and runtime templates fit the WiFi,
builder and remote-builder key material. Keep plaintext keys and decrypted
files out of Git.
