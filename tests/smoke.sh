#!/usr/bin/env bash
# smoke.sh — exercise the argument handling, state machine, concurrency and
# paragraph splitting of bin/piper-speak and bin/read-selection-aloud.
#
# Usage:  tests/smoke.sh
#
# Runs against the *installed* symlinks in ~/.local/bin, so it tests what the
# keyboard shortcuts actually invoke. Also runs shellcheck when available.
#
# Side effects: overwrites the PRIMARY selection and briefly plays audio. Trace
# files are redirected to a temp directory via $READ_ALOUD_DEBUG and
# $PIPER_SPEAK_DEBUG, so a debugging session in ~/.cache is left alone.
#
# Every invocation is wrapped in `timeout` — an unguarded `shift 2` past $# once
# spun forever at 100% CPU, and a test suite that can hang is worse than none.

set -uo pipefail

PIPER_SPEAK="$HOME/.local/bin/piper-speak"
READ_ALOUD="$HOME/.local/bin/read-selection-aloud"
MODULE_CONF="$HOME/.config/speech-dispatcher/modules/piper-generic.conf"

# Mirror the script's own branch exactly. Building "$XDG_RUNTIME_DIR-or-fallback"
# plus a /read-aloud suffix would inspect a directory the script never touches
# whenever XDG_RUNTIME_DIR is unset (cron, su, a bare TTY), and the state
# assertions would pass or fail for the wrong reason.
if [ -n "${XDG_RUNTIME_DIR:-}" ]; then
	STATE_DIR="$XDG_RUNTIME_DIR/read-aloud"
else
	STATE_DIR="/tmp/read-aloud-$(id --user)"
fi

TMPDIR_TEST=$(mktemp --directory --tmpdir smoke-read-aloud.XXXXXX)
export READ_ALOUD_DEBUG="$TMPDIR_TEST/read-aloud.debug"
export PIPER_SPEAK_DEBUG="$TMPDIR_TEST/piper-speak.debug"
trap 'rm --recursive --force "$TMPDIR_TEST"' EXIT

pass=0
fail=0

ok() {
	printf '  \033[32mPASS\033[0m %s\n' "$1"
	pass=$((pass + 1))
}

bad() {
	printf '  \033[31mFAIL\033[0m %s\n' "$1"
	fail=$((fail + 1))
}

skip() {
	printf '  \033[33mSKIP\033[0m %s\n' "$1"
}

# wl-copy forks a daemon to keep serving the selection. It reopens stdout to
# /dev/null but leaves *stderr* pointing at whatever it inherited — so if this
# script's output is piped anywhere, that daemon holds the pipe open and the
# reader never sees EOF. Always give it its own redirections.
set_primary() {
	# Bounded: wl-copy can block when a previous daemon is still contending for
	# the selection, and it was the one unbounded call in this suite — enough to
	# stall an otherwise minute-ish run past any sane timeout.
	timeout 5 wl-copy --primary "$1" > /dev/null 2>&1 || true
}

# Is any pw-play running that descends from sd_generic (i.e. speech-dispatcher's
# own playback) rather than from our reader?
sd_playback_alive() {
	python3 <<'PY'
import os, subprocess, sys

def field(pid, path, transform=lambda b: b):
    try:
        with open(f'/proc/{pid}/{path}', 'rb') as fh:
            return transform(fh.read())
    except OSError:
        return b''

def cmdline(pid):
    return field(pid, 'cmdline').replace(b'\0', b' ').decode(errors='replace')

def ppid(pid):
    for line in field(pid, 'status').decode(errors='replace').splitlines():
        if line.startswith('PPid:'):
            return int(line.split()[1])
    return 0

def origin(pid):
    for _ in range(12):
        if pid <= 1:
            break
        c = cmdline(pid)
        if 'sd_generic' in c:
            return 'sd'
        if 'read-selection-aloud' in c:
            return 'hotkey'
        pid = ppid(pid)
    return 'unknown'

out = subprocess.run(['pgrep', '--exact', 'pw-play'], capture_output=True, text=True).stdout
sys.exit(0 if any(origin(int(p)) == 'sd' for p in out.split()) else 1)
PY
}

