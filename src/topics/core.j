# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# ssh - core: the host, the checks, quoting for the remote shell, the `ssh`
# command line, running a program with a deadline and caps, `run` and
# `output`, and the errors. Spliced into ssh.j via include.

/** How long a command (`run`, `output`, a master call) may take, in milliseconds: one minute. */
export def const DEFAULT_TIMEOUT_MS as int init 60000;

/** How long a transfer (`put`, `get`, `upload`, `download`) may take, in milliseconds: one hour. */
export def const DEFAULT_TRANSFER_TIMEOUT_MS as int init 3600000;

/** The most a command may write to each of its two streams by default: 16 MiB. */
export def const DEFAULT_MAX_OUTPUT as int init 16777216;

/** The most `get` and `download` fetch by default: 64 MiB. */
export def const DEFAULT_MAX_FETCH as int init 67108864;

/** The largest output and `download` cap, the most the deck holds in memory: 256 MiB. */
export def const MAX_READ as int init 268435456;

/** The most files one `download` writes. */
export def const MAX_FILES as int init 100000;

/** The longest remote command line, in bytes. */
export def const MAX_COMMAND as int init 65536;

# control characters (C0, DEL, C1): none can travel inside a quoted word to
# every login shell, and NUL cannot be in an argument at all
def const CONTROL as string init '[\x00-\x1f\x7f-\x9f]';

# what single quotes do not protect everywhere: fish reads `\` inside them and
# csh `!`, so neither reaches a remote shell (the rule of deck-virtualbox's
# `remote`)
def const REMOTE_UNSAFE as string init '[\\!]';

# what an error message never shows: control characters, and the bidi marks,
# embeddings, overrides and isolates that reorder a terminal line
def const UNSHOWN as string init '[\x00-\x1f\x7f-\x9f\x{200e}\x{200f}' +
    '\x{202a}-\x{202e}\x{2066}-\x{2069}]';

# a destination: an optional user, then a host name, an ssh_config alias, an
# IPv4 address or an unbracketed IPv6 address
def const DESTINATION as string init '^([A-Za-z0-9._][A-Za-z0-9._-]*@)?' +
    '([A-Za-z0-9_][A-Za-z0-9._-]*|[0-9A-Fa-f.]*:[0-9A-Fa-f:.]*)$';

# one hop of a jump list: an optional user, a host name, an ssh_config alias,
# an IPv4 address or an IPv6 address in brackets, an optional port. Older
# OpenSSH puts a hop unquoted into a line for the local shell, so nothing
# a shell reads may be in it
def const HOP as string init '^([A-Za-z0-9._][A-Za-z0-9._-]*@)?' +
    '([A-Za-z0-9_][A-Za-z0-9._-]*|\[[0-9A-Fa-f.]*:[0-9A-Fa-f:.]*\])(:[0-9]{1,5})?$';

# an ssh_config keyword
def const OPTION_KEY as string init '^[A-Za-z][A-Za-z0-9]*$';

# the `-o` keywords `options` may not hold, lower case, and why: the ones the
# deck sets itself (a login prompt, host keys, the control socket, a
# terminal, anything that turns a command into something else), the ones a
# `Host` field carries with its own check, those that run a local command,
# and those that change which host keys are trusted
def const REFUSED_OPTIONS as map of string to string init {
    "batchmode": "the deck sets it itself",
    "controlmaster": "the deck sets it itself; use the control field",
    "controlpath": "the deck sets it itself; use the control field",
    "controlpersist": "the deck sets it itself",
    "forkafterauthentication": "the deck sets it itself",
    "remotecommand": "the deck sets it itself",
    "requesttty": "the deck sets it itself",
    "sessiontype": "the deck sets it itself",
    "stdinnull": "the deck sets it itself",
    "stricthostkeychecking": "the deck sets it itself; use the hostKeys field",
    "identityfile": "use the identity field",
    "identityfile2": "use the identity field",
    "port": "use the port field",
    "proxyjump": "use the jump field",
    "proxycommand": "it runs a local command",
    "localcommand": "it runs a local command",
    "permitlocalcommand": "it runs a local command",
    "knownhostscommand": "it runs a local command that names the trusted host keys",
    "xauthlocation": "it names a local program to run",
    "pkcs11provider": "it loads a local library",
    "smartcarddevice": "it loads a local library",
    "securitykeyprovider": "it loads a local library",
    "hostkeyalias": "it changes the trusted host keys; set it in the config file",
    "userknownhostsfile": "it changes the trusted host keys; set it in the config file",
    "globalknownhostsfile": "it changes the trusted host keys; set it in the config file",
    "nohostauthenticationforlocalhost": "it accepts any host key on this machine",
    "verifyhostkeydns": "it trusts host keys found in DNS",
    "host": "it starts a config block",
    "match": "it starts a config block",
    "include": "it reads another config file; use the config field"
};

# how long a process group told to stop may take after SIGTERM before it
# gets SIGKILL
def const STOP_GRACE_MS as int init 2000;

# the empty input: what `LocalOptions.input` holds when it is not set
def const NO_INPUT as bytes init encoding.encode("utf-8", "");

# the most of a stream an error keeps in its `stderr` field
def const MAX_ERROR_TEXT as int init 4096;

