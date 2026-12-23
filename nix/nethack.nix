{ pkgs, vm }:
let
  # These only end up as paths in the wrapper script, which isn't used here
  nethack = (vm.nethack.override { inherit (pkgs) bash coreutils less;
    gzip = ""; # so it packs save files with /bin/gzip
  }).overrideAttrs (old: {
    # musl's fortify headers and NetHack disagree about _GNU_SOURCE
    hardeningDisable = [ "fortify" ];
    stripAllList = [ "games" ];
    # The glibc name for a type musl calls sighandler_t
    postPatch = old.postPatch + ''
      sed -i 's/__sighandler_t/sighandler_t/g' sys/unix/hints/linux.500
      # Look for sysconf in the current folder, like everything else it reads
      sed -i 's/-DSYSCF -DSYSCF_FILE=[^ ]*//' sys/unix/hints/linux.500
      # The crash reporter needs backtrace(), which musl doesn't have
      sed -i '1i #define NOCRASHREPORT\n#define NOPANICTRACE' include/config.h
    '';
  });
in
{
  inherit nethack;
  files = ''
    install -Dm755 ${nethack}/games/lib/nethackdir/nethack -t $out/lib/nethack
    install -Dm644 ${nethack}/games/lib/nethackdir/{license,nhdat,symbols,sysconf} -t $out/lib/nethack
    install -Dm755 ${pkgs.writeScript "nethack" ''
      #!/bin/sh
      # It wants its data and its save files in the current folder
      d=$HOME/.nethack
      mkdir -p "$d/save" && cd "$d" || exit
      ln -sf /opt/lib/nethack/* .
      touch perm record logfile xlogfile livelog
      exec ./nethack "$@"
    ''} $out/bin/nethack
  '';
}
