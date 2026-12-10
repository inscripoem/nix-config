#!/usr/bin/env bash
# Update workbuddy, cc-switch, magpie, siyuan, ww-manager, notion-electron,
# zcode-cli, mcpp, hermes, dsh, dsh-orca-hooks, ene-fanctl and uuyc to their latest
# upstream versions, and update linuxqq-wayland-fix with its tested QQ pin.
# `dsh` also moves the pinned deepseek-harness flake input, gated on the
# upstream TUI's peer range and a turn smoke test.
# Usage:
#   ./update-versions.sh [--dry-run] [--only=<names>] [--verbose]
# Options:
#   --dry-run       Show what would change without modifying files.
#   --only=<names>  Comma-separated subset of {workbuddy,cc-switch,magpie,
#                   siyuan,ww-manager,notion-electron,zcode-cli,mcpp,hermes,hermes-kms,dsh,
#                   dsh-orca-hooks,ene-fanctl,qq,uuyc}. `notion` is accepted
#                   as an alias for notion-electron. Defaults to all packages;
#                   unknown names are an error.
#   --verbose       Full per-package detail (the old multi-line format).
#   -h, --help      Show this help.
# Output: one compact status line per package by default —
#   ✓ up to date   ↗ updated   ⊘ skipped (would downgrade)   ⇒ dry-run preview
# All four glyphs come from Maple Mono NF CN's own cmap (verified via
# `fc-list :charset=…`); e.g. ↻ U+21BB is NOT covered and falls back to
# Hack, which renders thin and misaligned — do not reintroduce it.
#   followed by a one-line tally. Colors and the transient in-place
#   "checking" label are TTY-only; piped output is plain lines.
# Requirements: curl, jq, git, nix (flakes), nix-prefetch-url, sed, python3.
# The hermes section resolves its fixed-output hashes by building the
# derivation with a sentinel hash and reading the `got:` line, so it needs
# no host tool beyond nix itself.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DRY_RUN=false
ONLY=""
VERBOSE=false
dsh_hooks_forced=false

# ── output layer ─────────────────────────────────────────────────────
# One compact status line per package; `--verbose` restores the old
# multi-line format. The transient "  <name> …" label is printed without
# a newline while a package is being checked and rewritten in place
# (TTY only); piped or NO_COLOR output is plain lines. The counters feed
# the final tally.

is_tty=false
if [[ -t 1 ]]; then is_tty=true; fi
use_color=false
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then use_color=true; fi
C_RESET="" C_DIM="" C_GREEN="" C_YELLOW="" C_CYAN="" C_RED=""
if [[ "$use_color" == true ]]; then
  C_RESET=$'\e[0m' C_DIM=$'\e[2m' C_GREEN=$'\e[32m'
  C_YELLOW=$'\e[33m' C_CYAN=$'\e[36m' C_RED=$'\e[31m'
fi
PENDING=false
n_uptodate=0 n_updated=0 n_skipped=0 n_dry=0

# Print an error line to stderr, clear any pending transient, exit 1.
# Extra arguments become indented continuation lines.
die() {
  if [[ "$is_tty" == true && "$PENDING" == true ]]; then
    printf '\r\033[K'
    PENDING=false
  fi
  printf '  %s✗ ERROR:%s %s\n' "$C_RED" "$C_RESET" "$1" >&2
  if [[ $# -gt 1 ]]; then
    shift
    local l
    for l in "$@"; do
      printf '    %s\n' "$l" >&2
    done
  fi
  exit 1
}

# Start a package's check: verbose gets the old header line, a TTY gets
# an in-place label, a pipe gets nothing (the status line says it all).
status_begin() {
  if [[ "$VERBOSE" == true ]]; then
    printf '==> Checking %s ...\n' "$1"
  elif [[ "$is_tty" == true ]]; then
    printf '  %s%s …%s' "$C_DIM" "$1" "$C_RESET"
    PENDING=true
  fi
}

# The four terminal states; each rewrites the transient label in place.
pkg_up() {
  n_uptodate=$((n_uptodate + 1))
  if [[ "$VERBOSE" == true ]]; then
    printf '    up to date.\n'
    return
  fi
  if [[ "$is_tty" == true ]]; then printf '\r\033[K'; fi
  PENDING=false
  printf '  %s✓%s %s%-18s%s %s%s\n' "$C_GREEN" "$C_RESET" "$C_DIM" "$1" "$C_RESET" "$2" "$C_RESET"
}

pkg_bump() {
  n_updated=$((n_updated + 1))
  if [[ "$VERBOSE" == true ]]; then
    printf '    updating ...\n'
    return
  fi
  if [[ "$is_tty" == true ]]; then printf '\r\033[K'; fi
  PENDING=false
  printf '  %s↗%s %-18s %s\n' "$C_YELLOW" "$C_RESET" "$1" "$2"
}

pkg_skip() {
  n_skipped=$((n_skipped + 1))
  if [[ "$VERBOSE" == true ]]; then
    printf '    skip: %s\n' "$2"
    return
  fi
  if [[ "$is_tty" == true ]]; then printf '\r\033[K'; fi
  PENDING=false
  printf '  %s⊘%s %s%-18s%s %s%s\n' "$C_DIM" "$C_RESET" "$C_DIM" "$1" "$C_RESET" "$2" "$C_RESET"
}

pkg_dry() {
  n_dry=$((n_dry + 1))
  if [[ "$VERBOSE" == true ]]; then
    printf '    [dry-run] would update: %s\n' "$2"
    return
  fi
  if [[ "$is_tty" == true ]]; then printf '\r\033[K'; fi
  PENDING=false
  printf '  %s⇒%s %-18s %s\n' "$C_CYAN" "$C_RESET" "$1" "$2"
}

# Progress line for slow steps; printed under the ↻ header (compact) or
# as detail lines (verbose). Must be called after pkg_bump/pkg_dry.
note() {
  if [[ "$is_tty" == true && "$PENDING" == true ]]; then
    printf '\r\033[K'
    PENDING=false
  fi
  printf '      %s\n' "$1"
}

# Verbose-only detail line.
vnote() {
  if [[ "$VERBOSE" == true ]]; then
    printf '    %s\n' "$1"
  fi
}

# Terminate a dangling transient label on any exit path (e.g. a
# mid-check failure outside the guarded diagnostics) so the next shell
# prompt does not append to it.
on_exit() {
  if [[ "$is_tty" == true && "$PENDING" == true ]]; then
    printf '\n'
  fi
}
trap on_exit EXIT

# ── arguments ────────────────────────────────────────────────────────

for arg in "$@"; do
  case "$arg" in
    --dry-run)
      DRY_RUN=true
      ;;
    --only=*)
      ONLY="${arg#--only=}"
      ;;
    --verbose)
      VERBOSE=true
      ;;
    -h|--help)
      awk 'NR >= 2 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "$0"
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

# Normalize aliases: `notion` → `notion-electron` (the package's pname),
# and reject unknown names so a typo cannot silently check nothing.
KNOWN_PKGS=(workbuddy cc-switch magpie siyuan ww-manager notion-electron
            zcode-cli mcpp hermes hermes-kms dsh dsh-orca-hooks ene-fanctl qq uuyc)
if [[ -n "$ONLY" ]]; then
  IFS=, read -ra items <<< "$ONLY"
  normalized=""
  for item in "${items[@]}"; do
    if [[ "$item" == "notion" ]]; then
      item="notion-electron"
    fi
    known=false
    for k in "${KNOWN_PKGS[@]}"; do
      if [[ "$item" == "$k" ]]; then
        known=true
        break
      fi
    done
    if [[ "$known" == false ]]; then
      die "unknown package in --only: $item" \
        "known packages: ${KNOWN_PKGS[*]}"
    fi
    normalized+="${normalized:+,}${item}"
  done
  ONLY="$normalized"
fi

should_update() {
  local name="$1"
  # A dsh pin bump must also refresh the hook bridge bundle, even for
  # `--only=dsh`; the dsh section sets this after a successful move.
  if [[ "${dsh_hooks_forced:-false}" == true && "$name" == "dsh-orca-hooks" ]]; then
    return 0
  fi
  if [[ -z "$ONLY" ]]; then
    return 0
  fi
  local IFS=,
  for item in $ONLY; do
    [[ "$item" == "$name" ]] && return 0
  done
  return 1
}

