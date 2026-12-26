<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# Hosts and commands

## A host

A `Host` is a struct whose fields have defaults: only `destination` must be
named, as `ssh` takes it, `[user@]host` (a host name, an alias from
`~/.ssh/config`, an IPv4 address or an unbracketed IPv6 address). Every
call checks the whole `Host` before anything runs and refuses a value it
cannot pass on safely (reason `"input"`). A changed copy is a copy with a
field set.

```jennifer
def h as ssh.Host init ssh.Host{
    destination: "ada@hpc.example.org",
    port: 2222,
    jump: "ada@gateway.example.org",
    identity: "/home/ada/.ssh/id_hpc",
    options: {"ConnectTimeout": "10"}
};
def slow as ssh.Host init $h;
$slow.timeoutMs = 600000;
```

| Field | Default | `ssh` option | Refused |
|---|---|---|---|
| `destination` | (required) | the destination after `--` | empty, a leading `-`, anything but letters, digits, `. _ -`, one `@` (and `:` in IPv6) |
| `port` | 0, `ssh`'s choice | `-p` (`-P` for `scp`) | outside 0 to 65535 |
| `identity` | `""` | `-i`, `%` doubled | a control character, `${` (OpenSSH expands it) |
| `jump` | `""` | `-J` | a leading `-`, white space, quotes, a control character |
| `options` | `{}` | `-o KEY=VALUE` each | a refused keyword (below), an empty value, a control character |
| `control` | `""` | `-o ControlMaster=no -o ControlPath=...` | white space, quotes, a control character, `${` |
| `hostKeys` | `"yes"` | `-o StrictHostKeyChecking=...` | anything but `"yes"` and `"accept-new"` |
| `config` | `""`, `~/.ssh/config` | `-F` | a control character |

`options` refuses these keywords in any case spelling:

| Keywords | Why |
|---|---|
| `BatchMode`, `StrictHostKeyChecking`, `ControlMaster`, `ControlPath`, `ControlPersist`, `RequestTTY`, `SessionType`, `StdinNull`, `ForkAfterAuthentication`, `RemoteCommand` | the deck sets them (`hostKeys`, `control`) |
| `Port`, `IdentityFile` (and `IdentityFile2`), `ProxyJump` | a field carries them, with its own check |
| `ProxyCommand`, `LocalCommand`, `PermitLocalCommand`, `KnownHostsCommand`, `XAuthLocation` | they run a local program the value names |
| `PKCS11Provider`, `SmartcardDevice` (its old name), `SecurityKeyProvider` | they load a local library |
| `UserKnownHostsFile`, `GlobalKnownHostsFile`, `VerifyHostKeyDNS`, `NoHostAuthenticationForLocalhost` | they change which host keys are trusted |
| `Host`, `Match`, `Include` | config blocks and files, not options (`config` names a file) |

The deck's options come first on the command line, and OpenSSH keeps the
first value it reads, so a `Host` line in `~/.ssh/config` cannot override
`BatchMode` or `StrictHostKeyChecking` either. A config file can still
name other known-hosts files or a `KnownHostsCommand`: it is the user's,
and the deck neither reads nor rewrites it.

Every call runs `ssh` with `BatchMode=yes`: a password, passphrase or
host-key question fails at once instead of waiting for an answer. Host keys
are checked against `known_hosts`. `hostKeys: "accept-new"` adds the key of
a host not listed yet; a changed key is refused under both policies.

## Quoting

`ssh` joins its arguments after the destination into one line for the
remote login shell, so an unquoted value is shell code there. The deck
quotes every word in single quotes (`'` written as `'\''`) and sends the
line as one argument:

| `argv` | the remote shell gets |
|---|---|
| `["ls", "-l", "my file"]` | `'ls' '-l' 'my file'` |
| `["echo", "$HOME", "*"]` | `'echo' '$HOME' '*'`: printed literally |
| `["printf", "%s", "it's"]` | `'printf' '%s' 'it'\''s'` |

A word that single quotes do not carry to every login shell is refused
(reason `"input"`) before anything runs:

