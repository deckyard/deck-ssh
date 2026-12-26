# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# ssh - master: one login shared by many calls through an OpenSSH
# ControlMaster socket in a private directory. Spliced into ssh.j via include.

# the longest control socket path: a Unix socket path holds 104 bytes on
# macOS and the BSDs (108 on Linux), and ssh first binds a name 17 bytes
# longer (`.` and 16 hex digits) before renaming it
def const MAX_SOCKET as int init 86;

# the start of the name of a socket directory the deck made, and the
# socket's name in it
def const MASTER_PREFIX as string init "jssh-";
def const SOCKET_NAME as string init "s";

/**
 * A ControlMaster the deck opened with `openMaster`. Pass `host` to every
 * call that should use the shared login; `closeMaster` ends it.
 *
 * @field host {Host} the host with `control` set to the socket
 * @field socket {string} the socket path
 * @field dir {string} the private directory (mode 0700) holding it, which `closeMaster` removes;
 *   `""` for a master opened elsewhere, which `closeMaster` stops but removes nothing of
 */
export def struct Master {
    host as Host,
    socket as string,
    dir as string
};

/**
 * Log in once and keep the connection as a ControlMaster (`ssh -fN` with
 * `ControlMaster=yes`) on a socket in a new private directory, so the calls
 * that take the returned `host` share it: one authentication, which matters
 * at a cluster that asks for a one-time password at every login. With
 * `prompt` the login may ask (`BatchMode=no`); OpenSSH asks on the
 * terminal (`/dev/tty`), or through `SSH_ASKPASS`, never on the program's
 * stdin. The call returns once the login is done and the master answers
 * `-O check`; the master runs on in the background until `closeMaster`.
 *
 * @param h {Host} the host; its `control` must be `""`
 * @param prompt {bool} whether the login may ask for a password, passphrase or one-time code
 * @return {Master} the master; use `$m.host` for the calls
 * @throws {SshError} kind "ssh": reason "input" for a refused host or one that already names a
 *   socket, "start" without an `ssh`, "ssh" if the login fails or the master does not answer
 * @throws {Error} kind "timeout" if the login takes longer than the host's deadline
 * @example
 *   def m as ssh.Master init ssh.openMaster(ssh.Host{destination: "ada@hpc.example.org"}, true);
 *   defer ssh.closeMaster($m);
 *   io.printf("%s", ssh.output($m.host, ["hostname"]));
 */
export func openMaster(h as Host, prompt as bool) as Master {
    checkHost($h);
    if ($h.control != "") {
        fail("input", "the host already names a control socket; use it as it is");
    }
    def dir as string init scratch(MASTER_PREFIX);
    errdefer removeTree($dir);
    def socket as string init $dir + "/" + SOCKET_NAME;
    if (encoding.lenBytes($socket) > MAX_SOCKET) {
        fail(
            "input",
            "the control socket path " + shown($socket) + " is longer than " +
                convert.toString(MAX_SOCKET) +
                " bytes; set TMPDIR to a shorter directory");
    }
    def through as Host init $h;
    $through.control = $socket;
    errdefer stopMaster($through);
    def argv as list of string init lists.concat(
        lists.concat(["ssh"], clientOptions($h, false, not $prompt)),
        [
            "-o",
            "ControlMaster=yes",
            "-o",
            "ControlPath=" + percentEscaped($socket),
            "-o",
            "ControlPersist=no",
            "-f",
            "-N",
            "-T",
            "--",
            $h.destination
        ]);
    def what as string init $h.destination + ": open the master";
    def work as string init scratch("jennifer-ssh-");
    defer removeTree($work);
    def r as os.BytesResult init execute(
        $work,
        $argv,
        "",
        NO_INPUT,
        orDefault($h.timeoutMs, DEFAULT_TIMEOUT_MS),
        DEFAULT_MAX_OUTPUT,
        "",
        $prompt,
        $what);
    if ($r.exitCode != 0) {
        failed($what, $r, true);
    }
    def m as Master init Master{host: $through, socket: $socket, dir: $dir};
    if (not checkMaster($m.host)) {
        fail("ssh", $what + ": the master does not answer on its socket");
    }
    return $m;
}

