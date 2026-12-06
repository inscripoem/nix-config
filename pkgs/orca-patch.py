#!/usr/bin/env python3
r"""Regex-based patcher for orca (Linux), five semantic edits.

Upstream gates every piece of tray plumbing on win32/darwin, so the Linux
build quits outright on window close, and there is no headless/silent
boot path. This script makes five semantic edits across the tray and main
window code:

  The tray chunk is unpacked in 1.4.283 and stored in app.asar in 1.4.290:
  1. Tray creation gate (platform!==`win32`&&platform!==`darwin`
     -> win32 becomes linux). On Linux the tray is then created through
     the exact code Windows uses (bundled icon + context menu Open
     Orca/Quit); the darwin branch (template icon, menubar extras) is
     not taken.
  2. Tray click/tooltip gate: upstream keeps this on win32 even after tray
     creation, so the Linux SNI item would have no tooltip and no click
     handler. In 1.4.290 the tooltip and click gates are separate. Un-gating
     both to linux makes a single left-click on the DMS
     tray icon call Activate -> Electron's Tray click event -> onOpen,
     restoring the hidden window. The tooltip text is "Orca"; Electron's
     appindicator backend does not surface it as the SNI Title property,
     so hosts keep showing the cosmetic Id "Orca_status_icon_1".

  app.asar (archive re-laid out after patching, replacements may change
  length):
  3. Close-handler platform gate: same win32->linux swap, so the close
     event is allowed to consider hiding instead of quitting.
  4. The persisted-setting read in the close handler becomes a constant
     falsy term (short-circuited, so the setting is never even read).
     Upstream's first-run settings migration persists
     "minimizeToTrayOnClose":false into profile-state.db for every fresh
     profile (verified in the wild), so a default-flip alone never helps
     existing profiles; treating the stored value as advisory makes
     close always hide.
  5. Boot-time show funnel: inserts `!process.env.ORCA_SILENT_START&&`
     in front of the inner quit check inside the main window's
     ready-to-show handler, so an autostart launch with
     ORCA_SILENT_START=1 boots to tray only (tray creation hooks the
     same ready-to-show event and is independent of window visibility;
     close-to-tray above keeps it resident). Every other entry point —
     manual launch (gate unset), tray Open Orca/click, second-instance
     restore — keeps its own show path untouched.

     The funnel shape changes between releases; re-verify against the
     current main-runtime.js when the anchor misses. 1.4.271 used a
     De Morgan form where the reveal group was an expression statement;
     1.4.283 wraps it in a one-shot latch and uses the group's value as
     an if condition, moving the fullscreen restore into the body:

       if(!c&&(c=!0,clearFallbackTimer(),!getIsQuitting()&&(
           revealInBackground?(showInactive(),savedMax&&linux&&maximize())
                             :(savedMax&&maximize(),show()),
           savedFullScreen&&!isQuitting&&!revealInBackground))){
         setFullScreen(!0)
       }

     That is why the gate must be conjunctive. A `...||` prefix was
     harmless in 1.4.271's expression position, but here autostart makes
     the whole condition truthy and runs the fullscreen-restore body on
     the hidden window; enter-full-screen then persists
     windowFullScreen:true, and every later launch (manual or tray)
     reopens fullscreen. (Observed on 1.4.283: state flipped false ->
     true after the first silent start.)

     The gate is inserted before the inner `!getIsQuitting()&&` group,
     i.e. after the latch is set and the fallback timer cleared, so the
     did-finish-load retrigger and the 10s fallback stay no-ops under
     silent start. Being conjunctive, it makes the condition false and
     short-circuits the whole group — fullscreen restore included.

Quit still works: the tray menu's Quit sets isQuitting first, and the
close handler short-circuits on getIsQuitting() before the hide branch.

Tolerance design: orca releases ship minified bundles whose identifiers
are reshuffled on every version bump, so anchors hard-coding names
(gf.setToolTip(Sf())) broke at 1.4.245. Every pattern here pins only
semantically stable scaffolding (process.platform comparisons, setting
names, call shapes) and wildcards the minified identifiers with \w+.
What still breaks the build: upstream refactoring one of the five sites
themselves — which fails loudly with a context dump rather than
silently shipping a close-quits-on-Linux regression.

Target discovery: 1.4.283 places the tray implementation in an unpacked
system-tray-*.js, while 1.4.290 stores it in an asar startup chunk. The
unpacked file's win32->linux swaps are byte-neutral and written in place;
the asar is re-laid out after its edits (other stored files' bytes kept
verbatim, all header offsets/sizes and the pickle framing recomputed,
"unpacked" entries untouched). Electron only enforces asar integrity
hashes on macOS/Windows (the EmbeddedAsarIntegrityValidation fuse is 0 in
this binary), so no fuse handling is needed on Linux.

Version bumps ride the llm-agents flake input (see home/packs/ai/orca.nix);
there is no update-versions.sh section (same exemption class as the
workbuddy autostart twin).
"""

