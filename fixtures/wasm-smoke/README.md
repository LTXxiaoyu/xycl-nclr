# WASM smoke package

A deliberately empty client mod used by release checks. It subscribes to nothing
and changes no game state: the production loader must link it against the
shipped standard library, accept the Mod API layout and run initialization.

It replaces a real game Mod as the representative package, so IPA acceptance no
longer depends on any particular optional Mod being present in the checkout.

Build it against a prepared Horizon checkout:

```sh
HORIZON_DIR="$PWD/.local/horizon" bash scripts/build-wasm-smoke.sh
```

The generated `wasm_smoke.hmod` is test input and is not packaged into the IPA.
