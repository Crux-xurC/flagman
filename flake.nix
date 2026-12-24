{
  description = "flagman — a PtoPmap editor (the Haskell engine; Elixir hub and Rust window to come)";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      hp = pkgs.haskellPackages;

      # The engine: mermaid/JSON -> L0, and the transforms (callCabal2nix, as self_tools).
      flagmanHs = hp.callCabal2nix "flagman" (pkgs.lib.fileset.toSource {
        root = ./haskell;
        fileset = pkgs.lib.fileset.unions
          (map (f: ./haskell + "/${f}") [ "flagman.cabal" "src" "app" "test" ]);
      }) { };
    in
    {
      packages.${system} = {
        flagman = pkgs.haskell.lib.justStaticExecutables flagmanHs;
        default = pkgs.haskell.lib.justStaticExecutables flagmanHs;
      };

      # nix develop: cabal build / cabal test, deps (aeson, text …) from nixpkgs.
      devShells.${system}.default = hp.shellFor {
        packages = _: [ flagmanHs ];
        nativeBuildInputs = [ pkgs.cabal-install hp.haskell-language-server ];
      };
    };
}