# One updater at a time: flake.lock is a single-writer file, and both the
# dsh and qq sections edit flake.nix. The lock lives in the shared git dir
# so worktrees of this repo serialize against each other too.
git_common=$(git -C "$REPO_ROOT" rev-parse --git-common-dir 2>/dev/null || true)
if [[ -n "$git_common" ]]; then
  case "$git_common" in
    /*) ;;
    *) git_common="$REPO_ROOT/$git_common" ;;
  esac
else
  git_common="$REPO_ROOT"
fi
exec 9>"$git_common/update-versions.lock"
if ! flock -n 9; then
  echo "ERROR: another update-versions.sh run is in progress." >&2
  exit 2
fi

SECONDS=0
header="update-versions"
if [[ "$DRY_RUN" == true ]]; then header+=" [dry-run]"; fi
if [[ "$VERBOSE" == true ]]; then header+=" (verbose)"; fi
printf '%s\n' "$header"

# ── helpers ──────────────────────────────────────────────────────────

prefetch_hash() {
  local url="$1"
  local raw
  raw=$(nix-prefetch-url --type sha256 "$url" 2>/dev/null | tail -1)
  nix hash to-sri --extra-experimental-features nix-command "sha256:$raw" 2>/dev/null | tail -1
}

update_nix_field() {
  local file="$1" field="$2" new_value="$3"
  # Matches every `field = "..."` line in the file. Files with more than
  # one such field (workbuddy's embedded patchelf, multi-hash packages)
  # must use a line-targeted sed instead, or the unrelated fields get
  # clobbered.
  sed -i "s|${field} = \".*\"|${field} = \"${new_value}\"|" "$file"
}

# ── workbuddy ────────────────────────────────────────────────────────
# Tencent CodeBuddy team's agentic desktop workspace. The official update
# API returns JSON {version,url,sha256hash}; the deb filename embeds
# "-<rev>", which pkgs/workbuddy.nix keeps in a separate `rev` field.
# Observed 2026-10-10: the API's sha256hash did NOT match the served
# artifact (stale after a same-version re-upload), so the hash is always
# prefetched from the artifact instead of trusting the API field.

if should_update "workbuddy"; then
  status_begin "workbuddy"
  wb_nix="$REPO_ROOT/pkgs/workbuddy.nix"
  wb_current=$(grep 'version = ' "$wb_nix" | head -1 | grep -oP '[\d.]+')
  wb_json=$(curl -sf --max-time 15 "https://copilot.tencent.com/v2/update?platform=workbuddy-linux-x64-deb") || true
  wb_version=$(echo "${wb_json:-}" | jq -r '.version // empty' 2>/dev/null)
  wb_url=$(echo "${wb_json:-}" | jq -r '.url // empty' 2>/dev/null)
  if [[ -z "$wb_version" || -z "$wb_url" ]]; then
    die "could not read .version/.url from the workbuddy update API."
  fi
  wb_rev=$(basename "$wb_url" .deb)
  wb_rev=${wb_rev#WorkBuddy-linux-x64-deb-${wb_version}-}

  vnote "current : $wb_current"
  vnote "target  : $wb_version (rev $wb_rev)"

  # Version gate: refuse to downgrade so a stale API response cannot roll
  # back a manual bump.
  skip_wb=false
  if [[ "$wb_version" != "$wb_current" ]]; then
    older=$(printf '%s\n%s\n' "$wb_version" "$wb_current" | sort -V | head -1)
    if [[ "$older" == "$wb_version" ]]; then
      pkg_skip "workbuddy" "API version $wb_version older than local $wb_current"
      skip_wb=true
    fi
  fi

  if [[ "$skip_wb" == true ]]; then
    :
  elif [[ "$wb_version" == "$wb_current" ]]; then
    pkg_up "workbuddy" "$wb_current"
  elif [[ "$DRY_RUN" == true ]]; then
    pkg_dry "workbuddy" "$wb_current → $wb_version"
  else
    pkg_bump "workbuddy" "$wb_current → $wb_version"
    note "prefetching (~430 MB deb) ..."
    wb_hash=$(prefetch_hash "$wb_url")
    # pkgs/workbuddy.nix also defines patchelf015 with its own version and
    # hash, so update_nix_field's whole-file replace is unsafe here. Touch
    # only the top-level version (first match) and the hash line directly
    # below the deb URL.
    sed -i "0,/^  version = \".*\"/s|^  version = \".*\"|  version = \"${wb_version}\"|" "$wb_nix"
    update_nix_field "$wb_nix" "rev" "$wb_rev"
    sed -i "/WorkBuddy-linux-x64-deb/{n;s|hash = \".*\"|hash = \"${wb_hash}\"|;}" "$wb_nix"
  fi
fi

# ── cc-switch ────────────────────────────────────────────────────────

if should_update "cc-switch"; then
  status_begin "cc-switch"
  if command -v gh &>/dev/null; then
    cc_version=$(gh api repos/farion1231/cc-switch/releases/latest --jq '.tag_name' | sed 's/^v//')
  else
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
      cc_json=$(curl -sf --max-time 10 -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/repos/farion1231/cc-switch/releases/latest" || true)
    else
      cc_json=$(curl -sf --max-time 10 "https://api.github.com/repos/farion1231/cc-switch/releases/latest" || true)
    fi
    if [[ -z "$cc_json" ]]; then
      die "Failed to reach GitHub API. Check your network or set GITHUB_TOKEN."
    fi
    if echo "$cc_json" | jq -e '.message' >/dev/null 2>&1; then
      die "GitHub API request failed: $(echo "$cc_json" | jq -r '.message')" \
        "Try again later, set GITHUB_TOKEN, or install gh CLI."
    fi
    cc_version=$(echo "$cc_json" | jq -r '.tag_name' | sed 's/^v//')
  fi

  cc_nix="$REPO_ROOT/pkgs/cc-switch.nix"
  cc_current=$(grep 'version = ' "$cc_nix" | head -1 | grep -oP '[\d.]+')

  vnote "current : $cc_current"
  vnote "latest  : $cc_version"

  if [[ "$cc_version" == "$cc_current" ]]; then
    pkg_up "cc-switch" "$cc_current"
  elif [[ "$DRY_RUN" == true ]]; then
    pkg_dry "cc-switch" "$cc_current → $cc_version"
  else
    pkg_bump "cc-switch" "$cc_current → $cc_version"
    x64_url="https://github.com/farion1231/cc-switch/releases/download/v${cc_version}/CC-Switch-v${cc_version}-Linux-x86_64.deb"
    arm64_url="https://github.com/farion1231/cc-switch/releases/download/v${cc_version}/CC-Switch-v${cc_version}-Linux-arm64.deb"

    note "prefetching x86_64 ..."
    x64_hash=$(prefetch_hash "$x64_url")
    note "prefetching aarch64 ..."
    arm64_hash=$(prefetch_hash "$arm64_url")

    update_nix_field "$cc_nix" "version" "$cc_version"

    # Update x86_64 hash (first occurrence after x86_64 URL)
    sed -i "/x86_64\.deb/{n;s|hash = \".*\"|hash = \"${x64_hash}\"|;}" "$cc_nix"
    # Update aarch64 hash (first occurrence after arm64 URL)
    sed -i "/arm64\.deb/{n;s|hash = \".*\"|hash = \"${arm64_hash}\"|;}" "$cc_nix"
  fi
fi

# ── uuyc ─────────────────────────────────────────────────────────────

if should_update "uuyc"; then
  status_begin "uuyc"
  uuyc_nix="$REPO_ROOT/pkgs/uuyc.nix"
  uuyc_url=$(sed -n 's/^    url = "\(https:[^"]*\)";$/\1/p' "$uuyc_nix")
  uuyc_current=$(sed -n 's/^  version = "\([^"]*\)";$/\1/p' "$uuyc_nix")
  uuyc_current_hash=$(sed -n 's/^    hash = "\([^"]*\)";$/\1/p' "$uuyc_nix")

  # Read the filename and digest from one GET. The endpoint may select a
  # different release by the time a second request is sent.
  uuyc_release=$(
    uuyc_deb=$(mktemp) || exit 1
    trap 'rm -- "$uuyc_deb"' EXIT
    asset_url=$(curl --fail --silent --show-error --location \
      --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 120 \
      --output "$uuyc_deb" --write-out '%{url_effective}' -- "$uuyc_url") || exit 1
    asset_path=${asset_url%%\?*}
    asset_hash=$(nix hash file --type sha256 --sri "$uuyc_deb") || exit 1
    printf '%s %s\n' "${asset_path##*/}" "$asset_hash"
  ) || die "could not download and hash the official UU Remote package."
  read -r uuyc_asset uuyc_hash <<< "$uuyc_release"
  if [[ ! "$uuyc_asset" =~ ^nrd-uuyc_([0-9]+([.][0-9]+){3}-[0-9]+)_amd64[.]deb$ ]]; then
    die "unexpected UU Remote release filename: $uuyc_asset"
  fi
  uuyc_version=${BASH_REMATCH[1]}
  vnote "current : $uuyc_current"
  vnote "latest  : $uuyc_version"

  older=$(printf '%s\n' "$uuyc_current" "$uuyc_version" | sort -V | head -1)
  if [[ "$uuyc_version" != "$uuyc_current" && "$older" == "$uuyc_version" ]]; then
    pkg_skip "uuyc" "release $uuyc_version older than local $uuyc_current"
  elif [[ "$uuyc_version" == "$uuyc_current" && "$uuyc_hash" == "$uuyc_current_hash" ]]; then
    pkg_up "uuyc" "$uuyc_current"
  else
    uuyc_change="$uuyc_current → $uuyc_version"
    if [[ "$uuyc_version" == "$uuyc_current" ]]; then
      uuyc_change="$uuyc_version (release digest changed)"
    fi
    if [[ "$DRY_RUN" == true ]]; then
      pkg_dry "uuyc" "$uuyc_change"
    else
      sed -i \
        -e "s|^  version = \".*\";|  version = \"$uuyc_version\";|" \
        -e "s|^    hash = \".*\";|    hash = \"$uuyc_hash\";|" \
        "$uuyc_nix"
      pkg_bump "uuyc" "$uuyc_change"
    fi
  fi
