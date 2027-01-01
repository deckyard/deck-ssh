# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# ssh - white-box tests for the core topic, and the helpers every topic's
# tests share. Spliced into ssh_test.j via include.

include "fixtures/fake_test.j";

# exits 0 while the pid runs and is not a zombie (Linux /proc, else kill -0)
def const PID_RUNNING as string init 'if [ -r "/proc/$1/stat" ]; then ' +
    'grep -qv ") Z " "/proc/$1/stat"; else kill -0 "$1" 2>/dev/null; fi';

# prints each argument on a line of its own, with no backslash or `!` in it
def const PRINT_WORDS as string init 'for a in "$@"; do printf "%s" "$a"; echo; done';

/**
 * Mark a call that should have thrown. The error reaches the test's own
 * `catch`, whose assertions on kind and reason then fail.
 *
 * @param what {string} what got through
 * @throws {Error} always, with `kind` `"missed"`
 */
func missed(what as string) {
    throw Error{kind: "missed", message: $what};
}

/**
 * A fresh directory for the fakes, made the one they use: the fake `ssh`
 * and `scp` in its `bin/`, which goes first on PATH.
 *
 * @return {string} the directory; remove it with `fs.removeAll`
 */
func fakeDir() {
    if (not os.hasEnv("FAKE_SSH_PATH0")) {
        os.setEnv("FAKE_SSH_PATH0", os.getEnv("PATH"));
    }
    def d as string init fs.realpath(fs.makeTempDir("", "ssh-test-"));
    os.setEnv("FAKE_SSH_DIR", $d);
    fs.mkdir($d + "/bin");
    fs.writeString($d + "/bin/ssh", FAKE_SSH);
    fs.chmod($d + "/bin/ssh", 0o755);
    fs.writeString($d + "/bin/scp", FAKE_SCP);
    fs.chmod($d + "/bin/scp", 0o755);
    os.setEnv("PATH", $d + "/bin:" + os.getEnv("FAKE_SSH_PATH0"));
    return $d;
}

# the destination the tests talk to
def const FAKE_DEST as string init "ada@login.example.org";

/**
 * The host the tests talk to.
 *
 * @return {Host} `ada@login.example.org` with the defaults
 */
func fakeHost() {
    return Host{destination: FAKE_DEST};
}

/**
 * Give a fake a canned answer.
 *
 * @param d {string} the fakes' directory
 * @param key {string} `run`, `master`, `check`, `exit` or `scp`
 * @param ext {string} `exit`, `out`, `err`, `sleep` or `ignoreterm`
 * @param content {string} the content
 */
func answer(d as string, key as string, ext as string, content as string) {
    fs.writeString($d + "/" + $key + "." + $ext, $content);
}

/**
 * Every argument list the fakes received, in order.
 *
 * @param d {string} the fakes' directory
 * @return {list of list of string} each call's arguments
 */
func calls(d as string) {
    def out as list of list of string init [];
    if (not fs.exists($d + "/argv.log")) {
        return $out;
    }
    def current as list of string init [];
    def lines as list of string init strings.split(fs.readString($d + "/argv.log"), "\n");
    for (def i in 0..len($lines) - 1) {
        if ($lines[$i] == "----") {
            $out[] = $current;
            $current = [];
        } else {
            $current[] = $lines[$i];
        }
    }
    return $out;
}

/**
 * The last argument list the fakes received.
 *
 * @param d {string} the fakes' directory
 * @return {list of string} its arguments
 */
func lastCall(d as string) {
    def all as list of list of string init calls($d);
    testing.assertTrue(len($all) > 0);
    return $all[len($all) - 1];
}

/**
 * Milliseconds since a start time.
 *
 * @param start {time.Time} the start
 * @return {int} the milliseconds
 */
func since(start as time.Time) {
    return time.milliseconds(time.sub(time.now(), $start));
}

/**
 * Whether the process whose pid a fake wrote is still running. A killed
 * child of a killed fake may stay a zombie for a moment until it is
 * reaped, so this asks for up to a second.
 *
 * @param pidFile {string} the file holding the pid
 * @return {bool} whether it still runs after a second
 */
func alive(pidFile as string) {
    def pid as string init strings.trim(fs.readString($pidFile));
    for (def i in 0..20) {
        def r as os.Result init os.run(["sh", "-c", PID_RUNNING, "sh", $pid]);
        if ($r.exitCode != 0) {
            return false;
        }
        time.sleep(time.fromMilliseconds(50));
    }
    return true;
}

