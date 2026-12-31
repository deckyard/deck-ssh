# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# ssh - files: single files through `scp`, directories as a tar stream
# through one `ssh` connection, and remote `mktemp -d` workspaces. Spliced
# into ssh.j via include.

# a remote path `scp` reads the same way in its SFTP mode (OpenSSH 9.0 on)
# and its legacy mode, where the remote shell parses it: no white space, no
# quotes, no glob characters, no `~`
def const SCP_PATH as string init '^[A-Za-z0-9._/+=@%,-]+$';

# a workspace `workspace` made: `mktemp -d` under an absolute base
def const WORKSPACE_PATH as string init '^/(.*/)?jennifer-ssh\.[A-Za-z0-9]{10}$';

# a remote environment variable name for a workspace base
def const VARIABLE as string init '^[A-Za-z_][A-Za-z0-9_]*$';

# the remote end of `upload`: make the directory, unpack stdin into it,
# owned by the remote user (`-o`)
def const UNPACK_SCRIPT as string init 'mkdir -p -- "$1" && cd -- "$1" && exec tar -xof -';

# the remote end of `download`, run as `sh -c PACK_SCRIPT sh DIR PATTERN...`:
# in the directory, expand each pattern (no field splitting: IFS is empty)
# and write the names that exist as one tar stream. A name is skipped when
# it has a `..` component, a `.` component the glob made (dash expands `.?`
# to `..`, and GNU tar strips a leading `../` but still reads the file), or
# a parent that is a symbolic link (tar would read through it); nothing to
# pack writes nothing. With several patterns a second pass drops a name that
# another pattern gave too, or whose directory (`.` for all) one did, so no
# file is in the stream twice: `all` and `seen` hold names between `//`,
# which no name has inside (`cleanPattern`)
def const PACK_SCRIPT as string init 'cd -- "$1" || exit 1; shift; n=$#; all=//; IFS=; ' +
    'for p in "$@"; do for f in $p; do ' +
    'case "/$f/" in */../*) continue ;; esac; ' +
    'case "$f" in "$p") ;; *) case "/$f/" in */./*) continue ;; esac ;; esac; ' +
    'd=$f; while :; do case "$d" in */*) d=${d%/*}; ' +
    'if [ -h "$d" ]; then continue 2; fi ;; *) break ;; esac; done; ' +
    'if [ -e "$f" ] || [ -h "$f" ]; then set -- "$@" "$f"; all="$all${f%/}//"; fi; done; done; ' +
    'shift "$n"; if [ "$n" -gt 1 ]; then n=$#; seen=//; for f in "$@"; do k=${f%/}; ' +
    'case "$seen" in *"//$k//"*) continue ;; esac; ' +
    'case "$all" in *//.//*) [ "$k" = . ] || continue ;; esac; ' +
    'd=$k; while :; do case "$d" in */*) d=${d%/*}; ' +
    'case "$all" in *"//$d//"*) continue 2 ;; esac ;; *) break ;; esac; done; ' +
    'seen="$seen$k//"; set -- "$@" "$f"; done; shift "$n"; fi; ' +
    'if [ "$#" -eq 0 ]; then exit 0; fi; exec tar -cf - -- "$@"';

# the remote end of `workspace`: the base from a variable, $TMPDIR (else
# /tmp) or the path given; exit 3 when it is empty
def const MKTEMP_SCRIPT as string init 'case "$1" in var) d=$(printenv "$2") || exit 3 ;; ' +
    'tmp) d=${TMPDIR:-/tmp} ;; *) d=$2 ;; esac; [ -n "$d" ] || exit 3; ' +
    'exec mktemp -d "$d/jennifer-ssh.XXXXXXXXXX"';

/**
 * A remote directory made by `workspace` for one job's files. `cleanup`
 * removes it.
 *
 * @field host {Host} the host it is on
 * @field path {string} its absolute path, ending in `jennifer-ssh.` and ten random characters
 */
export def struct Workspace {
    host as Host,
    path as string
};

