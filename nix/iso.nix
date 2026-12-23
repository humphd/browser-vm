# The same kernel and disk as a CD image, for real machines and other emulators.
# The page doesn't use it.
{ pkgs, kernel, initrd }:
pkgs.runCommand "browser-vm.iso" { nativeBuildInputs = [ pkgs.xorriso ]; } ''
  mkdir -p cd/isolinux
  cp ${pkgs.syslinux}/share/syslinux/{isolinux.bin,ldlinux.c32} cd/isolinux/
  cp ${kernel}/bzImage cd/bzImage
  cp ${initrd} cd/initrd.zst
  cat > cd/isolinux/isolinux.cfg <<CFG
  default linux
  label linux
    kernel /bzImage
    append initrd=/initrd.zst console=ttyS0
  CFG
  export SOURCE_DATE_EPOCH=1
  xorriso -as mkisofs -o $out -V BROWSERVM -b isolinux/isolinux.bin -c isolinux/boot.cat \
    -no-emul-boot -boot-load-size 4 -boot-info-table cd
''
