#!/usr/bin/env -S jennifer run
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * The deck against a real OpenSSH server, run by tools/check-extra.sh with
 * the local `ssh` and `scp`:
 *
 *   jennifer run tools/sshd-gate.j PORT WORKDIR
 *
 * WORKDIR holds the client key (`key`), an empty `known_hosts`, another
 * host key (`other.pub`) for the changed-key check, and the client config
 * (`config`). The server has `ada` (login shell /bin/sh, dash),
 * `bob` (bash) and `carol` (no authorized key). Each check prints `ok` and
 * its name; the first failure throws and ends the run with exit 1.
 */
use convert;
use fs;
use io;
use lists;
use os;
use strings;
use time;

import "../src/ssh.j" as ssh;

def const PRINT_WORDS as string init 'for a in "$@"; do printf "%s" "$a"; echo; done';

def const WORDS as list of string init [
    "it's",
    "'",
    "\"double\"",
    "$HOME",
    '${HOME}',
    "$(id)",
    "`id`",
    "a b  c",
    " leading",
    "trailing ",
    "",
    "*",
    "[a-z]",
    "~",
    ";",
    "&&",
    "|",
    ">out",
    "#comment",
    '{a,b}',
    "%s",
    "-n",
    "--",
    "ünïcödé"
];

def port as int init convert.toInt(os.ARGS[1]);
def work as string init os.ARGS[2];
def knownHosts as string init $work + "/known_hosts";

/**
 * Pass a check or stop the gate.
 *
 * @param ok {bool} whether it held
 * @param what {string} the check
 */
func check(ok as bool, what as string) {
    if (not $ok) {
        throw Error{kind: "gate", message: "FAIL " + $what};
    }
    io.printf("ok   %s\n", $what);
}

/**
 * A user on the server, with the gate's config (which names the gate's
 * known_hosts) and key.
 *
 * @param user {string} the user
 * @return {ssh.Host} the host
 */
func login(user as string) {
    return ssh.Host{
        destination: $user + "@127.0.0.1",
        port: $port,
        config: $work + "/config",
        identity: $work + "/key"
    };
}

/**
 * A host with another host-key policy.
 *
 * @param h {ssh.Host} the host
 * @param policy {string} the policy
 * @return {ssh.Host} the changed copy
 */
func keys(h as ssh.Host, policy as string) {
    def out as ssh.Host init $h;
    $out.hostKeys = $policy;
    return $out;
}

def ada as ssh.Host init login("ada");
def bob as ssh.Host init login("bob");

# --- host keys -------------------------------------------------------------

fs.writeString($knownHosts, "");
def got as string init "";
try {
    ssh.run($ada, ["true"]);
} catch (e) {
    $got = $e.kind;
    if ($e.kind == "ssh") {
        $got = "ssh:" + $e.reason;
    }
}
check($got == "ssh:ssh", "an unknown host key is refused under the default policy (" + $got + ")");

check(
    ssh.run(keys($ada, "accept-new"), ["true"]).exitCode == 0,
    "accept-new adds an unknown host key");
check(
    strings.contains(fs.readString($knownHosts), "ssh-ed25519"),
    "the key was written to known_hosts");
check(ssh.output($ada, ["id", "-un"]) == "ada\n", "the default policy accepts the known key");

def saved as string init fs.readString($knownHosts);
fs.writeString(
    $knownHosts,
    "[127.0.0.1]:" + convert.toString($port) + " " +
        strings.trim(fs.readString($work + "/other.pub")) + "\n");
$got = "";
try {
    ssh.run(keys($ada, "accept-new"), ["true"]);
} catch (e) {
    $got = $e.kind;
    if ($e.kind == "ssh") {
        $got = "ssh:" + $e.reason;
    }
}
check($got == "ssh:ssh", "a changed host key is refused even with accept-new (" + $got + ")");
fs.writeString($knownHosts, $saved);

# --- commands ----------------------------------------------------------------

for (def account in [$ada, $bob]) {
    def name as string init strings.split($account.destination, "@")[0];
    def entry as string init strings.trim(ssh.output($account, ["getent", "passwd", $name]));
    def fields as list of string init strings.split($entry, ":");
    def r as os.Result init ssh.run($account, lists.concat(["sh", "-c", PRINT_WORDS, "sh"], WORDS));
    def lines as list of string init strings.split($r.stdout, "\n");
    check(
        $r.exitCode == 0 and $lines[..len($lines) - 1] == WORDS,
        "awkward words round-trip for " + $name + ", login shell " + $fields[len($fields) - 1]);
}
check(
    strings.contains(ssh.output($bob, ["getent", "passwd", "bob"]), ":/bin/bash"),
    "bob logs in to bash");