/**
 * A local path made absolute against the working directory, so `scp` never
 * reads a `:` in it as a host.
 *
 * @param p {string} the path
 * @param what {string} what it is, for the message
 * @return {string} the absolute path
 * @throws {SshError} kind "ssh" (reason "input") if it is empty or holds a control character
 */
func localPath(p as string, what as string) {
    if ($p == "") {
        fail("input", $what + " is empty");
    }
    checkPlain($p, $what);
    if (path.isAbs($p)) {
        return path.clean($p);
    }
    try {
        return path.join(os.cwd(), $p);
    } catch (e) {
        fail(
            "local",
            "no working directory to resolve " + shown($p) + " against: " +
                cleaned($e.message, 200));
    }
}

/**
 * Refuse a remote path that `scp` would not read the same in both its
 * modes.
 *
 * @param p {string} the remote path
 * @throws {SshError} kind "ssh" (reason "input") if it is empty, starts with `-` or holds
 *   anything but letters, digits and `. _ / + = @ % , -`
 */
func checkScpPath(p as string) {
    if (not regex.matches(SCP_PATH, $p) or strings.startsWith($p, "-")) {
        fail(
            "input",
            "an scp path is letters, digits and . _ / + = @ % , - (not starting " +
                "with -), got " + shown($p) + "; download and upload take any name");
    }
}

/**
 * Refuse a remote directory for `upload`, `download` or a workspace base.
 *
 * @param dir {string} the remote directory
 * @param what {string} what it is, for the message
 * @throws {SshError} kind "ssh" (reason "input") if it is empty or cannot be quoted
 */
func checkRemoteDir(dir as string, what as string) {
    if ($dir == "") {
        fail("input", $what + " is empty");
    }
    checkWord($dir);
}

/**
 * A remote directory as the operand of `cd`: a relative one starts with
 * `./`, so the remote shell neither searches `CDPATH` for it (and prints
 * where it went, into the tar stream) nor reads `-` as the last directory.
 *
 * @param dir {string} the remote directory, checked
 * @return {string} the operand
 */
func cdOperand(dir as string) {
    if (strings.startsWith($dir, "/")) {
        return $dir;
    }
    return "./" + $dir;
}

/**
 * The `scp` operand for a remote path: `[user@]host:path`, an IPv6 address
 * in brackets.
 *
 * @param h {Host} the host
 * @param remotePath {string} the remote path, checked
 * @return {string} the operand
 */
func scpTarget(h as Host, remotePath as string) {
    def d as string init $h.destination;
    def at as list of string init strings.split($d, "@");
    def name as string init $at[len($at) - 1];
    if (strings.contains($name, ":")) {
        def user as string init "";
        if (len($at) > 1) {
            $user = $at[0] + "@";
        }
        $d = $user + "[" + $name + "]";
    }
    return $d + ":" + $remotePath;
}

/**
 * Run `scp` with the host's options, `-q`, `--` and two operands.
 *
 * @param h {Host} the host, checked
 * @param source {string} the first operand
 * @param target {string} the second operand
 * @param watch {string} a local file to cap at the fetch cap, `""` for none
 * @param what {string} the operation, for messages
 * @throws {SshError} kind "ssh": reason "start" without an `scp`, "ssh" for exit 255, "exit" for
 *   any other failure
 * @throws {Error} kind "timeout" past the transfer deadline, kind "limit" past the fetch cap
 */
func scp(h as Host, source as string, target as string, watch as string, what as string) {
    checkSocket($h);
    def argv as list of string init lists.concat(
        lists.concat(["scp"], clientOptions($h, true, true)),
        ["-q", "--", $source, $target]);
    def most as int init DEFAULT_MAX_OUTPUT;
    if ($watch != "") {
        $most = orDefault($h.maxFetch, DEFAULT_MAX_FETCH);
    }
    def work as string init scratch("jennifer-ssh-");
    defer removeTree($work);
    def r as os.BytesResult init execute(
        $work,
        $argv,
        "",
        NO_INPUT,
        orDefault($h.transferTimeoutMs, DEFAULT_TRANSFER_TIMEOUT_MS),
        $most,
        $watch,
        false,
        $what);
    if ($r.exitCode != 0) {
        failed($what, $r, true);
    }
}