/**
 * How to reach a host. Only `destination` must be named; every other field
 * has a default, so `ssh.Host{destination: "login", port: 2222}` is a host.
 * Every call checks the whole struct (`checkHost`) before anything runs and
 * refuses a value it cannot pass on safely. A changed copy is a copy with a
 * field set: `def slow as ssh.Host init $h; $slow.timeoutMs = 600000;`.
 *
 * Deadlines and caps take 0 for the default and `math.MAX_INT` for none (the
 * output cap: `MAX_READ`, the most the deck holds in memory).
 *
 * @field destination {string} `[user@]host`: a host name, an `ssh_config` alias, an IPv4 address
 *   or an unbracketed IPv6 address (letters, digits, `.`, `_`, `-`, one `@`; not starting with `-`)
 * @field port {int} 1 to 65535 (`-p` for `ssh`, `-P` for `scp`), 0 for `ssh`'s own choice
 * @field identity {string} a private key file for `-i`, `""` for none; OpenSSH still offers the
 *   agent's keys unless the config says `IdentitiesOnly yes`
 * @field jump {string} a jump host for `-J` (`[user@]host[:port]`, several separated by `,`; the
 *   characters of `destination`, an IPv6 address in brackets), `""` for none
 * @field options {map of string to string} more `-o` options, `ssh_config` keyword to value
 *   (`ConnectTimeout`: `10`); the keywords the deck sets, those a field carries (`Port`,
 *   `IdentityFile`, `ProxyJump`), those that run a local program (`ProxyCommand`, `LocalCommand`,
 *   `PermitLocalCommand`, `KnownHostsCommand`, `XAuthLocation`) or load a local library
 *   (`PKCS11Provider`, `SmartcardDevice`, `SecurityKeyProvider`) and those that change the
 *   trusted host keys (`UserKnownHostsFile`, `GlobalKnownHostsFile`, `HostKeyAlias`,
 *   `VerifyHostKeyDNS`, `NoHostAuthenticationForLocalhost`) are refused in any case
 * @field control {string} the socket of a running ControlMaster opened elsewhere, `""` for none;
 *   calls then pass `ControlMaster=no` and refuse to run while the socket is missing
 * @field hostKeys {string} `"yes"` (the default: only keys already in `known_hosts`) or
 *   `"accept-new"` (also adds the key of a host not listed yet); nothing accepts a changed key
 * @field config {string} a config file for `-F`, `""` for `~/.ssh/config`, `"/dev/null"` for none
 * @field timeoutMs {int} the deadline of a command (`run`, `output`, the master calls,
 *   `workspace`, `cleanup`), 0 for `DEFAULT_TIMEOUT_MS`
 * @field transferTimeoutMs {int} the deadline of a transfer (`put`, `get`, `upload`, `download`),
 *   0 for `DEFAULT_TRANSFER_TIMEOUT_MS`
 * @field maxOutput {int} the cap on each output stream of a command, 1 to `MAX_READ`, 0 for
 *   `DEFAULT_MAX_OUTPUT`, `math.MAX_INT` for `MAX_READ`
 * @field maxFetch {int} the cap on what `get` (the file) and `download` (the tar stream) fetch,
 *   0 for `DEFAULT_MAX_FETCH`, `math.MAX_INT` for none on `get` and `MAX_READ` on `download`,
 *   which holds the stream in memory and refuses any other cap above `MAX_READ`
 */
export def struct Host {
    destination as string,
    port as int init 0,
    identity as string init "",
    jump as string init "",
    options as map of string to string init {},
    control as string init "",
    hostKeys as string init "yes",
    config as string init "",
    timeoutMs as int init 0,
    transferTimeoutMs as int init 0,
    maxOutput as int init 0,
    maxFetch as int init 0
};

/**
 * How `runLocal` runs a program. Made without fields it means no input, the
 * default deadline and the default cap.
 *
 * @field input {bytes} the program's standard input, empty for none (the null device)
 * @field timeoutMs {int} the deadline, 0 for `DEFAULT_TIMEOUT_MS`, `math.MAX_INT` for none
 * @field maxOutput {int} the cap on each output stream, 1 to `MAX_READ`, 0 for
 *   `DEFAULT_MAX_OUTPUT`, `math.MAX_INT` for `MAX_READ`
 */
export def struct LocalOptions {
    input as bytes init NO_INPUT,
    timeoutMs as int init 0,
    maxOutput as int init 0
};

/**
 * A failed call. Every error of kind `"ssh"` is one, so its fields are safe
 * to read once the kind matches. A reached deadline is kind `"timeout"`, a
 * reached cap kind `"limit"`, a cancelled task stays kind `"cancelled"`.
 *
 * @field kind {string} always `"ssh"`
 * @field message {string} `ssh: ` and what went wrong
 * @field reason {string} `"input"` (a value refused before anything ran), `"start"` (a local
 *   program could not start), `"ssh"` (OpenSSH failed: exit 255), `"exit"` (the remote program,
 *   `scp` or the local `tar` exited non-zero where the call needs success), `"data"` (what came
 *   back is unusable: not UTF-8, not a tar stream, an unexpected path) or `"local"` (a local file
 *   or directory could not be made, written, read or renamed)
 * @field exitCode {int} the exit code for `"ssh"` and `"exit"`, 0 otherwise
 * @field stderr {string} the failed program's error output, cut to 4096 characters, `""` if none
 */
export def struct SshError {
    kind as string,
    message as string,
    reason as string,
    exitCode as int,
    stderr as string
};

/**
 * Throw an ssh error without an exit code.
 *
 * @param reason {string} `"input"`, `"start"` or `"data"`
 * @param message {string} what went wrong, without the `ssh: ` prefix
 * @throws {SshError} kind "ssh", always
 */
func fail(reason as string, message as string) {
    failWith($reason, $message, 0, "");
}

/**
 * Throw an ssh error with its exit code and error output.
 *
 * @param reason {string} the reason, as `SshError` lists them
 * @param message {string} what went wrong, without the `ssh: ` prefix
 * @param exitCode {int} the exit code, 0 for none
 * @param stderr {string} the error output, `""` for none
 * @throws {SshError} kind "ssh", always
 */