/**
 * The lines of a text, without the empty piece after a final newline.
 *
 * @param s {string} the text
 * @return {list of string} its lines
 */
func linesOf(s as string) {
    def parts as list of string init strings.split($s, "\n");
    if (len($parts) > 0 and $parts[len($parts) - 1] == "") {
        return $parts[..len($parts) - 1];
    }
    return $parts;
}

/**
 * Assert that a call threw an ssh error with a reason.
 *
 * @param e {SshError} the caught error
 * @param reason {string} the reason expected
 */
func assertSsh(e as SshError, reason as string) {
    testing.assertEqual($e.kind, "ssh");
    testing.assertEqual($e.reason, $reason);
    testing.assertTrue(strings.startsWith($e.message, "ssh: "));
}

# --- the host --------------------------------------------------------------

func testHostAcceptsNamesAliasesAndAddresses() {
    for (def d in [
        "login",
        "ada@login.example.org",
        "my_alias",
        "10.0.0.1",
        "::1",
        "ada@fe80::1",
        "a.b-c@x-1.example"
    ]) {
        checkHost(Host{destination: $d});
    }
}

func testHostRefusesDestinationsThatAreNotOneHost() {
    for (def d in [
        "",
        "-oProxyCommand=touch /tmp/x",
        "-p",
        "a b",
        "ada@login;id",
        "ssh://ada@login",
        "login/x",
        "@login",
        "ada@",
        "ada@login:22",
        "[::1]",
        "ada@lo\ngin",
        "$(id)",
        "-ada@login"
    ]) {
        try {
            checkHost(Host{destination: $d});
            missed($d);
        } catch (e) {
            assertSsh($e, "input");
        }
    }
}

func testHostFieldsHaveDefaults() {
    def made as Host;
    def h as Host init fakeHost();
    testing.assertEqual($made.hostKeys, "yes");
    testing.assertEqual($h.port, 0);
    testing.assertEqual($h.identity, "");
    testing.assertEqual($h.jump, "");
    testing.assertEqual($h.config, "");
    testing.assertEqual($h.timeoutMs, 0);
    testing.assertEqual($h.transferTimeoutMs, 0);
    testing.assertEqual($h.maxOutput, 0);
    testing.assertEqual($h.maxFetch, 0);
    def all as Host init Host{
        destination: FAKE_DEST,
        port: 2222,
        identity: "/home/ada/.ssh/id_ed25519",
        jump: "ada@bastion:2200,gw",
        options: {"ConnectTimeout": "5"},
        control: "/run/user/1000/ssh-login",
        hostKeys: "accept-new",
        config: "/dev/null",
        timeoutMs: math.MAX_INT,
        transferTimeoutMs: 2000,
        maxOutput: math.MAX_INT,
        maxFetch: math.MAX_INT
    };
    checkHost($all);
    def partial as Host init Host{destination: FAKE_DEST, port: 2222};
    def copy as Host init fakeHost();
    $copy.port = 2222;
    testing.assertEqual($partial, $copy);
}

func testJumpTakesAListOfHosts() {
    for (def j in [
        "",
        "gw",
        "my_alias",
        "ada@gw.example.org",
        "ada@gw.example.org:2222",
        "10.0.0.1:1",
        "[::1]",
        "[fe80::1]:65535",
        "ada@[2001:db8::1]:22",
        "a@one:22,two,[::1]:2200,b.c@three.example"
    ]) {
        def h as Host init Host{destination: FAKE_DEST, jump: $j};
        checkHost($h);
        if ($j != "") {
            def argv as list of string init commandFor($h, ["true"]);
            testing.assertEqual($argv[lists.indexOf($argv, "-J") + 1], $j);
        }
    }
}

