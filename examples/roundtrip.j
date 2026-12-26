#!/usr/bin/env -S jennifer run
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * A job's round trip over one login: open a ControlMaster (asking on the
 * terminal if the host wants a password or one-time code), make a remote
 * workspace, upload a directory, run a command in it, fetch its results by
 * pattern, and remove the workspace and the master, also on an error:
 *
 *   jennifer run examples/roundtrip.j [user@]host inputs-dir
 *
 * The results land in `results/` beside the inputs. CI only parses this
 * example.
 */
use io;
use os;
use strings;

import "../src/ssh.j" as ssh;

/**
 * The round trip.
 *
 * @param destination {string} `[user@]host`
 * @param inputs {string} the local directory to send
 */
func roundTrip(destination as string, inputs as string) {
    def m as ssh.Master init ssh.openMaster(ssh.Host{destination: $destination}, true);
    defer ssh.closeMaster($m);
    def ws as ssh.Workspace init ssh.workspace($m.host, "$HOME");
    defer ssh.cleanup($ws);
    ssh.upload($m.host, $inputs, $ws.path + "/in");
    ssh.output(
        $m.host,
        ["sh", "-c", 'cd "$1" && ls -lR in > listing.out && du -sh in > size.out', "sh", $ws.path]);
    def got as list of string init ssh.download($m.host, $ws.path, $inputs + "/results", ["*.out"]);
    io.printf("fetched %s\n", strings.join($got, ", "));
}

if (len(os.ARGS) != 3) {
    io.printf("usage: jennifer run examples/roundtrip.j [user@]host inputs-dir\n");
    exit 2;
}
roundTrip(os.ARGS[1], os.ARGS[2]);
