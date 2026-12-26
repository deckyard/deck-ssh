#!/usr/bin/env -S jennifer run
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * Run one command on a host and pass its output and exit code on:
 *
 *   jennifer run examples/run.j [user@]host program [argument...]
 *
 * Every argument reaches the remote program as one word, whatever it holds
 * (`'a b'`, `'$HOME'`, `'*'`). Needs key or agent authentication and the
 * host's key in `known_hosts`: the deck never prompts and never accepts a
 * host key silently. CI only parses this example.
 */
use io;
use os;

import "../src/ssh.j" as ssh;

if (len(os.ARGS) < 3) {
    io.printf("usage: jennifer run examples/run.j [user@]host program [argument...]\n");
    exit 2;
}

def h as ssh.Host init ssh.Host{destination: os.ARGS[1], options: {"ConnectTimeout": "10"}};
def r as os.Result;
try {
    $r = ssh.run($h, os.ARGS[2..]);
} catch (e) {
    if ($e.kind != "ssh") {
        throw $e;
    }
    io.printf("%s (reason %s)\n", $e.message, $e.reason);
    exit 255;
}
io.printf("%s", $r.stdout);
if ($r.stderr != "") {
    io.printf("[stderr] %s", $r.stderr);
}
exit $r.exitCode;