# Older OpenSSH writes a jump host unquoted into a line for /bin/sh, so no
# character of the shell passes, alone or behind a good hop.
func testJumpRefusesWhatAShellReads() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def bad as list of string init [
        'a`touch${IFS}x`@host',
        "$(id)host",
        '${HOME}',
        "$HOME",
        "host;id",
        "host|id",
        "host&id",
        "host&&id",
        "host>x",
        "host<x",
        "(id)",
        "host#x",
        "~ada",
        "h*",
        "h?",
        '{a,b}',
        "host\\x",
        "!!",
        "a=b",
        "%h",
        "[::1%$(id)]",
        "[$(id)]",
        "[::1]x",
        "[::1",
        "[host]:22",
        "::1",
        "ada@fe80::1",
        "host:22;id",
        "host:$(id)",
        "host:",
        "host:0",
        "host:65536",
        "host:123456",
        "host:-1",
        ":22",
        "@host",
        "ada@",
        "a@b@c",
        "host/x",
        "ssh://ada@host",
        "-W",
        "a b",
        "a\tb",
        "a\nb",
        "a'b",
        "a\"b",
        "\u00e4"
    ];
    for (def b in $bad) {
        for (def j in [$b, "gw," + $b, $b + ",gw"]) {
            try {
                run(Host{destination: FAKE_DEST, jump: $j}, ["true"]);
                missed($j);
            } catch (e) {
                assertSsh($e, "input");
            }
        }
    }
    for (def j in [",", "gw,", ",gw", "gw,,gw"]) {
        try {
            run(Host{destination: FAKE_DEST, jump: $j}, ["true"]);
            missed($j);
        } catch (e) {
            assertSsh($e, "input");
        }
    }
    # ssh never ran
    testing.assertEqual(fs.exists($d + "/argv.log"), false);
}

# how many bad hosts badHost knows
def const BAD_HOST_COUNT as int init 46;

/**
 * One of the hosts `checkHost` must refuse.
 *
 * @param i {int} which, 0 to BAD_HOST_COUNT - 1
 * @return {Host} the host
 */
func badHost(i as int) {
    def h as Host init fakeHost();
    def options as list of string init [
        "BatchMode",
        "stricthostkeychecking",
        "CONTROLPATH",
        "RequestTTY",
        "RemoteCommand",
        "Bad-Key",
        "",
        "ProxyCommand",
        "proxycommand",
        "LocalCommand",
        "PermitLocalCommand",
        "IdentityFile",
        "identityFILE",
        "IdentityFile2",
        "ProxyJump",
        "PROXYJUMP",
        "Port",
        "port",
        "UserKnownHostsFile",
        "userknownhostsfile",
        "GlobalKnownHostsFile",
        "HostKeyAlias",
        "hostkeyalias",
        "KnownHostsCommand",
        "VerifyHostKeyDNS",
        "Match",
        "Host",
        "Include"
    ];
    if ($i < len($options)) {
        $h.options = {$options[$i]: "x"};
        return $h;
    }
    match ($i - len($options)) {
        when 0 { $h.port = 65536; }
        when 1 { $h.port = -1; }
        when 2 { $h.identity = '/home/${USER}/key'; }
        when 3 { $h.identity = "/k\n"; }
        when 4 { $h.jump = "-oProxyCommand=x"; }
        when 5 { $h.jump = "a b"; }
        when 6 { $h.jump = "a'b"; }
        when 7 { $h.options = {"ConnectTimeout": ""}; }
        when 8 { $h.options = {"ConnectTimeout": "5\nProxyCommand x"}; }
        when 9 { $h.control = "/tmp/a b"; }
        when 10 { $h.control = "/tmp/\"s"; }
        when 11 { $h.control = '/tmp/${HOME}'; }
        when 12 { $h.hostKeys = "no"; }
        when 13 { $h.hostKeys = "ask"; }
        when 14 { $h.hostKeys = ""; }
        when 15 { $h.config = "/x\ty"; }
        when 16 { $h.timeoutMs = -1; }
        when 17 { $h.transferTimeoutMs = -1; }
        else { $h.maxFetch = -1; }
    }
    return $h;
}

func testCheckHostRefusesWhatItCannotPassOn() {
    for (def i in 0..BAD_HOST_COUNT) {
        try {
            checkHost(badHost($i));
            missed("bad host " + convert.toString($i));
        } catch (e) {
            assertSsh($e, "input");
        }
    }
    for (def most in [MAX_READ + 1, -5]) {
        def h as Host init fakeHost();
        $h.maxOutput = $most;
        try {
            checkHost($h);
            missed("output cap " + convert.toString($most));
        } catch (e) {
            assertSsh($e, "input");
        }
    }
}