/**
 * Copy one local file to the host with `scp`. The remote path is limited to
 * names both `scp` protocols read alike (see `checkScpPath`); a relative one
 * is under the remote home directory.
 *
 * @param h {Host} the host
 * @param local {string} the local file
 * @param remotePath {string} where it goes: a file, or a directory that keeps its name
 * @return {null} nothing
 * @throws {SshError} kind "ssh": reason "input" for a refused value or a local path that is not a
 *   file, "start", "ssh" or "exit" as `scp` fails
 * @throws {Error} kind "timeout" past the host's transfer deadline
 * @example
 *   ssh.put($h, "job.sh", $ws.path + "/job.sh");
 */
export func put(h as Host, local as string, remotePath as string) as null {
    checkHost($h);
    def source as string init localPath($local, "the local file");
    checkScpPath($remotePath);
    if (not fs.isFile($source)) {
        fail("input", "no local file at " + shown($source));
    }
    scp(
        $h,
        $source,
        scpTarget($h, $remotePath),
        "",
        $h.destination + ": put " +
            cleaned($remotePath, 80));
}

/**
 * Copy one remote file here with `scp`. It is written to a temporary file
 * beside the target and renamed into place once complete, so a failed or
 * stopped copy leaves the target as it was; one that grows past the host's
 * fetch cap is stopped.
 *
 * @param h {Host} the host
 * @param remotePath {string} the remote file
 * @param local {string} the local file to write; its directory must exist
 * @return {null} nothing
 * @throws {SshError} kind "ssh": reason "input" for a refused value or a missing local directory,
 *   "start", "ssh" or "exit" as `scp` fails, "local" if the file cannot be written there
 * @throws {Error} kind "timeout" past the transfer deadline, kind "limit" past the fetch cap
 * @example
 *   ssh.get($h, $ws.path + "/slurm-42.out", "slurm-42.out");
 */
export func get(h as Host, remotePath as string, local as string) as null {
    checkHost($h);
    checkScpPath($remotePath);
    def target as string init localPath($local, "the local file");
    def dir as string init path.dir($target);
    if (not fs.isDir($dir)) {
        fail("input", "no local directory at " + shown($dir));
    }
    def what as string init $h.destination + ": get " + cleaned($remotePath, 80);
    def part as string;
    try {
        $part = fs.makeTempFile($dir, "." + path.base($target) + ".", ".part");
    } catch (e) {
        fail("local", $what + ": cannot write in " + shown($dir) + ": " + cleaned($e.message, 200));
    }
    errdefer removeFile($part);
    scp($h, scpTarget($h, $remotePath), $part, $part, $what);
    try {
        fs.rename($part, $target);
    } catch (e) {
        fail("local", $what + ": cannot write " + shown($target) + ": " + cleaned($e.message, 200));
    }
}

/**
 * Remove a file if it is there, ignoring errors: the cleanup of a partial
 * download.
 *
 * @param p {string} the file
 */
func removeFile(p as string) {
    try {
        if (fs.exists($p)) {
            fs.remove($p);
        }
    } catch (e) {
        return;
    }
}

/**
 * Copy a local directory's contents into a remote directory as one tar
 * stream: the local `tar` packs it into a file in a private temporary
 * directory, `ssh` feeds that to `tar -x` on the host, which creates the
 * directory if needed and owns what it unpacks. Symbolic links, empty
 * directories and modes go as `tar` carries them.
 *
 * @param h {Host} the host
 * @param localDir {string} the local directory
 * @param remoteDir {string} the remote directory (created with its parents)
 * @return {null} nothing
 * @throws {SshError} kind "ssh": reason "input" for a refused value or a local path that is not a
 *   directory, "start" without `ssh` or `tar`, "exit" if either `tar` fails, "ssh" for exit 255
 * @throws {Error} kind "timeout" past the host's transfer deadline
 * @example
 *   ssh.upload($h, "inputs", $ws.path);
 */
