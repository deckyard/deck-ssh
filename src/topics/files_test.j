# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# ssh - white-box tests for the files topic. Spliced into ssh_test.j via
# include; the helpers are in core_test.j. The fakes act on this machine, so
# a "remote" path is a path under the test's directory.

/**
 * A small tree to send: a file with spaces and a quote in its name, an
 * executable script and a file in a subdirectory.
 *
 * @param dir {string} where to make it
 */
func makeTree(dir as string) {
    fs.mkdirAll($dir + "/sub");
    fs.writeString($dir + "/it's a file.txt", "quoted name\n");
    fs.writeString($dir + "/run.sh", "#!/bin/sh\necho hi\n");
    fs.chmod($dir + "/run.sh", 0o755);
    fs.writeString($dir + "/sub/a.out", "result a\n");
    fs.writeString($dir + "/sub/b.err", "result b\n");
    fs.writeString($dir + "/top.out", "top\n");
}

# --- scp ---------------------------------------------------------------------

func testPutCopiesOneFileWithScp() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.writeString($d + "/job.sh", "#!/bin/sh\n");
    def h as Host init Host{destination: FAKE_DEST, port: 2222};
    put($h, $d + "/job.sh", $d + "/remote-job.sh");
    testing.assertEqual(fs.readString($d + "/remote-job.sh"), "#!/bin/sh\n");
    testing.assertEqual(
        lastCall($d),
        [
            "-o",
            "BatchMode=yes",
            "-o",
            "StrictHostKeyChecking=yes",
            "-P",
            "2222",
            "-q",
            "--",
            $d + "/job.sh",
            "ada@login.example.org:" + $d + "/remote-job.sh"
        ]);
}

func testPutMakesARelativeLocalPathAbsolute() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def name as string init path.base($d) + "-rel:x.txt";
    fs.writeString($name, "rel\n");
    defer fs.remove($name);
    put(fakeHost(), $name, $d + "/copy.txt");
    def call as list of string init lastCall($d);
    testing.assertEqual($call[len($call) - 2], path.join(os.cwd(), $name));
    testing.assertEqual(fs.readString($d + "/copy.txt"), "rel\n");
}

func testPutRefusesWhatScpCouldReadOtherwise() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.writeString($d + "/f", "x");
    for (def remotePath in ["", "a b", "~/x", "*.txt", "-x", "x'y", "$HOME/x", "a;b", "f[1]"]) {
        try {
            put(fakeHost(), $d + "/f", $remotePath);
            missed($remotePath);
        } catch (e) {
            assertSsh($e, "input");
        }
    }
    try {
        put(fakeHost(), $d + "/missing", "x");
        missed("no local file");
    } catch (e) {
        assertSsh($e, "input");
    }
    testing.assertEqual(len(calls($d)), 0);
}

func testScpTargetBracketsAnIpv6Address() {
    testing.assertEqual(scpTarget(Host{destination: "ada@fe80::1"}, "x"), "ada@[fe80::1]:x");
    testing.assertEqual(scpTarget(Host{destination: "::1"}, "/x"), "[::1]:/x");
    testing.assertEqual(scpTarget(Host{destination: "login"}, "x"), "login:x");
}

func testGetWritesTheFileOnlyWhenComplete() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.writeString($d + "/slurm-42.out", "done\n");
    fs.mkdir($d + "/here");
    get(fakeHost(), $d + "/slurm-42.out", $d + "/here/result.out");
    testing.assertEqual(fs.readString($d + "/here/result.out"), "done\n");
    testing.assertEqual(fs.list($d + "/here"), ["result.out"]);
    def call as list of string init lastCall($d);
    testing.assertEqual($call[len($call) - 2], "ada@login.example.org:" + $d + "/slurm-42.out");
    testing.assertTrue(strings.endsWith($call[len($call) - 1], ".part"));
}

func testGetPastTheCapKeepsTheOldFile() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.writeString($d + "/big", strings.replicate("x", 5000));
    fs.writeString($d + "/kept", "old\n");
    try {
        get(Host{destination: FAKE_DEST, maxFetch: 1000}, $d + "/big", $d + "/kept");
        missed("cap");
    } catch (e) {
        testing.assertEqual($e.kind, "limit");
    }
    testing.assertEqual(fs.readString($d + "/kept"), "old\n");
    for (def n in fs.list($d)) {
        testing.assertFalse(strings.endsWith($n, ".part"));
    }
}