func failWith(reason as string, message as string, exitCode as int, stderr as string) {
    def kept as string init $stderr;
    if (len($kept) > MAX_ERROR_TEXT) {
        $kept = $kept[..MAX_ERROR_TEXT];
    }
    throw SshError{
        kind: "ssh",
        message: "ssh: " + $message,
        reason: $reason,
        exitCode: $exitCode,
        stderr: $kept
    };
}

/**
 * Throw the error of a program that exited non-zero: 255 from `ssh` as
 * reason `"ssh"`, anything else as `"exit"`. The message ends with the last
 * line of its error output, where OpenSSH and most programs say why.
 *
 * @param what {string} the operation, for the message
 * @param r {os.BytesResult} what the program left
 * @param sshCode {bool} whether 255 is OpenSSH's own failure (an `ssh` call, not `scp` or `tar`)
 * @throws {SshError} kind "ssh", always
 */
func failed(what as string, r as os.BytesResult, sshCode as bool) {
    def err as string init lenient($r.stderr);
    def reason as string init "exit";
    def head as string init $what + ": exit " + convert.toString($r.exitCode);
    if ($sshCode and $r.exitCode == 255) {
        $reason = "ssh";
        $head = $what + ": ssh failed (exit 255)";
    }
    def why as string init lastLine($err);
    if ($why != "") {
        $head = $head + ": " + cleaned($why, 300);
    }
    failWith($reason, $head, $r.exitCode, $err);
}

/**
 * Bytes as text for a message: UTF-8, or Latin-1 when they are not UTF-8.
 *
 * @param b {bytes} the bytes
 * @return {string} the text
 */
func lenient(b as bytes) {
    try {
        return encoding.decode("utf-8", $b);
    } catch (e) {
        return encoding.decode("iso-8859-1", $b);
    }
}

/**
 * The last line of a text that holds more than white space.
 *
 * @param s {string} the text
 * @return {string} the line, trimmed; `""` if there is none
 */
func lastLine(s as string) {
    def last as string init "";
    for (def line in strings.split($s, "\n")) {
        def t as string init strings.trim($line);
        if ($t != "") {
            $last = $t;
        }
    }
    return $last;
}

/**
 * Text quoted for an error message: at most 200 characters, control
 * characters and bidi controls as `?`.
 *
 * @param s {string} the text
 * @return {string} the text in double quotes
 */
func shown(s as string) {
    return "\"" + cleaned($s, 200) + "\"";
}

/**
 * Text cut to a length, with control characters and the bidi controls that
 * reorder a terminal line as `?`.
 *
 * @param s {string} the text
 * @param most {int} the longest result, before the `...`
 * @return {string} the cleaned text
 */
func cleaned(s as string, most as int) {
    def t as string init $s;
    if (len($t) > $most) {
        $t = $t[..$most] + "...";
    }
    return regex.replace(UNSHOWN, $t, "?");
}

# --- checks ----------------------------------------------------------------

/**
 * Refuse a host with any field the deck cannot pass on. Every call checks
 * the whole struct this way before anything runs; a deck that keeps a
 * `Host` checks it up front with this.
 *
 * @param h {Host} the host
 * @return {null} nothing
 * @throws {SshError} kind "ssh" (reason "input") naming the first bad field: an empty or odd
 *   destination, a port out of range, `${` or a control character in `identity` or `control`,
 *   a `jump` that is no list of hosts, white space or quotes in `control`, a refused or
 *   malformed option, a host-key policy other than `"yes"` and `"accept-new"`, a negative
 *   deadline or cap, an output cap above `MAX_READ` (`math.MAX_INT` excepted)
 * @example
 *   ssh.checkHost(ssh.Host{destination: "ada@login.example.org", port: 2222});
 */
export func checkHost(h as Host) as null {
    checkDestination($h.destination);
    checkPort($h.port);
    checkIdentity($h.identity);
    checkJump($h.jump);
    for (def key in $h.options) {
        checkOption($key, $h.options[$key]);
    }
    checkControl($h.control);
    checkHostKeys($h.hostKeys);
    checkConfig($h.config);
    checkNotNegative($h.timeoutMs, "the timeout");
    checkNotNegative($h.transferTimeoutMs, "the transfer timeout");
    if ($h.maxOutput != math.MAX_INT) {
        checkCap($h.maxOutput, MAX_READ, "the output cap");
    }
    checkNotNegative($h.maxFetch, "the fetch cap");
}

/**
 * The output cap to apply: the default for 0, `MAX_READ` for `math.MAX_INT`.
 *
 * @param n {int} the cap as set, checked
 * @return {int} the cap in bytes
 */
func outputCap(n as int) {
    if ($n == math.MAX_INT) {
        return MAX_READ;
    }
    return orDefault($n, DEFAULT_MAX_OUTPUT);
}

/**
 * Refuse a destination the deck does not pass to OpenSSH.
 *
 * @param d {string} the destination
 * @throws {SshError} kind "ssh" (reason "input") if it is unusable
 */
func checkDestination(d as string) {
    if ($d == "") {
        fail("input", "the destination is empty");
    }
    if (not regex.matches(DESTINATION, $d)) {
        fail(
            "input",
            "the destination must be [user@]host (letters, digits, . _ -, or an " +
                "IPv6 address), got " + shown($d));
    }
}

/**
 * Refuse a port out of range.
 *
 * @param port {int} the port, 0 for none
 * @throws {SshError} kind "ssh" (reason "input") if it is not 0 to 65535
 */
func checkPort(port as int) {
    if ($port < 0 or $port > 65535) {
        fail(
            "input",
            "the port must be 1 to 65535 (0 for the default), got " +
                convert.toString($port));
    }
}

