# flagman/haskell

The engine: `flag-direct undirect` takes a map that `direct` was written over, as stores once were, back to its source (`docs/ptopmap.md#d-views`).
The hub calls it. The mermaid importer that was here is `abstract-nonsense`, a repository of its own.

```sh
nix develop .#default -c bash -c 'cd haskell && cabal test'
```