func testGetFailureKeepsTheOldFile() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.writeString($d + "/kept", "old\n");
    answer($d, "scp", "exit", "1");
    answer($d, "scp", "err", "scp: /nope: No such file or directory\n");
    try {
        get(fakeHost(), "/nope", $d + "/kept");
        missed("scp failed");
    } catch (e) {
        assertSsh($e, "exit");
        testing.assertEqual($e.exitCode, 1);
        testing.assertTrue(strings.contains($e.message, "No such file or directory"));
    }
    testing.assertEqual(fs.readString($d + "/kept"), "old\n");
    testing.assertEqual(fs.list($d), ["argv.log", "bin", "kept", "scp.err", "scp.exit"]);
    try {
        get(fakeHost(), "x", $d + "/no/such/dir/file");
        missed("no local directory");
    } catch (e) {
        assertSsh($e, "input");
    }
}

func testTransfersHaveTheirOwnDeadline() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.writeString($d + "/f", "x");
    answer($d, "scp", "sleep", "10");
    def started as time.Time init time.now();
    try {
        put(Host{destination: FAKE_DEST, timeoutMs: 60000, transferTimeoutMs: 300}, $d + "/f", "x");
        missed("timeout");
    } catch (e) {
        testing.assertEqual($e.kind, "timeout");
    }
    testing.assertTrue(since($started) < 5000);
}

# --- tar streams -----------------------------------------------------------

func testUploadThenDownloadRoundTripsATree() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    makeTree($d + "/local");
    upload(fakeHost(), $d + "/local", $d + "/remote/ws");
    testing.assertEqual(fs.readString($d + "/remote/ws/it's a file.txt"), "quoted name\n");
    testing.assertEqual(fs.readString($d + "/remote/ws/sub/a.out"), "result a\n");
    testing.assertEqual(fs.stat($d + "/remote/ws/run.sh").mode & 0o777, 0o755);
    def call as list of string init lastCall($d);
    # the remote tar owns what it unpacks (-o), even when run as root
    testing.assertEqual(
        $call[len($call) - 1],
        "'sh' '-c' 'mkdir -p -- \"$1\" && cd -- \"$1\" && exec tar -xof -' 'sh' '" + $d +
            "/remote/ws'");
    def got as list of string init download(fakeHost(), $d + "/remote/ws", $d + "/back", ["."]);
    testing.assertEqual($got, ["it's a file.txt", "run.sh", "sub/a.out", "sub/b.err", "top.out"]);
    testing.assertEqual(fs.readString($d + "/back/sub/b.err"), "result b\n");
    testing.assertEqual(fs.stat($d + "/back/run.sh").mode & 0o777, 0o755);
}

func testDownloadFetchesByPattern() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    makeTree($d + "/remote");
    def got as list of string init download(
        fakeHost(),
        $d + "/remote",
        $d + "/back",
        ["*.out", "nothing-*", "sub/*.err", "it's*"]);
    testing.assertEqual($got, ["it's a file.txt", "sub/b.err", "top.out"]);
    testing.assertFalse(fs.exists($d + "/back/sub/a.out"));
    testing.assertEqual(download(fakeHost(), $d + "/remote", $d + "/none", ["*.missing"]), []);
}

func testDownloadFetchesAFileOfSeveralPatternsOnce() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    makeTree($d + "/remote");
    def all as list of string init download(fakeHost(), $d + "/remote", $d + "/all", ["."]);
    for (def patterns in [["*.out", "top.*", "./top.out"], ["top.out", "*.out", ".//top.out"]]) {
        testing.assertEqual(
            download(fakeHost(), $d + "/remote", $d + "/back", $patterns),
            ["top.out"]);
    }
    for (def patterns in [["sub/*.err", "sub", "sub/"], ["*/", "sub/b.err"]]) {
        testing.assertEqual(
            download(fakeHost(), $d + "/remote", $d + "/back", $patterns),
            download(fakeHost(), $d + "/remote", $d + "/back", ["sub"]));
    }
    testing.assertEqual(
        download(fakeHost(), $d + "/remote", $d + "/back", ["*.out", ".", "sub"]),
        $all);
}