export func upload(h as Host, localDir as string, remoteDir as string) as null {
    checkHost($h);
    checkRemoteDir($remoteDir, "the remote directory");
    def argv as list of string init commandFor(
        $h,
        ["sh", "-c", UNPACK_SCRIPT, "sh", cdOperand($remoteDir)]);
    def source as string init localPath($localDir, "the local directory");
    if (not fs.isDir($source)) {
        fail("input", "no local directory at " + shown($source));
    }
    checkSocket($h);
    def timeout as int init orDefault($h.transferTimeoutMs, DEFAULT_TRANSFER_TIMEOUT_MS);
    def work as string init scratch("jennifer-ssh-");
    defer removeTree($work);
    def stream as string init $work + "/upload.tar";
    def packed as os.BytesResult init execute(
        $work,
        ["tar", "-cf", $stream, "-C", $source, "--", "."],
        "",
        NO_INPUT,
        $timeout,
        DEFAULT_MAX_OUTPUT,
        "",
        false,
        "pack " + cleaned($source, 80));
    if ($packed.exitCode != 0) {
        failed("pack " + cleaned($source, 80), $packed, false);
    }
    def what as string init $h.destination + ": upload to " + cleaned($remoteDir, 80);
    def r as os.BytesResult init execute(
        $work,
        $argv,
        $stream,
        NO_INPUT,
        $timeout,
        outputCap($h.maxOutput),
        "",
        false,
        $what);
    if ($r.exitCode != 0) {
        failed($what, $r, true);
    }
}

/**
 * Fetch files from a remote directory as one tar stream and write them
 * under a local directory. Each pattern is a remote `sh` glob relative to
 * the remote directory (`"."` for all of it, `"*.out"`, `"results"`); a
 * pattern that matches nothing is skipped, a file several patterns match is
 * fetched once, and nothing matched returns an empty list. The stream is
 * capped at the host's fetch cap (at most `MAX_READ`, as it is held in
 * memory) and at `MAX_FILES` members, then unpacked by the `archive`
 * library, which refuses absolute names, `..` and symbolic links; a file no
 * pattern asked for is refused too, before anything is written. Regular
 * files are written with their mode (plus owner read and write); empty
 * directories are not created.
 *
 * @param h {Host} the host
 * @param remoteDir {string} the remote directory
 * @param localDir {string} the local directory (created with its parents)
 * @param patterns {list of string} what to fetch, relative to `remoteDir`
 * @return {list of string} the files written, relative to `localDir`, sorted
 * @throws {SshError} kind "ssh": reason "input" for a refused value (an empty list, an absolute
 *   pattern or one with a `..` segment), "exit" if the remote `tar` fails or the directory is
 *   missing, "ssh" for exit 255, "data" for a stream that is not tar, holds a link, a name with
 *   a control character or a file no pattern asked for
 * @throws {Error} kind "timeout" past the transfer deadline, kind "limit" past the fetch cap or
 *   `MAX_FILES`
 * @example
 *   def got as list of string init ssh.download($h, $ws.path, "results", ["*.out", "*.err"]);
 */
export func download(
    h as Host,
    remoteDir as string,
    localDir as string,
    patterns as list of string) as list of string {
    checkHost($h);
    checkRemoteDir($remoteDir, "the remote directory");
    def target as string init localPath($localDir, "the local directory");
    if (len($patterns) == 0) {
        fail("input", "download needs at least one pattern (\".\" for the whole directory)");
    }
    def wanted as list of string init [];
    for (def p in $patterns) {
        checkPattern($p);
        $wanted[] = cleanPattern($p);
    }
    def most as int init orDefault($h.maxFetch, DEFAULT_MAX_FETCH);
    if ($most == math.MAX_INT) {
        $most = MAX_READ;
    }
    if ($most > MAX_READ) {
        fail(
            "input",
            "download holds the stream in memory, so its cap is at most " +
                convert.toString(MAX_READ) +
                " bytes; use get for larger files");
    }
    def argv as list of string init commandFor(
        $h,
        lists.concat(["sh", "-c", PACK_SCRIPT, "sh", cdOperand($remoteDir)], $wanted));
    checkSocket($h);
    def what as string init $h.destination + ": download from " + cleaned($remoteDir, 80);
    def work as string init scratch("jennifer-ssh-");
    defer removeTree($work);
    def r as os.BytesResult init execute(
        $work,
        $argv,
        "",
        NO_INPUT,
        orDefault($h.transferTimeoutMs, DEFAULT_TRANSFER_TIMEOUT_MS),
        $most,
        "",
        false,
        $what);
    if ($r.exitCode != 0) {
        failed($what, $r, true);
    }
    if (len($r.stdout) == 0) {
        return [];
    }
    return unpackInto($r.stdout, $target, $wanted, $most, $what);
}

