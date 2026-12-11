#!/bin/bash
# Isolated regression for `Cadence poll-gemini-usage`.
# A fake `agy` on PATH replays recorded `agy usage --json` shapes into a
# throwaway HOME, so no real account is queried and no real snapshot is touched.
set -euo pipefail

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
bin="${CADENCE_BIN:-${CLAUDE_PACE_BIN:-$repo_dir/.build/release/Cadence}}"
[ -x "$bin" ] || { echo "build first: swift build -c release (or set CADENCE_BIN)" >&2; exit 1; }
scratch="$(mktemp -d "${TMPDIR:-/tmp}/cadence-gemini-poll-test.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

fake_home="$scratch/home"
appdir="$fake_home/Library/Application Support/Cadence"
mkdir -p "$appdir" "$scratch/bin"

cat > "$scratch/bin/agy" <<'FAKE'
#!/bin/bash
printf '%s\n' "$*" >> "${FAKE_CALL_LOG:-/dev/null}"
[ -n "${FAKE_AGY_SLEEP:-}" ] && exec sleep "$FAKE_AGY_SLEEP"
[ -n "${FAKE_AGY_STDOUT:-}" ] && [ -f "$FAKE_AGY_STDOUT" ] && cat "$FAKE_AGY_STDOUT"
[ -n "${FAKE_AGY_STDERR:-}" ] && [ -f "$FAKE_AGY_STDERR" ] && cat "$FAKE_AGY_STDERR" >&2
exit "${FAKE_AGY_EXIT:-0}"
FAKE
chmod +x "$scratch/bin/agy"

failures=0
check() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" != "$actual" ]; then
    failures=$((failures + 1))
    printf 'FAIL: %s\n  expected: %s\n  actual:   %s\n' "$name" "$expected" "$actual" >&2
  fi
}

poll_output=""
poll_gemini() {
  local name="$1" status=0
  shift
  poll_output="$(env HOME="$fake_home" PATH="$scratch/bin:$PATH" "$@" "$bin" poll-gemini-usage 2>/dev/null)" || status=$?
  if [ "$status" -ne 0 ]; then
    failures=$((failures + 1))
    printf 'FAIL: %s: poll-gemini-usage exited %s\n' "$name" "$status" >&2
  fi
}