/**
 * Refuse text that holds a control character.
 *
 * @param s {string} the text
 * @param what {string} what it is, for the message
 * @throws {SshError} kind "ssh" (reason "input") if it holds one
 */
func checkPlain(s as string, what as string) {
    if (regex.matches(CONTROL, $s)) {
        fail("input", $what + " holds a control character: " + shown($s));
    }
}

/**
 * Refuse a file name OpenSSH expands: it reads `${NAME}` as an environment
 * variable in `IdentityFile` and `ControlPath` (`%` is escaped instead).
 *
 * @param s {string} the path
 * @param what {string} what it is, for the message
 * @throws {SshError} kind "ssh" (reason "input") if it holds a control character or `${`
 */
func checkExpanded(s as string, what as string) {
    checkPlain($s, $what);
    if (strings.contains($s, '${')) {
        fail("input", $what + ' holds ${, which OpenSSH expands: ' + shown($s));
    }
}

/**
 * Refuse an identity file OpenSSH would read otherwise.
 *
 * @param file {string} the file, `""` for none
 * @throws {SshError} kind "ssh" (reason "input") if it is unusable
 */
func checkIdentity(file as string) {
    checkExpanded($file, "the identity file");
}

/**
 * Refuse a jump host that is not `[user@]host[:port]`, or a list of them
 * separated by `,`.
 *
 * @param jump {string} the jump host, `""` for none
 * @throws {SshError} kind "ssh" (reason "input") if it is unusable
 */
func checkJump(jump as string) {
    if ($jump == "") {
        return;
    }
    checkPlain($jump, "the jump host");
    for (def hop in strings.split($jump, ",")) {
        if (not regex.matches(HOP, $hop)) {
            fail(
                "input",
                "a jump host is [user@]host[:port], where user and host are letters, digits, " +
                    "., _ and - and an IPv6 address is in brackets, got " + shown($hop));
        }
        def colon as int init strings.lastIndexOf($hop, ":");
        if ($colon >= 0 and not strings.endsWith($hop, "]")) {
            def port as int init convert.toInt($hop[$colon + 1..]);
            if ($port < 1 or $port > 65535) {
                fail("input", "the port of a jump host must be 1 to 65535, got " + shown($hop));
            }
        }
    }
}

/**
 * Refuse an `-o` option that is not a keyword and a value, or one of
 * `REFUSED_OPTIONS` in any case spelling.
 *
 * @param key {string} the keyword
 * @param value {string} its value
 * @throws {SshError} kind "ssh" (reason "input") if it is unusable
 */
func checkOption(key as string, value as string) {
    if (not regex.matches(OPTION_KEY, $key)) {
        fail("input", "an option keyword is letters and digits, got " + shown($key));
    }
    def lower as string init strings.lower($key);
    if (maps.has(REFUSED_OPTIONS, $lower)) {
        fail("input", "the option " + $key + " is refused: " + REFUSED_OPTIONS[$lower]);
    }
    if ($value == "") {
        fail("input", "the option " + $key + " has no value");
    }
    checkPlain($value, "the option " + $key);
}

/**
 * Refuse a control socket path that `-o ControlPath=` cannot carry.
 *
 * @param socket {string} the path, `""` for none
 * @throws {SshError} kind "ssh" (reason "input") if it is unusable
 */
func checkControl(socket as string) {
    checkExpanded($socket, "the control socket");
    if (regex.matches('[\s"' + "']", $socket)) {
        fail(
            "input",
            "the control socket must not hold white space or quotes, got " +
                shown($socket));
    }
}

/**
 * Refuse a host-key policy other than `"yes"` and `"accept-new"`.
 *
 * @param policy {string} the policy
 * @throws {SshError} kind "ssh" (reason "input") for any other
 */
func checkHostKeys(policy as string) {
    if ($policy != "yes" and $policy != "accept-new") {
        fail("input", "the host-key policy must be yes or accept-new, got " + shown($policy));
    }
}

/**
 * Refuse a config file name with a control character.
 *
 * @param file {string} the file, `""` for none
 * @throws {SshError} kind "ssh" (reason "input") if it holds one
 */
func checkConfig(file as string) {
    checkPlain($file, "the config file");
}

/**
 * Refuse a negative deadline or cap.
 *
 * @param n {int} the number
 * @param what {string} what it is, for the message
 * @throws {SshError} kind "ssh" (reason "input") if it is negative
 */
func checkNotNegative(n as int, what as string) {
    if ($n < 0) {
        fail("input", $what + " must not be negative, got " + convert.toString($n));
    }
}

/**
 * Refuse a cap that is negative or above a ceiling.
 *
 * @param n {int} the cap, 0 for the default
 * @param most {int} the ceiling
 * @param what {string} what it is, for the message
 * @throws {SshError} kind "ssh" (reason "input") if it is out of range
 */
func checkCap(n as int, most as int, what as string) {
    if ($n < 0 or $n > $most) {
        fail(
            "input",
            $what + " must be 1 to " + convert.toString($most) +
                " (0 for the default), got " + convert.toString($n));
    }
}

/**
 * A value, or its default when it is 0.
 *
 * @param n {int} the value
 * @param fallback {int} the default
 * @return {int} the value to use
 */
func orDefault(n as int, fallback as int) {
    if ($n == 0) {
        return $fallback;
    }
    return $n;
}

# --- quoting ---------------------------------------------------------------

/**
 * Refuse a word the quoting cannot carry to every remote login shell: a
 * control character (NUL cannot be in an argument at all, and csh ends a
 * quoted word at a newline), `\` (fish reads it inside single quotes) and
 * `!` (csh history expansion).
 *
 * @param word {string} the word
 * @throws {SshError} kind "ssh" (reason "input") if it holds one
 */
