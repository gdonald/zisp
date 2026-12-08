#!/usr/bin/env bash
#
# Compare zisp's ansi-test results with those of other implementations.
# Each file has one "NAME pass" or "NAME fail" line per test, as
# tests/run-ansi-suite.sh and tests/run-ansi-reference.sh write them. A
# file's name without its extension names the implementation.
#
#   tests/compare-ansi.sh zig-out/ansi-results/zisp.txt \
#     zig-out/ansi-results/sbcl.txt zig-out/ansi-results/clisp.txt
#
# Prints each test whose result differs between zisp and a reference, with
# "-" for a test that implementation did not run. Exits non-zero when a
# test fails in zisp that every reference passes.

set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }

(( $# >= 2 )) || die "usage: tests/compare-ansi.sh zisp.txt reference.txt..."
for file in "$@"; do
  [[ -f "$file" ]] || die "$file not found"
done

names=()
for file in "$@"; do
  base="$(basename "$file")"
  names+=("${base%.*}")
done

awk -v names="${names[*]}" '
  BEGIN { count = split(names, label, " ") }
  FNR == 1 { file++ }
  { result[$1, file] = $2; if (!($1 in seen)) { seen[$1] = 1; order[++tests] = $1 } }
  END {
    status = 0
    for (index_ = 1; index_ <= tests; index_++) {
      name = order[index_]
      zisp = ((name, 1) in result) ? result[name, 1] : "-"
      differs = 0
      every_reference_passes = 1
      line = name " " label[1] "=" zisp
      for (ref = 2; ref <= count; ref++) {
        other = ((name, ref) in result) ? result[name, ref] : "-"
        line = line " " label[ref] "=" other
        if (other != zisp) differs = 1
        if (other != "pass") every_reference_passes = 0
      }
      if (differs) print line
      if (zisp == "fail" && every_reference_passes) {
        regressions++
        status = 1
      }
    }
    if (regressions) printf "%d tests fail in %s that every reference passes\n", regressions, label[1]
    exit status
  }
' "$@"
