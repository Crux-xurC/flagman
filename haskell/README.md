# flagman/haskell

The engine (docs `structure.md#d-three-languages`). First slice: `flag-import`, the mermaid
flowchart subset → L0 JSON (`docs/ptopmap.md#d-pipeline`, step 1). `direct` / `place` / `fit`
come next.

## Build and test

Through flagman's own flake:

```sh
cd flagman
nix build            # builds flag-import; cabal test runs as it builds
nix develop          # ghc, cabal, haskell-language-server (aeson, text … from nixpkgs)
cd haskell && cabal build && cabal test
```

While flagman has no realised flake yet, the engine also builds in `~/my_app`'s self-tools
shell (same deps):

```sh
cd flagman/haskell
nix develop /home/taro/my_app#self-tools -c runghc -isrc test/Spec.hs                 # -> ok
nix develop /home/taro/my_app#self-tools -c runghc -isrc app/Import.hs import examples/orders.mmd
```

## Use

```sh
flag-import list a.mmd            # mermaid -> the object list, JSON lines (docs/ptopmap.md#d-import)
flag-import import < a.mmd        # mermaid on stdin  -> L0 JSON on stdout
flag-import import a.mmd          # or from a file
```