/**
 * Refuse a download pattern that is empty, absolute, cannot be quoted, or
 * has a segment that is `..` or a glob that can match `.` or `..` (`.?`,
 * `.*`, `.[.]`, `[.][.]`). `PACK_SCRIPT` skips such names too; this
 * refuses them before anything runs. A literal `.` segment (the directory
 * itself) is allowed. `download` checks every pattern this way.
 *
 * @param p {string} the pattern
 * @return {null} nothing
 * @throws {SshError} kind "ssh" (reason "input") if it is unusable
 * @example
 *   ssh.checkPattern("*.out");
 */
export func checkPattern(p as string) as null {
    if ($p == "") {
        fail("input", "a download pattern is empty");
    }
    checkWord($p);
    if (strings.startsWith($p, "/")) {
        fail("input", "a download pattern is relative to the remote directory, got " + shown($p));
    }
    for (def segment in strings.split($p, "/")) {
        if ($segment == ".." or dotGlob($segment)) {
            fail(
                "input",
                "a download pattern segment may not be .. or a glob that matches . or .. " +
                    "(for dot files write .[a-zA-Z0-9_]*), got " + shown($p));
        }
    }
}

/**
 * A checked pattern without its empty and `.` segments (`./a//b` is `a/b`),
 * so a file has one name whichever pattern gave it. A final `/`, which
 * keeps a glob to directories, stays.
 *
 * @param p {string} the pattern, checked
 * @return {string} the pattern to send; `"."` for the directory itself
 */
func cleanPattern(p as string) {
    def out as string init path.clean($p);
    if ($out != "." and strings.endsWith($p, "/")) {
        return $out + "/";
    }
    return $out;
}

/**
 * Whether a pattern segment holds glob characters and can match `.` or
 * `..`. Only a segment that starts with `.` or a bracket can (a leading `*`
 * or `?` never matches a leading `.`); a bracket is taken to match a `.`
 * whatever the shell's rule.
 *
 * @param segment {string} one `/`-separated part of a pattern
 * @return {bool} whether it can
 */
func dotGlob(segment as string) {
    if (not regex.matches('[*?\[]', $segment)) {
        return false;
    }
    if (not strings.startsWith($segment, ".") and not strings.startsWith($segment, "[")) {
        return false;
    }
    def re as string init "^" + globRegex($segment) + "$";
    return regex.matches($re, ".") or regex.matches($re, "..");
}

/**
 * A shell glob as an RE2 expression: `*` any text, `?` one character, a
 * bracket expression as a class (`!` or `^` first negates), anything else
 * literal. An unclosed `[` is literal.
 *
 * @param glob {string} the glob, without `\`
 * @return {string} the expression, unanchored
 */
func globRegex(glob as string) {
    def out as string init "";
    def i as int init 0;
    def n as int init len($glob);
    while ($i < $n) {
        def c as string init $glob[$i..$i + 1];
        def close as int init -1;
        if ($c == "[") {
            $close = bracketEnd($glob, $i);
        }
        if ($c == "*") {
            $out = $out + ".*";
        } elseif ($c == "?") {
            $out = $out + ".";
        } elseif ($close > 0) {
            $out = $out + bracketClass($glob[$i + 1..$close]);
            $i = $close;
        } else {
            $out = $out + regex.escape($c);
        }
        $i = $i + 1;
    }
    return $out;
}

