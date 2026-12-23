{
  description = "The Linux that runs inside sreehari425.github.io";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    # Shown in ~/projects inside the VM. `nix flake update` brings them up to date.
    ping-pong = { url = "github:Sreehari425/ping-pong"; flake = false; };
    presenceforge = { url = "github:Sreehari425/presenceforge"; flake = false; };
    q6w = { url = "github:Sreehari425/q6w"; flake = false; };
    saeos = { url = "github:sae-os/saeos"; flake = false; };
  };

  outputs =
    { self, nixpkgs, ... }@inputs:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      # Programs for the VM: 32-bit, statically linked against musl
      vm = pkgs.pkgsCross.musl32.pkgsStatic;

      apps = import ./nix/apps.nix { inherit pkgs vm; };
      kernel = import ./nix/kernel.nix { inherit pkgs; };
      agent = import ./nix/agent.nix { inherit vm; };
      initrd = import ./nix/rootfs.nix {
        inherit pkgs vm agent apps;
        projects = { inherit (inputs) ping-pong presenceforge q6w saeos; };
      };
      lazy-fs = import ./nix/lazy-fs.nix { inherit pkgs apps; };
      helix = import ./nix/helix.nix { inherit pkgs vm; };
      licenses = import ./nix/licenses.nix {
        inherit pkgs;
        inherit (helix) crates;
        packages = {
          linux = kernel.src;
          busybox = vm.busybox.src;
          musl = pkgs.musl.src;
          ncurses = pkgs.ncurses.src;
          vim = vm.vim.src;
          htop = vm.htop.src;
          nano = vm.nano.src;
          nnn = vm.nnn.src;
          helix = vm.helix-unwrapped.src;
          nethack = vm.nethack.src;
          seabios = pkgs.seabios.src;
          # Built into the programs above
          "htop/libcap" = vm.libcap.src;
          "htop/libnl" = vm.libnl.src;
          "nano/libmagic" = vm.file.src;
          "nnn/readline" = vm.readline.src;
          "nnn/musl-fts" = vm.musl-fts.src;
          "helix/mimalloc" = pkgs.mimalloc.src;
        }
        // pkgs.lib.mapAttrs' (n: src: { name = "helix/grammars/${n}"; value = src; }) helix.grammarSources;
      };
      iso = import ./nix/iso.nix { inherit pkgs kernel initrd; };

      # What the site serves from vm/
      web = pkgs.runCommand "browser-vm-web" { } ''
        mkdir $out
        cp ${kernel}/bzImage $out/bzImage
        cp ${initrd} $out/initrd.zst
        cp ${lazy-fs}/fs.json $out/fs.json
        cp -r ${lazy-fs}/files $out/files
        cp ${licenses} $out/licenses.tar.gz
      '';

      run = pkgs.writeShellScriptBin "run-browser-vm" ''
        exec ${pkgs.qemu}/bin/qemu-system-i386 -m 128 -nographic -no-reboot \
          -kernel ${kernel}/bzImage -initrd ${initrd} -append "console=ttyS0" \
          -virtfs local,path=${lazy-fs.tree},mount_tag=host9p,security_model=none,readonly=on "$@"
      '';
    in
    {
      packages.${system} = {
        inherit kernel agent initrd lazy-fs licenses iso web run;
        # Slow to build, so handy to have by name
        inherit (helix) helix;
        nethack = (import ./nix/nethack.nix { inherit pkgs vm; }).nethack;
        default = web;
      };

      apps.${system}.run = {
        type = "app";
        program = "${run}/bin/run-browser-vm";
      };

      checks.${system}.agent = pkgs.rustPlatform.buildRustPackage {
        pname = "deskd-tests";
        version = "0.1.0";
        src = ./agent;
        cargoLock.lockFile = ./agent/Cargo.lock;
      };
    };
}