func testOptionsThatRunCommandsOrTrustKeysAreRefusedBeforeSsh() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    for (def key in [
        "ProxyCommand",
        "LocalCommand",
        "KnownHostsCommand",
        "XAuthLocation",
        "xauthlocation",
        "PKCS11Provider",
        "pkcs11PROVIDER",
        "SmartcardDevice",
        "SecurityKeyProvider",
        "UserKnownHostsFile",
        "NoHostAuthenticationForLocalhost"
    ]) {
        def h as Host init fakeHost();
        $h.options = {$key: "/dev/null"};
        try {
            run($h, ["true"]);
            missed($key);
        } catch (e) {
            assertSsh($e, "input");
            testing.assertTrue(strings.contains($e.message, $key));
        }
    }
    testing.assertEqual(len(calls($d)), 0);
}

# --- quoting ---------------------------------------------------------------

func testQuoteWrapsEveryWordInSingleQuotes() {
    testing.assertEqual(quote("plain"), "'plain'");
    testing.assertEqual(quote(""), "''");
    testing.assertEqual(quote("it's"), "'it'\\''s'");
    testing.assertEqual(quote("$HOME *"), "'$HOME *'");
}

func testQuoteRefusesWhatShellsReadInsideSingleQuotes() {
    for (def w in ["a\\b", "\\", "hi!", "!", "a\nb", "a\rb", "a\tb", "a\0b", "\u0085", "\u007f"]) {
        try {
            quote($w);
            missed($w);
        } catch (e) {
            assertSsh($e, "input");
        }
    }
}

func testCommandLineJoinsQuotedWords() {
    testing.assertEqual(commandLine(["echo", "a b", "$HOME"]), "'echo' 'a b' '$HOME'");
    testing.assertEqual(commandLine(["true"]), "'true'");
}

func testCommandLineRefusesAnEmptyOrOverlongCommand() {
    def tries as list of list of string init [
        [],
        [""],
        ["echo", strings.replicate("x", MAX_COMMAND)],
        ["echo", "fine", "bad!"]
    ];
    for (def argv in $tries) {
        try {
            commandLine($argv);
            missed(strings.join($argv, " "));
        } catch (e) {
            assertSsh($e, "input");
        }
    }
    # at the limit is fine: 9 bytes of 'echo' and quotes and a space
    testing.assertEqual(
        encoding.lenBytes(commandLine(["echo", strings.replicate("x", MAX_COMMAND - 9)])),
        MAX_COMMAND);
}

func testQuotingRoundTripsThroughEveryShellOnPath() {
    # the line a remote login shell gets from sshd: `$SHELL -c LINE`
    def line as string init commandLine(lists.concat(
        ["sh", "-c", PRINT_WORDS, "sh"],
        AWKWARD_WORDS));
    def tried as int init 0;
    for (def shell in ["sh", "dash", "bash", "zsh", "ksh", "mksh", "yash", "posh"]) {
        def found as bool init false;
        try {
            program($shell);
            $found = true;
        } catch (e) {
            $found = false;
        }
        if (not $found) {
            continue;
        }
        def r as os.Result init os.run([$shell, "-c", $line]);
        testing.assertEqual($r.exitCode, 0);
        testing.assertEqual(linesOf($r.stdout), AWKWARD_WORDS);
        $tried = $tried + 1;
    }
    testing.assertTrue($tried >= 1);
}

func testEachAwkwardWordIsOneWordToSh() {
    for (def w in AWKWARD_WORDS) {
        def r as os.Result init os.run([
            "sh",
            "-c",
            "set -- " + quote($w) + "; printf \"%s:%s\" \"$#\" \"$1\""
        ]);
        testing.assertEqual($r.stdout, "1:" + $w);
    }
}

# --- the ssh command line --------------------------------------------------

func testCommandForStartsWithTheDeckOptions() {
    testing.assertEqual(
        commandFor(fakeHost(), ["squeue", "--me"]),
        [
            "ssh",
            "-o",
            "BatchMode=yes",
            "-o",
            "StrictHostKeyChecking=yes",
            "-T",
            "--",
            "ada@login.example.org",
            "'squeue' '--me'"
        ]);
}