/**
 * Where the bracket expression that opens at an index closes: the first `]`
 * after the opening one, an optional `!` or `^` and a leading `]`.
 *
 * @param glob {string} the glob
 * @param at {int} the index of the `[`
 * @return {int} the index of its `]`, -1 if it is not closed
 */
func bracketEnd(glob as string, at as int) {
    def n as int init len($glob);
    def j as int init $at + 1;
    if ($j < $n and ($glob[$j..$j + 1] == "!" or $glob[$j..$j + 1] == "^")) {
        $j = $j + 1;
    }
    if ($j < $n and $glob[$j..$j + 1] == "]") {
        $j = $j + 1;
    }
    while ($j < $n and $glob[$j..$j + 1] != "]") {
        $j = $j + 1;
    }
    if ($j >= $n) {
        return -1;
    }
    return $j;
}

/**
 * A bracket expression's body as an RE2 class: a leading `!` as `^`, a `[`
 * escaped.
 *
 * @param body {string} what stands between the brackets
 * @return {string} the class, brackets included
 */
func bracketClass(body as string) {
    def b as string init $body;
    if (strings.startsWith($b, "!")) {
        $b = "^" + $b[1..];
    }
    return "[" + strings.replace($b, "[", "\\[") + "]";
}

/**
 * Whether a file of a download is what a pattern names, or lies below it.
 *
 * It accepts at least what a remote shell matches: `?` and a bracket
 * expression stand for any one character or none, as a shell may count bytes
 * and order letters by its locale. A name with a leading `.` needs a pattern
 * segment that starts with `.` or a bracket.
 *
 * @param name {string} the file's name in the stream, without a leading `./`
 * @param wanted {list of string} the patterns that were sent
 * @return {bool} whether one of them covers it
 */
func askedFor(name as string, wanted as list of string) {
    def parts as list of string init strings.split(path.clean($name), "/");
    for (def p in $wanted) {
        if ($p == ".") {
            return true;
        }
        def segments as list of string init strings.split(strings.trimRightSet($p, "/"), "/");
        if (len($segments) <= len($parts) and segmentsCover($segments, $parts)) {
            return true;
        }
    }
    return false;
}

/**
 * Whether each segment of a pattern covers the part of a name at its place.
 *
 * @param segments {list of string} the pattern's segments
 * @param parts {list of string} the name's parts, at least as many
 * @return {bool} whether all do
 */
func segmentsCover(segments as list of string, parts as list of string) {
    for (def i in 0..len($segments)) {
        def glob as string init $segments[$i];
        def part as string init $parts[$i];
        # equal also for a name that holds glob characters itself
        if ($glob == $part) {
            continue;
        }
        if (strings.startsWith($part, ".") and not strings.startsWith($glob, ".") and
            not strings.startsWith($glob, "[")) {
            return false;
        }
        if (not regex.matches("^" + looseRegex($glob) + "$", $part)) {
            return false;
        }
    }
    return true;
}

/**
 * A shell glob as an RE2 expression that matches at least what any shell
 * does; see `askedFor`. A bracket expression with a `[` inside (`[[:digit:]]`)
 * is any text, up to the last `]`.
 *
 * @param glob {string} one segment of a pattern
 * @return {string} the expression, unanchored
 */
func looseRegex(glob as string) {
    def out as list of string init [];
    def i as int init 0;
    while ($i < len($glob)) {
        def c as string init $glob[$i..$i + 1];
        def close as int init -1;
        if ($c == "[") {
            $close = bracketEnd($glob, $i);
        }
        if ($c == "*") {
            $out[] = ".*";
        } elseif ($c == "?") {
            $out[] = ".?";
        } elseif ($close > 0 and strings.contains($glob[$i + 1..$close], "[")) {
            $out[] = ".*";
            $i = strings.lastIndexOf($glob, "]");
        } elseif ($close > 0) {
            $out[] = ".?";
            $i = $close;
        } else {
            $out[] = regex.escape($c);
        }
        $i = $i + 1;
    }
    return strings.join($out, "");
}