func testRemoteDirectoriesAreNeverLookedUpElsewhere() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    makeTree($d + "/local");
    fs.mkdir($d + "/home");
    fs.mkdirAll($d + "/other/runs");
    fs.writeString($d + "/other/runs/wrong.out", "wrong\n");
    # the fake runs in $HOME as sshd does, with a CDPATH a .bashrc exported
    def ssh as string init fs.readString($d + "/bin/ssh");
    fs.writeString(
        $d + "/bin/ssh",
        strings.replace($ssh, "exec sh -c", "cd \"$FAKE_SSH_DIR/home\"; exec sh -c"));
    os.setEnv("CDPATH", $d + "/other:" + $d + "/home");
    defer os.unsetEnv("CDPATH");
    for (def dir in ["runs", "-", "-x"]) {
        upload(fakeHost(), $d + "/local", $dir);
        testing.assertTrue(fs.isFile($d + "/home/" + $dir + "/top.out"));
        testing.assertEqual(download(fakeHost(), $dir, $d + "/back", ["*.out"]), ["top.out"]);
    }
    testing.assertEqual(fs.list($d + "/other/runs"), ["wrong.out"]);
}

func testACancelledDownloadRemovesWhatItWrote() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def entries as list of archive.Entry init [];
    for (def i in 0..5000) {
        $entries[] = archive.Entry{
            name: "f" + convert.toString($i),
            data: encoding.encode("utf-8", "x")
        };
    }
    def stream as bytes init archive.pack("tar", $entries);
    def back as string init $d + "/back";
    def t as task of list of string init spawn {
        return unpackInto($stream, $back, ["."], MAX_READ, "test");
    };
    while (not fs.exists($back + "/f0")) {
        time.sleep(time.fromMilliseconds(1));
    }
    task.cancel($t);
    try {
        task.wait($t);
        missed("cancelled");
    } catch (e) {
        testing.assertEqual($e.kind, "cancelled");
    }
    testing.assertEqual(fs.list($back), []);
}

func testDownloadRefusesLinks() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    makeTree($d + "/remote");
    fs.symlink("/etc/passwd", $d + "/remote/link");
    try {
        download(fakeHost(), $d + "/remote", $d + "/back", ["."]);
        missed("a link");
    } catch (e) {
        assertSsh($e, "data");
    }
    testing.assertFalse(fs.exists($d + "/back"));
}

# The files a download of `patterns` writes when the remote sends `names`,
# or the reason it refuses them with; a refusal must write nothing.
func sentBack(patterns as list of string, names as list of string) {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def entries as list of archive.Entry init [];
    for (def n in $names) {
        $entries[] = archive.Entry{name: $n, data: encoding.encode("utf-8", "x"), mode: 0o644};
    }
    answer($d, "run", "exit", "0");
    fs.writeBytes($d + "/run.out", archive.pack("tar", $entries));
    try {
        return strings.join(download(fakeHost(), "/x", $d + "/back", $patterns), " ");
    } catch (e) {
        testing.assertFalse(fs.exists($d + "/back"));
        assertSsh($e, "data");
        testing.assertTrue(strings.contains($e.message, "no pattern asked for"));
        return "refused";
    }
}

# The host makes the tar stream: a file it adds is refused with the rest.
func testDownloadRefusesFilesNobodyAskedFor() {
    testing.assertEqual(sentBack(["*.out"], ["a.out", ".bashrc"]), "refused");
    testing.assertEqual(sentBack(["*.out"], ["a.out", "run.sh"]), "refused");
    testing.assertEqual(sentBack(["*.out"], [".out"]), "refused");
    testing.assertEqual(sentBack(["*"], ["a", ".bashrc"]), "refused");
    testing.assertEqual(sentBack(["?bashrc", "*.*"], [".bashrc"]), "refused");
    testing.assertEqual(sentBack(["results"], ["results/a", "results2/a"]), "refused");
    testing.assertEqual(sentBack(["results"], ["./.ssh/authorized_keys"]), "refused");
    testing.assertEqual(sentBack(["runs/*.out"], ["runs/run.sh"]), "refused");
    testing.assertEqual(sentBack(["runs/*.out"], ["runs"]), "refused");
    testing.assertEqual(sentBack(["runs/42/a"], ["runs/43/a"]), "refused");
    testing.assertEqual(sentBack(["log[0-9]"], ["log10"]), "refused");
}

