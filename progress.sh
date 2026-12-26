#!/usr/bin/env bash
# A long job in numbered parts, so that how far it is can be seen while it runs: a running job's log can't be read
# through GitHub's API, the state of its steps can. The work runs on its own; a step waits for each part of it.
#   progress.sh start <command>...   begin it
#   progress.sh <n> <of>             wait until part n is over, a line a minute
#   progress.sh end                  the work's own lines, and its result
# The log is public: numbers only, never a name, a path or what a test said.
# The work says where it is in $PROGRESS_DIR: part ("<n> <time it began>"), log (the file its tests write to, "#part <n>"
# where a part begins), total.<n> (how many tests that part has, when it is known beforehand).
# bash 3.2 and BSD tools: a Mac runs it.
set -uo pipefail
export PROGRESS_DIR="${RUNNER_TEMP:?}/progress"
d="$PROGRESS_DIR"
nap="${PROGRESS_NAP:-3}" every="${PROGRESS_EVERY:-60}"

over() { [ -f "$d/code" ] || ! kill -0 "$(cat "$d/pid" 2> /dev/null || echo 0)" 2> /dev/null; }
at() { local n=0; read -r n _ 2> /dev/null < "$d/part" || true; echo "${n:-0}"; }

# "<run> <failed> <begun>" of the part: tests of a program that said how many it runs ("running 5 tests"), or cargo-nextest's
counts() {
  local log; log="$(cat "$d/log" 2> /dev/null)"
  if [ -z "$log" ] || [ ! -f "$log" ]; then echo "0 0 0"; return; fi
  LC_ALL=C awk -v part="$1" '
    { sub(/\r$/, "") }
    /^#part [0-9]+$/ { on = $2 == part; if (on) { ran = failed = all = 0 } counted = near = 0; next }
    !on { next }
    /^running [0-9]+ tests?$/ { all += $2; counted = 1; next }
    /^== .*, each test alone$/ { counted = 1; next }
    /^ +Running / || /^== / { counted = 0; next }
    /^ +Starting [0-9]+ tests? across / { all += $2; near = 1; next }
    /^ +Summary \[/ { near = 0; next }
    near && /^ +(PASS|LEAK|FLAKY|FAIL|TIMEOUT|ABORT|SIG[A-Z]+) \[/ { ran++; if ($1 !~ /^(PASS|LEAK|FLAKY)$/) failed++; next }
    counted && /^test [^ ]+ (- should panic )?\.\.\. / { ran++ }
    counted && /^(test .* )?FAILED$/ { failed++ }
    END { print ran + 0, failed + 0, all + 0 }' "$log" 2> /dev/null || echo "0 0 0"
}
span() { if [ "$1" -lt 60 ]; then echo "$1 秒"; else echo "$(($1 / 60)) 分"; fi; }
line() { # <n> <of> <since>
  local now ran failed all total said began; now="$(date +%s)"
  began="$(cat "$d/began" 2> /dev/null || echo "$now")"
  read -r ran failed all <<< "$(counts "$1")"
  total="$(cat "$d/total.$1" 2> /dev/null || true)"
  case "$total" in "" | *[!0-9]*) [ "$all" -ge "$ran" ] || all="$ran"; total="至少 $all"; [ "$all" != 0 ] || total=0 ;; esac
  if [ "$total" = 0 ]; then said="这段不按条数算"; else said="已跑 $ran / $total 条，失败 $failed 条"; fi
  if [ "$ran" != "${last:-}" ]; then last="$ran" moved="$now"; fi
  if [ "$total" != 0 ] && [ "$((now - moved))" -ge 120 ]; then said="${said}，已有 $(span $((now - moved)))没跑完新的一条"; fi
  echo "$(date -u +%H:%M) 第 $1 段 / 共 $2 段：${said}，这段用时 $(span $((now - $3)))，总用时 $(span $((now - began)))"
}

case "${1:?}" in
  start)
    shift
    rm -rf "${d:?}"; mkdir -p "$d"
    date +%s > "$d/began"
    echo "1 $(date +%s)" > "$d/part"
    set -m # a group of its own, to be ended whole
    # GITHUB_OUTPUT is this step's alone, read when the step ends: the work's is kept until its own end
    # shellcheck disable=SC2016
    GITHUB_OUTPUT="$d/output" nohup bash -c 'code=0; "$@" || code=$?; echo "$code" > "$PROGRESS_DIR/code.new"; mv "$PROGRESS_DIR/code.new" "$PROGRESS_DIR/code"' work "$@" > "$d/said" 2>&1 < /dev/null &
    echo "$!" > "$d/pid"
    ;;
  end)
    if ! over; then # stopped by hand, or out of time
      kill -TERM -- "-$(cat "$d/pid")" 2> /dev/null || kill -TERM "$(cat "$d/pid")" 2> /dev/null
      echo "没跑完就停了，停在第 $(at) 段"
    fi
    cat "$d/said" 2> /dev/null
    if [ -s "$d/output" ] && [ -n "${GITHUB_OUTPUT:-}" ]; then cat "$d/output" >> "$GITHUB_OUTPUT"; fi
    [ "$(cat "$d/code" 2> /dev/null)" = 0 ]
    ;;
  *)
    n="$1" of="$2" since="" last="" moved=0 told=0
    while [ "$(at)" -lt "$n" ] && ! over; do sleep "$nap"; done
    if [ "$(at)" != "$n" ]; then echo "第 $n 段 / 共 $of 段：这台没有"; exit 0; fi
    read -r _ since < "$d/part"
    told="$since" moved="$since"
    while [ "$(at)" = "$n" ] && ! over; do
      if [ "$(($(date +%s) - told))" -ge "$every" ]; then told="$(date +%s)"; line "$n" "$of" "$since"; fi
      sleep "$nap"
    done
    moved="$(date +%s)"; last="$(counts "$n" | cut -d' ' -f1)"
    echo "$(line "$n" "$of" "$since")，完"
    ;;
esac
