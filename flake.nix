{
  description = "flagman — a PtoPmap editor (a Haskell engine, an Elixir hub, a GTK window)";

  # Pinned to the same nixpkgs rev as ~/my_app's flake, so flagman reuses the
  # GHC toolchain and Haskell deps already in the nix store (no fresh ~5GB
  # download). Bump both together when updating.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/6201e203d09599479a3b3450ed24fa81537ebc4e";

  # abstract-nonsense, which `import` calls, and recipe, which the hub runs
  inputs.haskell-svgs = {
    url = "github:Crux-xurC/haskell_svgs";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, haskell-svgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      hp = pkgs.haskellPackages;

      # The engine: `flag-direct undirect` (callCabal2nix, as self_tools).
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

      engine = pkgs.haskell.lib.justStaticExecutables flagmanHs;
      svgs = haskell-svgs.packages.${system}.default;

      # The hub as one file, run by Erlang; flag-direct and recipe on its PATH. The example
      # map is compiled in, so its source comes along.
      hub = pkgs.stdenv.mkDerivation {
        pname = "flagman-hub";
        version = "0.1.0";
        src = pkgs.lib.fileset.toSource {
          root = ./.;
          fileset = pkgs.lib.fileset.unions
            [ ./hub/mix.exs ./hub/lib ./hub/test ./window/examples ./window/uses.json ./window/tree.look.json ];
        };
        nativeBuildInputs = [ pkgs.elixir pkgs.makeWrapper engine svgs ];
        buildInputs = [ pkgs.erlang ]; # the escript's interpreter
        LANG = "C.UTF-8";
        configurePhase = ''
          export HOME=$TMPDIR MIX_ENV=prod
          cd hub
        '';
        buildPhase = "mix escript.build";
        doCheck = true;
        checkPhase = "MIX_ENV=test mix test --no-start";
        installPhase = ''
          install -Dm755 flagman-hub $out/bin/flagman-hub
        '';
        postFixup = ''
          wrapProgram $out/bin/flagman-hub --prefix PATH : ${pkgs.lib.makeBinPath [ engine svgs ]}
        '';
      };

      # The window; VisiData and tmux, the table's programs, on its PATH, and
      # abstract-nonsense, for `import`.
      window = pkgs.rustPlatform.buildRustPackage {
        pname = "flagman-window";
        version = "0.1.0";
        src = pkgs.lib.fileset.toSource {
          root = ./window;
          fileset = pkgs.lib.fileset.unions (map (f: ./window + "/${f}")
            [ "Cargo.toml" "Cargo.lock" "src" "examples" "visidata" "commands.json" "uses.json" ]);
        };
        cargoLock.lockFile = ./window/Cargo.lock;
        nativeBuildInputs = [ pkgs.pkg-config pkgs.wrapGAppsHook4 ];
        buildInputs = windowLibs;
        # the tests measure text
        FONTCONFIG_FILE = pkgs.makeFontsConf { fontDirectories = [ pkgs.dejavu_fonts ]; };
        postInstall = ''
          install -Dm644 visidata/flagman_vd.py $out/share/flagman/flagman_vd.py
        '';
        preFixup = ''
          gappsWrapperArgs+=(
            --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.visidata pkgs.tmux svgs ]}
            --set-default FLAGMAN_VD $out/share/flagman/flagman_vd.py
          )
        '';
      };

      # What `flagman` starts: the window, which starts its hub; or `import`, which
      # needs neither.
      launcher = pkgs.writeShellApplication {
        name = "flagman";
        text = ''
          export FLAGMAN_HUB_BIN="''${FLAGMAN_HUB_BIN:-${hub}/bin/flagman-hub}"
          if [ "''${1:-}" = import ]; then
            # what fontconfig says of the system's own files would bury the notes
            {
              ${window}/bin/flagman-window "$@" 2>&1 >&3 |
                { ${pkgs.gnugrep}/bin/grep -v '^Fontconfig ' >&2 || true; }
            } 3>&1
            exit
          fi
          exec ${window}/bin/flagman-window "$@"
        '';
      };

      # Named after the window's application id, so the desktop finds its icon.
      desktop = pkgs.makeDesktopItem {
        name = "org.flagman.Window";
        desktopName = "flagman";
        genericName = "PtoPmap editor";
        comment = "Turn a mermaid diagram or JSON into a readable point-to-point map";
        exec = "flagman";
        icon = "org.flagman.Window";
        categories = [ "Development" ];
      };

      app = pkgs.symlinkJoin {
        name = "flagman-0.1.0";
        paths = [ launcher desktop engine ];
        postBuild = ''
          install -Dm644 ${./packaging/icon.svg} \
            $out/share/icons/hicolor/scalable/apps/org.flagman.Window.svg
        '';
        meta.mainProgram = "flagman";
      };
    in
    {
      packages.${system} = {
        inherit engine hub window;
        flagman = app;
        default = app;
      };

      devShells.${system} = {
        # nix develop: cabal build / cabal test, deps (aeson, text …) from nixpkgs.
        default = hp.shellFor {
          packages = _: [ flagmanHs ];
          nativeBuildInputs = [ pkgs.cabal-install hp.haskell-language-server ];
        };

        # nix develop .#hub -c mix run --no-halt — the flagman hub (hub/).
        # flag-direct and recipe on PATH: the hub runs them.
        hub = pkgs.mkShell {
          packages = [ pkgs.elixir engine svgs ];
        };

        # nix develop .#window -c cargo run — the GTK4 window (window/).
        # cargo fetches the gtk4-rs crates from crates.io; the C libraries and
        # the GApps runtime (schemas, pixbuf loaders) come from here.
        window = pkgs.mkShell {
          nativeBuildInputs = [ pkgs.pkg-config pkgs.wrapGAppsHook4 ];
          buildInputs = windowLibs;
          # cargo/rustc build it; visidata + tmux are the table pane's program;
          # elixir + the engine run the hub, which the window starts.
          packages = [
            pkgs.elixir engine svgs
            pkgs.cargo pkgs.rustc pkgs.clippy pkgs.rust-analyzer
            pkgs.visidata pkgs.tmux
          ];
        };
      };
    };
}