fi

# ── magpie ───────────────────────────────────────────────────────────

if should_update "magpie"; then
  status_begin "magpie"
  # /latest by design (Captain's call, 2026-10-27): upstream re-edits old
  # releases, which can skew its timestamp-based pick behind the newest tag
  # for one release cycle (2026-10-27: it returned v0.1.1720 while
  # v0.1.1722 existed; we pinned 1722 manually). Self-heals at the next
  # publish. Beware: running this update before that next publish would
  # "update" the pin back to the skewed /latest pick.
  if command -v gh &>/dev/null; then
    mg_version=$(gh api repos/yetone/magpie-releases/releases/latest --jq '.tag_name' | sed 's/^v//')
  else
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
      mg_json=$(curl -sf --max-time 10 -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/repos/yetone/magpie-releases/releases/latest" || true)
    else
      mg_json=$(curl -sf --max-time 10 "https://api.github.com/repos/yetone/magpie-releases/releases/latest" || true)
    fi
    if [[ -z "$mg_json" ]]; then
      die "Failed to reach GitHub API. Check your network or set GITHUB_TOKEN."
    fi
    if echo "$mg_json" | jq -e '.message' >/dev/null 2>&1; then
      die "GitHub API request failed: $(echo "$mg_json" | jq -r '.message')" \
        "Try again later, set GITHUB_TOKEN, or install gh CLI."
    fi
    mg_version=$(echo "$mg_json" | jq -r '.tag_name' | sed 's/^v//')
  fi

  mg_nix="$REPO_ROOT/pkgs/magpie.nix"
  mg_current=$(grep 'version = ' "$mg_nix" | head -1 | grep -oP '[\d.]+')

  vnote "current : $mg_current"
  vnote "latest  : $mg_version"

  if [[ "$mg_version" == "$mg_current" ]]; then
    pkg_up "magpie" "$mg_current"
  elif [[ "$DRY_RUN" == true ]]; then
    pkg_dry "magpie" "$mg_current → $mg_version"
  else
    pkg_bump "magpie" "$mg_current → $mg_version"
    x64_url="https://github.com/yetone/magpie-releases/releases/download/v${mg_version}/magpie-linux-amd64"
    arm64_url="https://github.com/yetone/magpie-releases/releases/download/v${mg_version}/magpie-linux-arm64"
    cli_x64_url="https://github.com/yetone/magpie-releases/releases/download/v${mg_version}/magpie-cli-linux-amd64"
    cli_arm64_url="https://github.com/yetone/magpie-releases/releases/download/v${mg_version}/magpie-cli-linux-arm64"

    note "prefetching x86_64 ..."
    x64_hash=$(prefetch_hash "$x64_url")
    note "prefetching aarch64 ..."
    arm64_hash=$(prefetch_hash "$arm64_url")
    note "prefetching x86_64 (terminal build) ..."
    cli_x64_hash=$(prefetch_hash "$cli_x64_url")
    note "prefetching aarch64 (terminal build) ..."
    cli_arm64_hash=$(prefetch_hash "$cli_arm64_url")

    update_nix_field "$mg_nix" "version" "$mg_version"

    # Update x86_64 hash (first occurrence after the amd64 URL)
    sed -i "/magpie-linux-amd64/{n;s|hash = \".*\"|hash = \"${x64_hash}\"|;}" "$mg_nix"
    # Update aarch64 hash (first occurrence after the arm64 URL)
    sed -i "/magpie-linux-arm64/{n;s|hash = \".*\"|hash = \"${arm64_hash}\"|;}" "$mg_nix"
    # Same for the terminal build, which lives in the same file under the
    # `cli` output. The two patterns above cannot match these lines:
    # "magpie-cli-linux-amd64" does not contain "magpie-linux-amd64".
    sed -i "/magpie-cli-linux-amd64/{n;s|hash = \".*\"|hash = \"${cli_x64_hash}\"|;}" "$mg_nix"
    sed -i "/magpie-cli-linux-arm64/{n;s|hash = \".*\"|hash = \"${cli_arm64_hash}\"|;}" "$mg_nix"
  fi
fi

# ── siyuan ───────────────────────────────────────────────────────────

if should_update "siyuan"; then
  status_begin "siyuan"
  if command -v gh &>/dev/null; then
    siyuan_version=$(gh api repos/siyuan-note/siyuan/releases/latest --jq '.tag_name' | sed 's/^v//')
  else
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
      siyuan_json=$(curl -sf --max-time 10 -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/repos/siyuan-note/siyuan/releases/latest" || true)
    else
      siyuan_json=$(curl -sf --max-time 10 "https://api.github.com/repos/siyuan-note/siyuan/releases/latest" || true)
    fi
    if [[ -z "$siyuan_json" ]]; then
      die "Failed to reach GitHub API. Check your network or set GITHUB_TOKEN."
    fi
    if echo "$siyuan_json" | jq -e '.message' >/dev/null 2>&1; then
      die "GitHub API request failed: $(echo "$siyuan_json" | jq -r '.message')" \
        "Try again later, set GITHUB_TOKEN, or install gh CLI."
    fi
    siyuan_version=$(echo "$siyuan_json" | jq -r '.tag_name' | sed 's/^v//')
  fi

  siyuan_nix="$REPO_ROOT/pkgs/siyuan.nix"
  siyuan_current=$(grep 'version = ' "$siyuan_nix" | head -1 | grep -oP '[\d.]+')

  vnote "current : $siyuan_current"
  vnote "latest  : $siyuan_version"

  if [[ "$siyuan_version" == "$siyuan_current" ]]; then
    pkg_up "siyuan" "$siyuan_current"
  elif [[ "$DRY_RUN" == true ]]; then
    pkg_dry "siyuan" "$siyuan_current → $siyuan_version"
  else
    pkg_bump "siyuan" "$siyuan_current → $siyuan_version"
    sums_url="https://github.com/siyuan-note/siyuan/releases/download/v${siyuan_version}/SHA256SUMS.txt"
    x64_asset="siyuan-${siyuan_version}-linux.deb"
    arm64_asset="siyuan-${siyuan_version}-linux-arm64.deb"

    note "fetching SHA256SUMS.txt ..."
    sums=$(curl -sfL --max-time 10 "$sums_url")
    if [[ -z "$sums" ]]; then
      die "Failed to fetch $sums_url"
    fi

    x64_raw=$(echo "$sums" | awk -v f="$x64_asset" '$2==f || $2=="*"f {print $1}')
    arm64_raw=$(echo "$sums" | awk -v f="$arm64_asset" '$2==f || $2=="*"f {print $1}')

    if [[ -z "$x64_raw" || -z "$arm64_raw" ]]; then
      die "Could not find hashes for $x64_asset / $arm64_asset in SHA256SUMS.txt"
    fi

    x64_hash=$(nix hash to-sri --extra-experimental-features nix-command "sha256:$x64_raw" 2>/dev/null | tail -1)
    arm64_hash=$(nix hash to-sri --extra-experimental-features nix-command "sha256:$arm64_raw" 2>/dev/null | tail -1)

    note "prefetching source tree (fetchFromGitHub v${siyuan_version}) ..."
    # nix flake prefetch resolves a tag through api.github.com, whose
    # anonymous quota is shared per egress IP and easily exhausted (403).
    # git ls-remote talks to github.com directly; prefetching by the
    # resolved commit skips the API entirely.
    src_rev=$(git ls-remote https://github.com/siyuan-note/siyuan \
      "refs/tags/v${siyuan_version}^{}" | awk '{print $1}' | head -1) || true
    if [[ -z "$src_rev" ]]; then
      src_rev=$(git ls-remote https://github.com/siyuan-note/siyuan \
        "refs/tags/v${siyuan_version}" | awk '{print $1}' | head -1) || true
    fi
    if [[ -z "$src_rev" ]]; then
      die "could not resolve siyuan v${siyuan_version} to a commit" \
        "(git ls-remote found no refs/tags/v${siyuan_version})."
    fi
    src_prefetch=$(nix --extra-experimental-features 'nix-command flakes' \
      flake prefetch --json "github:siyuan-note/siyuan/${src_rev}" 2>&1) || true
    src_hash=$(printf '%s\n' "$src_prefetch" | tail -1 | jq -r '.hash // empty' 2>/dev/null) || true
    if [[ -z "$src_hash" ]]; then
      die "nix flake prefetch failed for github:siyuan-note/siyuan/${src_rev}" \
        "$(printf '%s\n' "$src_prefetch" | tail -5)"
    fi

    update_nix_field "$siyuan_nix" "version" "$siyuan_version"

    # src tree hash (fetchFromGitHub) — the first `hash = "..."` line, sits
    # inside srcTag near the top of siyuan.nix.
    sed -i "0,/hash = \".*\"/{s|hash = \".*\"|hash = \"${src_hash}\"|}" "$siyuan_nix"

    # .deb hashes for x86_64 and aarch64 (unchanged pattern).
    sed -i "/siyuan-\${version}-linux\.deb/{n;s|hash = \".*\"|hash = \"${x64_hash}\"|;}" "$siyuan_nix"
    sed -i "/siyuan-\${version}-linux-arm64\.deb/{n;s|hash = \".*\"|hash = \"${arm64_hash}\"|;}" "$siyuan_nix"

    # vendorHash: reset to zero-hash so the next `nix build` will fail with the
    # correct one. We probe automatically and copy it back in. The probe
    # targets whichever NixOS host first lists siyuan in its home-manager
    # packages (siyuan is linux-only, so darwin hosts are skipped) —
    # no host name is hardcoded.
    zero_hash="sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    sed -i "s|vendorHash = \".*\"|vendorHash = \"${zero_hash}\"|" "$siyuan_nix"
    note "probing vendorHash (this triggers one build attempt that is expected to fail) ..."
    vendor_hash=""
    probe_attempt=1
    probe_max_attempts=3
    while [[ "$probe_attempt" -le "$probe_max_attempts" ]]; do
      vendor_probe_output=$(nix --extra-experimental-features 'nix-command flakes' build \
        --no-link --no-warn-dirty \
        --impure --expr "
          let
            f = builtins.getFlake (toString \"$REPO_ROOT\");
            hosts = f.nixosConfigurations;
            pkg = \"siyuan\";
            hasPkg = u: builtins.any (p: (p.pname or \"\") == pkg) (u.home.packages or [ ]);
            hostName = builtins.head (builtins.filter (n:
              builtins.any hasPkg
                (builtins.attrValues (hosts.\${n}.config.home-manager.users or { }))
            ) (builtins.attrNames hosts));
            users = hosts.\${hostName}.config.home-manager.users;
          in
          builtins.head (builtins.filter (p: (p.pname or \"\") == pkg)
            ((builtins.head (builtins.filter hasPkg (builtins.attrValues users))).home.packages))" \
        2>&1 || true)
      vendor_hash=$(echo "$vendor_probe_output" | awk '/got:/{print $2; exit}')
      [[ -n "$vendor_hash" ]] && break
      # Structural failures cannot be fixed by retrying; fall through to the
      # diagnostics below. Anything else (e.g. proxy.golang.org EOFs) is
      # usually transient — try again.
      if echo "$vendor_probe_output" | grep -qE "doesn't match anything|called on an empty list"; then
        break
      fi
      note "probe attempt ${probe_attempt}/${probe_max_attempts} produced no hash; retrying ..."
      probe_attempt=$((probe_attempt + 1))
      sleep 5
    done
    if [[ -z "$vendor_hash" ]]; then
      diag=("vendorHash probe failed. Last 20 lines of probe output follow.")
      if echo "$vendor_probe_output" | grep -q "doesn't match anything"; then
        diag+=("A modPostBuild substituteInPlace anchor no longer matches upstream")
        diag+=("(most likely the gulu 0644 patch in pkgs/siyuan.nix).")
        diag+=("Update the patch anchor for the new version, then re-run.")
      elif echo "$vendor_probe_output" | grep -q "called on an empty list"; then
        diag+=("No Linux host in this flake installs siyuan via home-manager,")
        diag+=("so there is nowhere to probe from.")
      fi
      die "${diag[@]}" "$(echo "$vendor_probe_output" | tail -20)"
    fi
    sed -i "s|vendorHash = \".*\"|vendorHash = \"${vendor_hash}\"|" "$siyuan_nix"
  fi
fi

# ── ww-manager ───────────────────────────────────────────────────────

if should_update "ww-manager"; then
  status_begin "ww-manager"
  ww_json=$(curl -sf --max-time 10 "https://pypi.org/pypi/ww-manager/json" || true)
  if [[ -z "$ww_json" ]]; then
    die "Failed to reach PyPI JSON API for ww-manager."
  fi
  ww_version=$(echo "$ww_json" | jq -r '.info.version')
  if [[ -z "$ww_version" || "$ww_version" == "null" ]]; then
    die "could not extract .info.version from PyPI response."
  fi

  ww_nix="$REPO_ROOT/pkgs/ww-manager.nix"
  ww_current=$(grep 'version = ' "$ww_nix" | head -1 | grep -oP '[\d.]+')

  vnote "current : $ww_current"
  vnote "latest  : $ww_version"

  if [[ "$ww_version" == "$ww_current" ]]; then
    pkg_up "ww-manager" "$ww_current"
  elif [[ "$DRY_RUN" == true ]]; then
    pkg_dry "ww-manager" "$ww_current → $ww_version"
  else
    pkg_bump "ww-manager" "$ww_current → $ww_version"
    ww_url="https://pypi.io/packages/source/w/ww-manager/ww_manager-${ww_version}.tar.gz"
    ww_hash=$(prefetch_hash "$ww_url")
    update_nix_field "$ww_nix" "version" "$ww_version"
    update_nix_field "$ww_nix" "hash" "$ww_hash"
  fi
fi

# ── notion-electron ─────────────────────────────────────────────────

if should_update "notion-electron"; then
  status_begin "notion-electron"
  if command -v gh &>/dev/null; then
    ne_version=$(gh api repos/anechunaev/notion-electron/releases/latest --jq '.tag_name' | sed 's/^v//')
  else
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
      ne_json=$(curl -sf --max-time 10 -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/repos/anechunaev/notion-electron/releases/latest" || true)
    else
      ne_json=$(curl -sf --max-time 10 "https://api.github.com/repos/anechunaev/notion-electron/releases/latest" || true)
    fi
    if [[ -z "$ne_json" ]]; then
      die "Failed to reach GitHub API. Check your network or set GITHUB_TOKEN."
    fi
    if echo "$ne_json" | jq -e '.message' >/dev/null 2>&1; then
      die "GitHub API request failed: $(echo "$ne_json" | jq -r '.message')" \
        "Try again later, set GITHUB_TOKEN, or install gh CLI."
    fi
    ne_version=$(echo "$ne_json" | jq -r '.tag_name' | sed 's/^v//')
  fi

  ne_nix="$REPO_ROOT/pkgs/notion-electron.nix"
  ne_current=$(grep 'version = ' "$ne_nix" | head -1 | grep -oP '[\d.]+')

  vnote "current : $ne_current"
  vnote "latest  : $ne_version"

  if [[ "$ne_version" == "$ne_current" ]]; then
    pkg_up "notion-electron" "$ne_current"
  elif [[ "$DRY_RUN" == true ]]; then
    pkg_dry "notion-electron" "$ne_current → $ne_version"
  else
    pkg_bump "notion-electron" "$ne_current → $ne_version"
    ne_url="https://github.com/anechunaev/notion-electron/releases/download/v${ne_version}/Notion_Electron-${ne_version}-x86_64.AppImage"

    note "prefetching ..."
    ne_hash=$(prefetch_hash "$ne_url")

    update_nix_field "$ne_nix" "version" "$ne_version"
    update_nix_field "$ne_nix" "hash" "$ne_hash"
  fi
fi

# ── zcode-cli ────────────────────────────────────────────────────────

if should_update "zcode-cli"; then
  status_begin "zcode-cli"
  # GitHub releases lag the git tags here (latest release 3.14.3 vs tag
  # v3.15.1), so resolve the highest tag instead of the releases API.
  zc_version=$(
    git ls-remote --tags --refs https://github.com/zai-org/ZCode 'v*' \
      | awk -F/ '{print $3}' | sed 's/^v//' | sort -V | tail -1)
  if [[ -z "$zc_version" ]]; then
    die "git ls-remote found no tags for zai-org/ZCode."
  fi

  zc_nix="$REPO_ROOT/pkgs/zcode-cli.nix"
  zc_current=$(grep 'version = ' "$zc_nix" | head -1 | grep -oP '[\d.]+')

  vnote "current : $zc_current"
  vnote "latest  : $zc_version"

  if [[ "$zc_version" == "$zc_current" ]]; then
    pkg_up "zcode-cli" "$zc_current"
  elif [[ "$DRY_RUN" == true ]]; then
    pkg_dry "zcode-cli" "$zc_current → $zc_version"
  else
    pkg_bump "zcode-cli" "$zc_current → $zc_version"
    zc_url="https://github.com/zai-org/ZCode/archive/refs/tags/v${zc_version}.tar.gz"

    note "prefetching source ..."
    zc_hash=$(prefetch_hash "$zc_url")

    update_nix_field "$zc_nix" "version" "$zc_version"
    # Two hash lines exist (src + pnpmDeps); anchor each on its preceding
    # line instead of update_nix_field, which would hit both.
    sed -i "/archive\/refs\/tags/{n;s|hash = \".*\"|hash = \"${zc_hash}\"|;}" "$zc_nix"

    note "resolving pnpm store hash (downloads the whole lockfile store) ..."
    # The pnpmDeps hash cannot be prefetched: point it at a sentinel and
    # read the got-hash from the failed FOD build.
    sed -i '/fetcherVersion = 4;/{n;s|hash = ".*"|hash = lib.fakeHash|;}' "$zc_nix"
    zc_deps_hash=$(
      nix build --no-link --impure --expr \
        "(((builtins.getFlake \"$REPO_ROOT\").inputs.nixpkgs.legacyPackages.x86_64-linux).extend (import $REPO_ROOT/pkgs/default.nix)).zcode-cli.pnpmDeps" 2>&1 \
        | grep -oP 'got:\s+\Ksha256-[^=]+=' | head -1) || true
    if [[ -z "$zc_deps_hash" ]]; then
      die "could not resolve pnpmDeps hash; pkgs/zcode-cli.nix left at version $zc_version with a fakeHash sentinel."
    fi
    sed -i "/fetcherVersion = 4;/{n;s|hash = lib.fakeHash|hash = \"${zc_deps_hash}\"|;}" "$zc_nix"

    vnote "src ${zc_hash:0:14}... deps ${zc_deps_hash:0:14}..."
    note "run nix build on the package once to verify the full build."
  fi
fi

# ── dsh (deepseek-harness flake input) ───────────────────────────────
# The only pinned input that needs compatibility logic. The candidate is
# the flake's HEAD (or DSH_REV); it is accepted only when the candidate
# kernel appears in the candidate TUI's upstream peer range, the hook
# bridge packages exist for it, and a turn smoke test passes. On success
# the flake.nix rev moves and flake.lock is updated; the dsh-orca-hooks
# section below then follows the new kernel (forced even for --only=dsh).
# The flake's dshEngines override is deliberately not used as evidence:
# it only lowers the Nix load gate, not the TUI runtime contract.

update_dsh() {
  status_begin "dsh"
  local flake="$REPO_ROOT/flake.nix"
  local current_rev target_rev target_kernel current_kernel tui_bundle tui_pkg
  local tui_peer tui_version preset tmp p

  current_rev=$(grep -oP 'deepseek-harness\.url = "github:moraxyc/deepseek-harness\.nix/\K[0-9a-f]{40}' "$flake" || true)
  if [[ -z "$current_rev" ]]; then
    die "could not read the pinned deepseek-harness rev from flake.nix."
  fi

  target_rev="${DSH_REV:-}"
  if [[ -z "$target_rev" ]]; then
    target_rev=$(git ls-remote https://github.com/moraxyc/deepseek-harness.nix HEAD 2>/dev/null |
      awk 'NR == 1 { print $1 }')
  fi
  if [[ ! "$target_rev" =~ ^[0-9a-f]{40}$ ]]; then
    pkg_skip "dsh" "could not resolve upstream HEAD (set DSH_REV=<full rev>)"
    return 0
  fi

  vnote "current : $current_rev"
  vnote "target  : $target_rev"

  if [[ "$target_rev" == "$current_rev" ]]; then
    pkg_up "dsh" "$current_rev"
    return 0
  fi

  target_kernel=$(nix --extra-experimental-features 'nix-command flakes' eval \
    --raw "github:moraxyc/deepseek-harness.nix/${target_rev}#packages.x86_64-linux.dsh.version" 2>/dev/null) || true
  if [[ -z "$target_kernel" ]]; then
    pkg_skip "dsh" "could not resolve the candidate kernel ($target_rev)"
    return 0
  fi

  current_kernel=$(nix --extra-experimental-features 'nix-command flakes' eval \
    --raw "github:moraxyc/deepseek-harness.nix/${current_rev}#packages.x86_64-linux.dsh.version" 2>/dev/null) || true
  if [[ -z "$current_kernel" ]]; then
    pkg_skip "dsh" "could not resolve the current kernel ($current_rev)"
    return 0
  fi
  if [[ "$target_kernel" != "$current_kernel" ]] &&
    [[ "$(printf '%s\n%s\n' "$current_kernel" "$target_kernel" | sort -V | head -1)" == "$target_kernel" ]]; then
    pkg_skip "dsh" "candidate kernel $target_kernel is older than current $current_kernel"
    return 0
  fi
  vnote "kernels : $current_kernel -> $target_kernel"

  tui_bundle=$(nix build --no-link --print-out-paths --extra-experimental-features 'nix-command flakes' \
    "github:moraxyc/deepseek-harness.nix/${target_rev}#legacyPackages.x86_64-linux.bundles.tui" 2>/dev/null | tail -1) || true
  if [[ -z "$tui_bundle" ]]; then
    pkg_skip "dsh" "could not build the candidate TUI bundle"
    return 0
  fi
  tui_pkg="$tui_bundle/lib/node_modules/@deepseek-harness-tui/dsh-tui/package.json"
  tui_version=$(jq -r '.version // "?"' "$tui_pkg" 2>/dev/null) || true
  tui_peer=$(jq -r '.peerDependencies["@deepseek-ai/dsh-agent"] // empty' "$tui_pkg" 2>/dev/null) || true
  if [[ -z "$tui_peer" ]]; then
    pkg_skip "dsh" "TUI $tui_version does not declare a dsh-agent peer range"
    return 0
  fi
  if ! printf '%s' "$tui_peer" |
    sed 's/||/\n/g; s/^[[:space:]]*//; s/[[:space:]]*$//' |
    grep -Fxq -- "$target_kernel"; then
    pkg_skip "dsh" "TUI $tui_version does not validate kernel $target_kernel"
    return 0
  fi

  for p in dsh-hooks-claude-code dsh-hook-protocol; do
    if ! npm view "@deepseek-ai/$p@${target_kernel}" version >/dev/null 2>&1; then
      pkg_skip "dsh" "$p@$target_kernel is not published"
      return 0
    fi
  done

  if [[ "$DRY_RUN" == true ]]; then
    pkg_dry "dsh" "$current_rev → $target_rev (kernel $target_kernel)"
    return 0
  fi

  preset=$(nix build --no-link --print-out-paths --extra-experimental-features 'nix-command flakes' \
    "github:moraxyc/deepseek-harness.nix/${target_rev}#legacyPackages.x86_64-linux.presets.tui" 2>/dev/null | tail -1) || true
  if [[ -z "$preset" ]]; then
    pkg_skip "dsh" "could not build the candidate TUI preset"
    return 0
  fi
  note "checking candidate TUI turn ..."
  if ! "$REPO_ROOT/scripts/check-dsh-tui.py" "$preset"; then
    pkg_skip "dsh" "candidate TUI turn smoke failed"
    return 0
  fi

  pkg_bump "dsh" "$current_rev → $target_rev (kernel $target_kernel)"
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dsh-pin.XXXXXX")
  cp "$flake" "$REPO_ROOT/flake.lock" "$tmp/"
  sed -i "s|deepseek-harness.url = \"github:moraxyc/deepseek-harness.nix/${current_rev}\"|deepseek-harness.url = \"github:moraxyc/deepseek-harness.nix/${target_rev}\"|" "$flake"
  if ! nix --extra-experimental-features 'nix-command flakes' \
    flake update --flake "$REPO_ROOT" deepseek-harness; then
    cp "$tmp/flake.nix" "$flake"
    cp "$tmp/flake.lock" "$REPO_ROOT/flake.lock"
    rm -rf "$tmp"
    die "failed to lock deepseek-harness at $target_rev; pin restored."
  fi
  rm -rf "$tmp"
  dsh_hooks_forced=true
}

if should_update "dsh"; then
  update_dsh
fi

# ── dsh-orca-hooks ───────────────────────────────────────────────────
# Minimal dsh bundle carrying Orca's Claude Code hook bridge packages
# (pkgs/dsh-orca-hooks.nix). The bridge's @deepseek-ai/* peers must equal
# the pinned kernel version, so the version is resolved from flake.lock
# and both npm tarballs are re-prefetched. A kernel bump whose bridge
# packages are not on npm fails here, loudly, instead of shipping a bundle
# the kernel would reject at load time.

if should_update "dsh-orca-hooks"; then
  status_begin "dsh-orca-hooks"
  doh_nix="$REPO_ROOT/pkgs/dsh-orca-hooks.nix"
  doh_current=$(grep 'version = ' "$doh_nix" | head -1 | grep -oP '"[^"]+"' | tr -d '"')
  doh_lock_rev=$(jq -r '.nodes["deepseek-harness"].locked.rev // empty' "$REPO_ROOT/flake.lock")
  if [[ -z "$doh_lock_rev" ]]; then
    die "deepseek-harness missing from flake.lock (run: nix flake lock)."
  fi
  doh_kernel=$(nix --extra-experimental-features 'nix-command flakes' eval \
    --raw "github:moraxyc/deepseek-harness.nix/${doh_lock_rev}#packages.x86_64-linux.dsh.version" 2>/dev/null) || true
  if [[ -z "$doh_kernel" ]]; then
    die "could not resolve the kernel version from the locked deepseek-harness rev ${doh_lock_rev:0:7}."
  fi

  vnote "current : $doh_current"
  vnote "kernel  : $doh_kernel"

  if [[ "$doh_kernel" == "$doh_current" ]]; then
    pkg_up "dsh-orca-hooks" "$doh_current"
  elif [[ "$DRY_RUN" == true ]]; then
    pkg_dry "dsh-orca-hooks" "$doh_current → $doh_kernel"
  else
    pkg_bump "dsh-orca-hooks" "$doh_current → $doh_kernel"
    doh_hooks_url="https://registry.npmjs.org/@deepseek-ai/dsh-hooks-claude-code/-/dsh-hooks-claude-code-${doh_kernel}.tgz"
    doh_proto_url="https://registry.npmjs.org/@deepseek-ai/dsh-hook-protocol/-/dsh-hook-protocol-${doh_kernel}.tgz"

    note "prefetching hook bridge tarballs ..."
    doh_hooks_hash=$(prefetch_hash "$doh_hooks_url")
    doh_proto_hash=$(prefetch_hash "$doh_proto_url")

    update_nix_field "$doh_nix" "version" "$doh_kernel"
    update_nix_field "$doh_nix" "hooksHash" "$doh_hooks_hash"
    update_nix_field "$doh_nix" "protocolHash" "$doh_proto_hash"
  fi
fi

# ── ene-fanctl ───────────────────────────────────────────────────────
# Userspace driver for the ENE 6K7750 ARGB controller
# (pkgs/ene-fanctl.nix). Upstream is a one-shot repo: created 2026-10-01,
# one commit, zero stars/issues since — no releases exist, so this tracks
# the default-branch HEAD. Two local patches
# (pkgs/ene-fanctl-scale.patch, pkgs/ene-fanctl-no-park.patch) ride on
# the pinned rev and are re-applied at build time; if a build fails after
# a bump, refresh those two patches against the new source.

if should_update "ene-fanctl"; then
  status_begin "ene-fanctl"
  ef_nix="$REPO_ROOT/pkgs/ene-fanctl.nix"
  ef_current=$(grep -oP 'rev = "\K[0-9a-f]{40}' "$ef_nix" | head -1)
  ef_json=""
  ef_sha=""
  if command -v gh &>/dev/null; then
    ef_json=$(gh api repos/teamlocabit/ene-6k7750-rgb/commits/main 2>/dev/null) || true
    ef_sha=$(echo "${ef_json:-}" | jq -r '.sha // empty' 2>/dev/null)
  fi
  if [[ -z "$ef_sha" || "$ef_sha" == "null" ]]; then
    ef_auth=()
    [[ -n "${GITHUB_TOKEN:-}" ]] && ef_auth=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
    ef_json=$(curl -sf --max-time 10 "${ef_auth[@]}" \
      "https://api.github.com/repos/teamlocabit/ene-6k7750-rgb/commits/main") || true
    ef_sha=$(echo "${ef_json:-}" | jq -r '.sha // empty' 2>/dev/null)
  fi
  if [[ -z "$ef_sha" || "$ef_sha" == "null" ]]; then
    die "could not read the HEAD sha of teamlocabit/ene-6k7750-rgb."
  fi

  vnote "current : ${ef_current:0:7}"
  vnote "target  : ${ef_sha:0:7}"

  # Commit shas are unordered, so there is no downgrade gate here; the
  # equality check alone decides.
  if [[ "$ef_sha" == "$ef_current" ]]; then
    pkg_up "ene-fanctl" "${ef_current:0:7}"
  elif [[ "$DRY_RUN" == true ]]; then
    pkg_dry "ene-fanctl" "${ef_current:0:7} → ${ef_sha:0:7}"
    note "if the next build fails, refresh pkgs/ene-fanctl-{scale,no-park}.patch against the new source."
  else
    pkg_bump "ene-fanctl" "${ef_current:0:7} → ${ef_sha:0:7}"
    ef_date=$(echo "$ef_json" | jq -r '.commit.committer.date // empty' 2>/dev/null | cut -d'T' -f1)
    # fetchFromGitHub's hash is the unpacked-tree narHash, NOT the raw
    # tarball hash that prefetch_hash computes — flake prefetch speaks the
    # same hash (verified: reproduces the pinned sha256 for the current rev).
    ef_hash=$(nix --extra-experimental-features 'nix-command flakes' flake prefetch --json \
      "github:teamlocabit/ene-6k7750-rgb/${ef_sha}" 2>/dev/null | jq -r '.hash // empty')
    if [[ -z "$ef_hash" ]]; then
      die "could not prefetch the source tree hash."
    fi
    update_nix_field "$ef_nix" "rev" "$ef_sha"
    update_nix_field "$ef_nix" "hash" "$ef_hash"
    [[ -n "$ef_date" ]] && update_nix_field "$ef_nix" "version" "0-unstable-${ef_date}"
    note "if the next build fails, refresh pkgs/ene-fanctl-{scale,no-park}.patch against the new source."
  fi
fi

# ── qq (linuxqq-wayland-fix and its pinned nixpkgs input) ─────────────
# Track the newest stable fix tag, resolving annotated tags to commits.
# Keep QQ at the nixpkgs revision tested by that fix, and update both
# flake inputs together. A manually pinned, untagged fix is left alone.

if should_update "qq"; then
  status_begin "qq"
  flake_nix="$REPO_ROOT/flake.nix"
  flake_lock="$REPO_ROOT/flake.lock"
  fix_url="https://github.com/SHORiN-KiWATA/linuxqq-wayland-fix.git"

  # qq version shipped by an nixpkgs rev (x86_64-linux entry of sources.nix).
  qq_version_at() {
    curl -sf --max-time 30 "https://raw.githubusercontent.com/NixOS/nixpkgs/$1/pkgs/by-name/qq/qq/sources.nix" |
      awk '/x86_64-linux = \{/ { f = 1; next } f && /version = / { sub(/.*version = "/, ""); sub(/".*/, ""); print; exit }' || true
  }

  current_rev=$(grep -oP 'nixpkgs-qq\.url = "github:NixOS/nixpkgs/\K[0-9a-f]{40}' "$flake_nix" || true)
  if [[ -z "$current_rev" ]]; then
    die "could not read the nixpkgs-qq rev from flake.nix."
  fi

  fix_current=$(grep -oP 'linuxqq-wayland-fix\.url = "github:SHORiN-KiWATA/linuxqq-wayland-fix/\K[0-9a-f]{40}' "$flake_nix" || true)
  fix_locked=$(jq -r '.nodes["linuxqq-wayland-fix"].locked.rev // empty' "$flake_lock")
  if [[ -z "$fix_current" || "$fix_current" != "$fix_locked" ]]; then
    die "linuxqq-wayland-fix pins in flake.nix and flake.lock do not match."
  fi

  fix_refs=$(git ls-remote --tags "$fix_url") || die "could not list linuxqq-wayland-fix tags."
  fix_target_tag=$(printf '%s\n' "$fix_refs" |
    awk '$2 ~ /^refs\/tags\/v[0-9]+\.[0-9]+\.[0-9]+$/ { sub(/^refs\/tags\//, "", $2); print $2 }' |
    sort -V | tail -1)
  if [[ -z "$fix_target_tag" ]]; then
    die "could not find a stable linuxqq-wayland-fix tag."
  fi
  fix_target=$(printf '%s\n' "$fix_refs" | awk -v tag="refs/tags/$fix_target_tag" '
    $2 == tag { direct = $1 }
    $2 == tag "^{}" { peeled = $1 }
    END { print peeled ? peeled : direct }
  ')
  fix_current_tag=$(printf '%s\n' "$fix_refs" | awk -v rev="$fix_current" '
    $1 == rev {
      sub(/\^\{\}$/, "", $2)
      if ($2 ~ /^refs\/tags\/v[0-9]+\.[0-9]+\.[0-9]+$/) {
        sub(/^refs\/tags\//, "", $2)
        print $2
      }
    }
  ' | sort -V | tail -1)
  if [[ ! "$fix_target" =~ ^[0-9a-f]{40}$ ]]; then
    die "could not resolve linuxqq-wayland-fix $fix_target_tag to a commit."
  fi
  if [[ "$fix_current" != "$fix_target" && -z "$fix_current_tag" ]]; then
    pkg_skip "qq" "current fix commit is not a stable tag; leaving the manual pin unchanged"
  else
    target_rev=$(curl -sf --max-time 30 "https://raw.githubusercontent.com/SHORiN-KiWATA/linuxqq-wayland-fix/${fix_target}/flake.lock" |
    jq -r '.nodes.nixpkgs.locked.rev // empty' || true)
    if [[ -z "$target_rev" ]]; then
      die "could not read the nixpkgs rev from linuxqq-wayland-fix's flake.lock (fix rev ${fix_target:0:7}). Upstream layout changed?"
    fi

    qq_current=$(qq_version_at "$current_rev")
    qq_target=$(qq_version_at "$target_rev")
    if [[ -z "$qq_current" || -z "$qq_target" ]]; then
      die "could not read qq versions from nixpkgs sources.nix" \
        "(pin ${current_rev:0:7}, target ${target_rev:0:7})."
    fi

    vnote "fix     : ${fix_current_tag:-$fix_current} → $fix_target_tag"
    vnote "current : $qq_current @ ${current_rev:0:7}"
    vnote "target  : $qq_target @ ${target_rev:0:7}"

    # Never advance the fix while leaving it paired with a different QQ.
    older=$(printf '%s\n%s\n' "$qq_target" "$qq_current" | sort -V | head -1)
    if [[ "$qq_target" != "$qq_current" && "$older" == "$qq_target" ]]; then
      pkg_skip "qq" "fix pins qq $qq_target, older than local $qq_current"
    elif [[ "$fix_current" == "$fix_target" && "$current_rev" == "$target_rev" ]]; then
      pkg_up "qq" "$fix_target_tag / $qq_current"
    elif [[ "$DRY_RUN" == true ]]; then
      pkg_dry "qq" "${fix_current_tag:-$fix_current} → $fix_target_tag; qq $qq_current → $qq_target"
    else
      pkg_bump "qq" "${fix_current_tag:-$fix_current} → $fix_target_tag; qq $qq_current → $qq_target"
      qq_tmp=$(mktemp -d "${TMPDIR:-/tmp}/qq-pin.XXXXXX")
      cp "$flake_nix" "$flake_lock" "$qq_tmp/"
      if ! {
        sed -i "s|linuxqq-wayland-fix.url = \"github:SHORiN-KiWATA/linuxqq-wayland-fix/${fix_current}\"|linuxqq-wayland-fix.url = \"github:SHORiN-KiWATA/linuxqq-wayland-fix/${fix_target}\"|; s|# Pinned to v[0-9.]* (commit);|# Pinned to ${fix_target_tag} (commit);|" "$flake_nix" &&
        sed -i "s|nixpkgs-qq.url = \"github:NixOS/nixpkgs/${current_rev}\"|nixpkgs-qq.url = \"github:NixOS/nixpkgs/${target_rev}\"|" "$flake_nix" &&
        nix --extra-experimental-features 'nix-command flakes' flake update --flake "$REPO_ROOT" linuxqq-wayland-fix nixpkgs-qq
      }; then
        cp "$qq_tmp/flake.nix" "$flake_nix"
        cp "$qq_tmp/flake.lock" "$flake_lock"
        rm -rf "$qq_tmp"
        die "failed to update linuxqq-wayland-fix and nixpkgs-qq; pins restored."
      fi
      rm -rf "$qq_tmp"
    fi
  fi
fi

# ── mcpp ─────────────────────────────────────────────────────────────
# mcpp-community/mcpp, the prebuilt C++23 build tool that drives the Hermes
# 0.8.0 workspace (pkgs/mcpp/default.nix). Hermes pins an exact bundle:
# scripts/prepare-mcpp-ci.sh asserts `mcpp --version`. Follow that pin from
# the latest Hermes release instead of GitHub's newest mcpp, so the tool
# cannot drift ahead of the host that was validated against it.

if should_update "mcpp"; then
  status_begin "mcpp"
  mcpp_nix="$REPO_ROOT/pkgs/mcpp/default.nix"
  mcpp_current=$(grep -m1 '^  version = ' "$mcpp_nix" | grep -oP '[\d.]+')

  if command -v gh &>/dev/null; then
    hm_latest=$(gh api repos/MrOz59/Hermes/releases/latest --jq '.tag_name' | sed 's/^v//')
    mcpp_version=$(gh api "repos/MrOz59/Hermes/contents/scripts/prepare-mcpp-ci.sh?ref=v${hm_latest}" --jq '.content' \
      | base64 -d | sed -n 's/^version=\([0-9.]*\)$/\1/p' | head -1)
  else
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
      hm_json=$(curl -sf --max-time 10 -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/repos/MrOz59/Hermes/releases/latest" || true)
    else
      hm_json=$(curl -sf --max-time 10 "https://api.github.com/repos/MrOz59/Hermes/releases/latest" || true)
    fi
    if [[ -z "$hm_json" ]]; then
      die "Failed to reach GitHub API. Check your network or set GITHUB_TOKEN."
    fi
    hm_latest=$(echo "$hm_json" | jq -r '.tag_name' | sed 's/^v//')
    mcpp_version=$(curl -sf "https://raw.githubusercontent.com/MrOz59/Hermes/v${hm_latest}/scripts/prepare-mcpp-ci.sh" \
      | sed -n 's/^version=\([0-9.]*\)$/\1/p' | head -1)
  fi
  [[ -n "$mcpp_version" ]] || die "could not read the mcpp pin from Hermes v${hm_latest}"

  vnote "current : $mcpp_current"
  vnote "pinned  : $mcpp_version (Hermes v$hm_latest)"

  if [[ "$mcpp_version" == "$mcpp_current" ]]; then
    pkg_up "mcpp" "$mcpp_current"
  elif [[ "$DRY_RUN" == true ]]; then
    pkg_dry "mcpp" "$mcpp_current → $mcpp_version (Hermes v$hm_latest)"
  else
    older=$(printf '%s\n%s\n' "$mcpp_version" "$mcpp_current" | sort -V | head -1)
    if [[ "$older" == "$mcpp_version" ]]; then
      pkg_skip "mcpp" "Hermes pins $mcpp_version, older than local $mcpp_current"
    else
      pkg_bump "mcpp" "$mcpp_current → $mcpp_version (Hermes v$hm_latest)"
      mcpp_url="https://github.com/mcpp-community/mcpp/releases/download/v${mcpp_version}/mcpp-${mcpp_version}-linux-x86_64.tar.gz"
      note "prefetching release bundle ..."
      mcpp_hash=$(nix store prefetch-file --json "$mcpp_url" 2>/dev/null | jq -r '.hash')
      if [[ -z "$mcpp_hash" || "$mcpp_hash" == "null" ]]; then
        die "mcpp prefetch failed for $mcpp_url"
      fi
      update_nix_field "$mcpp_nix" "version" "$mcpp_version"
      update_nix_field "$mcpp_nix" "hash" "$mcpp_hash"
    fi
  fi
fi

# ── hermes ───────────────────────────────────────────────────────────
# MrOz59/Hermes (Apollo-derived streaming host), pkgs/hermes/default.nix.
# Since 0.8.0 the upstream build is mcpp+bun rather than CMake+npm, so a
# bump moves these pins:
#   - the source tree, fetched WITH submodules (vendored static ffmpeg,
#     moonlight-common-c, glad);
#   - the libvirtualhid commit, read from scripts/prepare-mcpp-linux-sdk.sh
#     at the new tag so the pin stays in lockstep with upstream;
#   - the source hash (Fixed-output gitSrc);
#   - the bun web-dependency hash (Fixed-output webDeps).
# The mcpp bundle itself has its own target (mcpp).
# nix-prefetch-git tolerates a failed submodule update, so a flaky network
# can produce a hash-consistent but incomplete tree; the package's
# postPatch fails loudly on that, and the run must simply be repeated.

if should_update "hermes"; then
  status_begin "hermes"
  hm_nix="$REPO_ROOT/pkgs/hermes/default.nix"
  hm_attr=".nixosConfigurations.briefcase.pkgs.hermes"
  hm_current=$(grep -m1 '^  version = ' "$hm_nix" | grep -oP '[\d.]+')
  hm_fake="sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="

  if command -v gh &>/dev/null; then
    hm_version=$(gh api repos/MrOz59/Hermes/releases/latest --jq '.tag_name' | sed 's/^v//')
  else
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
      hm_json=$(curl -sf --max-time 10 -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/repos/MrOz59/Hermes/releases/latest" || true)
    else
      hm_json=$(curl -sf --max-time 10 "https://api.github.com/repos/MrOz59/Hermes/releases/latest" || true)
    fi
    if [[ -z "$hm_json" ]]; then
      die "Failed to reach GitHub API. Check your network or set GITHUB_TOKEN."
    fi
    hm_version=$(echo "$hm_json" | jq -r '.tag_name' | sed 's/^v//')
  fi

  vnote "current : $hm_current"
  vnote "latest  : $hm_version"

  if [[ "$hm_version" == "$hm_current" ]]; then
    pkg_up "hermes" "$hm_current"
  elif [[ "$DRY_RUN" == true ]]; then
    pkg_dry "hermes" "$hm_current → $hm_version"
  else
    pkg_bump "hermes" "$hm_current → $hm_version"

    # 1. libvirtualhid commit, read from the new tag's SDK script.
    note "pinning libvirtualhid ..."
    if command -v gh &>/dev/null; then
      hm_sdk=$(gh api "repos/MrOz59/Hermes/contents/scripts/prepare-mcpp-linux-sdk.sh?ref=v${hm_version}" --jq '.content' | base64 -d)
    else
      hm_sdk=$(curl -sf "https://raw.githubusercontent.com/MrOz59/Hermes/v${hm_version}/scripts/prepare-mcpp-linux-sdk.sh" || true)
    fi
    hm_vhid_rev=$(printf '%s\n' "$hm_sdk" | sed -n 's/^revision=\([0-9a-f]\{40\}\)/\1/p' | head -1)
    [[ -n "$hm_vhid_rev" ]] || die "could not read the libvirtualhid revision from v${hm_version}"
    hm_old_vhid_rev=$(grep -m1 -A2 'repo = "libvirtualhid"' "$hm_nix" | grep -oP 'rev = "\K[0-9a-f]{40}')
    if [[ "$hm_vhid_rev" != "$hm_old_vhid_rev" ]]; then
      sed -i "s|rev = \"$hm_old_vhid_rev\"|rev = \"$hm_vhid_rev\"|" "$hm_nix"
      sed -i "/repo = \"libvirtualhid\"/,/hash = \"/{s|hash = \"sha256-[^\"]*\"|hash = \"${hm_fake}\"|}" "$hm_nix"
      hm_vhid_got=$(nix build "$hm_attr.libvirtualhid" --no-link --option builders "" 2>&1 \
        | grep -oP 'got:\s+sha256-\S+' | head -1 | grep -oP 'sha256-\S+')
      [[ -n "$hm_vhid_got" ]] || die "could not read the libvirtualhid hash from the build error"
      sed -i "/repo = \"libvirtualhid\"/,/hash = \"/{s|hash = \"sha256-[^\"]*\"|hash = \"${hm_vhid_got}\"|}" "$hm_nix"
    fi

    # 2. source hash, submodules included.
    note "prefetching source with submodules ..."
    update_nix_field "$hm_nix" "version" "$hm_version"
    sed -i "/repo = \"Hermes\"/,/hash = \"/{s|hash = \"sha256-[^\"]*\"|hash = \"${hm_fake}\"|}" "$hm_nix"
    hm_src_got=$(nix build "$hm_attr.gitSrc" --no-link --option builders "" 2>&1 \
      | grep -oP 'got:\s+sha256-\S+' | head -1 | grep -oP 'sha256-\S+')
    [[ -n "$hm_src_got" ]] || die "could not read the source hash from the build error"
    sed -i "/repo = \"Hermes\"/,/hash = \"/{s|hash = \"sha256-[^\"]*\"|hash = \"${hm_src_got}\"|}" "$hm_nix"

    # 3. bun web-dependency hash. The lockfile pins the whole node_modules
    #    tree, so its fixed-output hash moves with any dependency change.
    note "resolving bun web dependency hash ..."
    hm_old_web=$(grep -m1 'outputHash = ' "$hm_nix" | grep -oP 'sha256-[^"]+')
    sed -i "s|outputHash = \"$hm_old_web\"|outputHash = \"$hm_fake\"|" "$hm_nix"
    hm_web_got=$(nix build "$hm_attr.webDeps" --no-link --option builders "" 2>&1 \
      | grep -oP 'got:\s+sha256-\S+' | head -1 | grep -oP 'sha256-\S+')
    [[ -n "$hm_web_got" ]] || die "could not read the webDeps hash from the build error"
    sed -i "s|outputHash = \"$hm_fake\"|outputHash = \"$hm_web_got\"|" "$hm_nix"

    # 4. full verification build, local by repo policy (AGENTS.md §6).
    note "verifying build ..."
    nix build "$hm_attr" --no-link --option builders "" \
      || die "hermes v${hm_version} failed to build; hashes above were applied but the build is broken"
  fi
fi

# ── hermes-kms ───────────────────────────────────────────────────────
# MrOz59/Hermes-KMS, the out-of-tree virtual-display kernel module
# (pkgs/hermes-kms/default.nix). No submodules, so a plain tarball
# prefetch yields the fetchFromGitHub hash. The module currently cannot
# drive an output under niri (Smithay multigpu requires a per-device GL
# renderer; Mesa has no DRI driver for the virtual card) — the package is
# kept current so the backend is one config flip away when that changes.

if should_update "hermes-kms"; then
  status_begin "hermes-kms"
  hk_nix="$REPO_ROOT/pkgs/hermes-kms/default.nix"
  hk_current=$(grep -m1 '^  version = ' "$hk_nix" | grep -oP '[\d.]+')

  if command -v gh &>/dev/null; then
    hk_version=$(gh api repos/MrOz59/Hermes-KMS/releases/latest --jq '.tag_name' | sed 's/^v//')
  else
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
      hk_json=$(curl -sf --max-time 10 -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/repos/MrOz59/Hermes-KMS/releases/latest" || true)
    else
      hk_json=$(curl -sf --max-time 10 "https://api.github.com/repos/MrOz59/Hermes-KMS/releases/latest" || true)
    fi
    if [[ -z "$hk_json" ]]; then
      die "Failed to reach GitHub API. Check your network or set GITHUB_TOKEN."
    fi
    hk_version=$(echo "$hk_json" | jq -r '.tag_name' | sed 's/^v//')
  fi

  vnote "current : $hk_current"
  vnote "latest  : $hk_version"

  if [[ "$hk_version" == "$hk_current" ]]; then
    pkg_up "hermes-kms" "$hk_current"
  elif [[ "$DRY_RUN" == true ]]; then
    pkg_dry "hermes-kms" "$hk_current → $hk_version"
  else
    pkg_bump "hermes-kms" "$hk_current → $hk_version"

    note "prefetching hermes-kms v${hk_version} ..."
    hk_url="https://github.com/MrOz59/Hermes-KMS/archive/refs/tags/v${hk_version}.tar.gz"
    hk_hash=$(prefetch_hash "$hk_url") || die "hermes-kms prefetch failed"

    hk_old=$(grep -m1 'hash = ' "$hk_nix" | grep -oP 'sha256-[^"]+')
    update_nix_field "$hk_nix" "version" "$hk_version"
    sed -i "s|hash = \"$hk_old\"|hash = \"$hk_hash\"|" "$hk_nix"

    note "verifying build ..."
    nix build ".#nixosConfigurations.briefcase.pkgs.hermes-kms" --no-link --option builders "" \
      || die "hermes-kms v${hk_version} failed to build against the host kernel"
  fi
fi

# ── summary ──────────────────────────────────────────────────────────

parts=()
if [[ $n_updated -gt 0 ]]; then parts+=("$n_updated updated"); fi
if [[ $n_dry -gt 0 ]]; then parts+=("$n_dry would update"); fi
if [[ $n_skipped -gt 0 ]]; then parts+=("$n_skipped skipped"); fi
if [[ $n_uptodate -gt 0 ]]; then parts+=("$n_uptodate up to date"); fi
tally=""
for p in "${parts[@]}"; do
  tally+="${tally:+ · }$p"
done
if [[ -z "$tally" ]]; then
  tally="nothing selected (--only matched no package)"
fi
printf '\n%s (%ss)\n' "$tally" "$SECONDS"
