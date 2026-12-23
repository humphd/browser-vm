# A 32-bit kernel with only what v86 emulates. The kernel needs no libc, so the
# ordinary x86_64 gcc builds it.
{ pkgs }:
let
  base = pkgs.linux_6_12;
in
pkgs.stdenv.mkDerivation {
  pname = "linux-v86";
  inherit (base) version src;

  nativeBuildInputs = with pkgs; [ bc bison flex perl python3 zstd elfutils kmod ];
  hardeningDisable = [ "all" ];
  enableParallelBuilding = true;

  # Same input, same bytes
  KBUILD_BUILD_TIMESTAMP = "1970-01-01";
  KBUILD_BUILD_USER = "nix";
  KBUILD_BUILD_HOST = "nix";
  KBUILD_BUILD_VERSION = "1";

  postPatch = "patchShebangs scripts";
  makeFlags = [ "ARCH=i386" ];

  configurePhase = ''
    runHook preConfigure
    make ARCH=i386 tinyconfig
    ARCH=i386 scripts/kconfig/merge_config.sh -m .config ${../kernel/v86.config}
    make ARCH=i386 olddefconfig
    # merge_config only warns about options that didn't stick
    grep -E '^CONFIG_[A-Z0-9_]+=' ${../kernel/v86.config} | grep -v '=n$' | while read -r want; do
      grep -qxF "$want" .config || { echo "kernel config lost: $want"; exit 1; }
    done
    runHook postConfigure
  '';
  buildFlags = [ "bzImage" ];
  installPhase = ''
    runHook preInstall
    install -Dm644 arch/x86/boot/bzImage $out/bzImage
    install -Dm644 .config $out/config
    install -Dm644 COPYING $out/COPYING
    runHook postInstall
  '';
  dontStrip = true;
  dontPatchELF = true;
  meta.license = pkgs.lib.licenses.gpl2Only;
}