# Count reader loops: processes running read-selection-aloud with no arguments.
# Counting piper-speak children instead gets sampled between paragraphs and
# reports 0, which passes an "at most one" check without proving anything started.
count_readers() {
	python3 - "$READ_ALOUD" <<'PYCOUNT'
import os, sys
script = sys.argv[1]
mine = {os.getpid(), os.getppid()}

def ppid(pid):
    try:
        with open(f'/proc/{pid}/status') as fh:
            for line in fh:
                if line.startswith('PPid:'):
                    return int(line.split()[1])
    except OSError:
        pass
    return 0

candidates = set()
for entry in os.scandir('/proc'):
    if not entry.name.isdigit():
        continue
    pid = int(entry.name)
    if pid in mine:
        continue
    try:
        with open(f'/proc/{pid}/cmdline', 'rb') as fh:
            parts = [a for a in fh.read().split(b'\0') if a]
    except OSError:
        continue
    args = [a.decode(errors='replace') for a in parts]
    if not args:
        continue
    # Skip the `timeout N <script>` wrapper: its argv also contains the script
    # path, so counting it would double every invocation.
    if os.path.basename(args[0]) == 'timeout':
        continue
    if any(script in a for a in args) and not any(a.startswith('--') for a in args):
        candidates.add(pid)

# A forked bash subshell keeps its parent's argv, so the left-hand side of the
# reader's `printf | piper-speak` pipeline and its process substitutions also
# present as `bash .../read-selection-aloud` with no `--` argument. Those are
# children of a reader; a genuine reader's own parent (a shell, or the `timeout`
# wrapper skipped above) is never a candidate. So drop anything parented by one.
print(sum(1 for pid in candidates if ppid(pid) not in candidates))
PYCOUNT
}

# expect_rc <expected> <label> <command...>
expect_rc() {
	local want=$1 label=$2
	shift 2
	local got
	timeout 10 "$@" > /dev/null 2>&1
	got=$?
	if [ "$got" = "$want" ]; then
		ok "$label (rc=$got)"
	elif [ "$got" = 124 ]; then
		bad "$label — TIMED OUT (expected rc=$want); likely an infinite loop"
	else
		bad "$label — expected rc=$want, got rc=$got"
	fi
}

quiesce() {
	timeout 10 "$READ_ALOUD" --stop > /dev/null 2>&1
	sleep 1
}

# Needed by both the rate-mapping assertion and the voice section below.
want_voice=$(sed --quiet --regexp-extended 's/^DefaultVoice[[:space:]]+"?([^"[:space:]]+)"?.*/\1/p' \
	"$MODULE_CONF" 2>/dev/null | tail --lines=1)

printf '\n== piper-speak argument handling ==\n'
expect_rc 2 'missing value for --rate is rejected, not looped' "$PIPER_SPEAK" --rate
expect_rc 2 'missing value for --voice is rejected, not looped' "$PIPER_SPEAK" --voice
expect_rc 2 'unknown flag is rejected' "$PIPER_SPEAK" --nonsense
# Each of these was accepted by the character-class check this guard replaced,
# and then read by awk's strtod as 0, 0, 5 and 1 respectively — speaking at a
# wrong speed with no sign the value had been mangled.
expect_rc 2 'non-numeric --rate is rejected, not coerced to 0' "$PIPER_SPEAK" --rate abc
expect_rc 2 'a bare sign --rate is rejected, not coerced to 0' "$PIPER_SPEAK" --rate -
expect_rc 2 'trailing-sign --rate is rejected, not coerced to 5' "$PIPER_SPEAK" --rate 5-
expect_rc 2 'interior-sign --rate is rejected, not coerced to 1' "$PIPER_SPEAK" --rate 1-2
expect_rc 1 'nonexistent voice fails with a message' "$PIPER_SPEAK" --voice definitely-not-a-voice

