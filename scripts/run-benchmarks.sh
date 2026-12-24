#!/bin/bash
# Performance checks against the 10,000-task fixture, measured inside the app.
# Unlike UI tests they never take the mouse or keyboard: the app scrolls and types into
# itself and prints one result line per benchmark. Each check fails above its limit.
#
#   scripts/run-benchmarks.sh            build an optimized profiling build, then run
#   scripts/run-benchmarks.sh --no-build reuse the last build
#
# Limits are loose enough for a hosted CI runner (about half the speed of an M-series
# Mac) and tight enough to catch a list that rebuilds every row: that made search
# typing take 5 s instead of 0.5 s. Override with SCROLL_MIN_FPS, SCROLL_MAX_HITCH_MS
# and SEARCH_MAX_MS.
#
# Search typing gets up to three tries and the fastest one counts. It lasts a second or two,
# so a busy hosted runner can triple it (1.7 s one run, 5-6 s the next, same app code). Load
# only ever adds time, and a real slowdown is over the limit in every try.
#
# TASK_SCROLL_REPORT_ONLY=1 prints the task list scroll result without checking it. CI sets
# it: scrolling a List reaches new rows constantly, and AppKit has each one sized by SwiftUI
# ("automatic row heights"). That takes 1-2 ms per row on an M-series Mac and about 20 ms on
# a hosted runner without a GPU, so CI measured 3-4 fps there against 118 fps on an M4.
set -euo pipefail
cd "$(dirname "$0")/.."
derived="${BENCHMARK_DERIVED_DATA:-build/benchmarks}"
app="$derived/Build/Products/Release/Disciplina.app/Contents/MacOS/Disciplina"
min_fps="${SCROLL_MIN_FPS:-30}"
max_hitch="${SCROLL_MAX_HITCH_MS:-400}"
max_search="${SEARCH_MAX_MS:-4000}"

if [[ "${1:-}" != "--no-build" ]]; then
  xcodebuild build -project Disciplina.xcodeproj -scheme Disciplina -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" \
    CODE_SIGN_IDENTITY=- ARCHS=arm64 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SEARCH_PROFILING' -quiet
fi

failures=0
run() {
  # The app quits by itself after printing its result; the timeout catches a hang.
  # With BENCHMARK_SAMPLE=1, a 5-second CPU sample is saved next to the build for each run.
  local log="$derived/benchmark-$1-${2// /_}.log" pid line
  mkdir -p "$derived"
  perl -e 'alarm shift; exec @ARGV' 180 "$app" --ui-testing --seed-goals-performance --seed-running-timer "$@" >"$log" 2>&1 &
  pid=$!
  if [[ "${BENCHMARK_SAMPLE:-}" == 1 ]]; then
    sleep 12  # launch, seeding and the start of the measurement
    sample "$pid" 5 -file "${log%.log}.sample.txt" >/dev/null 2>&1 || true
  fi
  wait "$pid" || true
  line=$(grep -E '^(SCROLL|SEARCH)_BENCHMARK' "$log" | tail -1 || true)
  if [[ -z "$line" ]]; then echo "FAIL $*: no result" >&2; failures=$((failures + 1)); return 1; fi
  echo "$line"
  RESULT="$line"
}
value() { sed -nE "s/.* $1=([0-9.]+).*/\1/p" <<<"$RESULT"; }
check() { # name, value, comparison, limit
  # A benchmark that printed an error has no value; an empty one must not pass a "<=" check.
  if [[ -n "$2" ]] && awk -v v="$2" -v l="$4" "BEGIN { exit !(v $3 l) }"; then
    echo "  ok   $1 = $2 (limit $3 $4)"
  else
    echo "  FAIL $1 = ${2:-no value} (limit $3 $4)" >&2; failures=$((failures + 1))
  fi
}

for target in tasks goal; do
  if run --scroll-benchmark "$target"; then
    if [[ "$target" == tasks && "${TASK_SCROLL_REPORT_ONLY:-}" == 1 ]]; then
      echo "  info tasks scroll is reported, not checked (TASK_SCROLL_REPORT_ONLY=1)"
      continue
    fi
    check "$target scroll fps" "$(value fps)" ">=" "$min_fps"
    check "$target scroll hitch ms/s" "$(value hitch_ms_per_s)" "<=" "$max_hitch"
  fi
done
best=""
measured=1
for attempt in 1 2 3; do
  run --search-benchmark "Work 42-" || { measured=0; break; }
  total=$(value total_ms)
  if [[ -n "$total" ]] && { [[ -z "$best" ]] || (( total < best )); }; then best="$total"; fi
  if [[ -n "$best" ]] && (( best <= max_search )); then break; fi
done
if (( measured )); then
  check "search typing total ms, fastest of $attempt" "$best" "<=" "$max_search"
fi

if (( failures > 0 )); then echo "$failures benchmark check(s) failed" >&2; exit 1; fi
echo "All benchmark checks passed"