/**
 * Whether a ControlMaster answers on the host's socket (`ssh -O check`).
 *
 * @param h {Host} the host, with `control` set
 * @return {bool} true when the master runs; false when the socket is missing or nothing answers
 * @throws {SshError} kind "ssh": reason "input" for a refused host or one without a socket,
 *   "start" without an `ssh`
 * @throws {Error} kind "timeout" past the host's deadline
 */
export func checkMaster(h as Host) as bool {
    checkHost($h);
    if ($h.control == "") {
        fail("input", "the host names no control socket");
    }
    if (not fs.exists($h.control)) {
        return false;
    }
    return masterCommand($h, "check").exitCode == 0;
}

/**
 * Stop a master (`ssh -O exit`) and remove the private directory the deck
 * made for it. A master that is already gone is not an error, so this fits
 * a `defer`. A master opened elsewhere (`dir` `""`) is stopped and nothing
 * is removed.
 *
 * @param m {Master} the master from `openMaster`
 * @return {null} nothing
 * @throws {SshError} kind "ssh": reason "input" for a `Master` the deck did not make (a `dir`
 *   that is not the socket's directory), "ssh" if the master runs on after `-O exit`, "local" if
 *   its directory cannot be removed
 * @throws {Error} kind "timeout" past the host's deadline
 */
export func closeMaster(m as Master) as null {
    checkHost($m.host);
    if ($m.socket == "" or $m.host.control != $m.socket) {
        fail("input", "the master's host does not use its socket");
    }
    if ($m.dir != "" and
        ($m.socket != $m.dir + "/" + SOCKET_NAME or
        not strings.startsWith(path.base($m.dir), MASTER_PREFIX))) {
        fail("input", "the master's directory " + shown($m.dir) + " is not one the deck made");
    }
    if (fs.exists($m.socket)) {
        def r as os.BytesResult init masterCommand($m.host, "exit");
        if ($r.exitCode != 0 and checkMaster($m.host)) {
            failed($m.host.destination + ": stop the master", $r, true);
        }
    }
    if ($m.dir != "") {
        try {
            fs.removeAll($m.dir);
        } catch (e) {
            fail(
                "local",
                "cannot remove the master's directory " + shown($m.dir) + ": " +
                    cleaned($e.message, 200));
        }
    }
}

/**
 * Stop a master, ignoring the outcome: the cleanup when `openMaster` fails
 * after the login (no answer, a cancelled task), so no master runs on
 * without its socket.
 *
 * @param h {Host} the host, with `control` set
 */
func stopMaster(h as Host) {
    try {
        if (fs.exists($h.control)) {
            masterCommand($h, "exit");
        }
    } catch (e) {
        return;
    }
}

/**
 * Send a control command (`-O check`, `-O exit`) to the master on the
 * host's socket.
 *
 * @param h {Host} the host, with `control` set
 * @param command {string} `"check"` or `"exit"`
 * @return {os.BytesResult} the result of `ssh -O`
 * @throws {SshError} kind "ssh" (reason "start") without an `ssh`
 * @throws {Error} kind "timeout" past the host's deadline
 */
func masterCommand(h as Host, command as string) {
    def argv as list of string init lists.concat(
        lists.concat(["ssh"], clientOptions($h, false, true)),
        ["-O", $command, "--", $h.destination]);
    def work as string init scratch("jennifer-ssh-");
    defer removeTree($work);
    return execute(
        $work,
        $argv,
        "",
        NO_INPUT,
        orDefault($h.timeoutMs, DEFAULT_TIMEOUT_MS),
        DEFAULT_MAX_OUTPUT,
        "",
        false,
        $h.destination + ": -O " + $command);
}