# Assert the fractional rate actually reaches awk and maps correctly, rather
# than only that it parsed. An rc-based check cannot do this: the run would exit
# at the voice lookup before awk ever sees the value, and rc=1 is also what a
# missing $PIPER returns, so it could pass without touching the rate at all.
if [ -z "$want_voice" ]; then
	skip "no DefaultVoice in $MODULE_CONF, cannot check rate mapping"
elif [ ! -r "$HOME/.local/share/piper/voices/$want_voice.onnx" ]; then
	# piper-speak checks $PIPER and the model file before it writes the trace
	# line, so without this guard a missing install would report a mapping
	# failure and point at the arithmetic instead of the real problem.
	skip "voice model for $want_voice is not installed, cannot check rate mapping"
else
	: > "$PIPER_SPEAK_DEBUG"
	printf '' | timeout 10 "$PIPER_SPEAK" --rate 12.5 --voice "$want_voice" > /dev/null 2>&1
	# 2^(-12.5/100) = 0.9170. Spelled out rather than recomputed here, so that
	# changing the mapping in piper-speak fails this assertion instead of moving
	# both sides together.
	if grep --quiet 'rate=12.5 length_scale=0.9170' "$PIPER_SPEAK_DEBUG" 2>/dev/null; then
		ok 'a fractional --rate is accepted and maps to the right length scale'
	elif [ ! -s "$PIPER_SPEAK_DEBUG" ]; then
		bad 'piper-speak exited before tracing — check the install, not the rate'
	else
		bad "fractional --rate mapped wrong: $(head --lines=1 "$PIPER_SPEAK_DEBUG")"
	fi
fi

printf '\n== read-selection-aloud argument handling ==\n'
expect_rc 2 'unknown flag is rejected' "$READ_ALOUD" --nonsense
quiesce
expect_rc 0 '--skip is a no-op when nothing is reading' "$READ_ALOUD" --skip
expect_rc 0 '--stop is a no-op when nothing is reading' "$READ_ALOUD" --stop

printf '\n== stale state handling ==\n'
# Mirrors the script's own mkdir, including the SC2174 rationale there.
# shellcheck disable=SC2174
mkdir --parents --mode=700 "$STATE_DIR"
# A live process we own, so `kill -0` succeeds and only the /proc identity check
# can reject it. Using pid 1 would fail `kill -0` with EPERM and never reach the
# identity check at all, making the assertion vacuous.
sleep 60 &
victim=$!
echo "$victim" > "$STATE_DIR/reader.pid"
timeout 10 "$READ_ALOUD" --skip > /dev/null 2>&1
if kill -0 "$victim" 2>/dev/null; then
	ok 'a live process that is not ours is left alone'
else
	bad 'a live process that is not ours was killed'
fi
if [ -e "$STATE_DIR/reader.pid" ]; then
	bad 'pid file for a foreign process is discarded'
else
	ok 'pid file for a foreign process is discarded'
fi
kill "$victim" 2>/dev/null
wait "$victim" 2>/dev/null

echo 'not-a-number' > "$STATE_DIR/reader.pid"
timeout 10 "$READ_ALOUD" --skip > /dev/null 2>&1
if [ -e "$STATE_DIR/reader.pid" ]; then
	bad 'non-numeric pid file is discarded'
else
	ok 'non-numeric pid file is discarded'
fi

printf '\n== empty selection ==\n'
printf '' | timeout 5 wl-copy --primary > /dev/null 2>&1 || true
sleep 0.3
expect_rc 0 'empty selection exits cleanly' "$READ_ALOUD"
if [ -e "$STATE_DIR/reader.pid" ]; then
	bad 'empty selection leaves no reader registered'
else
	ok 'empty selection leaves no reader registered'
fi

printf '\n== paragraph splitting ==\n'
: > "$READ_ALOUD_DEBUG"
set_primary "One.

Two.