# What a remote shell may match goes through, whatever its locale.
func testDownloadTakesWhatPatternsCover() {
    testing.assertEqual(sentBack(["."], ["a", ".bashrc", "d/e"]), ".bashrc a d/e");
    testing.assertEqual(sentBack(["./runs//42/"], ["./runs/42/a/b"]), "runs/42/a/b");
    testing.assertEqual(sentBack(["*/"], ["one/.hidden", "two/x"]), "one/.hidden two/x");
    testing.assertEqual(sentBack([".[a-z]*"], [".bashrc"]), ".bashrc");
    testing.assertEqual(sentBack(["*.out", "*.err"], ["a.err", "a.out"]), "a.err a.out");
    testing.assertEqual(sentBack(["log[0-9]", "log[^0-9]"], ["log1", "logx"]), "log1 logx");
    testing.assertEqual(sentBack(["x[[:digit:]]?.txt"], ["x12.txt"]), "x12.txt");
    testing.assertEqual(sentBack(["a[1].txt"], ["a[1].txt"]), "a[1].txt");
    testing.assertEqual(sentBack(["??.txt"], ["\u00e9.txt"]), "\u00e9.txt");
    testing.assertEqual(sentBack(["a+b(1).txt"], ["a+b(1).txt"]), "a+b(1).txt");
}

func testDownloadRefusesAStreamThatIsNotTar() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    answer($d, "run", "exit", "0");
    answer($d, "run", "out", "this is not a tar stream");
    try {
        download(fakeHost(), "/x", $d + "/back", ["."]);
        missed("not tar");
    } catch (e) {
        assertSsh($e, "data");
    }
}

func testDownloadStopsPastTheFetchCap() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.mkdir($d + "/remote");
    fs.writeString($d + "/remote/big", strings.replicate("x", 50000));
    try {
        download(
            Host{destination: FAKE_DEST, maxFetch: 20000},
            $d + "/remote",
            $d + "/back",
            ["."]);
        missed("cap");
    } catch (e) {
        testing.assertEqual($e.kind, "limit");
    }
    testing.assertFalse(fs.exists($d + "/back"));
}

func testDownloadRefusesPatternsAndCapsBeforeRunning() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    for (def patterns in [
        [],
        [""],
        ["/etc"],
        ["../x"],
        ["a/../b"],
        [".."],
        ["a\\b"],
        ["x!"],
        [".?"],
        [".?/.?/.?/.?/etc/hostname"],
        [".?/.?/.secret_token"],
        ["sub/.?"],
        [".*"],
        [".[.]"],
        ["[.][.]"],
        [".?*"],
        ["[^a]?"]
    ]) {
        try {
            download(fakeHost(), "/x", $d + "/back", $patterns);
            missed(strings.join($patterns, ","));
        } catch (e) {
            assertSsh($e, "input");
        }
    }
    try {
        download(Host{destination: FAKE_DEST, maxFetch: MAX_READ + 1}, "/x", $d + "/back", ["."]);
        missed("cap too large");
    } catch (e) {
        assertSsh($e, "input");
    }
    try {
        download(fakeHost(), "", $d + "/back", ["."]);
        missed("empty remote dir");
    } catch (e) {
        assertSsh($e, "input");
    }
    testing.assertEqual(len(calls($d)), 0);
}

func testCheckPatternTakesGlobsThatStayInTheDirectory() {
    for (def p in ["*", "*.out", ".", "./sub", "sub/*.err", ".[a-z]*", "a.?", "[ab]*", "it's*"]) {
        checkPattern($p);
    }
    for (def p in [".?", ".*", "sub/.?", "[.]?", "..", "a/../b", "/x", ""]) {
        try {
            checkPattern($p);
            missed($p);
        } catch (e) {
            assertSsh($e, "input");
        }
    }
}

func testDownloadFetchesDotFilesWithAPatternThatCannotMatchDots() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.mkdirAll($d + "/remote/run");
    fs.writeString($d + "/remote/run/.hidden", "h\n");
    fs.writeString($d + "/remote/secret", "s\n");
    def got as list of string init download(
        fakeHost(),
        $d + "/remote/run",
        $d + "/back",
        [".[a-z]*"]);
    testing.assertEqual($got, [".hidden"]);
    testing.assertFalse(fs.exists($d + "/back/secret"));
}