func checkWord(word as string) {
    checkPlain($word, "a remote word");
    if (regex.matches(REMOTE_UNSAFE, $word)) {
        fail("input", "a remote word may not hold \\ or !, got " + shown($word));
    }
}

/**
 * One word quoted for the remote POSIX shell: in single quotes, each `'`
 * written as `'\''`. The quoted word is always one word to `sh`, `bash`,
 * `dash`, `ksh` and `zsh`, whatever it holds.
 *
 * @param word {string} the word; may be empty
 * @return {string} the quoted word
 * @throws {SshError} kind "ssh" (reason "input") if it holds a control character, `\` or `!`
 * @example
 *   ssh.quote("it's");   # 'it'\''s'
 */
export func quote(word as string) as string {
    checkWord($word);
    return "'" + strings.replace($word, "'", "'\\''") + "'";
}

/**
 * The command line `ssh` hands the remote login shell for an argument list:
 * every word quoted, joined by spaces. `ssh` joins its own arguments the same
 * way without quoting them, so an unquoted value would be shell code.
 *
 * @param argv {list of string} the program and its arguments
 * @return {string} the command line
 * @throws {SshError} kind "ssh" (reason "input") if the list or its program is empty, a word
 *   cannot be quoted, or the line is longer than `MAX_COMMAND` bytes
 * @example
 *   ssh.commandLine(["echo", "a b", "$HOME"]);   # 'echo' 'a b' '$HOME'
 */
export func commandLine(argv as list of string) as string {
    if (len($argv) == 0) {
        fail("input", "the remote argument list is empty");
    }
    if ($argv[0] == "") {
        fail("input", "the remote program is empty");
    }
    def words as list of string init [];
    for (def a in $argv) {
        $words[] = quote($a);
    }
    def line as string init strings.join($words, " ");
    if (encoding.lenBytes($line) > MAX_COMMAND) {
        fail(
            "input",
            "the remote command line is longer than " + convert.toString(MAX_COMMAND) +
                " bytes; send long input on stdin");
    }
    return $line;
}

/**
 * A path for `ssh_config`, which expands `%` tokens in identity files and
 * control paths: each `%` doubled.
 *
 * @param p {string} the path
 * @return {string} the escaped path
 */
func percentEscaped(p as string) {
    return strings.replace($p, "%", "%%");
}

/**
 * The options every `ssh` and `scp` call of a host starts with: the config
 * file, `BatchMode`, the host-key policy, the port, the identity, the jump
 * host, the control socket and the host's own `-o` options, in that order
 * (OpenSSH keeps the first value it sees, so the host's options cannot
 * override the deck's).
 *
 * @param h {Host} the host, checked
 * @param scp {bool} whether it is for `scp`, which takes the port as `-P`
 * @param batch {bool} whether a login may not prompt (`BatchMode=yes`)
 * @return {list of string} the options
 */
func clientOptions(h as Host, scp as bool, batch as bool) {
    def out as list of string init [];
    if ($h.config != "") {
        $out = lists.concat($out, ["-F", $h.config]);
    }
    def batchMode as string init "no";
    if ($batch) {
        $batchMode = "yes";
    }
    def keys as string init $h.hostKeys;
    if ($keys == "") {
        $keys = "yes";
    }
    $out = lists.concat(
        $out,
        ["-o", "BatchMode=" + $batchMode, "-o", "StrictHostKeyChecking=" + $keys]);
    if ($h.port != 0) {
        def flag as string init "-p";
        if ($scp) {
            $flag = "-P";
        }
        $out = lists.concat($out, [$flag, convert.toString($h.port)]);
    }
    if ($h.identity != "") {
        $out = lists.concat($out, ["-i", percentEscaped($h.identity)]);
    }
    if ($h.jump != "") {
        $out = lists.concat($out, ["-J", $h.jump]);
    }
    if ($h.control != "") {
        $out = lists.concat(
            $out,
            ["-o", "ControlMaster=no", "-o", "ControlPath=" + percentEscaped($h.control)]);
    }
    for (def key in $h.options) {
        $out = lists.concat($out, ["-o", $key + "=" + $h.options[$key]]);
    }
    return $out;
}

/**
 * The local argument list that runs a remote command: `ssh`, the host's
 * options, `-T` (no terminal), `--`, the destination and the quoted command
 * line. For a caller that starts `ssh` itself (`os.spawn`, a deck that
 * streams); `run` uses the same list.
 *
 * @param h {Host} the host
 * @param argv {list of string} the remote program and its arguments
 * @return {list of string} the argument list, `"ssh"` first
 * @throws {SshError} kind "ssh" (reason "input") if the host or a word is unusable
 * @example
 *   def argv as list of string init ssh.commandFor(ssh.Host{destination: "login"}, ["squeue"]);
 */
export func commandFor(h as Host, argv as list of string) as list of string {
    checkHost($h);
    def line as string init commandLine($argv);
    return lists.concat(
        lists.concat(["ssh"], clientOptions($h, false, true)),
        ["-T", "--", $h.destination, $line]);
}

# --- running a program -----------------------------------------------------

/**
 * The full path of a program on `PATH`. Only a bare name is looked up: a
 * name with a `/` is refused, so `PATH` decides what runs.
 *
 * @param name {string} the program, such as `ssh`
 * @return {string} its path
 * @throws {SshError} kind "ssh": reason "input" if the name holds a `/`, "start" if no `PATH`
 *   directory holds an executable file of that name
 */
func program(name as string) {
    if (strings.contains($name, "/")) {
        fail("input", "a program is a name looked up on PATH, not a path: " + shown($name));
    }
    def dirs as list of string;
    try {
        $dirs = strings.split(os.getEnv("PATH"), ":");
    } catch (e) {
        fail(
            "start",
            "cannot run " + shown($name) + ": PATH is unreadable: " +
                cleaned($e.message, 200));
    }
    for (def dir in $dirs) {
        if ($dir == "") {
            continue;
        }
        def candidate as string init $dir + "/" + $name;
        if (runnable($candidate)) {
            return $candidate;
        }
    }
    fail("start", "cannot run " + shown($name) + ": not found on PATH");
}

