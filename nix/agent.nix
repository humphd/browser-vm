{ vm }:
vm.rustPlatform.buildRustPackage {
  pname = "deskd";
  version = "0.1.0";
  src = ../agent;
  cargoLock.lockFile = ../agent/Cargo.lock;
  # They need no 32-bit machine, so `nix flake check` runs them natively
  doCheck = false;
}