func testPackScriptSkipsNamesOutsideTheDirectory() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.mkdirAll($d + "/ws/run");
    fs.mkdirAll($d + "/ws/sibling");
    fs.mkdirAll($d + "/outside");
    fs.writeString($d + "/ws/run/ok.txt", "ok\n");
    fs.writeString($d + "/ws/sibling/x.txt", "sibling\n");
    fs.writeString($d + "/ws/secret", "secret\n");
    fs.writeString($d + "/outside/key", "key\n");
    fs.symlink($d + "/outside", $d + "/ws/run/link");
    # the remote end on its own, as a shell with `.?` -> `..` (dash) would
    # leave it after globbing: literal `..` names, a link as a parent
    def r as os.BytesResult init os.runBytes([
        "sh",
        "-c",
        PACK_SCRIPT,
        "sh",
        $d + "/ws/run",
        "../secret",
        "../sibling",
        "./../secret",
        "link/key",
        "ok.txt"
    ]);
    testing.assertEqual($r.exitCode, 0);
    def names as list of string init [];
    for (def e in archive.unpack("tar", $r.stdout)) {
        $names[] = $e.name;
    }
    testing.assertEqual($names, ["ok.txt"]);
    # the link itself still travels, and download refuses it
    def only as os.BytesResult init os.runBytes([
        "sh",
        "-c",
        PACK_SCRIPT,
        "sh",
        $d + "/ws/run",
        "link"
    ]);
    testing.assertTrue(len($only.stdout) > 0);
}

func testDownloadThatCannotWriteRemovesWhatItWrote() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.mkdirAll($d + "/remote/sub");
    fs.writeString($d + "/remote/a.txt", "a\n");
    fs.writeString($d + "/remote/sub/b.txt", "b\n");
    # `sub` is a file here, so sub/b.txt cannot be written after a.txt was
    fs.mkdirAll($d + "/back");
    fs.writeString($d + "/back/sub", "in the way\n");
    try {
        download(fakeHost(), $d + "/remote", $d + "/back", ["a.txt", "sub"]);
        missed("a write that cannot succeed");
    } catch (e) {
        assertSsh($e, "local");
    }
    testing.assertFalse(fs.exists($d + "/back/a.txt"));
    testing.assertEqual(fs.readString($d + "/back/sub"), "in the way\n");
}

func testDownloadRefusesSpecialFilesInItsOwnWords() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.mkdirAll($d + "/remote");
    fs.symlink("/etc/passwd", $d + "/remote/link");
    try {
        download(fakeHost(), $d + "/remote", $d + "/back", ["."]);
        missed("a link");
    } catch (e) {
        assertSsh($e, "data");
        testing.assertTrue(strings.contains($e.message, "symbolic link"));
        testing.assertFalse(strings.contains($e.message, "skipSpecial"));
        testing.assertFalse(strings.contains($e.message, "archive."));
    }
}

func testDownloadTakesMaxIntAsTheLargestCap() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    makeTree($d + "/remote");
    def h as Host init Host{destination: FAKE_DEST, maxFetch: math.MAX_INT};
    testing.assertEqual(len(download($h, $d + "/remote", $d + "/back", ["."])), 5);
}

func testGetThatCannotWriteIsLocal() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.writeString($d + "/remote.txt", "r\n");
    fs.mkdir($d + "/ro");
    fs.chmod($d + "/ro", 0o500);
    defer fs.chmod($d + "/ro", 0o700);
    # root writes into a read-only directory anyway
    if (os.run(["id", "-u"]).stdout == "0\n") {
        return;
    }
    try {
        get(fakeHost(), $d + "/remote.txt", $d + "/ro/copy.txt");
        missed("a read-only directory");
    } catch (e) {
        assertSsh($e, "local");
    }
}

func testDownloadFromAMissingDirectoryFails() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    try {
        download(fakeHost(), $d + "/no-such-dir", $d + "/back", ["."]);
        missed("missing");
    } catch (e) {
        assertSsh($e, "exit");
        testing.assertEqual($e.exitCode, 1);
    }
}