field() { python3 -c "
import json,sys
try: d=json.load(open(sys.argv[1]))
except Exception: print('<missing>'); sys.exit(0)
cur=d
for k in sys.argv[2].split('.'):
    if isinstance(cur, list):
        cur = cur[int(k)]
    elif isinstance(cur, dict) and k in cur:
        cur = cur[k]
    else:
        print('<none>'); sys.exit(0)
print('<none>' if cur is None else cur)
" "$1" "$2"; }

iso_utc() {
  python3 -c 'import datetime, sys; t = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=int(sys.argv[1])); print(t.strftime("%Y-%m-%dT%H:%M:%SZ"), int(t.timestamp()))' "$1"
}

read -r week_iso week_epoch < <(iso_utc $((6 * 86400 + 23 * 3600)))
read -r five_iso five_epoch < <(iso_utc $((4 * 3600)))

# --- 1) live-measured `agy usage --json` shape: Gemini active + 3p unopened (epoch 0)
cat > "$scratch/live.json" <<JSON
{
  "conversation_id": "",
  "status": "SUCCESS",
  "response": "Gemini Models\tWeekly Limit Remaining\t94%\t$week_iso\n",
  "duration_seconds": 0,
  "num_turns": 0,
  "command": {
    "name": "usage",
    "data": {
      "groups": [
        {
          "name": "Gemini Models",
          "description": "Models within this group: Gemini 4 Neon, Gemini 4 Carbon",
          "buckets": [
            {
              "id": "gemini-weekly",
              "name": "Weekly Limit Remaining",
              "window": "weekly",
              "remaining_fraction": 0.94,
              "reset_time": "$week_iso"
            },
            {
              "id": "gemini-5h",
              "name": "Five Hour Limit Remaining",
              "window": "5h",
              "remaining_fraction": 0.82,
              "reset_time": "$five_iso"
            }
          ]
        },
        {
          "name": "Claude and GPT models",
          "buckets": [
            {
              "id": "3p-weekly",
              "name": "Weekly Limit Remaining",
              "window": "weekly",
              "remaining_fraction": 1,
              "reset_time": "1970-01-01T00:00:00Z"
            },
            {
              "id": "3p-5h",
              "name": "Five Hour Limit Remaining",
              "window": "5h",
              "remaining_fraction": 1,
              "reset_time": "1970-01-01T00:00:00Z"
            }
          ]
        }
      ]
    }
  }
}
JSON

call_log="$scratch/calls.txt"
: > "$call_log"
poll_gemini "live shape" FAKE_CALL_LOG="$call_log" FAKE_AGY_STDOUT="$scratch/live.json"
check "live: args" "usage --json" "$(cat "$call_log")"
check "live: state" "ok" "$(field "$appdir/gemini-collector-state.json" status)"
check "live: schema" "gemini-usage.v1" "$(field "$appdir/gemini-snapshot.json" schema)"
check "live: source" "agy-usage" "$(field "$appdir/gemini-snapshot.json" source)"
check "live: weekly used" "6" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(round(d["groups"][0]["buckets"][0]["used_percentage"]))' "$appdir/gemini-snapshot.json")"
check "live: 5h used" "18" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(round(d["groups"][0]["buckets"][1]["used_percentage"]))' "$appdir/gemini-snapshot.json")"
check "live: weekly reset" "$week_epoch" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(int(d["groups"][0]["buckets"][0]["resets_at"]))' "$appdir/gemini-snapshot.json")"
check "live: 5h reset" "$five_epoch" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(int(d["groups"][0]["buckets"][1]["resets_at"]))' "$appdir/gemini-snapshot.json")"
check "live: 3p unopened flag" "True" "$(field "$appdir/gemini-snapshot.json" groups.1.buckets.0.unopened)"
check "live: 3p epoch-0 reset is null" "<none>" "$(field "$appdir/gemini-snapshot.json" groups.1.buckets.0.resets_at)"

# menu-preview on that snapshot: hides idle 3p, shows Gemini weekly + 5h as concentric double ring
menu="$(HOME="$fake_home" AI_USAGE_PRIMARY_PROVIDER=gemini "$bin" menu-preview </dev/null)"
check "live preview: ring is double (weekly 6% / 5h 18%)" "1" "$(grep -cxF -- "ring: Gemini 겉 주간 전체 6% / 안 5시간 18%" <<<"$menu")"
check "live preview: idle 3p hidden" "0" "$(grep -cF -- "Claude and GPT models" <<<"$menu")"
check "live preview: no 1970 artifact" "0" "$(grep -cF -- "1970" <<<"$menu")"

# --- 2) fractional-second ISO-8601 reset_time parses cleanly
frac_iso="${five_iso%Z}.250Z"
cat > "$scratch/frac.json" <<JSON
{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.5,"reset_time":"$frac_iso"}]}]}}}
JSON
poll_gemini "fractional iso" FAKE_AGY_STDOUT="$scratch/frac.json"
check "fractional iso: state" "ok" "$(field "$appdir/gemini-collector-state.json" status)"
check "fractional iso: reset parsed" "$five_epoch" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(int(d["groups"][0]["buckets"][0]["resets_at"]))' "$appdir/gemini-snapshot.json")"

# Restore live snapshot before failure cases so we can assert snapshot preservation
poll_gemini "restore live" FAKE_AGY_STDOUT="$scratch/live.json"
before="$(cat "$appdir/gemini-snapshot.json")"

# --- 3) signed-out stderr (real agy error format): snapshot untouched, signed-out recorded
: > "$scratch/empty"
printf 'Error: Please sign in to view account usage. Launch the CLI without arguments to sign in.\n' > "$scratch/signedout.err"
poll_gemini "signed-out" FAKE_AGY_STDOUT="$scratch/empty" FAKE_AGY_STDERR="$scratch/signedout.err" FAKE_AGY_EXIT=1
check "signed-out: snapshot untouched" "$before" "$(cat "$appdir/gemini-snapshot.json")"
check "signed-out: state" "signed-out" "$(field "$appdir/gemini-collector-state.json" status)"