/**
 * Unpack a tar stream and write its regular files under a directory. A
 * local write that fails, or a cancelled task, removes the files this call
 * wrote.
 *
 * @param stream {bytes} the tar stream
 * @param target {string} the local directory, absolute
 * @param wanted {list of string} the patterns that were sent (`cleanPattern`)
 * @param most {int} the cap on the whole and on each member
 * @param what {string} the operation, for messages
 * @return {list of string} the files written, relative to the directory, sorted
 * @throws {SshError} kind "ssh": reason "data" for a stream that is not tar, holds a link or
 *   another special file, an unsafe name, a name with a control character or one no pattern asked
 *   for; "local" if a file cannot be written
 * @throws {Error} kind "limit" past the cap or `MAX_FILES`
 */
func unpackInto(
    stream as bytes,
    target as string,
    wanted as list of string,
    most as int,
    what as string) {
    def entries as list of archive.Entry;
    try {
        $entries = archive.unpack(
            "tar",
            $stream,
            archive.UnpackOptions{
                maxTotalBytes: $most,
                maxEntryBytes: $most,
                maxEntries: MAX_FILES,
                skipSpecial: false
            });
    } catch (e) {
        if ($e.kind == "limit") {
            throw Error{kind: "limit", message: "ssh: " + $what + ": " + $e.message};
        }
        unusable($stream, $most, $what, $e.message);
    }
    def names as list of string init [];
    for (def e in $entries) {
        def name as string init $e.name;
        while (strings.startsWith($name, "./")) {
            $name = $name[2..];
        }
        if ($name == "") {
            continue;
        }
        if (regex.matches(CONTROL, $name)) {
            fail("data", $what + ": a remote file name holds a control character: " +
                shown($name));
        }
        if (not askedFor($name, $wanted)) {
            fail("data", $what + ": the remote sent a file no pattern asked for: " +
                shown($name));
        }
        $names[] = $name;
    }
    def written as list of string init [];
    try {
        fs.mkdirAll($target);
        for (def i in 0..len($entries)) {
            def name as string init $entries[$i].name;
            while (strings.startsWith($name, "./")) {
                $name = $name[2..];
            }
            if ($name == "") {
                continue;
            }
            def dest as string init path.join($target, $name);
            fs.mkdirAll(path.dir($dest));
            # a file already there is not this call's until it is overwritten
            def fresh as bool init not fs.exists($dest);
            if ($fresh) {
                $written[] = $dest;
            }
            fs.writeBytes($dest, $entries[$i].data);
            if (not $fresh) {
                $written[] = $dest;
            }
            fs.chmod($dest, ($entries[$i].mode & 0o777) | 0o600);
        }
    } catch (e) {
        undo($written);
        if ($e.kind == "cancelled") {
            throw $e;
        }
        fail(
            "local",
            $what + ": cannot write under " + shown($target) + ": " +
                cleaned($e.message, 200) + "; the files written were removed");
    }
    return lists.sort($names);
}

/**
 * Remove the files a failed download wrote. A deferred call, so that it
 * completes in a cancelled task, whose loops throw elsewhere.
 *
 * @param files {list of string} the files
 */
func undo(files as list of string) {
    defer removeFiles($files);
}

/**
 * Remove files, ignoring errors.
 *
 * @param files {list of string} the files
 */
func removeFiles(files as list of string) {
    for (def f in $files) {
        removeFile($f);
    }
}

/**
 * Throw the `"data"` error for a stream `archive` refused, in the deck's
 * words: unpacked again with special files skipped, a stream that then
 * reads held a link, device or FIFO.
 *
 * @param stream {bytes} the tar stream
 * @param most {int} the cap
 * @param what {string} the operation, for the message
 * @param why {string} what `archive` said
 * @throws {SshError} kind "ssh" (reason "data"), always
 */
