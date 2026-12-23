# /opt in the VM. v86 serves it over 9p and fetches each file the first time it's read, so
# the page can offer big programs without everyone downloading them.
#
# out/fs.json   the directory tree (the format v86 expects, version 3)
# out/files/    contents, named by hash and compressed
{ pkgs, apps }:
let
  inherit (pkgs) lib;
  tree = pkgs.runCommand "opt" { nativeBuildInputs = [ pkgs.binutils ]; } ''
    mkdir -p $out
    ${lib.concatStrings (lib.mapAttrsToList (_: a: lib.optionalString a.lazy "(\n${a.files}\n)\n") apps)}
    find $out -type f -perm -u+x -exec sh -c 'head -c4 "$1" | grep -q ELF && strip -s "$1"' _ {} \;
  '';
in
pkgs.runCommand "lazy-fs" { nativeBuildInputs = with pkgs; [ python3 zstd ]; passthru = { inherit tree; }; } ''
  python3 -I ${./lazy-fs.py} ${tree} $out
''