Three."
sleep 0.3
timeout 20 "$READ_ALOUD" > /dev/null 2>&1 &
sleep 2
quiesce
if grep --quiet 'reading 3 paragraph(s)' "$READ_ALOUD_DEBUG" 2>/dev/null; then
	ok 'three blank-line-separated paragraphs are split into three'
else
	bad "three paragraphs not detected; log: $(head --lines=1 "$READ_ALOUD_DEBUG" 2>/dev/null)"
fi

: > "$READ_ALOUD_DEBUG"
set_primary "Single paragraph
with a soft wrap inside it."
sleep 0.3
timeout 20 "$READ_ALOUD" > /dev/null 2>&1 &
sleep 2
quiesce
if grep --quiet 'reading 1 paragraph(s)' "$READ_ALOUD_DEBUG" 2>/dev/null; then
	ok 'a soft-wrapped block stays one paragraph'
else
	bad "soft-wrapped block mis-split; log: $(head --lines=1 "$READ_ALOUD_DEBUG" 2>/dev/null)"
fi

printf '\n== voice reaches piper-speak ==\n'
if [ -z "$want_voice" ]; then
	skip "no DefaultVoice in $MODULE_CONF"
else
	: > "$PIPER_SPEAK_DEBUG"
	set_primary "Voice check."
	sleep 0.3
	timeout 20 "$READ_ALOUD" > /dev/null 2>&1
	if grep --quiet "requested=$want_voice" "$PIPER_SPEAK_DEBUG" 2>/dev/null; then
		ok "hotkey requests DefaultVoice ($want_voice)"
	else
		bad "expected requested=$want_voice, got: $(head --lines=1 "$PIPER_SPEAK_DEBUG" 2>/dev/null)"
	fi
fi

printf '\n== start is serialised (flock) ==\n'
# Only the second invocation reaching its *lock* attempt exercises this. If the
# first has already registered in reader.pid by then, the second correctly takes
# the toggle->stop branch instead and there is no serialisation to observe —
# which used to read as "0 readers" and fail, on roughly a third of runs. Which
# branch it takes is pure timing (mostly how long wl-paste takes in the first),
# so retry until the lock path is the one under test.
n=
for _ in 1 2 3 4 5 6; do
	quiesce
	: > "$READ_ALOUD_DEBUG"
	set_primary "First paragraph of a passage long enough to still be speaking shortly after it begins.

Second paragraph so the reader stays alive for a while."
	sleep 0.3
	timeout 25 "$READ_ALOUD" > /dev/null 2>&1 &
	sleep 0.05
	timeout 25 "$READ_ALOUD" > /dev/null 2>&1 &
	sleep 3
	if grep --quiet 'another start is already in progress' "$READ_ALOUD_DEBUG" 2>/dev/null; then
		n=$(count_readers)
		break
	fi
done
if [ -z "$n" ]; then
	skip 'the second start never landed on the lock; nothing to assert'
elif [ "$n" -eq 1 ]; then
	ok 'two near-simultaneous starts yield exactly one reader'
else
	bad "two near-simultaneous starts yielded $n readers (expected exactly 1)"
fi
quiesce

# The mirror image of the flock assertion above: that lock must not swallow a
# legitimate start. stop_all waits for the reader to exit precisely so the lock
# is free by the time it returns — without that wait, the second of two quick
# Alt+Esc presses can be dropped with an "already being started" notification.
printf '\n== a stop does not swallow the start after it ==\n'
set_primary "A first passage long enough that the reader is still speaking when it is stopped.

A second paragraph to keep the reader alive."
sleep 0.3
timeout 25 "$READ_ALOUD" > /dev/null 2>&1 &
sleep 2
# Assert the precondition. Without this the test passes vacuously whenever the
# reader never started — set_primary swallows wl-copy failures, and an empty
# selection exits before the lock is ever taken, after which --stop is a no-op
# and the second start trivially succeeds.
if [ "$(count_readers)" -ne 1 ]; then
	skip 'no reader running to stop; cannot test the stop-then-start path'