import glob
import json
import os
import re
import struct
import sys

# Conjunctive: the funnel group is an if condition in 1.4.283, so silent
# start must make it false (see patch 5 in the docstring).
GATE = b"!process.env.ORCA_SILENT_START&&"

# Minified identifiers may start with "$": 1.4.246 renamed the tray
# tooltip helper to `$i`, which \w does not match.
ID = rb"[\w$]+"

# (name, pattern, replacement): replacement is a function over the match
# bytes. win32->linux swaps are byte-length neutral, which is why the
# unpacked tray chunk can be rewritten in place.
TRAY_PATCHES = [
    (
        "tray-creation-gate",
        rb"process\.platform!==`win32`&&process\.platform!==`darwin`\)return null",
        lambda m: m.group(0).replace(b"win32", b"linux"),
    ),
    (
        "tray-click-tooltip-gate",
        rb"process\.platform===`win32`\?\(" + ID + rb"\.setToolTip\(" + ID + rb"\(\)\)",
        lambda m: m.group(0).replace(b"win32", b"linux"),
    ),
]

# In 1.4.290 the tray chunk is stored in the archive and its tooltip and
# click platform checks are separate. The creation gate is unchanged.
ASAR_TRAY_PATCHES = [
    TRAY_PATCHES[0],
    (
        "tray-tooltip-gate",
        rb"process\.platform===`win32`\?" + ID + rb"\.setToolTip\(" + ID + rb"\(\)\):" + ID + rb"\(\)",
        lambda m: m.group(0).replace(b"win32", b"linux"),
    ),
    (
        "tray-click-gate",
        rb"process\.platform===`win32`\?" + ID + rb"\.on\(`click`," + ID + rb"\(\(\)=>" + ID + rb"\.onOpen\(\)\)\):" + ID + rb"\(!0\)",
        lambda m: m.group(0).replace(b"win32", b"linux"),
    ),
]

# (name, pattern, replacement): these edit app.asar, whose header is
# re-laid out after patching, so lengths may change.
ASAR_PATCHES = [
    (
        "close-handler-platform-gate",
        rb"process\.platform!==`win32`\|\|(" + ID + rb")\.isRendererProcessGone\(\)",
        lambda m: m.group(0).replace(b"win32", b"linux"),
    ),
    (
        "close-handler-setting-read",
        rb"(" + ID + rb")\?\.getSettings\(\)\.minimizeToTrayOnClose!==!0",
        lambda m: b"!!0&&" + m.group(0)[: -len(b"!==!0")],
    ),
    # 1.4.283 latch form (see module docstring). Stable scaffolding: the
    # latch/timer wrapper, revealInBackground split, maximize/showInactive/
    # setFullScreen call shapes, and the win32 comparison.
    (
        "boot-show-silent-gate",
        rb"!" + ID + rb"\." + ID + rb"\(\)&&\("
        + ID + rb"\?\(" + ID + rb"\.showInactive\(\)," + ID
        + rb"&&process\.platform!==`win32`&&" + ID + rb"\.maximize\(\)\):\("
        + ID + rb"&&" + ID + rb"\.maximize\(\)," + ID + rb"\." + ID
        + rb"\(" + ID + rb"\)\)," + ID + rb"&&!" + ID + rb"\." + ID
        + rb"\(\)&&!" + ID + rb"\)",
        lambda m: GATE + m.group(0),
    ),
]


def fail(msg):
    sys.exit(f"orca patch: {msg}")


def find_tray_chunk(asar):
    pattern = os.path.join(
        os.path.dirname(asar),
        "app.asar.unpacked",
        "out",
        "main",
        "chunks",
        "system-tray-*.js",
    )
    matches = sorted(glob.glob(pattern))
    if len(matches) > 1:
        fail(f"expected at most one system-tray chunk matching {pattern}, found {len(matches)}")
    return matches[0] if matches else None


def apply_tray_patches(path):
    with open(path, "rb") as fh:
        original = fh.read()
    data = original
    applied = []
    for name, pattern, repl in TRAY_PATCHES:
        linux_form = pattern.replace(b"win32", b"linux")
        hits = list(re.finditer(pattern, data))
        done = list(re.finditer(linux_form, data))
        if not hits:
            if len(done) == 1:
                continue
            fail(f"{name}: pattern matched 0 times in {path} (linux form: {len(done)}); refresh the anchor")
        if len(hits) != 1 or done:
            fail(
                f"{name}: pattern matched {len(hits)} times in {path} "
                f"(linux form: {len(done)}), expected 1; refresh the anchor"
            )
        m = hits[0]
        data = data[: m.start()] + repl(m) + data[m.end() :]
        applied.append(name)
    if len(data) != len(original):
        fail(f"{path}: tray patch changed the file length; byte-neutrality broken")
    if data != original:
        with open(path, "wb") as fh:
            fh.write(data)
    return applied