func testUploadFailures() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    try {
        upload(fakeHost(), $d + "/missing", "/x");
        missed("no local dir");
    } catch (e) {
        assertSsh($e, "input");
    }
    makeTree($d + "/local");
    try {
        upload(fakeHost(), $d + "/local", "");
        missed("empty remote dir");
    } catch (e) {
        assertSsh($e, "input");
    }
    answer($d, "run", "exit", "2");
    answer($d, "run", "err", "tar: ./x: Cannot open: Permission denied\n");
    try {
        upload(fakeHost(), $d + "/local", "/x");
        missed("remote tar failed");
    } catch (e) {
        assertSsh($e, "exit");
        testing.assertEqual($e.exitCode, 2);
    }
    # what the remote tar got on stdin was the packed tree
    def names as list of string init [];
    for (def e in archive.unpack("tar", fs.readBytes($d + "/run.stdin"))) {
        $names[] = $e.name;
    }
    testing.assertTrue(lists.contains($names, "./sub/a.out"));
}

# --- workspaces --------------------------------------------------------------

func testWorkspaceUnderAPathAndCleanup() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def ws as Workspace init workspace(fakeHost(), $d);
    testing.assertEqual(path.dir($ws.path), $d);
    testing.assertTrue(regex.matches(WORKSPACE_PATH, $ws.path));
    testing.assertTrue(fs.isDir($ws.path));
    testing.assertEqual(fs.stat($ws.path).mode & 0o777, 0o700);
    testing.assertEqual($ws.host.destination, "ada@login.example.org");
    testing.assertEqual(
        lastCall($d)[len(lastCall($d)) - 1],
        commandLine(["sh", "-c", MKTEMP_SCRIPT, "sh", "path", $d]));
    upload($ws.host, $d + "/bin", $ws.path);
    cleanup($ws);
    testing.assertFalse(fs.exists($ws.path));
    testing.assertEqual(
        lastCall($d)[len(lastCall($d)) - 1],
        commandLine(["rm", "-rf", "--", $ws.path]));
    # already gone is fine
    cleanup($ws);
}

func testWorkspaceUnderARemoteVariable() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    os.setEnv("JSSHTESTBASE", $d);
    def ws as Workspace init workspace(fakeHost(), "$JSSHTESTBASE");
    testing.assertEqual(path.dir($ws.path), $d);
    os.unsetEnv("JSSHTESTBASE");
    try {
        workspace(fakeHost(), "$JSSHTESTBASE");
        missed("unset");
    } catch (e) {
        assertSsh($e, "exit");
        testing.assertEqual($e.exitCode, 3);
        testing.assertTrue(strings.contains($e.message, "JSSHTESTBASE is not set"));
    }
}

func testWorkspaceUnderTheRemoteTmpdir() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def saved as string init os.getEnv("TMPDIR");
    os.setEnv("TMPDIR", $d);
    def ws as Workspace init workspace(fakeHost(), "");
    os.setEnv("TMPDIR", $saved);
    testing.assertEqual(path.dir($ws.path), $d);
}

func testWorkspaceRefusesBases() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    for (def base in ["relative/dir", "$", "$1X", "$A-B", '${HOME}', "/x!", "/a\nb", "~"]) {
        try {
            workspace(fakeHost(), $base);
            missed($base);
        } catch (e) {
            assertSsh($e, "input");
        }
    }
    testing.assertEqual(len(calls($d)), 0);
}

func testWorkspaceRefusesWhatMktempShouldNotPrint() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    answer($d, "run", "exit", "0");
    for (def printed in [
        "/etc\n",
        "",
        "relative/jennifer-ssh.abcdefghij\n",
        "/tmp/jennifer-ssh.short\n"
    ]) {
        answer($d, "run", "out", $printed);
        try {
            workspace(fakeHost(), "/tmp");
            missed($printed);
        } catch (e) {
            assertSsh($e, "data");
        }
    }
}

func testCleanupRefusesPathsWorkspaceWouldNotMake() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    for (def p in [
        "/home/ada",
        "/",
        "",
        "/tmp/jennifer-ssh.abc",
        "jennifer-ssh.abcdefghij",
        "/tmp/x/jennifer-ssh.abcdefghij/.."
    ]) {
        try {
            cleanup(Workspace{host: fakeHost(), path: $p});
            missed($p);
        } catch (e) {
            assertSsh($e, "input");
        }
    }
    testing.assertEqual(len(calls($d)), 0);
}