else
	: > "$READ_ALOUD_DEBUG"
	# No sleep between the two: this is the back-to-back keypress being reproduced.
	timeout 10 "$READ_ALOUD" --stop > /dev/null 2>&1
	timeout 25 "$READ_ALOUD" > /dev/null 2>&1 &
	sleep 2.5
	n=$(count_readers)
	if grep --quiet 'another start is already in progress' "$READ_ALOUD_DEBUG" 2>/dev/null; then
		bad 'the start right after a stop was dropped on the lock'
	elif [ "$n" -eq 1 ]; then
		ok 'a start immediately after a stop is honoured, not dropped on the lock'
	else
		bad "expected exactly 1 reader after stop-then-start, found $n"
	fi
fi
quiesce

# CUR_FILE belongs to the reader loop. An external --skip that judges it stale
# must leave it alone: the loop may already have replaced it with the next
# paragraph's live pid, and unlinking that would leave the child unsupervised
# and further skips silent no-ops.
printf '\n== an external --skip leaves current.pid to the reader loop ==\n'
set_primary "A passage long enough to still be mid-paragraph when the skip arrives, with several clauses to draw it out."
sleep 0.3
timeout 25 "$READ_ALOUD" > /dev/null 2>&1 &
sleep 2
# Assert the precondition: with no reader running, --skip takes its "nothing is
# reading" branch, silence_current is never reached, and both assertions below
# would pass without exercising anything.
if [ "$(count_readers)" -ne 1 ]; then
	skip 'no reader running; cannot test what --skip does to current.pid'
else
	# A live process we own whose command line is not piper-speak, so kill -0
	# succeeds and only the identity check rejects it — the same shape as the
	# reader.pid case above, and it lets us prove nothing was killed by mistake.
	sleep 60 &
	cur_victim=$!
	echo "$cur_victim" > "$STATE_DIR/current.pid"
	timeout 10 "$READ_ALOUD" --skip > /dev/null 2>&1
	if [ -e "$STATE_DIR/current.pid" ]; then
		ok 'an external --skip leaves a stale current.pid in place'
	else
		bad 'an external --skip unlinked current.pid, which the loop owns'
	fi
	if kill -0 "$cur_victim" 2>/dev/null; then
		ok 'a current.pid naming a live non-piper-speak process is not killed'
	else
		bad 'a current.pid naming a live non-piper-speak process was killed'
	fi
	kill "$cur_victim" 2>/dev/null
	wait "$cur_victim" 2>/dev/null
fi
quiesce

# `printf` is a builtin, so bash forks a subshell for the left-hand side of the
# synthesis pipeline, and that subshell inherits the start-lock fd unless the
# 9>&- is applied to it as well as to piper-speak. It only shows up when the
# paragraph exceeds the 64 KiB pipe buffer — otherwise the subshell writes and
# exits at once — so this is the one section that needs an oversized selection.
printf '\n== the synthesis pipeline does not hold the start lock ==\n'
# Fed on stdin: wl-copy silently fails to carry a payload this large as an
# argument, leaving the previous selection in place and the test vacuous.
python3 -c 'print("word " * 20000, end="")' | timeout 5 wl-copy --primary > /dev/null 2>&1 || true
sleep 0.5
sel_bytes=$(timeout 5 wl-paste --primary --no-newline 2>/dev/null | wc --bytes)
if [ "${sel_bytes:-0}" -lt 65536 ]; then
	skip "could not stage a >64 KiB selection (got ${sel_bytes:-0} bytes)"
