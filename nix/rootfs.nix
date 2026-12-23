# Everything in memory at boot: BusyBox, the agent, the small apps, and overlay/ on top.
{ pkgs, vm, agent, apps, projects }:
let
  inherit (pkgs) lib;

  desktop = id: a: pkgs.writeText "${id}.desktop" ''
    [Desktop Entry]
    Type=Application
    Name=${a.name}
    Comment=${a.comment}
    Exec=${a.exec}
    Terminal=true
    ${lib.optionalString (a ? minSize) "X-MinSize=${a.minSize}"}
  '';
in
pkgs.runCommand "initrd.zst" { nativeBuildInputs = with pkgs; [ cpio zstd ncurses nukeReferences binutils ]; } ''
  mkdir -p root/{proc,sys,dev,run,tmp,opt,root,etc/applications,usr/share/terminfo}
  cp -r --no-preserve=ownership ${vm.busybox}/bin root/bin
  chmod -R u+w root
  ln -s bin/busybox root/init
  ln -s bin root/sbin

  ${lib.concatStrings (
    lib.mapAttrsToList (id: a: ''
      cp ${desktop id a} root/etc/applications/${id}.desktop
      ${lib.optionalString (!a.lazy) ''
        out=$PWD/root/usr; ${a.files}
      ''}
    '') apps
  )}
  install -Dm755 ${agent}/bin/deskd root/usr/bin/deskd

  for t in x/xterm-256color x/xterm v/vt100 l/linux d/dumb; do
    install -Dm644 ${pkgs.ncurses}/share/terminfo/$t root/usr/share/terminfo/$t
  done

  # Your files win over everything above
  cp -r --no-preserve=ownership ${../overlay}/. root/
  chmod -R u+w root
  ${lib.concatStrings (
    lib.mapAttrsToList (name: src: ''
      mkdir -p root/home/sreehari/projects
      cp -r --no-preserve=ownership ${src} root/home/sreehari/projects/${name}
      chmod -R u+w root/home/sreehari/projects/${name}
    '') projects
  )}
  # 8 MB of published crypto test vectors, more than the rest of the disk put together
  rm -rf root/home/sreehari/projects/saeos/shared/crypto/tests/vectors

  chmod 600 root/etc/shadow

  # Nothing in the image may point back at the build machine
  find root -type f -perm -u+x -exec sh -c 'head -c4 "$1" | grep -q ELF && strip -s "$1"' _ {} \;
  find root -type f -perm -u+x -exec nuke-refs {} +
  find root -type l -lname '/nix/*' -print | { ! grep .; }

  out=${placeholder "out"}
  find root -exec touch -hd @1 {} +
  (cd root && find . -print0 | LC_ALL=C sort -z | cpio --null -o -H newc -R 0:0 --reproducible --quiet) \
    | zstd -19 -T1 -q > $out # -22 needs more memory to unpack than the kernel has at that point
''