/**
 * Whether a path is an executable file. One in a directory that cannot be
 * searched is not, as for a shell's own lookup.
 *
 * @param p {string} the path
 * @return {bool} whether it is
 */
func runnable(p as string) {
    try {
        return fs.isFile($p) and (fs.stat($p).mode & 0o111) != 0;
    } catch (e) {
        return false;
    }
}

/**
 * A private scratch directory (mode 0700) for one call's streams.
 *
 * @param prefix {string} the start of its name
 * @return {string} its path; the caller removes it with `removeTree`
 * @throws {SshError} kind "ssh" (reason "local") if it cannot be made
 */
func scratch(prefix as string) {
    try {
        def d as string init fs.makeTempDir("", $prefix);
        if ((fs.stat($d).mode & 0o777) != 0o700) {
            fs.chmod($d, 0o700);
        }
        return $d;
    } catch (e) {
        fail("local", "cannot make a private directory: " + cleaned($e.message, 200));
    }
}

/**
 * Remove a local directory tree, ignoring errors: the cleanup of a scratch
 * directory, which must not hide the error that ended the call.
 *
 * @param d {string} the directory
 */
func removeTree(d as string) {
    try {
        fs.removeAll($d);
    } catch (e) {
        return;
    }
}

/**
 * Create an empty file only its owner can read (mode 0600), for a stream
 * that may carry secrets; one already there (an earlier step of the same
 * call) is replaced.
 *
 * @param p {string} the file, in a scratch directory
 * @param what {string} the operation, for the message
 * @throws {SshError} kind "ssh" (reason "local") if it cannot be made
 */
func privateFile(p as string, what as string) {
    try {
        if (fs.exists($p)) {
            fs.remove($p);
        }
        fs.writeNew($p, "");
        fs.chmod($p, 0o600);
    } catch (e) {
        fail("local", $what + ": cannot make " + shown($p) + ": " + cleaned($e.message, 200));
    }
}

/**
 * Read a local file the deck wrote.
 *
 * @param p {string} the file
 * @param what {string} the operation, for the message
 * @return {bytes} its content
 * @throws {SshError} kind "ssh" (reason "local") if it cannot be read
 */
func readLocal(p as string, what as string) {
    try {
        return fs.readBytes($p);
    } catch (e) {
        fail("local", $what + ": cannot read " + shown($p) + ": " + cleaned($e.message, 200));
    }
}

/**
 * Run a local program with its streams in files (mode 0600) in a scratch
 * directory, polling (1 to 64 ms backoff) until it ends, its deadline passes
 * or a stream grows past the cap. Stdin is a file, the input bytes
 * (`os.SpawnOptions.input`) or the null device. The program runs as a
 * process group leader, except one that may ask on the terminal: only the
 * terminal's foreground group, this program's own, can read it. At the
 * deadline, a cap or any error (a cancelled task too) the group, or that
 * one program, is stopped (`halt`).
 *
 * @param dir {string} the scratch directory
 * @param argv {list of string} the program (looked up on `PATH`) and its arguments
 * @param stdinPath {string} an absolute file to read stdin from, `""` for none
 * @param input {bytes} the input when there is no stdin file, empty for none (the null device)
 * @param timeoutMs {int} the deadline, `math.MAX_INT` for none
 * @param most {int} the cap on stdout, stderr and the watched file, `math.MAX_INT` for none
 * @param watch {string} another file to cap (a download target), `""` for none
 * @param asks {bool} whether the program may ask on the terminal
 * @param what {string} the operation, for messages
 * @return {os.BytesResult} the exit code and both streams
 * @throws {SshError} kind "ssh": reason "start" if the program cannot start, "local" if a stream
 *   file cannot be made or read
 * @throws {Error} kind "timeout" at the deadline, kind "limit" past the cap
 */
func execute(
    dir as string,
    argv as list of string,
    stdinPath as string,
    input as bytes,
    timeoutMs as int,
    most as int,
    watch as string,
    asks as bool,
    what as string) {
    def full as list of string init $argv;
    $full[0] = program($argv[0]);
    def outPath as string init $dir + "/stdout";
    def errPath as string init $dir + "/stderr";
    privateFile($outPath, $what);
    privateFile($errPath, $what);
    def opts as os.SpawnOptions init os.SpawnOptions{
        stdout: $outPath,
        stderr: $errPath,
        group: not $asks,
        input: $input
    };
    if ($stdinPath != "") {
        $opts.stdin = $stdinPath;
    }
    def p as os.Process;
    try {
        $p = os.spawn($full, $opts);
    } catch (e) {
        fail("start", $what + ": cannot run " + shown($argv[0]) + ": " + cleaned($e.message, 200));
    }
    errdefer halt($p);
    def started as time.Time init time.now();
    def pause as int init 1;
    while (not os.poll($p)) {
        overCap($outPath, $errPath, $watch, $most, $what);
        if ($timeoutMs != math.MAX_INT and
            time.milliseconds(time.sub(time.now(), $started)) > $timeoutMs) {
            throw Error{
                kind: "timeout",
                message: "ssh: " + $what + ": no answer after " + convert.toString($timeoutMs) +
                    " ms, stopped"
            };
        }
        nap($pause);
        if ($pause < 64) {
            $pause = $pause * 2;
        }
    }
    overCap($outPath, $errPath, $watch, $most, $what);
    def r as os.BytesResult init os.waitBytes($p);
    os.release($p);
    return os.BytesResult{
        exitCode: $r.exitCode,
        stdout: readLocal($outPath, $what),
        stderr: readLocal($errPath, $what)
    };
}

