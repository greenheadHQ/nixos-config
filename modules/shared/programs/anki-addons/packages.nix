# Start from pinned AnkiWeb distributions: their bundled JS/vendor files can
# differ from repository HEAD. Reviewed local patches are explicit below.
{ pkgs }:
let
  sources = builtins.fromJSON (builtins.readFile ./sources.json);
in
pkgs.lib.mapAttrs (
  id: source:
  pkgs.runCommand "anki-addon-${id}-${toString source.mod}"
    {
      src = pkgs.fetchurl {
        inherit (source) url hash;
        name = "anki-addon-${id}.zip";
      };
      nativeBuildInputs = [
        pkgs.unzip
        pkgs.patch
      ];
      passthru = { inherit source; };
    }
    ''
      mkdir -p "$out"
      unzip -q "$src" -d "$out"
      test -f "$out/__init__.py"
      test ! -e "$out/meta.json"
      ${pkgs.lib.optionalString (id == "1077002392") ''
        # Keep code samples literal without changing Note Linker's graph/index.
        patch --batch --fuzz=0 -d "$out" -p1 < ${./note-linker-code-literals.patch}
        cp ${./note-linker-html.py} "$out/anki_note_linker/core/html_links.py"
      ''}
    ''
) sources
// {
  # AnkiWeb serves a rewritten AnkiConnect for every point version. The reviewed
  # desktop code is the upstream 25.11.9.0 plugin that nixpkgs builds from its
  # immutable release archive, installed under the AnkiWeb ID with the original mod.
  # Like the former fetchurl hash, a content change (source, patches or the nixpkgs
  # build) fails the build until the new code is reviewed: the NAR hash below equals
  # the original AnkiWeb archive's package.
  "2055492159" =
    let
      upstream = pkgs.ankiAddons.anki-connect;
      reviewedNarHash = "1hvaqf0253h1pvp7448wl1nlb4sdv3gddn1mlfi61phzj08c3hdl";
    in
    pkgs.runCommand "anki-addon-2055492159-${upstream.version}"
      {
        passthru.source = {
          name = "AnkiConnect";
          mod = 1762717231;
          inherit (upstream) version;
        };
      }
      ''
        cp -r ${upstream}/share/anki/addons/anki-connect "$out"
        chmod -R u+w "$out"
        # nixpkgs adds an empty user_files directory that the AnkiWeb archive lacks.
        rmdir "$out/user_files"
        test -f "$out/__init__.py"
        test ! -e "$out/meta.json"
        actual=$(${pkgs.nix}/bin/nix-hash --type sha256 --base32 "$out")
        if [ "$actual" != "${reviewedNarHash}" ]; then
          echo "AnkiConnect ${upstream.version} content changed (NAR sha256 $actual)." >&2
          echo "Review the new plugin code, then update reviewedNarHash and the eval check." >&2
          exit 1
        fi
      '';
  "nixos-difficulty-badge" =
    pkgs.runCommand "anki-addon-difficulty-badge-1"
      {
        passthru.source = {
          name = "점검 후보";
          mod = 1;
        };
      }
      ''
        mkdir -p "$out"
        cp ${./difficulty-badge/__init__.py} "$out/__init__.py"
        cp ${./difficulty-badge/manifest.json} "$out/manifest.json"
        # The host/MCP and desktop evaluate one policy source, not separate copies.
        cp ${../../../nixos/programs/anki-host/sync-addon/difficulty.py} "$out/difficulty.py"
      '';
}