func testCommandForCarriesEveryHostField() {
    def h as Host init Host{
        destination: FAKE_DEST,
        config: "/etc/ssh/test_config",
        port: 2222,
        identity: "/k/id%1",
        jump: "bastion",
        control: "/run/s%h",
        hostKeys: "accept-new",
        options: {"ConnectTimeout": "5", "ServerAliveInterval": "30"}
    };
    testing.assertEqual(
        commandFor($h, ["true"]),
        [
            "ssh",
            "-F",
            "/etc/ssh/test_config",
            "-o",
            "BatchMode=yes",
            "-o",
            "StrictHostKeyChecking=accept-new",
            "-p",
            "2222",
            "-i",
            "/k/id%%1",
            "-J",
            "bastion",
            "-o",
            "ControlMaster=no",
            "-o",
            "ControlPath=/run/s%%h",
            "-o",
            "ConnectTimeout=5",
            "-o",
            "ServerAliveInterval=30",
            "-T",
            "--",
            "ada@login.example.org",
            "'true'"
        ]);
}

func testCommandForChecksAHandBuiltHost() {
    def h as Host init fakeHost();
    def tries as list of Host init [];
    def a as Host init $h;
    $a.destination = "-oProxyCommand=id";
    $tries[] = $a;
    def b as Host init $h;
    $b.options = {"StrictHostKeyChecking": "no"};
    $tries[] = $b;
    def c as Host init $h;
    $c.hostKeys = "no";
    $tries[] = $c;
    def e2 as Host init $h;
    $e2.maxOutput = -1;
    $tries[] = $e2;
    def f as Host init $h;
    $f.hostKeys = "";
    $tries[] = $f;
    for (def t in $tries) {
        try {
            commandFor($t, ["true"]);
            missed($t.destination);
        } catch (e) {
            assertSsh($e, "input");
        }
    }
}

# --- running ---------------------------------------------------------------

func testRunReturnsTheRemoteExitAndStreams() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def r as os.Result init run(fakeHost(), ["sh", "-c", "echo out; echo err >&2; exit 3"]);
    testing.assertEqual($r.exitCode, 3);
    testing.assertEqual($r.stdout, "out\n");
    testing.assertEqual($r.stderr, "err\n");
    def call as list of string init lastCall($d);
    testing.assertEqual($call[len($call) - 2], "ada@login.example.org");
    testing.assertEqual($call[len($call) - 1], "'sh' '-c' 'echo out; echo err >&2; exit 3'");
}

func testRunCarriesAwkwardWordsThroughSsh() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def r as os.Result init run(
        fakeHost(),
        lists.concat(["sh", "-c", PRINT_WORDS, "sh"], AWKWARD_WORDS));
    testing.assertEqual($r.exitCode, 0);
    testing.assertEqual(linesOf($r.stdout), AWKWARD_WORDS);
}

func testRunThrowsOnExit255() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    answer($d, "run", "exit", "255");
    answer($d, "run", "err", "ada@login.example.org: Permission denied (publickey).\n");
    try {
        run(fakeHost(), ["hostname"]);
        missed("exit 255");
    } catch (e) {
        assertSsh($e, "ssh");
        testing.assertEqual($e.exitCode, 255);
        testing.assertTrue(strings.contains($e.message, "Permission denied (publickey)."));
        testing.assertEqual($e.stderr, "ada@login.example.org: Permission denied (publickey).\n");
    }
}

func testRunReturnsOtherExitCodes() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    answer($d, "run", "exit", "254");
    testing.assertEqual(run(fakeHost(), ["false"]).exitCode, 254);
}

func testOutputReturnsStdoutOrThrowsOnFailure() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    testing.assertEqual(output(fakeHost(), ["echo", "42"]), "42\n");
    try {
        output(
            fakeHost(),
            [
                "sh",
                "-c",
                "echo first >&2; echo sbatch: error: Batch job " +
                    "submission failed >&2; exit 2"
            ]);
        missed("exit 2");
    } catch (e) {
        assertSsh($e, "exit");
        testing.assertEqual($e.exitCode, 2);
        testing.assertTrue(strings.contains(
            $e.message,
            "exit 2: sbatch: error: Batch job submission failed"));
        testing.assertTrue(strings.startsWith($e.stderr, "first\n"));
    }
}

func testRunInputFeedsStdin() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def r as os.Result init runInput(fakeHost(), ["cat"], "line one\nline 'two'\n");
    testing.assertEqual($r.stdout, "line one\nline 'two'\n");
    # what ssh itself was handed on stdin
    answer($d, "run", "exit", "0");
    runInput(fakeHost(), ["cat"], "secret\n");
    testing.assertEqual(fs.readString($d + "/run.stdin"), "secret\n");
    # without input, stdin is empty
    run(fakeHost(), ["cat"]);
    testing.assertEqual(fs.readString($d + "/run.stdin"), "");
}

