# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# ssh - white-box tests for the master topic. Spliced into ssh_test.j via
# include; the helpers are in core_test.j.

/**
 * The private socket directories the deck has left in the temporary
 * directory.
 *
 * @return {list of string} their names
 */
func masterDirs() {
    def out as list of string init [];
    for (def name in fs.list(os.tempDir())) {
        if (strings.startsWith($name, MASTER_PREFIX)) {
            $out[] = $name;
        }
    }
    return $out;
}

func testOpenMasterLogsInOnceOnAPrivateSocket() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def m as Master init openMaster(fakeHost(), false);
    defer closeMaster($m);
    testing.assertEqual(fs.stat($m.dir).mode & 0o777, 0o700);
    testing.assertEqual($m.socket, $m.dir + "/s");
    testing.assertTrue(fs.exists($m.socket));
    testing.assertEqual($m.host.control, $m.socket);
    def all as list of list of string init calls($d);
    testing.assertEqual(len($all), 2);
    testing.assertEqual(
        $all[0],
        [
            "-o",
            "BatchMode=yes",
            "-o",
            "StrictHostKeyChecking=yes",
            "-o",
            "ControlMaster=yes",
            "-o",
            "ControlPath=" + $m.socket,
            "-o",
            "ControlPersist=no",
            "-f",
            "-N",
            "-T",
            "--",
            "ada@login.example.org"
        ]);
    # then -O check, through the socket
    testing.assertTrue(lists.contains($all[1], "check"));
    testing.assertTrue(lists.contains($all[1], "ControlPath=" + $m.socket));
    testing.assertTrue(lists.contains($all[1], "ControlMaster=no"));
}

func testOpenMasterWithPromptAllowsTheLoginToAsk() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def m as Master init openMaster(fakeHost(), true);
    defer closeMaster($m);
    def first as list of string init calls($d)[0];
    testing.assertTrue(lists.contains($first, "BatchMode=no"));
    testing.assertFalse(lists.contains($first, "BatchMode=yes"));
}

func testALoginThatAsksStaysInTheTerminalsGroup() {
    if (not fs.exists("/proc/self/stat")) {
        return;
    }
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def own as string init os.run(["sh", "-c", "cut -d ' ' -f 5 /proc/$$/stat"]).stdout;
    # only the terminal's foreground group can read a password from it
    closeMaster(openMaster(fakeHost(), true));
    testing.assertEqual(fs.readString($d + "/master.pgrp"), $own);
    closeMaster(openMaster(fakeHost(), false));
    testing.assertNotEqual(fs.readString($d + "/master.pgrp"), $own);
}

func testAMasterDoesNotOutliveACancelledTask() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def before as list of string init masterDirs();
    # a stop that takes longer than one poll
    answer($d, "exit", "sleep", "0.3");
    def t as task of null init spawn {
        def m as Master init openMaster(fakeHost(), false);
        defer closeMaster($m);
        fs.writeString($d + "/open", $m.socket);
        while (true) { # lint-disable: L105
            time.sleep(time.fromMilliseconds(5));
        }
    };
    while (not fs.exists($d + "/open")) {
        time.sleep(time.fromMilliseconds(5));
    }
    task.cancel($t);
    try {
        task.wait($t);
        missed("cancelled");
    } catch (e) {
        testing.assertEqual($e.kind, "cancelled");
    }
    testing.assertTrue(lists.contains(lastCall($d), "exit"));
    testing.assertEqual(masterDirs(), $before);
}

func testAnOpenCancelledAfterTheLoginStopsTheMaster() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def before as list of string init masterDirs();
    answer($d, "check", "sleep", "20");
    def t as task of Master init spawn {
        return openMaster(fakeHost(), false);
    };
    while (not fs.exists($d + "/check.pid")) {
        time.sleep(time.fromMilliseconds(5));
    }
    task.cancel($t);
    try {
        task.wait($t);
        missed("cancelled");
    } catch (e) {
        testing.assertEqual($e.kind, "cancelled");
    }
    testing.assertTrue(lists.contains(lastCall($d), "exit"));
    testing.assertEqual(masterDirs(), $before);
}

func testCallsThroughTheMasterUseItsSocket() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def m as Master init openMaster(fakeHost(), false);
    defer closeMaster($m);
    testing.assertEqual(output($m.host, ["echo", "via master"]), "via master\n");
    def call as list of string init lastCall($d);
    testing.assertTrue(lists.contains($call, "ControlMaster=no"));
    testing.assertTrue(lists.contains($call, "ControlPath=" + $m.socket));
    testing.assertTrue(checkMaster($m.host));
}

