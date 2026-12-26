#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# When a request has answered, it is over — and its answer is its own problem.
#
# A handler can start a process, let go of the result pipe and return. The
# agent then answers at once, and that process used to run on for as long as
# the sandbox was warm: past the request's deadline, on the function's CPU,
# with nobody waiting for it. This suite leaves one behind and looks for it.
#
# It also sends back answers the supervisor cannot take — too deep, too dense,
# endless — beside a request that is only sleeping, and checks that the
# sleeper is not failed along with them; and it counts what is left in the
# cgroup tree and in the store's `tmp/` afterwards.
#
# Run:  make verify-request-end-linux
#   or, on a host: systemd-run --user --scope -p Delegate=yes -- \
#                  SRC=$PWD sh tests/linux/verify_request_end.sh
set -u

SRC=${SRC:-/src}
ZYGO=${ZYGO:-$SRC/tests/linux/bin/zygo-linux-musl}
IMAGE=${IMAGE:-python:3.12-slim}
PASS=0
FAIL=0

ZYGO_DATA_HOME=${ZYGO_DATA_HOME:-/tmp/zdata-end}
export ZYGO_DATA_HOME

. "$(dirname "$0")/cgroup_harness.sh"
clear_data_home "$ZYGO_DATA_HOME" || exit 1

say() { printf '%s\n' "$*"; }
ok()  { PASS=$((PASS+1)); say "  PASS  $*"; }
bad() { FAIL=$((FAIL+1)); say "  FAIL  $*"; }

WORK=$(mktemp -d)
cd "$WORK" || exit 1
cat > end.py <<'PY'
import os
import time


def handler(event):
    do = (event or {}).get("do")
    if do == "leave":
        if os.fork() == 0:
            os.setsid()
            os.closerange(0, 256)
            time.sleep(300)
            os._exit(0)
    elif do == "alive":
        states = []
        for pid in filter(str.isdigit, os.listdir("/proc")):
            try:
                with open("/proc/%s/stat" % pid) as f:
                    states.append(f.read().rsplit(")", 1)[1].split()[0])
            except OSError:
                pass
        dead = states.count("Z")
        return "%d running, %d unreaped" % (len(states) - dead, dead)
    elif do == "sleep":
        time.sleep(4)
    elif do == "deep":
        value = []
        for _ in range(300):
            value = [value]
        return value
    elif do == "dense":
        return [{"a": 0}] * 1_000_000
    return "fine"
PY
cat > sandbox.toml <<TOML
[fn.noisy]
image = "$IMAGE"
cmd = ["yes"]
timeout = "20s"
mem = "256M"
TOML

zygo_supervisor "$WORK/supervisor.log"
i=0
until "$ZYGO" supervisor status >/dev/null 2>&1; do
    i=$((i+1))
    [ $i -gt 100 ] && { say "  could not start a supervisor"; tail -3 "$WORK/supervisor.log"; exit 1; }
    sleep 0.1
done
pull_image "$IMAGE" || exit 1

say "a request that has answered is over"
say "  kernel $(uname -r)"
"$ZYGO" serve end.py --name end --image "$IMAGE" --concurrency 4 --mem 512M >serve.log 2>&1 ||
    { bad "could not serve: $(tail -2 serve.log | tr '\n' ' ')"; exit 1; }

# The handler's own view of how many processes there are, before and after.
before=$("$ZYGO" exec end '{"do":"alive"}' 2>/dev/null | tail -1)
"$ZYGO" exec end '{"do":"leave"}' >/dev/null 2>&1
"$ZYGO" exec end '{"do":"leave"}' >/dev/null 2>&1
sleep 0.5
after=$("$ZYGO" exec end '{"do":"alive"}' 2>/dev/null | tail -1)
if [ -n "$before" ] && [ "${before%%,*}" = "${after%%,*}" ]; then
    ok "a process the handler left behind is gone (${after%%,*} in the sandbox)"
else
    bad "in the sandbox: $after; before the handler left some: $before"
fi
# The agent collects the dead ones between requests, every couple of seconds.
sleep 5
after=$("$ZYGO" exec end '{"do":"alive"}' 2>/dev/null | tail -1)
case "$after" in
    *", 0 unreaped"*) ok "and was collected, so it does not count against \`pids\`" ;;
    *) bad "dead processes stay in the table: $after" ;;
esac

say ""
say "an answer that cannot be taken fails its own request"
( "$ZYGO" exec end '{"do":"sleep"}' >/dev/null 2>&1; echo $? > sleeper ) &
sleeper=$!
sleep 0.5
for do in deep dense; do
    if "$ZYGO" exec end "{\"do\":\"$do\"}" >"$do.out" 2>&1; then
        bad "a $do answer was accepted"
    elif grep -q "could not be read\|does not fit" "$do.out"; then
        ok "a $do answer is refused, and says why"
    else
        bad "a $do answer failed with: $(tail -1 "$do.out" | cut -c1-200)"
    fi
done
wait $sleeper
[ "$(cat sleeper)" = 0 ] && ok "the request beside them finished" ||
    bad "the request beside them failed too (exit $(cat sleeper))"

say ""
say "a program that prints without pause"
if "$ZYGO" up >serve.log 2>&1; then
    peak() { sed -n 's/^VmHWM:[^0-9]*\([0-9]*\).*/\1/p' "/proc/$SUPERVISOR_PID/status"; }
    "$ZYGO" exec noisy '{}' >noisy.out 2>&1
    if grep -q "printed more than" noisy.out; then
        ok "it is killed for it (the supervisor peaked at $(($(peak) / 1024)) MB)"
    else
        bad "it was not: $(tail -c 200 noisy.out | tr '\n' ' ')"
    fi
else
    bad "could not serve \`yes\`: $(tail -2 serve.log | tr '\n' ' ')"
fi

say ""
say "nothing is left behind"
i=0; while [ $i -lt 5 ]; do "$ZYGO" exec end '{}' >/dev/null 2>&1; i=$((i+1)); done
left=$(find "$CG" -type d -name 'req-*' 2>/dev/null | wc -l)
[ "$left" -le 1 ] && ok "$left request cgroups remain" || bad "$left request cgroups remain"
"$ZYGO" stop end >/dev/null 2>&1
"$ZYGO" stop noisy >/dev/null 2>&1
sleep 1
left=$(ls "$ZYGO_DATA_HOME/tmp" 2>/dev/null | grep -c '^warm-\|^scripts-')
[ "$left" -eq 0 ] && ok "no sandbox directories remain in tmp/" ||
    bad "$left sandbox directories remain in tmp/"

"$ZYGO" supervisor stop >/dev/null 2>&1
kill "$SUPERVISOR_PID" 2>/dev/null
wait "$SUPERVISOR_PID" 2>/dev/null

say ""
say "$PASS passed, $FAIL failed"
harness_verdict
[ "$FAIL" -eq 0 ]
