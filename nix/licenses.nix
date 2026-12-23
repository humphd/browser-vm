# The licence of everything in the image, and of everything built into those programs, as the
# page's credits promise. It won't build if one is missing.
{ pkgs, packages, crates }:
pkgs.runCommand "licenses.tar.gz" { } ''
  mkdir licenses
  ${pkgs.lib.concatStrings (
    pkgs.lib.mapAttrsToList (name: src: ''
      mkdir -p src/${name} licenses/${name}
      if [ -d ${src} ]; then cp -r --no-preserve=mode ${src}/. src/${name}; else tar xf ${src} -C src/${name}; fi
      find src/${name} -maxdepth 3 -type f \( -iname 'COPYING*' -o -iname 'LICEN[CS]E*' -o -iname 'COPYRIGHT*' -o -ipath '*/dat/license' \) \
        -exec cp --no-preserve=mode --backup=numbered -t licenses/${name} {} +
      [ -n "$(ls licenses/${name})" ] || { echo "no licence found for ${name}"; exit 1; }
    '') packages
  )}
  # Lua keeps its licence at the end of a header
  mkdir -p src/lua licenses/nethack/lua
  tar xf ${pkgs.lua5_4.src} -C src/lua
  sed -n '/^\* Copyright (C)/,/^\*\*\*/p' src/lua/*/src/lua.h > licenses/nethack/lua/COPYRIGHT
  grep -q 'Permission is hereby granted' licenses/nethack/lua/COPYRIGHT

  # Rust libraries: a list of all of them, and every notice they come with
  mkdir -p licenses/helix/crates
  for c in ${crates}/source-registry-0/*/; do
    n=$(basename $c)
    printf '%s: %s\n' "$n" "$(sed -n 's/^license = "\(.*\)"/\1/p' $c/Cargo.toml | head -1)" >> licenses/helix/crates/LIST
    find -L $c -maxdepth 1 -type f \( -iname 'LICEN[CS]E*' -o -iname 'COPYING*' -o -iname 'COPYRIGHT*' -o -iname 'NOTICE*' -o -iname 'UNLICENSE*' \) | while read -r f; do
      install -Dm644 "$f" "licenses/helix/crates/$n/$(basename "$f")"
    done
  done
  tar --sort=name --mtime=@1 --owner=0 --group=0 --numeric-owner -c licenses | gzip -9n > $out
''
