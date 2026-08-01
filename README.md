# speech-dispatcher + piper read-aloud

Neural text-to-speech read-aloud on Fedora 44 / GNOME Wayland, using
[piper](https://github.com/OHF-Voice/piper1-gpl) as a speech-dispatcher output
module. Gives a good local voice to Firefox's Reader Mode read-aloud, Orca,
`spd-say`, and a keyboard shortcut that reads whatever text is highlighted.

Set up 2026-07-29.

## Layout

This directory holds the speech-dispatcher configuration. It is symlinked into
place, so the files live here and speech-dispatcher still finds them:

```
~/proj/speech-dispatcher/
├── README.md
├── LICENSE
├── speechd.conf                  <- ~/.config/speech-dispatcher/speechd.conf
├── modules/
│   └── piper-generic.conf        <- ~/.config/speech-dispatcher/modules/
├── bin/
│   ├── piper-speak               <- ~/.local/bin/piper-speak
│   └── read-selection-aloud      <- ~/.local/bin/read-selection-aloud
└── tests/
    └── smoke.sh
```

Everything is symlinked into place from here, so the working copy is the only
copy:

```
~/.config/speech-dispatcher/speechd.conf -> ~/proj/speech-dispatcher/speechd.conf
~/.config/speech-dispatcher/modules      -> ~/proj/speech-dispatcher/modules
~/.local/bin/piper-speak                 -> ~/proj/speech-dispatcher/bin/piper-speak
~/.local/bin/read-selection-aloud        -> ~/proj/speech-dispatcher/bin/read-selection-aloud
```

Nothing under `/etc` is modified.

| Script | Role |
|---|---|
| `bin/piper-speak` | Synthesis + playback. Converts speech-dispatcher's rate into piper's `--length-scale`, reads the voice's sample rate from its JSON, streams `piper --output-raw` into `pw-play`. |
| `bin/read-selection-aloud` | Reads the PRIMARY selection one paragraph at a time, with stop and skip. Bound to the keyboard shortcuts below. |

**`modules/piper-generic.conf` hardcodes `/home/vernica`** on its
`GenericExecuteSynth` and `GenericCmdDependency` lines — speech-dispatcher does
not expand `~` or `$HOME` there. That is the only file needing edits for another
user; both scripts use `$HOME` throughout.

Both carry substantial comments explaining *why* they are written the way they
are — read those before changing them. Several obvious-looking simplifications
are actively wrong; see [Gotchas](#gotchas).

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| `Alt+Esc` | Read highlighted text aloud; press again to stop |
| `Shift+Alt+Esc` | Skip to the next paragraph |

Reads the PRIMARY selection, so highlighting is enough — no copy step. Works in
any app that exports PRIMARY: terminals, PDF viewers, LibreOffice, browsers.

Both combinations were taken from the window manager (`cycle-windows` and
`cycle-windows-backward`). Restore them with:

```sh
gsettings reset org.gnome.desktop.wm.keybindings cycle-windows
gsettings reset org.gnome.desktop.wm.keybindings cycle-windows-backward
```

`Super+Alt+S` is deliberately **not** used for stop — see [Gotchas](#gotchas).

The bindings themselves are GNOME custom shortcuts, stored in dconf rather than
in this directory:

```sh
gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings
```

## Usage from the shell

```sh
spd-say --wait "hello"                                  # default voice
spd-say --wait --rate 40 "faster"                       # -100..100
spd-say --wait --synthesis-voice en_US-ryan-high "hi"   # pick a voice
some-command | spd-say --wait --pipe-mode               # speak stdout, pass it through
echo "text" | piper-speak --rate 40                     # bypass speech-dispatcher
```

`--wait` is not optional for anything longer than a few words. See
[Gotchas](#gotchas).

## Installing from scratch

```sh
# piper itself. --python 3.12 is required: system Python 3.14 has no
# onnxruntime wheels.
uv tool install --python 3.12 piper-tts

# Voices. Only the one named by DefaultVoice in modules/piper-generic.conf is
# required; the other three are here so `spd-say --synthesis-voice <name>` can
# reach them. Fetch fewer if you'd rather (~60 MB each, 116 MB for ryan-high) —
# see Voices below for why the AddVoice entries do not select anything.
mkdir --parents ~/.local/share/piper/voices
~/.local/share/uv/tools/piper-tts/bin/python -m piper.download_voices \
    --download-dir ~/.local/share/piper/voices \
    en_US-hfc_female-medium en_US-lessac-medium en_GB-alba-medium en_US-ryan-high

# Config and scripts, symlinked from a clone of this repo.
mkdir --parents ~/.config/speech-dispatcher ~/.local/bin
ln --symbolic ~/proj/speech-dispatcher/speechd.conf ~/.config/speech-dispatcher/speechd.conf
ln --symbolic ~/proj/speech-dispatcher/modules     ~/.config/speech-dispatcher/modules
ln --symbolic ~/proj/speech-dispatcher/bin/piper-speak          ~/.local/bin/piper-speak
ln --symbolic ~/proj/speech-dispatcher/bin/read-selection-aloud ~/.local/bin/read-selection-aloud

pkill --exact speech-dispatch      # note the truncated name, see Gotchas
spd-say --list-output-modules      # expect: espeak-ng, piper
```

The keyboard shortcuts are GNOME custom shortcuts held in dconf, not in this
repo. Recreate them with:

```sh
SCHEMA=org.gnome.settings-daemon.plugins.media-keys
BASE=/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings
gsettings set $SCHEMA custom-keybindings "['$BASE/custom0/', '$BASE/custom1/']"
gsettings set "$SCHEMA.custom-keybinding:$BASE/custom0/" name 'Read selection aloud (start/stop)'
gsettings set "$SCHEMA.custom-keybinding:$BASE/custom0/" command "$HOME/.local/bin/read-selection-aloud"
gsettings set "$SCHEMA.custom-keybinding:$BASE/custom0/" binding '<Alt>Escape'
gsettings set "$SCHEMA.custom-keybinding:$BASE/custom1/" name 'Read aloud: next paragraph'
gsettings set "$SCHEMA.custom-keybinding:$BASE/custom1/" command "$HOME/.local/bin/read-selection-aloud --skip"
gsettings set "$SCHEMA.custom-keybinding:$BASE/custom1/" binding '<Shift><Alt>Escape'

# Free the combinations from the window manager.
gsettings set org.gnome.desktop.wm.keybindings cycle-windows "[]"
gsettings set org.gnome.desktop.wm.keybindings cycle-windows-backward "[]"
```

Requires `speech-dispatcher`, `speech-dispatcher-utils`, `wl-clipboard`, and
`libnotify`, all of which are present on a default Fedora Workstation install.

## Voices

Default is `en_US-hfc_female-medium`, chosen by ear from four candidates. All
four are registered as speech-dispatcher voice *types*:

| Voice type | piper voice |
|---|---|
| FEMALE1 (default) | `en_US-hfc_female-medium` |
| FEMALE2 | `en_US-lessac-medium` |
| FEMALE3 | `en_GB-alba-medium` |
| MALE1 | `en_US-ryan-high` |

**Voice *types* turn out to be inert with this module.** `spd-say --voice-type
male1`, `female1` and `female3` all produce `en_US-hfc_female-medium` — the
module's `DefaultVoice`. Changing `DefaultVoiceType` in `speechd.conf` does not
change what the module receives either. Only an explicit synthesis voice is
honoured:

```sh
spd-say --wait --synthesis-voice en_US-ryan-high "hello"    # works
spd-say --wait --voice-type male1 "hello"                   # ignored
```

So the `AddVoice` table above documents what is installed rather than a working
selection mechanism, and `DefaultVoiceType "FEMALE1"` in `speechd.conf` is
harmless but has no effect. To change the default voice for every client, edit
`DefaultVoice` in `modules/piper-generic.conf` — the hotkey reads that same key.

Add more voices with `download_voices` as above (browse names at
[rhasspy/piper-voices](https://huggingface.co/rhasspy/piper-voices)). To make one
the default, point `DefaultVoice` in `modules/piper-generic.conf` at it and
restart the daemon; to reach it per-message, use `spd-say --synthesis-voice
<name>`. An `AddVoice` line keeps the table above honest but selects nothing on
its own — `--voice-type` is inert here. `medium` is the quality sweet spot;
`high` sounds marginally better but synthesises noticeably slower, which matters
because playback cannot start until synthesis does.

Reclaim ~236 MB by dropping the three unused voices (also remove their
`AddVoice` lines):

```sh
rm ~/.local/share/piper/voices/{en_US-lessac-medium,en_GB-alba-medium,en_US-ryan-high}.onnx*
```

## Speed

One setting, in `speechd.conf`:

```
DefaultRate  40
```

Range is -100..100. `piper-speak` maps it exponentially onto piper's
`--length-scale` (`2^(-rate/100)`), so +100 is roughly double speed and -100
roughly half. 40 is the current setting; 70 is very brisk; beyond that the voice
starts to sound clipped.

`read-selection-aloud` parses this same value out of `speechd.conf` on every
invocation, so the hotkey picks up a change immediately. speech-dispatcher
clients (Firefox, Orca) need a daemon restart. The voice is shared the same way —
the hotkey reads `DefaultVoice` from `modules/piper-generic.conf` — so changing
either setting moves both paths together.

Diminishing returns are real: piper pads each sentence with a fixed amount of
silence that `length_scale` does not shrink, so on short text the difference
between 40 and 50 is nearly inaudible.

## Architecture

Two independent paths, deliberately:

```
Firefox / Orca / spd-say
    └─> speech-dispatcher ──> sd_generic ──> piper-speak ──> piper | pw-play

Alt+Esc
    └─> read-selection-aloud ─────────────> piper-speak ──> piper | pw-play
                                              (one child per paragraph)
```

The hotkey path bypasses speech-dispatcher entirely. That is a reversal of the
original design, forced by speech-dispatcher's cancellation semantics: it is not
possible to reliably stop or skip speech that another process queued. Driving
`piper-speak` directly gives ordinary process control — one child per paragraph,
killed to skip, tracked by PID files in `$XDG_RUNTIME_DIR/read-aloud/`. Speed
still comes from `speechd.conf` so there is a single place to change it.

## Gotchas

Everything here was established by testing, not documentation. Each one cost
real debugging time.

**1. `spd-say` without `--wait` truncates after ~1.5 seconds.**
speech-dispatcher cancels a client's pending messages the moment that client
disconnects, and `--pipe-mode` exits as soon as the text is sent. The output
module receives the *complete* text and still stops mid-sentence, which makes
this look like a text-handling bug rather than a lifetime bug.

**2. `spd-say --cancel` cannot stop speech started by another process.** Cancel
is scoped to the calling connection, and every `spd-say` invocation is a new
client — so calling it from a second process is a silent no-op. Killing the
client that queued the text does work, but cancel-on-disconnect is asynchronous:
the next message submitted lands while the cancel is still in flight and is
swallowed too, returning rc=0 having spoken nothing. This is why the paragraph
loop does not go through speech-dispatcher.

**3. `set -m` in `piper-speak` breaks cancellation.** speech-dispatcher cancels
a generic module by `SIGKILL`ing the module's whole process group. Enabling job
control would move the `piper | pw-play` pipeline into a group of its own, so the
kill would sweep the shells and leave `pw-play` playing, reparented to systemd.
The pipeline must stay in the module's process group. Because the signal is
`SIGKILL`, no trap can compensate.

**4. `pkill --exact speech-dispatcher` matches nothing.** The kernel truncates
`comm` to 15 characters, so the process is `speech-dispatch`. The no-op `pkill`
exits non-zero and reads as "already stopped" while a stale daemon keeps serving
the old config — which looks exactly like a broken config file.

**5. `pgrep --full` / `pkill --full` match the invoking shell.** The shell's own
command line contains the pattern string, so these report phantom processes, and
the `pkill` form will kill the calling shell. Use `pgrep --exact <comm>`.

**6. `Super+Alt+S` is GNOME's screen-reader toggle**, hardcoded in
gnome-settings-daemon rather than stored in gsettings. It is therefore invisible
to `gsettings list-recursively | grep '<Super><Alt>s'`, and binding it launches
Orca. Note the same command cannot see relocatable custom-keybinding schemas
either, so it will not list your own custom shortcuts.

**7. A replaced socket file looks healthy in `ss`.** If a second daemon
recreates `speechd.sock`, the live daemon keeps listening on the now-unlinked
inode while the path points at a fresh socket with no listener. `ss --listen`
prints the path recorded at bind time, so it looks fine while every connect gets
`ECONNREFUSED`. Fix:

```sh
pkill --exact speech-dispatch
rm --force /run/user/$UID/speech-dispatcher/speechd.sock \
           /run/user/$UID/speech-dispatcher/pid/speech-dispatcher.pid
spd-say --list-output-modules      # autospawns cleanly
```

**8. Chrome needs `--enable-speech-dispatcher`.** Without it Chrome never loads
`libspeechd` and silently uses remote Google voices — which can sound perfectly
good and fool you into thinking piper is working. Chrome also names
speech-dispatcher voices `<Language> <module>`, so piper voices appear as
"English piper", not as `en_US-hfc_female-medium`. Chrome prints an "unsupported
command-line flag" warning banner when the flag is used. Firefox needs no flag.

**9. The `printf %s \'$DATA\'` pattern** in generic module configs looks like an
apostrophe-injection bug, and at the raw shell level it is — but
speech-dispatcher escapes the text before substitution, so apostrophes arrive
intact. It does strip `+`, so "Super+Alt+S" is read aloud as "Super Alt S".

**10. An `flock` belongs to the open file description, and `exec 9>` fds are
inherited across exec.** The synthesis children therefore held the reader's start
lock until they finished: a stop followed by a quick restart was silently
dropped, and a SIGKILLed reader left its children holding the lock forever. Hence
the `9>&-` on the `piper-speak` invocation — and on the `printf` beside it, since
a redirection binds only to its own pipeline element and `printf` being a builtin
means bash forks a subshell for it that inherits fd 9 just the same. (Wrapping
the whole pipeline in `{ ... } 9>&-` would close both in one go but make `$!` the
subshell instead of `piper-speak`, breaking the identity check that `--skip`
relies on.) Releasing the lock early instead is *not* equivalent — a second
invocation does its liveness check *before* taking the lock, so it would pass
that check, acquire the just-released lock, and two readers would speak at once.

**11. `wl-copy` forks a daemon that keeps stderr on whatever it inherited.** It
reopens stdout to `/dev/null` but not stderr, so piping the output of any script
that calls `wl-copy` leaves that daemon holding the pipe and the reader never
sees EOF. It can also block long enough to matter, so bound it with `timeout`.

**12. Voice types are inert** with this module — see [Voices](#voices).

## Tests

```sh
tests/smoke.sh
```

Assertions covering:

- argument handling — missing option values (which once caused a 100% CPU spin),
  rates that would otherwise be coerced to a wrong number, unknown flags, a
  nonexistent voice
- that a fractional rate reaches `awk` and maps to the expected length scale
- stale state — a pid file naming a live process that isn't ours, and a
  malformed one; both must be discarded without killing anything
- the empty selection
- paragraph splitting — blank-line separation, and soft wraps staying together
- that the voice the hotkey requests matches `DefaultVoice`
- that two near-simultaneous starts yield exactly one reader (the `flock` path),
  and — the mirror image — that a start immediately after a stop is *not* dropped
  on that same lock
- that an external `--skip` leaves a stale `current.pid` for the reader loop to
  replace, and kills nothing when the pid is not one of ours
- that a concurrently running speech-dispatcher playback survives a hotkey stop

Runs against the installed symlinks in `~/.local/bin`, so it tests what the
keyboard shortcuts actually invoke. Every invocation is wrapped in `timeout`, so
a hang is reported as a failure rather than wedging the run. Takes about 45
seconds, longer when the `flock` section has to retry for the race it needs.

It overwrites the PRIMARY selection and briefly plays audio. Trace files are
redirected into a temp directory via `$READ_ALOUD_DEBUG` and
`$PIPER_SPEAK_DEBUG`, so a debugging session in `~/.cache` is left untouched.
Also runs `shellcheck` over both scripts when present:

```sh
sudo dnf install ShellCheck
```

## Debugging

The module's own log stays empty at `Debug 0`, so both scripts have opt-in
tracing controlled by the presence of a file:

```sh
touch ~/.cache/piper-speak.debug     # logs requested/resolved voice, rate, length_scale
touch ~/.cache/read-aloud.debug      # logs paragraph progress, skip/stop events
# reproduce, then read the file
rm ~/.cache/piper-speak.debug ~/.cache/read-aloud.debug
```

Both paths are overridable with `$PIPER_SPEAK_DEBUG` and `$READ_ALOUD_DEBUG`. The
`requested=` field distinguishes "the caller asked for this voice" from "the
caller asked for nothing and the default was used" — indistinguishable from
`voice=` alone when the two happen to coincide, which is exactly what made the
voice-type behaviour above hard to pin down.

speech-dispatcher's own logs are in `/run/user/$UID/speech-dispatcher/log/`.
Raise verbosity with `Debug 1` in `modules/piper-generic.conf`.

To see what text the module is actually handed, temporarily insert a `tee` into
the `GenericExecuteSynth` pipeline in `modules/piper-generic.conf`.

## Reverting

```sh
rm ~/.config/speech-dispatcher/speechd.conf ~/.config/speech-dispatcher/modules
pkill --exact speech-dispatch
```

That restores the system espeak-ng defaults without removing anything from this
directory. To keep piper installed but not default, set `DefaultModule espeak-ng`
in `speechd.conf` instead.

Full removal:

```sh
uv tool uninstall piper-tts
rm --recursive --force ~/.local/share/piper
rm ~/.local/bin/piper-speak ~/.local/bin/read-selection-aloud
rm --recursive --force ~/.config/speech-dispatcher
gsettings reset org.gnome.desktop.wm.keybindings cycle-windows
gsettings reset org.gnome.desktop.wm.keybindings cycle-windows-backward
gsettings reset org.gnome.settings-daemon.plugins.media-keys custom-keybindings
pkill --exact speech-dispatch
```

## License

MIT — see [LICENSE](LICENSE). Note that this repo contains only configuration
and scripts; piper itself is licensed separately (GPL-3.0), as are the voice
models.
