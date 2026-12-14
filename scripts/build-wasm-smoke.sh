#!/bin/bash
# Builds fixtures/wasm-smoke against a prepared Horizon checkout.
#
# The sandbox package has no game code: it exists so a release build can prove
# that a client mod links through the shipped standard library, passes the API
# layout check and initializes. Its output is test input, never an IPA resource.
#
# Inputs:
#   HORIZON_DIR  prepared Horizon checkout (default: .local/horizon)
#   TOOL         cargo-horizon-mod binary (default: fast build of that checkout)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT/fixtures/wasm-smoke"
HORIZON_DIR="${HORIZON_DIR:-$ROOT/.local/horizon}"
STAGE="$HORIZON_DIR/target/wasm-smoke"
TOOL="${TOOL:-$HORIZON_DIR/target/fast/cargo-horizon-mod}"
OUTPUT="$PROJECT/wasm_smoke.hmod"

export RUSTUP_HOME="${RUSTUP_HOME:-$ROOT/.local/rustup}"
export CARGO_HOME="${CARGO_HOME:-$ROOT/.local/cargo-home}"
export PATH="$HOME/.cargo/bin:$PATH"

test -d "$HORIZON_DIR/crates/horizon-mod-api" || {
    echo "no Horizon checkout at $HORIZON_DIR: run scripts/prepare-horizon.sh" >&2
    exit 1
}
if [ ! -x "$TOOL" ]; then
    echo "missing $TOOL: build cargo-horizon-mod or pass TOOL" >&2
    exit 1
fi

rm -rf "$STAGE"
rsync -a --exclude target --exclude '*.hmod' "$PROJECT/" "$STAGE/"
python3 - "$STAGE/Cargo.toml" <<'PY'
import sys
from pathlib import Path
path = Path(sys.argv[1])
path.write_text(path.read_text().replace(
    '../../.horizon/sdk/api/crates/horizon-mod-api',
    '../../crates/horizon-mod-api',
))
PY

(cd "$STAGE" && "$TOOL" horizon-mod build --wasm)
cp "$STAGE/target/horizon-mod/wasm_smoke.hmod" "$OUTPUT"

python3 - "$STAGE/horizon-mod.toml" "$PROJECT/horizon-mod.toml" <<'PY'
import sys

staged, project = sys.argv[1], sys.argv[2]
wasm = open(staged).read().split("[wasm]", 1)[1]
head = open(project).read().split("[wasm]", 1)[0].rstrip()
open(project, "w").write(head + "\n\n[wasm]" + wasm)
PY

echo "built $OUTPUT"
shasum -a 256 "$OUTPUT"
