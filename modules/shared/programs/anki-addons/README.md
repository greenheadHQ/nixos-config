# Desktop Anki add-ons

AnkiWeb sync does not install desktop add-ons on another computer. This Home
Manager module pins the nine AnkiWeb add-ons in `sources.json`, AnkiConnect
from nixpkgs and the local `nixos-difficulty-badge` package, and applies them
to the existing macOS Anki installation. The deployment manager does not install/upgrade Anki,
enable `programs.anki`, or open/change `prefs21.db`, collections or sync accounts.
The MiniPC's `anki-host` service builds its own patched variant of the same
nixpkgs AnkiConnect package.

The personal Mac enables this module; the work Mac imports it but leaves it off.
Opt in on another Mac with `programs.ankiAddons.enable = true`. The base path is
defined in `libraries/constants.nix`; a custom Anki `-b` directory can be selected
with `programs.ankiAddons.baseDirectory`. Linux desktop support is not wired in.

## Apply and ownership

Close Anki before `nrs`. Home Manager runs `anki-addons apply` after the write
boundary. If any Anki process owned by the user is running, activation prints
that deployment is deferred and leaves the add-ons untouched. After closing it,
run `anki-addons apply`. No automatic process termination or background retry.
Do not launch Anki while applying; the process guard is checked twice, but Anki
does not participate in the deployment lock.

Each add-on is a writable directory, not a symlink into the Nix store.
`tests/anki-addons/test_manage.py` pins the `meta.json` config, enabled-state
and package-metadata merge rules. Defaults and the declared custom
config overrides are shared across machines, not every transient GUI setting.
Never put API keys or other secrets in the Nix config.

Customize Keyboard Shortcuts disables the reviewer's `delete note` and the
Browser's `delete` shortcuts with `<nop>`. This leaves Command+Backspace available
for text editing without accidentally deleting a note. The deletion menus remain
available. This desktop setting is shared by local profiles and does not sync to
AnkiMobile.

`tests/anki-addons/test_manage.py` pins the `user_files`, unknown-runtime-file,
obsolete-code and symlinked-tree handling. Removing an
entry from the complete declared add-on set removes only an add-on recorded in
`addons21/.nix-managed.json`; removing the module/setting `enable = false` does
not uninstall anything. For a smaller list, override the set with `lib.mkForce`.
Interrupted transactions require explicit recovery before another apply.

Anki's `update_enabled = false` keeps managed add-ons out of automatic update
prompts/default selections. A user can still explicitly select an update in
Anki; the next apply restores the pinned code. Perform durable updates in Nix.

`tests/anki-addons/test_manage.py` pins the numeric AnkiWeb ID and local-package
allowlist rules.

## Inspection candidate badge

The local add-on supplies a fresh, card-specific payload before each reviewer
question and answer for the managed `학습 Basic` note type. The managed template
shows a yellow `점검 후보` badge above the question; selecting it reveals the
Again/Hard evidence. This is a suggestion to inspect the content, not a diagnosis
of difficulty or motivation. Sibling cards are evaluated independently.

The add-on reads the local review history and replays the same policy used by
the host/MCP helper. It never writes cards, notes, tags, flags, review logs or
scheduling settings. `tests/anki-addons/test_difficulty_desktop.py` pins the
per-display payload, failure and preview/unmanaged-card behavior.

