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

      # What the Rust window (window/) links to, mirrored from tezcatlipoca's
      # proven set (librsvg and vte are themselves crates of it).
      windowLibs = [
        pkgs.gtk4 pkgs.vte-gtk4 pkgs.cairo pkgs.pango
        pkgs.libxml2 pkgs.freetype pkgs.harfbuzz pkgs.librsvg
      ];
    in
    {
      packages.${system} = {
        flagman = pkgs.haskell.lib.justStaticExecutables flagmanHs;
        default = pkgs.haskell.lib.justStaticExecutables flagmanHs;
      };

      devShells.${system} = {
        # nix develop: cabal build / cabal test, deps (aeson, text …) from nixpkgs.
        default = hp.shellFor {
          packages = _: [ flagmanHs ];
          nativeBuildInputs = [ pkgs.cabal-install hp.haskell-language-server ];
        };

        # nix develop .#hub -c mix run --no-halt — the flagman hub (hub/).
        # flag-import / flag-direct on PATH: the hub runs the pipeline (all
        # pipeline steps go through Elixir).
        hub = pkgs.mkShell {
          packages = [ pkgs.elixir self.packages.${system}.flagman ];
        };

        # nix develop .#window -c cargo run — the GTK4 window (window/).
        # cargo fetches the gtk4-rs crates from crates.io; the C libraries and
        # the GApps runtime (schemas, pixbuf loaders) come from here.
        window = pkgs.mkShell {
          nativeBuildInputs = [ pkgs.pkg-config pkgs.wrapGAppsHook4 ];
          buildInputs = windowLibs;
          # cargo/rustc build it; visidata + tmux are the table pane's program.
          packages = [
            pkgs.cargo pkgs.rustc pkgs.clippy pkgs.rust-analyzer
            pkgs.visidata pkgs.tmux
          ];
        };
      };
    };
}