/**
 * Throw `"limit"` when a stream file or the watched file has grown past the
 * cap.
 *
 * @param outPath {string} the stdout file
 * @param errPath {string} the stderr file
 * @param watch {string} another file, `""` for none
 * @param most {int} the cap, `math.MAX_INT` for none
 * @param what {string} the operation, for the message
 * @throws {Error} kind "limit" if one is larger
 */
func overCap(outPath as string, errPath as string, watch as string, most as int, what as string) {
    if ($most == math.MAX_INT) {
        return;
    }
    def files as list of string init [$outPath, $errPath];
    def names as list of string init ["standard output", "error output"];
    if ($watch != "") {
        $files[] = $watch;
        $names[] = "the fetched file";
    }
    for (def i in 0..len($files)) {
        if (fs.exists($files[$i]) and fs.stat($files[$i]).size > $most) {
            throw Error{
                kind: "limit",
                message: "ssh: " + $what + ": " + $names[$i] + " passed the " +
                    convert.toString($most) +
                    "-byte cap, stopped"
            };
        }
    }
}

/**
 * Stop a process group that may still run: SIGTERM to the group, up to
 * `STOP_GRACE_MS` for its leader to end, then SIGKILL to the group whatever
 * the leader did (a member that ignores SIGTERM outlives its leader), then
 * reap and release. Never throws, so it can run as an `errdefer` behind any
 * error.
 *
 * @param p {os.Process} the process; one spawned without a group gets the signals alone
 */
func halt(p as os.Process) {
    try {
        os.signal($p, "term");
    } catch (e) {
        return;
    }
    try {
        ended($p, STOP_GRACE_MS);
        os.signal($p, "kill");
        os.waitBytes($p);
        os.release($p);
    } catch (e) {
        return;
    }
}

/**
 * Wait for a process to end, polling every 10 ms (`nap`).
 *
 * @param p {os.Process} the process
 * @param ms {int} how long to wait
 * @return {bool} whether it ended in time
 */
func ended(p as os.Process, ms as int) {
    def started as time.Time init time.now();
    while (not os.poll($p)) {
        if (time.milliseconds(time.sub(time.now(), $started)) > $ms) {
            return false;
        }
        nap(10);
    }
    return true;
}

/**
 * Sleep between two polls. In a cancelled task `time.sleep` throws at once,
 * in a deferred call too, where loops run on so that cleanup completes
 * (`closeMaster`, `cleanup`, `halt`): the wait is then a `sleep` child's,
 * which is no cancellation checkpoint. Outside a deferred call the polling
 * loop itself throws `"cancelled"` right after.
 *
 * @param ms {int} how long to sleep
 */
func nap(ms as int) {
    try {
        time.sleep(time.fromMilliseconds($ms));
    } catch (e) {
        blockingSleep();
    }
}

/**
 * Block for 50 ms on a `sleep` child, ignoring errors: without a `sleep`
 * it does not wait.
 */
func blockingSleep() {
    try {
        os.run(["sleep", "0.05"]);
    } catch (e) {
        return;
    }
}

/**
 * Run a remote command and wait for it: `commandFor`'s argument list, the
 * host's deadline and output cap, the input on stdin (`os.SpawnOptions.input`,
 * never a file or the command line). Exit 255 throws.
 *
 * @param h {Host} the host
 * @param argv {list of string} the remote program and its arguments
 * @param input {bytes} the remote program's input, empty for none
 * @return {os.BytesResult} the exit code and both streams
 * @throws {SshError} kind "ssh" for a refused value, an `ssh` that cannot start, or exit 255
 * @throws {Error} kind "timeout" at the deadline, kind "limit" past the output cap
 */
func runRemote(h as Host, argv as list of string, input as bytes) {
    def sshArgv as list of string init commandFor($h, $argv);
    checkSocket($h);
    def dir as string init scratch("jennifer-ssh-");
    defer removeTree($dir);
    def what as string init $h.destination + ": " + cleaned($argv[0], 80);
    def r as os.BytesResult init execute(
        $dir,
        $sshArgv,
        "",
        $input,
        orDefault($h.timeoutMs, DEFAULT_TIMEOUT_MS),
        outputCap($h.maxOutput),
        "",
        false,
        $what);
    if ($r.exitCode == 255) {
        failed($what, $r, true);
    }
    return $r;
}

/**
 * Refuse a host whose control socket is missing: OpenSSH would quietly log
 * in again without it, which a one-time-password cluster cannot answer.
 *
 * @param h {Host} the host
 * @throws {SshError} kind "ssh" (reason "input") if `control` names no file
 */
func checkSocket(h as Host) {
    if ($h.control != "" and not fs.exists($h.control)) {
        fail("input", "no control socket at " + shown($h.control) +
            "; open the master first");
    }
}

/**
 * Output bytes as UTF-8 text.
 *
 * @param b {bytes} the bytes
 * @param which {string} the stream, for the message
 * @param what {string} the operation, for the message
 * @return {string} the text
 * @throws {SshError} kind "ssh" (reason "data") if they are not UTF-8
 */
func text(b as bytes, which as string, what as string) {
    try {
        return encoding.decode("utf-8", $b);
    } catch (e) {
        fail("data", $what + ": the " + $which + " is not UTF-8; use runBytes");
    }
}