func testRunBytesCarriesBinaryBothWays() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def b as bytes;
    for (def i in [0, 255, 10, 128, 39, 0]) {
        $b[] = $i;
    }
    def r as os.BytesResult init runBytes(fakeHost(), ["cat"], $b);
    testing.assertEqual($r.exitCode, 0);
    testing.assertEqual($r.stdout, $b);
    testing.assertFalse($r.truncated);
}

func testRunRefusesOutputThatIsNotUtf8() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def b as bytes;
    $b[] = 255;
    answer($d, "run", "exit", "0");
    fs.writeBytes($d + "/run.out", $b);
    try {
        run(fakeHost(), ["cat"]);
        missed("not UTF-8");
    } catch (e) {
        assertSsh($e, "data");
    }
}

func testRunStopsAtTheDeadline() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    answer($d, "run", "exit", "0");
    answer($d, "run", "sleep", "10");
    def started as time.Time init time.now();
    try {
        run(Host{destination: FAKE_DEST, timeoutMs: 300}, ["true"]);
        missed("timeout");
    } catch (e) {
        testing.assertEqual($e.kind, "timeout");
        testing.assertTrue(strings.contains($e.message, "no answer after 300 ms"));
    }
    testing.assertTrue(since($started) < 5000);
    testing.assertFalse(alive($d + "/run.sleeppid"));
}

func testRunKillsWhatIgnoresSigterm() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    answer($d, "run", "exit", "0");
    answer($d, "run", "sleep", "30");
    answer($d, "run", "ignoreterm", "");
    def started as time.Time init time.now();
    try {
        run(Host{destination: FAKE_DEST, timeoutMs: 200}, ["true"]);
        missed("timeout");
    } catch (e) {
        testing.assertEqual($e.kind, "timeout");
    }
    def took as int init since($started);
    testing.assertTrue($took >= STOP_GRACE_MS);
    testing.assertTrue($took < 15000);
    # the fake and its sleep, the whole group, are gone
    testing.assertFalse(alive($d + "/run.pid"));
    testing.assertFalse(alive($d + "/run.sleeppid"));
}

func testRunStopsOutputPastTheCap() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def h as Host init Host{destination: FAKE_DEST, maxOutput: 1000};
    testing.assertEqual(len(run($h, ["head", "-c", "1000", "/dev/zero"]).stdout), 1000);
    for (def argv in [
        ["head", "-c", "1001", "/dev/zero"],
        ["sh", "-c", "head -c 5000 /dev/zero >&2"],
        ["cat", "/dev/zero"]
    ]) {
        try {
            run($h, $argv);
            missed(strings.join($argv, " "));
        } catch (e) {
            testing.assertEqual($e.kind, "limit");
            testing.assertTrue(strings.contains($e.message, "1000-byte cap"));
        }
    }
}

func testCancellingTheTaskStopsSsh() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    def h as Host init fakeHost();
    def started as time.Time init time.now();
    def t as task of os.Result init spawn {
        return run($h, ["sleep", "30"]);
    };
    time.sleep(time.fromMilliseconds(300));
    task.cancel($t);
    try {
        task.wait($t);
        missed("cancelled");
    } catch (e) {
        testing.assertEqual($e.kind, "cancelled");
    }
    testing.assertTrue(since($started) < 10000);
    testing.assertFalse(alive($d + "/run.pid"));
}

func testRunWithoutSshOnPathCannotStart() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.mkdir($d + "/empty");
    os.setEnv("PATH", $d + "/empty");
    try {
        run(fakeHost(), ["true"]);
        missed("no ssh");
    } catch (e) {
        os.setEnv("PATH", $d + "/bin:" + os.getEnv("FAKE_SSH_PATH0"));
        assertSsh($e, "start");
        testing.assertTrue(strings.contains($e.message, "ssh"));
    }
    os.setEnv("PATH", $d + "/bin:" + os.getEnv("FAKE_SSH_PATH0"));
}

func testAPathDirectoryThatCannotBeSearchedIsPassedOver() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    fs.mkdir($d + "/locked");
    fs.chmod($d + "/locked", 0);
    defer fs.chmod($d + "/locked", 0o700);
    os.setEnv("PATH", $d + "/locked:" + os.getEnv("PATH"));
    defer os.setEnv("PATH", os.getEnv("FAKE_SSH_PATH0"));
    testing.assertEqual(output(fakeHost(), ["echo", "found"]), "found\n");
}