func unusable(stream as bytes, most as int, what as string, why as string) {
    def special as bool init false;
    try {
        archive.unpack(
            "tar",
            $stream,
            archive.UnpackOptions{
                maxTotalBytes: $most,
                maxEntryBytes: $most,
                maxEntries: MAX_FILES,
                skipSpecial: true
            });
        $special = true;
    } catch (e) {
        $special = false;
    }
    if ($special) {
        fail(
            "data",
            $what + ": the stream holds a symbolic link, device or FIFO, " +
                "which download refuses");
    }
    fail("data", $what + ": unusable tar stream: " + cleaned($why, 300));
}

/**
 * Make a fresh remote directory with `mktemp -d` (mode 0700, named
 * `jennifer-ssh.` and ten random characters) under a base: `""` for the
 * remote `$TMPDIR` (else `/tmp`), `"$NAME"` for the directory a remote
 * environment variable names (`"$SCRATCH"` on a cluster; read with
 * `printenv` in the remote shell, which for a non-interactive command may
 * not have read the login profile), or an absolute path.
 *
 * @param h {Host} the host
 * @param base {string} `""`, `"$NAME"` or an absolute path
 * @return {Workspace} the workspace
 * @throws {SshError} kind "ssh": reason "input" for a refused base, "exit" if the variable is
 *   unset or empty or `mktemp` fails, "ssh" for exit 255, "data" if `mktemp` printed something that
 *   is not such a directory
 * @throws {Error} kind "timeout" past the host's deadline
 * @example
 *   def ws as ssh.Workspace init ssh.workspace($h, "$SCRATCH");
 *   defer ssh.cleanup($ws);
 */
export func workspace(h as Host, base as string) as Workspace {
    def mode as string init "path";
    def value as string init $base;
    if ($base == "") {
        $mode = "tmp";
    } elseif (strings.startsWith($base, "$")) {
        $mode = "var";
        $value = $base[1..];
        if (not regex.matches(VARIABLE, $value)) {
            fail("input", "a workspace base variable is $ and a name, got " + shown($base));
        }
    } elseif (not strings.startsWith($base, "/")) {
        fail("input", "a workspace base is \"\", $NAME or an absolute path, got " + shown($base));
    }
    def argv as list of string init ["sh", "-c", MKTEMP_SCRIPT, "sh", $mode, $value];
    def r as os.BytesResult init runRemote($h, $argv, NO_INPUT);
    def what as string init $h.destination + ": make a workspace";
    if ($r.exitCode == 3 and len($r.stdout) == 0) {
        def why as string init "the base is empty";
        if ($mode == "var") {
            $why = "the remote variable " + $value + " is not set";
        }
        failWith("exit", $what + ": " + $why, 3, lenient($r.stderr));
    }
    if ($r.exitCode != 0) {
        failed($what, $r, true);
    }
    def made as string init strings.trim(text($r.stdout, "standard output", $what));
    if (not regex.matches(WORKSPACE_PATH, $made) or regex.matches(CONTROL, $made) or
        regex.matches(REMOTE_UNSAFE, $made)) {
        fail(
            "data",
            $what + ": mktemp printed " + shown($made) +
                ", not an absolute jennifer-ssh directory");
    }
    return Workspace{host: $h, path: $made};
}

/**
 * Remove a workspace and everything in it (`rm -rf`). Only a path shaped
 * like one `workspace` made is accepted; one that is already gone is not
 * an error.
 *
 * @param ws {Workspace} the workspace
 * @return {null} nothing
 * @throws {SshError} kind "ssh": reason "input" for a path `workspace` would not have made, "exit"
 *   if `rm` fails, "ssh" for exit 255
 * @throws {Error} kind "timeout" past the host's deadline
 */
export func cleanup(ws as Workspace) as null {
    if (not regex.matches(WORKSPACE_PATH, $ws.path) or regex.matches(CONTROL, $ws.path) or
        regex.matches(REMOTE_UNSAFE, $ws.path)) {
        fail("input", "not a workspace path: " + shown($ws.path));
    }
    output($ws.host, ["rm", "-rf", "--", $ws.path]);
}