check(
    ssh.output($ada, ["printf", "%s|", "a b", "it's", ""]) == "a b|it's||",
    "words as a program's arguments");

def r7 as os.Result init ssh.run($ada, ["sh", "-c", "echo out; echo err >&2; exit 7"]);
check(
    $r7.exitCode == 7 and $r7.stdout == "out\n" and $r7.stderr == "err\n",
    "a remote exit code and both streams");

$got = "";
try {
    ssh.output($ada, ["ls", "/nonexistent"]);
} catch (e) {
    $got = $e.kind;
    if ($e.kind == "ssh") {
        $got = "ssh:" + $e.reason + ":" + convert.toString($e.exitCode);
    }
}
check($got == "ssh:exit:2", "output throws reason exit for a failing program (" + $got + ")");

check(ssh.runInput($ada, ["wc", "-c"], "hello").stdout == "5\n", "stdin reaches the program");
def blob as bytes;
for (def i in 0..256) {
    $blob[] = $i;
}
check(ssh.runBytes($ada, ["cat"], $blob).stdout == $blob, "bytes go both ways unchanged");

def started as time.Time init time.now();
$got = "";
try {
    ssh.run(login("carol"), ["true"]);
} catch (e) {
    $got = $e.kind;
    if ($e.kind == "ssh") {
        $got = "ssh:" + $e.reason;
    }
}
check(
    $got == "ssh:ssh" and time.milliseconds(time.sub(time.now(), $started)) < 15000,
    "a user without a key fails at once under BatchMode (" + $got + ")");

$started = time.now();
$got = "";
try {
    def slow as ssh.Host init $ada;
    $slow.timeoutMs = 1500;
    ssh.run($slow, ["sleep", "30"]);
} catch (e) {
    $got = $e.kind;
}
check(
    $got == "timeout" and time.milliseconds(time.sub(time.now(), $started)) < 10000,
    "a deadline stops the call (" + $got + ")");

$got = "";
try {
    def capped as ssh.Host init $ada;
    $capped.maxOutput = 100000;
    ssh.run($capped, ["head", "-c", "1000000", "/dev/zero"]);
} catch (e) {
    $got = $e.kind;
}
check($got == "limit", "output past the cap throws limit (" + $got + ")");

def jumped as ssh.Host init ssh.Host{
    destination: "bob@127.0.0.1",
    config: $work + "/config",
    hostKeys: "accept-new",
    jump: "ada@127.0.0.1:" + convert.toString($port)
};
check(ssh.output($jumped, ["id", "-un"]) == "bob\n", "through a jump host (-J)");

# --- ControlMaster -----------------------------------------------------------

def m as ssh.Master init ssh.openMaster($ada, false);
check(ssh.checkMaster($m.host), "openMaster: the master answers -O check");
check((fs.stat($m.dir).mode & 0o777) == 0o700, "the socket directory is private");
$started = time.now();
for (def i in 0..10) {
    ssh.output($m.host, ["true"]);
}
def viaMaster as int init time.milliseconds(time.sub(time.now(), $started));
$started = time.now();
for (def i in 0..10) {
    ssh.output($ada, ["true"]);
}
def direct as int init time.milliseconds(time.sub(time.now(), $started));
check(
    ssh.output($m.host, ["id", "-un"]) == "ada\n",
    "commands through the master (10 calls: " +
        convert.toString($viaMaster) +
        " ms, without it " +
        convert.toString($direct) +
        " ms)");
fs.writeString($work + "/via-master.txt", "scp over the master\n");
ssh.put($m.host, $work + "/via-master.txt", "via-master.txt");
check(
    ssh.output($m.host, ["cat", "via-master.txt"]) == "scp over the master\n",
    "scp through the master");
def handed as ssh.Host init $ada;
$handed.control = $m.socket;
check(ssh.output($handed, ["echo", "shared"]) == "shared\n", "a socket handed in as control");
ssh.closeMaster($m);
check(
    not fs.exists($m.dir) and not ssh.checkMaster($m.host),
    "closeMaster stops it and removes the directory");

# --- files -----------------------------------------------------------------

def ws as ssh.Workspace init ssh.workspace($ada, "$HOME");
check(
    strings.startsWith($ws.path, "/home/ada/jennifer-ssh."),
    "a workspace under $HOME: " +
        $ws.path);
def tmpWs as ssh.Workspace init ssh.workspace($ada, "");
check(strings.startsWith($tmpWs.path, "/tmp/jennifer-ssh."), "a workspace under the remote TMPDIR");
ssh.cleanup($tmpWs);
check(ssh.run($ada, ["test", "-e", $tmpWs.path]).exitCode == 1, "cleanup removes it");

