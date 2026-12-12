{
  description = "LocalFlow voice dictation";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      supportedSystems = [ "x86_64-linux" ];
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;
    in
    {
      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
          localflow = pkgs.callPackage ./nix/package.nix { };
        in
        {
          default = localflow;
          inherit localflow;
          openwhispr = localflow;
        }
      );

      overlays.default = _final: _prev: {
        inherit (self.packages.x86_64-linux) localflow openwhispr;
      };

      nixosModules.default = import ./nix/module.nix self;
    };
}
