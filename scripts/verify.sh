#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
forge=$(command -v "${FORGE:-forge}")
forge=$(realpath "$forge")
solc=$(command -v "${SOLC:-solc}")
solc=$(realpath "$solc")
version=$("$forge" --version)
grep -Fxq 'forge Version: 1.10.1' <<<"$version"
grep -Fxq 'Commit SHA: 7c15a1dd0ca75f2b4d6d7961ac55aacbe5cf6378' <<<"$version"
printf '%s  %s\n' f3e987dc6ecebd4bd350c48edcbc320b46cf9e3109bd3fc3d88f1acaf4c428f7 "$solc" | sha256sum --check --status

if [[ -n $(git status --porcelain --untracked-files=all) ]]; then
    echo 'Verification requires a clean checkout.' >&2
    exit 1
fi
printf 'Clean checkout: %s\n' "$(git rev-parse HEAD)"
"$forge" fmt --check
"$forge" test --offline --use "$solc" --color never

# Change only the reported liability in an isolated copy. No transfer or settlement code changes.
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cp -R src test foundry.toml "$scratch/"
python3 - "$scratch/src/StreamVault.sol" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
source = path.read_text()
baseline = "        return escrow;"
if source.count(baseline) != 1:
    raise SystemExit("Expected exactly one liability-reporting mutation site")
path.write_text(source.replace(baseline, "        return escrow + 1;", 1))
PY

if (cd -- "$scratch" && "$forge" test --offline --use "$solc" --color never \
    --match-test '^testEscrowMatchesObservedBalance\(\)$') >"$scratch/unit.log" 2>&1; then
    echo 'Accounting mutation was not rejected by the unit test.' >&2
    exit 1
fi
grep -m1 -F '[FAIL: escrow balance mismatch] testEscrowMatchesObservedBalance()' "$scratch/unit.log"

if (cd -- "$scratch" && "$forge" test --offline --use "$solc" --color never \
    --match-test '^invariant_SolventAndMatchesIndependentLiability\(\)$') >"$scratch/invariant.log" 2>&1; then
    echo 'Accounting mutation was not rejected by the solvency invariant.' >&2
    exit 1
fi
grep -m1 -F '[FAIL: aggregate debt disagrees with model' "$scratch/invariant.log"
printf '%s\n' 'MUTATION REJECTED: +1 in reported escrow; unit and solvency checks both detected the mismatch.'

if [[ -n $(git status --porcelain --untracked-files=all) ]]; then
    echo 'Verification changed the original checkout.' >&2
    exit 1
fi
printf '%s\n' 'Original checkout unchanged.'