else
	timeout 40 "$READ_ALOUD" > /dev/null 2>&1 &
	# Drop it from the job table: this reader gets SIGKILLed below, and bash
	# would otherwise print its own "Killed" notice into the middle of the
	# results.
	disown $! 2>/dev/null || true
	# Poll rather than sleep: the subshell only exists between the pipeline
	# starting and piper draining it, roughly half a second, and a fixed sleep
	# would make this flaky in both directions.
	reader_pid=
	for _ in $(seq 1 120); do
		reader_pid=$(cat "$STATE_DIR/reader.pid" 2>/dev/null)
		[ -n "$reader_pid" ] &&
			[ "$(pgrep --parent "$reader_pid" 2>/dev/null | wc --lines)" -ge 2 ] &&
			break
		sleep 0.05
	done
	kids=$(pgrep --parent "${reader_pid:-0}" 2>/dev/null | wc --lines)
	if [ -z "$reader_pid" ] || [ "$kids" -lt 2 ]; then
		skip 'never caught the reader with its printf subshell still blocked'
	else
		# Direct assertion on the mechanism: with the fd left open, one of these
		# two children holds the lock and a start cannot proceed while it lives.
		holders=0
		for p in $(pgrep --parent "$reader_pid" 2>/dev/null); do
			[ -e "/proc/$p/fd/9" ] && holders=$((holders + 1))
		done
		if [ "$holders" -eq 0 ]; then
			ok 'no synthesis child holds the start lock fd'
		else
			bad "$holders synthesis child(ren) hold the start lock fd"
		fi

		# And the symptom: SIGKILL leaves no trap to tear the subshell down, so a
		# leaked fd would keep the lock held and drop the next start entirely.
		orphans=$(pgrep --parent "$reader_pid" 2>/dev/null | tr '\n' ' ')
		for k in $orphans; do
			orphans="$orphans $(pgrep --parent "$k" 2>/dev/null | tr '\n' ' ')"
		done
		kill -KILL "$reader_pid" 2>/dev/null
		: > "$READ_ALOUD_DEBUG"
		timeout 20 "$READ_ALOUD" > /dev/null 2>&1 &
		sleep 3
		if grep --quiet 'another start is already in progress' "$READ_ALOUD_DEBUG" 2>/dev/null; then
			bad 'a SIGKILLed reader left the start lock held by its printf subshell'
		elif grep --quiet 'reading .* paragraph' "$READ_ALOUD_DEBUG" 2>/dev/null; then
			ok 'a start after a SIGKILLed reader is not blocked on a leaked lock fd'
		else
			bad "restart neither started nor hit the lock: $(tr '\n' '|' < "$READ_ALOUD_DEBUG")"
		fi
		# These are orphans now; the new reader's stop cannot reach them.
		# shellcheck disable=SC2086
		[ -n "${orphans// /}" ] && kill $orphans 2>/dev/null
	fi
fi
quiesce

printf '\n== speech-dispatcher playback survives a hotkey stop ==\n'
if ! timeout 15 spd-say --wait "Priming speech dispatcher." > /dev/null 2>&1; then
	skip 'speech-dispatcher not usable in this environment'
else
	timeout 60 spd-say --wait "$(printf 'The speech dispatcher client speaks a long passage that must survive. %.0s' 1 2 3 4 5 6 7 8)" > /dev/null 2>&1 &
	sd_client=$!
	sleep 3
	if ! sd_playback_alive; then
		skip 'no speech-dispatcher playback to observe'
	else
		set_primary "The hotkey reader speaks its own separate paragraph, at a little length."
		sleep 0.3
		timeout 25 "$READ_ALOUD" > /dev/null 2>&1 &
		sleep 2.5
		timeout 10 "$READ_ALOUD" --stop > /dev/null 2>&1
		sleep 1.5
		if sd_playback_alive; then
			ok 'speech-dispatcher playback survived the hotkey stop'
		else
			bad 'hotkey stop also killed speech-dispatcher playback'
		fi
	fi
	kill "$sd_client" 2>/dev/null
	wait "$sd_client" 2>/dev/null
	spd-say --cancel > /dev/null 2>&1
fi
quiesce

printf '\n== lint ==\n'
if command -v shellcheck > /dev/null; then
	if shellcheck --severity=warning "$(dirname "$0")/../bin/"* "$0"; then
		ok 'shellcheck clean at --severity=warning'
	else
		bad 'shellcheck reported issues'
	fi
else
	skip 'shellcheck not installed (dnf install ShellCheck)'
fi

printf '\n== summary ==\n  %d passed, %d failed\n\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