func testRunRefusesAMissingControlSocket() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    try {
        run(Host{destination: FAKE_DEST, control: $d + "/no-such-socket"}, ["true"]);
        missed("no socket");
    } catch (e) {
        assertSsh($e, "input");
    }
    testing.assertEqual(len(calls($d)), 0);
}

func testRunRefusesBadArgumentsBeforeStarting() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    for (def argv in [[], [""], ["echo", "hi!"], ["printf", "a\\n"], ["echo", "a\nb"]]) {
        try {
            run(fakeHost(), $argv);
            missed(strings.join($argv, " "));
        } catch (e) {
            assertSsh($e, "input");
        }
    }
    testing.assertEqual(len(calls($d)), 0);
}

func testScratchDirectoriesArePrivate() {
    def s as string init scratch("jennifer-ssh-");
    defer fs.removeAll($s);
    testing.assertEqual(fs.stat($s).mode & 0o777, 0o700);
}

func testFailedUsesTheLastLineOfErrorOutput() {
    def r as os.BytesResult init os.BytesResult{
        exitCode: 255,
        stdout: encoding.encode("utf-8", ""),
        stderr: encoding.encode("utf-8", "Warning: something\nHost key verification failed.\n\n")
    };
    try {
        failed("login: hostname", $r, true);
    } catch (e) {
        assertSsh($e, "ssh");
        testing.assertEqual(
            $e.message,
            "ssh: login: hostname: ssh failed (exit 255): Host key verification failed.");
    }
    try {
        failed("pack x", $r, false);
    } catch (e) {
        assertSsh($e, "exit");
        testing.assertEqual($e.exitCode, 255);
    }
}

# --- checkHost and runLocal -------------------------------------------------------

func testCheckHostAcceptsAHostAndRunsNothing() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    checkHost(Host{destination: FAKE_DEST, port: 2222, jump: "gw.example.org"});
    testing.assertEqual(len(calls($d)), 0);
}

func testCheckHostRefusesAFieldSetByHand() {
    def bad as list of Host init [];
    def h as Host init fakeHost();
    $h.destination = "-oProxyCommand=id";
    $bad[] = $h;
    $h = fakeHost();
    $h.port = 70000;
    $bad[] = $h;
    $h = fakeHost();
    $h.hostKeys = "no";
    $bad[] = $h;
    $h = fakeHost();
    $h.options = {"BatchMode": "no"};
    $bad[] = $h;
    $h = fakeHost();
    $h.timeoutMs = -1;
    $bad[] = $h;
    $h = fakeHost();
    $h.maxOutput = MAX_READ + 1;
    $bad[] = $h;
    for (def b in $bad) {
        try {
            checkHost($b);
            missed("checkHost took a bad host");
        } catch (e) {
            assertSsh($e, "input");
        }
    }
}

func testRunLocalReturnsTheExitCodeUnchecked() {
    for (def code in [0, 3, 255]) {
        def r as os.BytesResult init runLocal([
            "sh",
            "-c",
            "printf out; printf err >&2; exit " + convert.toString($code)
        ]);
        testing.assertEqual($r.exitCode, $code);
        testing.assertEqual(encoding.decode("utf-8", $r.stdout), "out");
        testing.assertEqual(encoding.decode("utf-8", $r.stderr), "err");
        testing.assertFalse($r.truncated);
    }
}

func testRunLocalPassesWordsAndInputUnchanged() {
    def r as os.BytesResult init runLocal(
        [
            "sh",
            "-c",
            'printf "%s|" "$@"; cat',
            "sh",
            "a b",
            "$HOME",
            "it's",
            ""
        ],
        LocalOptions{input: encoding.encode("utf-8", "in\n")});
    testing.assertEqual(encoding.decode("utf-8", $r.stdout), "a b|$HOME|it's||in\n");
    def empty as os.BytesResult init runLocal(["cat"]);
    testing.assertEqual(len($empty.stdout), 0);
    # more input than a pipe buffer holds, while the output is written
    def big as string init strings.replicate("0123456789abcdef", 65536);
    def echoed as os.BytesResult init runLocal(
        ["cat"],
        LocalOptions{input: encoding.encode("utf-8", $big)});
    testing.assertEqual(len($echoed.stdout), 1048576);
}