func testCloseMasterStopsItAndRemovesTheDirectory() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def m as Master init openMaster(fakeHost(), false);
    closeMaster($m);
    testing.assertFalse(fs.exists($m.dir));
    def call as list of string init lastCall($d);
    testing.assertEqual($call[len($call) - 4], "-O");
    testing.assertEqual($call[len($call) - 3], "exit");
    # the master is gone: closing again asks nothing and is no error
    def before as int init len(calls($d));
    closeMaster($m);
    testing.assertEqual(len(calls($d)), $before);
    testing.assertFalse(checkMaster($m.host));
}

func testCloseMasterThrowsWhenTheMasterRunsOn() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def m as Master init openMaster(fakeHost(), false);
    answer($d, "exit", "exit", "255");
    answer($d, "exit", "err", "mux_client_request_session: read from master failed\n");
    try {
        closeMaster($m);
        missed("master runs on");
    } catch (e) {
        assertSsh($e, "ssh");
        testing.assertTrue(fs.exists($m.dir));
    }
    fs.remove($d + "/exit.exit");
    closeMaster($m);
    testing.assertFalse(fs.exists($m.dir));
}

func testOpenMasterFailureLeavesNothingBehind() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def before as list of string init masterDirs();
    answer($d, "master", "exit", "255");
    answer(
        $d,
        "master",
        "err",
        "ada@login.example.org: Permission denied (keyboard-interactive).\n");
    try {
        openMaster(fakeHost(), false);
        missed("login failed");
    } catch (e) {
        assertSsh($e, "ssh");
        testing.assertTrue(strings.contains($e.message, "Permission denied"));
    }
    testing.assertEqual(masterDirs(), $before);
}

func testOpenMasterThatDoesNotAnswerIsStopped() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def before as list of string init masterDirs();
    answer($d, "check", "exit", "255");
    try {
        openMaster(fakeHost(), false);
        missed("no answer");
    } catch (e) {
        assertSsh($e, "ssh");
    }
    testing.assertEqual(masterDirs(), $before);
    testing.assertEqual(lastCall($d)[len(lastCall($d)) - 3], "exit");
}

func testOpenMasterRefusesAHostWithASocket() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    try {
        openMaster(Host{destination: FAKE_DEST, control: $d + "/s"}, false);
        missed("socket given");
    } catch (e) {
        assertSsh($e, "input");
    }
}

func testOpenMasterRefusesASocketPathTooLong() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def long as string init $d + "/" + strings.replicate("t", 80);
    fs.mkdir($long);
    def saved as string init os.getEnv("TMPDIR");
    os.setEnv("TMPDIR", $long);
    try {
        openMaster(fakeHost(), false);
        os.setEnv("TMPDIR", $saved);
        missed("long path");
    } catch (e) {
        os.setEnv("TMPDIR", $saved);
        assertSsh($e, "input");
    }
    testing.assertEqual(fs.list($long), []);
    testing.assertEqual(len(calls($d)), 0);
}

func testCheckMasterNeedsASocket() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    try {
        checkMaster(fakeHost());
        missed("no socket");
    } catch (e) {
        assertSsh($e, "input");
    }
    # a socket path with nothing there: false, without asking ssh
    testing.assertFalse(checkMaster(Host{destination: FAKE_DEST, control: $d + "/gone"}));
    testing.assertEqual(len(calls($d)), 0);
}

func testAUserOpenedSocketIsUsedAndOnlyStopped() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def socket as string init $d + "/user-master";
    fs.writeString($socket, "");
    def h as Host init Host{destination: FAKE_DEST, control: $socket};
    testing.assertEqual(output($h, ["echo", "ok"]), "ok\n");
    testing.assertTrue(lists.contains(lastCall($d), "ControlPath=" + $socket));
    testing.assertTrue(checkMaster($h));
    closeMaster(Master{host: $h, socket: $socket, dir: ""});
    testing.assertFalse(fs.exists($socket));
    testing.assertTrue(fs.isDir($d));
}

func testCloseMasterRefusesAMasterTheDeckDidNotMake() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def socket as string init $d + "/s";
    fs.writeString($socket, "");
    def h as Host init Host{destination: FAKE_DEST, control: $socket};
    for (def m in [
        Master{host: $h, socket: $socket, dir: $d},
        Master{host: $h, socket: $d + "/other", dir: ""},
        Master{host: fakeHost(), socket: $socket, dir: ""}
    ]) {
        try {
            closeMaster($m);
            missed($m.dir);
        } catch (e) {
            assertSsh($e, "input");
        }
    }
    testing.assertTrue(fs.exists($socket));
}
