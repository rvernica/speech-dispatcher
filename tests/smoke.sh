#!/usr/bin/env bash
# smoke.sh — exercise the argument handling, state machine and paragraph
# splitting of bin/piper-speak and bin/read-selection-aloud.
#
# Usage:  tests/smoke.sh
#
# Runs against the *installed* symlinks in ~/.local/bin, so it tests what the
# keyboard shortcuts actually invoke. Also runs shellcheck when available.
#
# Side effects: overwrites the PRIMARY selection, and briefly plays audio for the
# paragraph-splitting test. Every invocation is wrapped in `timeout` — an
# unguarded `shift 2` past $# once spun forever at 100% CPU, and a test suite
# that can hang is worse than none.

set -uo pipefail

PIPER_SPEAK="$HOME/.local/bin/piper-speak"
READ_ALOUD="$HOME/.local/bin/read-selection-aloud"
STATE_DIR="${XDG_RUNTIME_DIR:-/tmp/read-aloud-$(id --user)}/read-aloud"

# wl-copy forks a daemon to keep serving the selection. It reopens stdout to
# /dev/null but leaves *stderr* pointing at whatever it inherited — so if this
# script's output is piped anywhere, that daemon holds the pipe open and the
# reader never sees EOF. Always give it its own redirections.
set_primary() {
	wl-copy --primary "$1" > /dev/null 2>&1
}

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

printf '\n== piper-speak argument handling ==\n'
expect_rc 2 'missing value for --rate is rejected, not looped' \
	"$PIPER_SPEAK" --rate
expect_rc 2 'missing value for --voice is rejected, not looped' \
	"$PIPER_SPEAK" --voice
expect_rc 2 'unknown flag is rejected' \
	"$PIPER_SPEAK" --nonsense
expect_rc 1 'nonexistent voice fails with a message' \
	"$PIPER_SPEAK" --voice definitely-not-a-voice

printf '\n== read-selection-aloud argument handling ==\n'
expect_rc 2 'unknown flag is rejected' "$READ_ALOUD" --nonsense
quiesce
expect_rc 0 '--skip is a no-op when nothing is reading' "$READ_ALOUD" --skip
expect_rc 0 '--stop is a no-op when nothing is reading' "$READ_ALOUD" --stop

printf '\n== stale state handling ==\n'
mkdir --parents --mode=700 "$STATE_DIR"
# A pid that exists but is definitely not ours: pid 1.
echo 1 > "$STATE_DIR/reader.pid"
expect_rc 0 'pid belonging to another process is not killed' "$READ_ALOUD" --skip
if [ -e "$STATE_DIR/reader.pid" ]; then
	bad 'stale pid file (wrong process) is discarded'
else
	ok 'stale pid file (wrong process) is discarded'
fi

echo 'not-a-number' > "$STATE_DIR/reader.pid"
timeout 10 "$READ_ALOUD" --skip > /dev/null 2>&1
if [ -e "$STATE_DIR/reader.pid" ]; then
	bad 'non-numeric pid file is discarded'
else
	ok 'non-numeric pid file is discarded'
fi

printf '\n== empty selection ==\n'
printf '' | wl-copy --primary 2>/dev/null
sleep 0.3
expect_rc 0 'empty selection exits cleanly' "$READ_ALOUD"
if [ -e "$STATE_DIR/reader.pid" ]; then
	bad 'empty selection leaves no reader registered'
else
	ok 'empty selection leaves no reader registered'
fi

printf '\n== paragraph splitting ==\n'
DEBUG="$HOME/.cache/read-aloud.debug"
: > "$DEBUG"
set_primary "One.

Two.

Three."
sleep 0.3
timeout 20 "$READ_ALOUD" > /dev/null 2>&1 &
sleep 2
quiesce
if grep --quiet 'reading 3 paragraph(s)' "$DEBUG" 2>/dev/null; then
	ok 'three blank-line-separated paragraphs are split into three'
else
	bad "three paragraphs not detected; log said: $(head --lines=1 "$DEBUG" 2>/dev/null)"
fi

: > "$DEBUG"
set_primary "Single paragraph
with a soft wrap inside it."
sleep 0.3
timeout 20 "$READ_ALOUD" > /dev/null 2>&1 &
sleep 2
quiesce
if grep --quiet 'reading 1 paragraph(s)' "$DEBUG" 2>/dev/null; then
	ok 'a soft-wrapped block stays one paragraph'
else
	bad "soft-wrapped block mis-split; log said: $(head --lines=1 "$DEBUG" 2>/dev/null)"
fi
rm --force "$DEBUG"

printf '\n== lint ==\n'
if command -v shellcheck > /dev/null; then
	if shellcheck --severity=warning "$(dirname "$0")/../bin/"* "$0"; then
		ok 'shellcheck clean at --severity=warning'
	else
		bad 'shellcheck reported issues'
	fi
else
	printf '  \033[33mSKIP\033[0m shellcheck not installed (dnf install ShellCheck)\n'
fi

printf '\n== summary ==\n  %d passed, %d failed\n\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
