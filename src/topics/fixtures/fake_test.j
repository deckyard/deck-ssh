# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# ssh - the test fixtures, kept in src/ because jvc runs the overlays from a
# copy of src/ alone: the fake `ssh` and `scp` (POSIX sh, written out by
# `fakeDir`) and the awkward words for the quoting tests.

/**
 * The stand-in for `ssh`. It appends its arguments, one per line and then a
 * `----` line, to `$FAKE_SSH_DIR/argv.log`. Its key is `run`, `master` (with
 * `-N`) or the `-O` command (`check`, `exit`). With `<key>.exit` in the
 * directory it replays: stdin to `<key>.stdin`, then `<key>.out`, `<key>.err`
 * and that exit code. Without, it acts as a working `ssh` to this machine:
 * `master` creates the `ControlPath` file, `check` answers whether it
 * exists, `exit` removes it, and `run` hands the command line after the
 * destination to `sh -c`, stdin and all. It writes its pid to `<key>.pid`
 * and, where there is a `/proc`, its process group to `<key>.pgrp`.
 * `<key>.sleep` waits that many seconds first in a child `sleep` whose pid
 * goes to `<key>.sleeppid`; `<key>.ignoreterm` ignores SIGTERM (and so does
 * the sleep).
 */
def const FAKE_SSH as string init '#!/bin/sh
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# A stand-in for ssh in the tests of @deckyard/ssh.
dir="${FAKE_SSH_DIR:?FAKE_SSH_DIR is not set}"
for a in "$@"; do printf "%s\n" "$a"; done >>"$dir/argv.log"
printf -- "----\n" >>"$dir/argv.log"
key=run
control=""
cmd=""
while [ $# -gt 0 ]; do
    case "$1" in
        -O) key="$2"; shift 2 ;;
        -N) key=master; shift ;;
        -F|-p|-i|-J) shift 2 ;;
        -o)
            case "$2" in ControlPath=*) control="${2#ControlPath=}" ;; esac
            shift 2 ;;
        --) cmd="$3"; break ;;
        *) shift ;;
    esac
done
control=$(printf "%s" "$control" | sed "s/%%/%/g")
echo "$$" >"$dir/$key.pid"
if [ -r "/proc/$$/stat" ]; then cut -d " " -f 5 "/proc/$$/stat" >"$dir/$key.pgrp"; fi
if [ -e "$dir/$key.ignoreterm" ]; then trap "" TERM; fi
if [ -e "$dir/$key.sleep" ]; then
    sleep "$(cat "$dir/$key.sleep")" &
    echo "$!" >"$dir/$key.sleeppid"
    wait "$!"
fi
if [ -e "$dir/$key.exit" ]; then
    cat >"$dir/$key.stdin"
    if [ -e "$dir/$key.out" ]; then cat "$dir/$key.out"; fi
    if [ -e "$dir/$key.err" ]; then cat "$dir/$key.err" >&2; fi
    exit "$(cat "$dir/$key.exit")"
fi
case "$key" in
    master) : >"$control"; exit 0 ;;
    check)
        if [ -e "$control" ]; then exit 0; fi
        echo "Control socket connect($control): No such file or directory" >&2
        exit 255 ;;
    exit) rm -f "$control"; echo "Exit request sent." >&2; exit 0 ;;
esac
exec sh -c "$cmd"
';

/**
 * The stand-in for `scp`. It logs its arguments as the fake `ssh` does.
 * With `scp.exit` it replays `scp.err` and that exit code; without, it
 * copies the two operands after `--` with `cp`, reading `host:path` as
 * `path` on this machine. `scp.sleep` waits first.
 */
def const FAKE_SCP as string init '#!/bin/sh
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# A stand-in for scp in the tests of @deckyard/ssh.
dir="${FAKE_SSH_DIR:?FAKE_SSH_DIR is not set}"
for a in "$@"; do printf "%s\n" "$a"; done >>"$dir/argv.log"
printf -- "----\n" >>"$dir/argv.log"
src=""
dst=""
while [ $# -gt 0 ]; do
    case "$1" in
        -F|-P|-i|-J|-o) shift 2 ;;
        --) src="$2"; dst="$3"; break ;;
        *) shift ;;
    esac
done
if [ -e "$dir/scp.sleep" ]; then sleep "$(cat "$dir/scp.sleep")"; fi
if [ -e "$dir/scp.exit" ]; then
    if [ -e "$dir/scp.err" ]; then cat "$dir/scp.err" >&2; fi
    exit "$(cat "$dir/scp.exit")"
fi
here() { case "$1" in /*) printf "%s" "$1" ;; *) printf "%s" "${1#*:}" ;; esac; }
exec cp -- "$(here "$src")" "$(here "$dst")"
';

/**
 * Words that a remote shell would read as code, split or expand if they
 * were not quoted: quotes, expansions, globs, operators, white space at the
 * ends, an empty word, option-like words and text outside ASCII.
 */
def const AWKWARD_WORDS as list of string init [
    "it's",
    "''",
    "'",
    "\"double\"",
    "\"",
    "$HOME",
    '${HOME}',
    "$(id)",
    "`id`",
    "a b  c",
    " leading",
    "trailing ",
    "",
    "*",
    "?",
    "[a-z]",
    "~",
    "~root",
    ";",
    "&&",
    "||",
    "|",
    "&",
    ">out",
    "<in",
    "#comment",
    '{a,b}',
    "%s",
    "%%",
    "a=b",
    "-n",
    "--",
    "-e",
    "if",
    "()",
    "^",
    "=",
    "ünïcödé",
    "é€\U0001F600",
    "end'quote'mid"
];