/**
 * Run a remote command and wait for it. A non-zero exit is the remote
 * program's and comes back in the result; 255, OpenSSH's own failure
 * (no connection, no login, a refused host key, a missing master), throws.
 * A remote program that itself exits 255 cannot be told apart from it.
 *
 * @param h {Host} the host
 * @param argv {list of string} the remote program and its arguments, quoted word by word
 * @return {os.Result} the exit code and both streams as text
 * @throws {SshError} kind "ssh": reason "input" for a refused value, "start" without an `ssh`,
 *   "ssh" for exit 255, "data" for output that is not UTF-8
 * @throws {Error} kind "timeout" at the host's deadline, kind "limit" past its output cap
 * @example
 *   def r as os.Result init ssh.run($h, ["squeue", "--me", "--noheader"]);
 *   if ($r.exitCode != 0) {
 *       io.printf("squeue failed: %s", $r.stderr);
 *   }
 */
export func run(h as Host, argv as list of string) as os.Result {
    def r as os.BytesResult init runRemote($h, $argv, NO_INPUT);
    def what as string init $h.destination + ": " + cleaned($argv[0], 80);
    return os.Result{
        exitCode: $r.exitCode,
        stdout: text($r.stdout, "standard output", $what),
        stderr: text($r.stderr, "error output", $what)
    };
}

/**
 * `run` with text on the remote program's stdin. The input goes to `ssh`
 * through a pipe; it is never written to a file or put on a command line.
 *
 * @param h {Host} the host
 * @param argv {list of string} the remote program and its arguments
 * @param stdin {string} its input
 * @return {os.Result} the exit code and both streams as text
 * @throws {SshError} kind "ssh", as `run`
 * @throws {Error} kind "timeout" and "limit", as `run`
 * @example
 *   def r as os.Result init ssh.runInput($h, ["sh", "-c", "cat > job.sh"], $script);
 */
export func runInput(h as Host, argv as list of string, stdin as string) as os.Result {
    def r as os.BytesResult init runRemote($h, $argv, encoding.encode("utf-8", $stdin));
    def what as string init $h.destination + ": " + cleaned($argv[0], 80);
    return os.Result{
        exitCode: $r.exitCode,
        stdout: text($r.stdout, "standard output", $what),
        stderr: text($r.stderr, "error output", $what)
    };
}

/**
 * `run` with bytes in and out: stdin from bytes (empty for none), both
 * streams as bytes, unchecked. `truncated` is always false: output past the
 * cap throws instead.
 *
 * @param h {Host} the host
 * @param argv {list of string} the remote program and its arguments
 * @param stdin {bytes} its input, empty for none
 * @return {os.BytesResult} the exit code and both streams
 * @throws {SshError} kind "ssh", as `run` (never reason "data")
 * @throws {Error} kind "timeout" and "limit", as `run`
 */
export func runBytes(h as Host, argv as list of string, stdin as bytes) as os.BytesResult {
    return runRemote($h, $argv, $stdin);
}

/**
 * Run a remote command that must succeed and return what it printed.
 *
 * @param h {Host} the host
 * @param argv {list of string} the remote program and its arguments
 * @return {string} its standard output
 * @throws {SshError} kind "ssh" as `run`, and reason "exit" for a non-zero exit, with the exit
 *   code, the last line of its error output in the message and the output in `stderr`
 * @throws {Error} kind "timeout" and "limit", as `run`
 * @example
 *   def id as string init strings.trim(ssh.output($h, ["sbatch", "--parsable", "job.sh"]));
 */
export func output(h as Host, argv as list of string) as string {
    def r as os.BytesResult init runRemote($h, $argv, NO_INPUT);
    def what as string init $h.destination + ": " + cleaned($argv[0], 80);
    if ($r.exitCode != 0) {
        failed($what, $r, true);
    }
    return text($r.stdout, "standard output", $what);
}

/**
 * Run a program on this machine with the deck's machinery: looked up on
 * `PATH`, the input on stdin, both streams captured in files (mode 0600) in
 * a private directory, a deadline and a cap on each stream; at either, or on
 * any error (a cancelled task too), its process group gets SIGTERM and,
 * once the leader ended or after two seconds, SIGKILL. The exit code comes
 * back unchecked (255 is not special here); `truncated` is always false, as
 * output past the cap throws.
 *
 * @param argv {list of string} the program, a bare name looked up on `PATH`, and its arguments,
 *   passed unchanged (no shell)
 * @param opts? {LocalOptions} the input, deadline and cap; left out, no input and the defaults
 * @return {os.BytesResult} the exit code and both streams
 * @throws {SshError} kind "ssh": reason "input" for an empty program or one with a `/`, a NUL in
 *   a word, a negative deadline or a cap out of range, "start" if the program is not on `PATH` or
 *   cannot start, "local" if its stream files cannot be made or read
 * @throws {Error} kind "timeout" at the deadline, kind "limit" past the cap
 * @example
 *   def r as os.BytesResult init ssh.runLocal(
 *       ["sbatch", "--version"],
 *       ssh.LocalOptions{timeoutMs: 10000});
 */
export func runLocal(argv as list of string, opts? as LocalOptions) as os.BytesResult {
    if (len($argv) == 0 or $argv[0] == "") {
        fail("input", "a local command needs a program");
    }
    for (def word in $argv) {
        if (strings.contains($word, "\0")) {
            fail("input", "a local command word holds NUL");
        }
    }
    checkNotNegative($opts.timeoutMs, "the timeout");
    if ($opts.maxOutput != math.MAX_INT) {
        checkCap($opts.maxOutput, MAX_READ, "the output cap");
    }
    def what as string init "local " + cleaned($argv[0], 80);
    def dir as string init scratch("jennifer-ssh-");
    defer removeTree($dir);
    return execute(
        $dir,
        $argv,
        "",
        $opts.input,
        orDefault($opts.timeoutMs, DEFAULT_TIMEOUT_MS),
        outputCap($opts.maxOutput),
        "",
        false,
        $what);
}
