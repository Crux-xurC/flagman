{
  description = "flagman — a PtoPmap editor (the Haskell engine; Elixir hub and Rust window to come)";

  # Pinned to the same nixpkgs rev as ~/my_app's flake, so flagman reuses the
  # GHC toolchain and Haskell deps already in the nix store (no fresh ~5GB
  # download). Bump both together when updating.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/6201e203d09599479a3b3450ed24fa81537ebc4e";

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