def tree as string init $work + "/tree";
fs.mkdirAll($tree + "/sub");
fs.writeString($tree + "/it's a file.txt", "quoted name\n");
fs.writeString($tree + "/sub/a.out", "a\n");
fs.writeString($tree + "/run.sh", "#!/bin/sh\necho ran\n");
fs.chmod($tree + "/run.sh", 0o755);
ssh.upload($ada, $tree, $ws.path + "/in");
check(ssh.output($ada, [$ws.path + "/in/run.sh"]) == "ran\n", "upload keeps modes");
check(
    ssh.output($ada, ["cat", $ws.path + "/in/it's a file.txt"]) == "quoted name\n",
    "upload carries an awkward name");
def back as list of string init ssh.download(
    $ada,
    $ws.path + "/in",
    $work + "/back",
    ["*.txt", "sub"]);
check(
    $back == ["it's a file.txt", "sub/a.out"],
    "download by pattern: " +
        strings.join($back, ", "));

fs.writeString($work + "/single.txt", strings.replicate("x", 100000));
ssh.put($ada, $work + "/single.txt", $ws.path + "/single.txt");
ssh.get($ada, $ws.path + "/single.txt", $work + "/single-back.txt");
check(
    fs.readString($work + "/single-back.txt") == fs.readString($work + "/single.txt"),
    "put and get one file with scp");
fs.writeString($work + "/kept.txt", "old\n");
$got = "";
try {
    def small as ssh.Host init $ada;
    $small.maxFetch = 1000;
    ssh.get($small, $ws.path + "/single.txt", $work + "/kept.txt");
} catch (e) {
    $got = $e.kind;
}
check(
    $got == "limit" and fs.readString($work + "/kept.txt") == "old\n",
    "get past the fetch cap throws limit and keeps the old file (" + $got + ")");

ssh.output($ada, ["ln", "-s", "/etc/passwd", $ws.path + "/in/link"]);
$got = "";
try {
    ssh.download($ada, $ws.path + "/in", $work + "/back2", ["."]);
} catch (e) {
    $got = $e.kind;
    if ($e.kind == "ssh") {
        $got = "ssh:" + $e.reason;
    }
}
check($got == "ssh:data", "download refuses a symbolic link (" + $got + ")");

# dash, ada's login shell, expands `.?` to `..`: a pattern must not reach
# the directory's parent, a sibling or the root
ssh.output($ada, ["mkdir", "-p", $ws.path + "/runs/42", $ws.path + "/runs/41"]);
ssh.output($ada, ["sh", "-c", 'echo sibling > "$1"/runs/41/x', "sh", $ws.path]);
check(
    strings.contains(
        ssh.output($ada, ["sh", "-c", 'cd "$1" && echo .?', "sh", $ws.path + "/runs/42"]),
        ".."),
    "the remote sh expands .? to .., the hole patterns must not open");
for (def pattern in [
    ".?",
    ".?/.?/.?/.?/.?/etc/hostname",
    ".?/.?/.?/.secret_token",
    ".?/41/x",
    ".*"
]) {
    $got = "";
    try {
        ssh.download($ada, $ws.path + "/runs/42", $work + "/escape", [$pattern]);
    } catch (e) {
        $got = $e.kind;
        if ($e.kind == "ssh") {
            $got = "ssh:" + $e.reason;
        }
    }
    check(
        $got == "ssh:input" and not fs.exists($work + "/escape"),
        "download refuses the pattern " + $pattern + " and writes nothing (" + $got + ")");
}
ssh.output($ada, ["ln", "-s", "/etc", $ws.path + "/runs/42/up"]);
check(
    ssh.download($ada, $ws.path + "/runs/42", $work + "/escape", ["up/hostname"]) == [] and
        not fs.exists($work + "/escape/up/hostname"),
    "download does not read through a linked directory");

for (def key in ["ProxyCommand", "LocalCommand", "KnownHostsCommand", "UserKnownHostsFile"]) {
    def loose as ssh.Host init $ada;
    $loose.options = {$key: "/dev/null"};
    $got = "";
    try {
        ssh.run($loose, ["true"]);
    } catch (e) {
        $got = $e.kind;
        if ($e.kind == "ssh") {
            $got = "ssh:" + $e.reason;
        }
    }
    check($got == "ssh:input", "the option " + $key + " is refused (" + $got + ")");
}

ssh.cleanup($ws);
check(ssh.run($ada, ["test", "-e", $ws.path]).exitCode == 1, "cleanup removes the workspace");
io.printf("sshd gate: all checks passed\n");
