{
  description = "Build and run disposable local Firecracker guests";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/3c1b4aef12b6d7161428c0a4caf721a9ebc69277";
  outputs = { nixpkgs, ... }: {
    packages.x86_64-linux.default = nixpkgs.legacyPackages.x86_64-linux.callPackage
      ./firecracker-helpers.nix { };
    checks.x86_64-linux.managed = import ./tests/managed.nix {
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
    };
    nixosModules.default = import ./nixos-module.nix;
  };
}
