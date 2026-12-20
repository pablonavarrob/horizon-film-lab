#!/bin/bash
# No dependencies or photographs. Compare a local revision with the working tree.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/horizon-benchmark.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

reference=""
memory=0
if [[ $# == 1 && ${1:-} == --memory ]]; then
  memory=1
  shift
elif [[ ${1:-} == --compare ]]; then
  reference=$(git rev-parse --verify "${2:?Specify a local commit}^{commit}")
  shift 2
  mkdir "$scratch/reference"
  git archive "$reference" Sources/horizon | tar -x -C "$scratch/reference"
fi
if [[ $# != 0 && $# != 3 ]]; then
  echo "Usage: Tests/benchmark.sh [--compare REF] [width height frames] | --memory" >&2
  exit 2
fi
dimensions=("${1:-4500}" "${2:-3000}" "${3:-5}")

run_benchmark() {
  local label=$1 folder=$2 file
  local sources=() flags=()
  for file in "$folder"/Sources/horizon/*.swift; do
    if [[ "$file" != */main.swift ]]; then sources+=("$file"); fi
  done
  if [[ -f "$folder/Sources/horizon/FrameSource.swift" ]]; then flags+=(-DORIGINALS); fi
  echo "Building $label"
  swiftc -O -whole-module-optimization -module-cache-path "$scratch/modules" \
    ${flags[@]+"${flags[@]}"} "${sources[@]}" Tests/Benchmarks/FilmLab.swift -o "$scratch/$label-bin"
  if [[ $memory == 1 ]]; then
    "$scratch/$label-bin" "$scratch/$label" "${dimensions[@]}" --memory
    return
  fi
  "$scratch/$label-bin" "$scratch/$label" "${dimensions[@]}" | tee "$scratch/$label.log" | grep '^BENCH'
}

if [[ -n "$reference" ]]; then
  echo "Local reference $reference"
  run_benchmark baseline "$scratch/reference"
fi
run_benchmark current .
if [[ -n "$reference" ]]; then
  compared=0
  for f in "$scratch"/baseline/disk/cache/*.ntg.tif "$scratch"/baseline/export-*; do
    cmp "$f" "$scratch/current/${f#"$scratch/baseline/"}"
    compared=$((compared + 1))
  done
  echo "$compared masters and exports are byte-identical."
  awk '/^BENCH .* ms / {
      if (NR == FNR) {base[$2] = $3}
      else if (($2 in base) && $3 > 0) {
        printf "%-26s %9.2f → %9.2f ms   %6.2fx\n", $2, base[$2], $3, base[$2]/$3
      }
  }' "$scratch/baseline.log" "$scratch/current.log"
fi