The policy, reassessment and mobile initialization are defined in the
[host README](../../../nixos/programs/anki-host/README.md#점검-후보-배지와-재평가).

## Sources and updates

`sources.json` records the official source URL, archive SHA-256 and modification
timestamp. The `p` parameter selects a distribution for the requested Anki version; **it is not an
immutable add-on version URL**. The initial archives match the installed code
byte for byte. We use those distributions rather than upstream HEAD or a
different nixpkgs revision, preserving bundled JavaScript and vendor files.

Note Linker uses the upstream `v.2026.08.10` release asset after AnkiWeb replaced
its distribution. That asset is byte-identical to the original pinned archive;
the hash and modification timestamp remain unchanged.

AnkiConnect comes from the nixpkgs `ankiAddons.anki-connect` package, which
builds the upstream `25.11.9.0` release from its immutable archive. AnkiWeb now
returns a JSON-RPC API rewrite for every point version, including the `p=250903`
selector that had kept the original distribution. The upstream plugin directory
is byte-identical to that original archive, so the package keeps the AnkiWeb ID
and the original modification timestamp, and an existing installation sees no
code change. A flake update can change the nixpkgs package. The add-on is a
fixed-output derivation pinned to the reviewed plugin directory's NAR hash, like
the former `fetchurl`: a store that already holds it keeps installing the
reviewed code, while a fresh build (CI) fails on the hash mismatch after a new
version, patch or build change. An eval check also pins the reviewed version.
Review the new code before updating both.

The Note Linker package applies one local rendering patch: markers inside
`pre`, `code`, `script`, `style` and `textarea` remain literal. This prevents
code examples from becoming links before syntax highlighting runs. Its
graph/index extraction is unchanged. The patch is applied with zero fuzz;
review it again when updating the pinned distribution.

If AnkiWeb replaces a distribution, a fresh build fails on the hash mismatch
rather than silently updating. Existing Nix generations/cache retain the old
package while rooted, but AnkiWeb does not guarantee old downloads. Preserve
the package closure in a Nix cache for long-term/offline recovery. A Nix hash
alone is not a permanent source archive. Do not blindly replace the hash after
a mismatch: download/review the new distribution, compare its metadata and
code, test it with the desktop Anki version, then update URL/hash/mod together.

Build all packages independently of Anki:

```sh
nix develop --command nix build .#ankiDesktopAddons --no-link
```

## Backups and rollback

Before a changed apply, the whole previous `addons21` tree is retained under
`Anki2/.nix-anki-addons/<backup-id>` with private parent permissions. The ID is
printed after deployment. Identical applies do not create another backup.
Backups are not automatically pruned and are local, not synced by AnkiWeb.

```sh
anki-addons list-backups --json
anki-addons restore <backup-id>
anki-addons recover
```

`list-backups` reads the local snapshots without creating directories, a lock,
or config, and works while Anki is running. Without `--json`, it prints a short
ID/size/add-on-count list. `tests/anki-addons/test_manage.py` pins the `--json`
field contract and its redaction.

Backups are ordered by ID, not time. Symlinks, special
files and malformed metadata are refused with a generic error rather than
partial or misleading inventory. Listing takes no write lock, so retry if a
concurrent apply/recovery makes the scan fail. Inventory does not establish
that a snapshot is compatible with the current Anki version.

`restore` restores the entire add-on snapshot (including unmanaged add-ons and
runtime files), preserving the replaced tree as a new backup. The original
snapshot remains available. It does not restore cards. `recover` is only for
an apply interrupted between the directory renames: it restores the pre-apply
tree and retains an already installed replacement as another backup. Review
the recovered tree before reapplying. A subsequent apply enforces the currently
installed Nix declaration again; use the previous Nix generation/declaration
for a durable code rollback. Runtime data migrations may require restoring the
matching snapshot too.

## Verification

```sh
nix develop --command bash tests/run-anki-addons-tests.sh
nix develop --command bash tests/run-eval-tests.sh
```

Filesystem tests cover adoption, state preservation, removal, reapplication,
rollback, process guards, lock contention and failed/interrupted swaps. They
use temporary directories and never the user's collection. Runtime acceptance
must additionally load the selected distributions in a separate Anki `-b`
directory without a sync login and check editor/reviewer functionality.

For a compatibility check, select one actual Anki version and one pinned add-on
set. Use a disposable `-b` directory, never sign in to AnkiWeb, and use synthetic
notes. For GUI editing, follow the [hosting-anki Mac GUI safety boundary](../../../../.claude/skills/hosting-anki/SKILL.md#mac-gui-자동화-안전-경계):
use manual or API operations for the restricted editor/Browse windows until
their isolated A/B verification passes.

Run at least these checks in normal mode with the selected add-ons loaded:

1. Start Anki and confirm the selected add-ons load without an error.
2. Add/edit a synthetic note and exercise representative editor add-on actions.
3. Review question → answer → grade → next card, including representative
   reviewer add-on actions such as a Note Linker preview or a configured control.

Keep the acceptance summary for the exact combination tested in the relevant
PR or issue; keep only personal or sensitive diagnostic material private:

| Item | Recorded value |
| --- | --- |
| Run date | `<date with timezone>` |
| Anki / OS | `<actual Anki version>` / `<OS version>` |
| Source manifest | `<SHA-256 of sources.json>` |
| Packages actually loaded | `<add-on IDs and package-tree SHA-256 hashes; state the hash method>` |
| Representative note types / enabled-config combination | `<exact note types/templates; enabled/disabled add-on IDs; non-secret config combination identifier>` |
| Normal startup | `unverified` / `pass` / `fail`; `<evidence>` |
| Synthetic-note editing | `unverified` / `pass` / `fail`; `<actions and evidence>` |
| Review sequence and representative actions | `unverified` / `pass` / `fail`; `<actions and evidence>` |
| File-management tests | `<separate result and run date>` |
| Qt-free Note Linker checks | `<separate result and run date>` |
| Linux Anki-engine checks, if performed | `<separate result and run date>` |

Record the actual package trees, including local patches; an upstream archive
hash alone does not identify the code loaded. A NAR SHA-256 from `nix hash path`
is one option for a Nix package tree. The file-management, Qt-free Note Linker
and Linux engine results do not count as GUI checks. Leave unexecuted checks
`unverified`; this record covers only the selected version/package combination,
note types and config, not every Anki version or add-on combination. A stock
Basic result does not verify the managed 학습 Basic renderers.