def main():
    asar = sys.argv[1]
    tray = find_tray_chunk(asar)
    tray_applied = apply_tray_patches(tray) if tray else []

    with open(asar, "rb") as fh:
        data = fh.read()

    if GATE in data:
        if tray_applied:
            print(f"orca patch: asar already patched; applied {', '.join(tray_applied)} to {tray}")
        else:
            print("orca patch: already applied, nothing to do")
        return

    # Frame layout: [0:4] pickle tag (4), [4:8] h1, [8:12] h2, [12:16] h3
    # = header JSON byte length; JSON at [16:16+h3]; data section starts
    # at base = 8 + h1 and entry offsets are relative to base. Chromium
    # pickle pads the payload to a 4-byte boundary.
    h1, h2, h3 = struct.unpack("<III", data[4:16])
    base = 8 + h1
    pad = (-h3) % 4
    if not (h1 == h2 + 4 and h2 == 4 + h3 + pad and base == 16 + h3 + pad):
        fail(f"unexpected pickle framing h1={h1} h2={h2} h3={h3}")
    header = json.loads(data[16 : 16 + h3])

    entries = []

    def walk(node, path):
        if "files" in node:
            for name, child in node["files"].items():
                walk(child, f"{path}/{name}")
            return
        if node.get("unpacked"):
            return
        entries.append([path, node, None])

    walk(header, "")
    if not entries:
        fail("asar header contains no stored entries")

    # Extract every stored file in archive order.
    recs = []
    for path, node, _chunk in entries:
        off = int(node["offset"])
        size = node["size"]
        if off + size > len(data):
            fail(f"{path} extends past archive end")
        recs.append([path, node, off, data[base + off : base + off + size]])
    recs.sort(key=lambda r: r[2])

    # Locate each pattern across the whole archive first: every patch must
    # match exactly one stored byte range, so a future reshuffle that moves
    # or duplicates a site fails loudly with its context instead of
    # silently skipping or corrupting a second match.
    applied = list(tray_applied)
    patches = ASAR_PATCHES if tray else ASAR_TRAY_PATCHES + ASAR_PATCHES
    for name, pattern, repl in patches:
        hits = []
        for rec in recs:
            for m in re.finditer(pattern, rec[3]):
                hits.append((rec, m))
        if len(hits) != 1:
            contexts = [
                data[base + r[2] + m.start() - 40 : base + r[2] + m.end() + 40]
                for r, m in hits[:3]
            ]
            fail(
                f"{name}: pattern matched {len(hits)} times across the archive, "
                f"expected 1; refresh the anchor. Contexts: {contexts!r}"
            )
        rec, m = hits[0]
        chunk = rec[3]
        rec[3] = chunk[: m.start()] + repl(m) + chunk[m.end() :]
        applied.append(name)

    # Re-layout: sequential offsets, sizes updated in place (assignment
    # keeps each key's original position, so upstream JSON key order is
    # preserved).
    out = bytearray()
    cur = 0
    for path, node, _off, chunk in recs:
        node["offset"] = str(cur)
        node["size"] = len(chunk)
        out += chunk
        cur += len(chunk)

    new_json = json.dumps(header, separators=(",", ":")).encode()
    new_pad = (-len(new_json)) % 4
    new_h2 = 4 + len(new_json) + new_pad
    new_h1 = new_h2 + 4
    blob = (
        struct.pack("<IIII", 4, new_h1, new_h2, len(new_json))
        + new_json
        + b"\0" * new_pad
        + bytes(out)
    )

    # Roundtrip: the rebuilt frame must parse back to the same content.
    rb1, rb2, rb3 = struct.unpack("<III", blob[4:16])
    if not (rb1 == new_h1 and rb2 == new_h2 and rb3 == len(new_json)):
        fail("rebuilt frame does not roundtrip")
    if json.loads(blob[16 : 16 + rb3]) != header:
        fail("rebuilt header does not roundtrip")
    if blob.count(GATE) != 1:
        fail("gate missing after re-layout")

    with open(asar, "wb") as fh:
        fh.write(blob)
    targets = f"{asar} and {tray}" if tray else asar
    print(
        f"orca patch: applied {', '.join(applied)} to {targets} "
        f"(archive re-laid out, {len(data)} -> {len(blob)} bytes)"
    )


if __name__ == "__main__":
    main()