# --- 4) CLI missing
poll_gemini "cli-missing" AGY_BIN="$scratch/no-such-agy"
check "cli-missing: snapshot untouched" "$before" "$(cat "$appdir/gemini-snapshot.json")"
check "cli-missing: state" "cli-missing" "$(field "$appdir/gemini-collector-state.json" status)"

# --- 5) outdated CLI (pre-1.5.22 without `usage` subcommand)
printf 'Usage of agy:\nunknown command "usage"\n' > "$scratch/outdated.err"
poll_gemini "cli-outdated" FAKE_AGY_STDOUT="$scratch/empty" FAKE_AGY_STDERR="$scratch/outdated.err" FAKE_AGY_EXIT=1
check "cli-outdated: snapshot untouched" "$before" "$(cat "$appdir/gemini-snapshot.json")"
check "cli-outdated: state" "cli-outdated" "$(field "$appdir/gemini-collector-state.json" status)"

# --- 6) empty output (exit 0)
poll_gemini "empty-output" FAKE_AGY_STDOUT="$scratch/empty" FAKE_AGY_STDERR="$scratch/empty" FAKE_AGY_EXIT=0
check "empty-output: snapshot untouched" "$before" "$(cat "$appdir/gemini-snapshot.json")"
check "empty-output: state" "empty-output" "$(field "$appdir/gemini-collector-state.json" status)"

# --- 7) invalid JSON
printf 'not json at all\n' > "$scratch/bad.json"
poll_gemini "invalid json" FAKE_AGY_STDOUT="$scratch/bad.json"
check "invalid json: snapshot untouched" "$before" "$(cat "$appdir/gemini-snapshot.json")"
check "invalid json: state" "parse-failed" "$(field "$appdir/gemini-collector-state.json" status)"

# --- 8) ERROR status envelope
printf '{"status":"ERROR","error":"backend temporarily unavailable"}\n' > "$scratch/err-status.json"
poll_gemini "error status" FAKE_AGY_STDOUT="$scratch/err-status.json"
check "error status: snapshot untouched" "$before" "$(cat "$appdir/gemini-snapshot.json")"
check "error status: state" "parse-failed" "$(field "$appdir/gemini-collector-state.json" status)"

# --- 9) no groups / no buckets -> no-limits
printf '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}\n' > "$scratch/nolimits.json"
poll_gemini "no-limits" FAKE_AGY_STDOUT="$scratch/nolimits.json"
check "no-limits: snapshot untouched" "$before" "$(cat "$appdir/gemini-snapshot.json")"
check "no-limits: state" "no-limits" "$(field "$appdir/gemini-collector-state.json" status)"

# --- 10) all buckets out-of-range remaining_fraction -> parse-failed
printf '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":1.7,"reset_time":"%s"}]}]}}}\n' "$five_iso" > "$scratch/badfrac.json"
poll_gemini "bad fraction" FAKE_AGY_STDOUT="$scratch/badfrac.json"
check "bad fraction: snapshot untouched" "$before" "$(cat "$appdir/gemini-snapshot.json")"
check "bad fraction: state" "parse-failed" "$(field "$appdir/gemini-collector-state.json" status)"

# --- 11) timeout stops promptly and preserves snapshot, then recovers
started=$SECONDS
poll_gemini "timeout" GEMINI_USAGE_TIMEOUT=2 FAKE_AGY_SLEEP=60 FAKE_AGY_STDOUT="$scratch/live.json"
elapsed=$((SECONDS - started))
check "timeout: snapshot untouched" "$before" "$(cat "$appdir/gemini-snapshot.json")"
check "timeout: state" "timed-out" "$(field "$appdir/gemini-collector-state.json" status)"
[ "$elapsed" -lt 20 ] || { failures=$((failures + 1)); echo "FAIL: timeout took ${elapsed}s" >&2; }

poll_gemini "recover" GEMINI_USAGE_TIMEOUT=5 FAKE_AGY_STDOUT="$scratch/live.json"
check "recover: state" "ok" "$(field "$appdir/gemini-collector-state.json" status)"

if [ "$failures" -ne 0 ]; then
  echo "FAIL: $failures gemini-usage-poll assertions failed" >&2
  exit 1
fi
echo "PASS: gemini usage poll assertions"