func testRunLocalStopsAtTheDeadline() {
    def start as time.Time init time.now();
    try {
        runLocal(["sleep", "5"], LocalOptions{timeoutMs: 200});
        missed("sleep 5 finished within 200 ms");
    } catch (e) {
        testing.assertEqual($e.kind, "timeout");
    }
    testing.assertTrue(since($start) < 4000);
}

func testRunLocalStopsAtTheCap() {
    try {
        runLocal(["sh", "-c", "head -c 100000 /dev/zero; sleep 5"], LocalOptions{maxOutput: 1000});
        missed("100000 bytes passed a 1000-byte cap");
    } catch (e) {
        testing.assertEqual($e.kind, "limit");
    }
    # math.MAX_INT is MAX_READ, the most the deck holds
    def r as os.BytesResult init runLocal(
        ["head", "-c", "100000", "/dev/zero"],
        LocalOptions{maxOutput: math.MAX_INT});
    testing.assertEqual(len($r.stdout), 100000);
}

func testRunLocalKillsAGroupMemberThatOutlivesItsLeader() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    # the leader ends at SIGTERM; its child ignores SIGTERM and must still go
    fs.writeString(
        $d + "/child.sh",
        "trap '' TERM\necho $$ > " + $d + "/child.pid\nexec sleep 30\n");
    try {
        runLocal(
            ["sh", "-c", 'sh "$1" & sleep 30', "sh", $d + "/child.sh"],
            LocalOptions{timeoutMs: 500});
        missed("the leader finished within 500 ms");
    } catch (e) {
        testing.assertEqual($e.kind, "timeout");
    }
    testing.assertTrue(fs.exists($d + "/child.pid"));
    testing.assertFalse(alive($d + "/child.pid"));
}

func testCancellingKillsWhatIgnoresSigterm() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    answer($d, "run", "exit", "0");
    answer($d, "run", "sleep", "30");
    answer($d, "run", "ignoreterm", "");
    def h as Host init fakeHost();
    def t as task of os.Result init spawn {
        return run($h, ["true"]);
    };
    time.sleep(time.fromMilliseconds(300));
    task.cancel($t);
    try {
        task.wait($t);
        missed("cancelled");
    } catch (e) {
        testing.assertEqual($e.kind, "cancelled");
    }
    testing.assertFalse(alive($d + "/run.pid"));
    testing.assertFalse(alive($d + "/run.sleeppid"));
}

func testStreamFilesAreOnlyTheOwners() {
    def r as os.BytesResult init runLocal([
        "sh",
        "-c",
        "stat -L -c %a /proc/self/fd/1; stat -L -c %a /proc/self/fd/2 >&2"
    ]);
    testing.assertEqual(strings.trim(encoding.decode("utf-8", $r.stdout)), "600");
    testing.assertEqual(strings.trim(encoding.decode("utf-8", $r.stderr)), "600");
}

func testRunLocalRefusesBadArguments() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    try {
        runLocal(["no-such-program-for-ssh"]);
        missed("a missing program ran");
    } catch (e) {
        assertSsh($e, "start");
    }
    for (def argv in [
        [],
        [""],
        ["echo", "a\0b"],
        ["../../bin/echo", "x"],
        ["/bin/echo"],
        ["bin/x"]
    ]) {
        try {
            runLocal($argv);
            missed("runLocal took a bad command");
        } catch (e) {
            assertSsh($e, "input");
        }
    }
    for (def limits in [[-1, 0], [0, -1], [0, MAX_READ + 1]]) {
        try {
            runLocal(["true"], LocalOptions{timeoutMs: $limits[0], maxOutput: $limits[1]});
            missed("runLocal took a bad limit");
        } catch (e) {
            assertSsh($e, "input");
        }
    }
}

func testMessagesHideBidiMarksInTheProgram() {
    def d as string init fakeDir();
    defer fs.removeAll($d);
    answer($d, "run", "exit", "0");
    fs.writeBytes($d + "/run.out", encoding.encode("iso-8859-1", "\u00ff"));
    for (def i in 0..2) {
        try {
            if ($i == 0) {
                run(fakeHost(), ["\u202ex"]);
            } else {
                runInput(fakeHost(), ["\u202ex"], "");
            }
            missed("output that is not UTF-8");
        } catch (e) {
            assertSsh($e, "data");
            testing.assertFalse(strings.contains($e.message, "\u202e"));
            testing.assertTrue(strings.contains($e.message, "?x"));
        }
    }
}