| Refused | Why |
|---|---|
| control characters (C0, DEL, C1): NUL, newline, tab, ... | NUL cannot be in an argument; csh ends a quoted word at a newline |
| `\` | fish reads it inside single quotes |
| `!` | csh expands history inside single quotes |

A line longer than `MAX_COMMAND` bytes is refused too; send long input on
stdin. Shell syntax is still available on purpose, as a word of `sh -c`:

```jennifer
def r as os.Result init ssh.run($h, ["sh", "-c", 'cd "$1" && make', "sh", "/srv/build"]);
```

`quote` and `commandLine` are exported for callers that build lines
themselves; `commandFor` returns the whole local argument list `run` uses,
for a caller that starts `ssh` with `os.spawn`.

## Running

| Function | stdin | Returns |
|---|---|---|
| `run(h, argv)` | empty | `os.Result`, text checked as UTF-8 |
| `runInput(h, argv, stdin)` | the string | `os.Result` |
| `runBytes(h, argv, stdin)` | the bytes, empty for none | `os.BytesResult`, unchecked |
| `output(h, argv)` | empty | stdout as `string`; any non-zero exit throws |

A remote program's non-zero exit is data: `run` returns it in `exitCode`
with both streams. Exit 255 is OpenSSH's own (no connection, a refused
login or host key, a master that is gone) and throws an `SshError` with
reason `"ssh"`; a remote program that exits 255 itself cannot be told apart
from it. `output` throws reason `"exit"` for any other non-zero exit, with
the last line of the error output in the message.

```jennifer
use strings;

def id as string init strings.trim(ssh.output($h, ["sbatch", "--parsable", "job.sh"]));
```

Stdin reaches `ssh` through a pipe (`os.SpawnOptions.input`); it is never
written to a file or put on a command line. Both output streams go to files
only their owner can read (mode 0600) in a private temporary directory
(mode 0700), removed after the call.

## Deadlines and caps

| Field | 0 means | Applies to |
|---|---|---|
| `timeoutMs` | `DEFAULT_TIMEOUT_MS`, 60 s | commands, master calls, `workspace`, `cleanup` |
| `transferTimeoutMs` | `DEFAULT_TRANSFER_TIMEOUT_MS`, 1 hour | `put`, `get`, `upload`, `download` |
| `maxOutput` | `DEFAULT_MAX_OUTPUT`, 16 MiB | each output stream of a command, at most `MAX_READ` |
| `maxFetch` | `DEFAULT_MAX_FETCH`, 64 MiB | the file of `get`, the stream of `download` (at most `MAX_READ`) |

`math.MAX_INT` means no deadline, no cap on `get`, and `MAX_READ` (256 MiB,
the most the deck holds in memory) for an output stream and a `download`; a
negative value is refused. At the deadline the call throws `"timeout"`;
past a cap, `"limit"`. Either way the local `ssh` (its whole process group,
a `ProxyJump` client too) gets SIGTERM, then SIGKILL once its leader ended
or two seconds later, so a member that ignores SIGTERM is killed too. The
remote program is not signalled: without a terminal it runs on, at most
until it writes to the closed connection, so a program that must not
outlive the call needs its own limit (`timeout 600 make`). A cancelled task
stops `ssh` the same way and stays kind `"cancelled"`. A deferred call
(`defer ssh.closeMaster($m);`, `defer ssh.cleanup($ws);`) still runs to its
end in a cancelled task, under its usual deadline.

```jennifer
def quick as ssh.Host init $h;
$quick.timeoutMs = 5000;
$quick.maxOutput = 65536;
def up as os.Result init ssh.run($quick, ["uptime"]);
```

## Checking a host, running locally

| Function | Does |
|---|---|
| `checkHost(h)` | the checks every call makes on a `Host`, without running anything |
| `runLocal(argv, opts?)` | a program on this machine with the deck's deadline, caps and process-group stop |

A deck that keeps a `Host` in its own struct checks it up front with
`checkHost`. `runLocal` serves a deck with a local and a remote backend
(`@skiffyard/slurm`): the program is a bare name looked up on `PATH` (one
with a `/` is refused, reason `"input"`; missing: reason `"start"`), the
words go to it unchanged (no shell, only NUL refused), and both streams are
captured under the same deadline and cap rules as a command. A
`LocalOptions` sets `input` (bytes for stdin, empty for none), `timeoutMs`
and `maxOutput`, each 0 for the default; left out, it is all defaults. The
exit code is returned unchecked; 255 means nothing special here.

```jennifer
def r as os.BytesResult init ssh.runLocal(
    ["squeue", "--version"],
    ssh.LocalOptions{timeoutMs: 10000});
```
