<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# ssh cheatsheet

Every export of `@deckyard/ssh`. Guides are listed in
[the introduction](index.md).

```jennifer
import "@deckyard/ssh/" as ssh;
```

An `h` argument is a `Host`, `argv` a remote program and its arguments.
Every failure is an `SshError` (kind `"ssh"`), except a reached deadline
(kind `"timeout"`), a reached cap (kind `"limit"`) and a cancelled task
(kind `"cancelled"`). See [Errors](errors.md).

## Constants

| Constant | Value | Meaning |
|---|---|---|
| `DEFAULT_TIMEOUT_MS` | `60000` | deadline of a command, a master call, `workspace`, `cleanup` |
| `DEFAULT_TRANSFER_TIMEOUT_MS` | `3600000` | deadline of `put`, `get`, `upload`, `download` |
| `DEFAULT_MAX_OUTPUT` | `16777216` | cap on each output stream of a command (16 MiB) |
| `DEFAULT_MAX_FETCH` | `67108864` | cap on what `get` and `download` fetch (64 MiB) |
| `MAX_READ` | `268435456` | largest output cap and `download` cap (256 MiB) |
| `MAX_FILES` | `100000` | most files one `download` writes |
| `MAX_COMMAND` | `65536` | longest remote command line, in bytes |

## Hosts

A `Host` is built as a literal: only `destination` must be named, every
other field has a default (see [Types](#host)).

```jennifer
def h as ssh.Host init ssh.Host{destination: "ada@hpc.example.org", port: 2222};
```

| Function | Returns | Does |
|---|---|---|
| `checkHost(h)` | `null` | refuse a host with a field the deck cannot pass on, as every call does |

## Commands

| Function | Returns | Does |
|---|---|---|
| `run(h, argv)` | `os.Result` | run and wait; a non-zero exit is in the result, exit 255 throws reason `"ssh"` |
| `runInput(h, argv, stdin)` | `os.Result` | `run` with text on stdin |
| `runBytes(h, argv, stdin)` | `os.BytesResult` | bytes in (empty for none) and out, unchecked |
| `output(h, argv)` | `string` | `run` that must exit 0; its stdout, else reason `"exit"` |
| `quote(word)` | `string` | one word in single quotes for the remote `sh`; refuses control characters, `\`, `!` |
| `commandLine(argv)` | `string` | every word quoted, joined by spaces |
| `commandFor(h, argv)` | `list of string` | the local `ssh` argument list `run` uses |
| `runLocal(argv, opts?)` | `os.BytesResult` | a local program (a bare name on `PATH`) with the same deadline, caps and stop; exit code unchecked |

## ControlMaster

| Function | Returns | Does |
|---|---|---|
| `openMaster(h, prompt)` | `Master` | log in once (`-fN`, `ControlMaster=yes`) on a socket in a private directory; `prompt` allows a password or one-time code |
| `checkMaster(h)` | `bool` | whether a master answers on `h.control` (`-O check`) |
| `closeMaster(m)` | `null` | `-O exit` and remove the deck's directory; a gone master is no error |

## Files

| Function | Returns | Does |
|---|---|---|
| `put(h, local, remotePath)` | `null` | one file up with `scp` |
| `get(h, remotePath, local)` | `null` | one file down with `scp`, renamed into place when complete, capped |
| `upload(h, localDir, remoteDir)` | `null` | a directory's contents as one tar stream; `remoteDir` is created |
| `checkPattern(p)` | `null` | the check `download` makes on each pattern: refuses absolute, `..` and globs that can match `.` or `..` |
| `download(h, remoteDir, localDir, patterns)` | `list of string` | remote globs as one tar stream, capped, links and names outside `remoteDir` refused; the files written |
| `workspace(h, base)` | `Workspace` | `mktemp -d` under `""` (remote `$TMPDIR`), `"$NAME"` or an absolute path |
| `cleanup(ws)` | `null` | `rm -rf` the workspace |

## Types

### `Host`

| Field | Default | Meaning |
|---|---|---|
| `destination as string` | (required) | `[user@]host`, an `ssh_config` alias or an address |
| `port as int` | `0` | `-p` (`-P` for `scp`), 0 for `ssh`'s own choice |
| `identity as string` | `""` | identity file for `-i`, `""` for none |
| `jump as string` | `""` | jump host for `-J`, `""` for none |
| `options as map of string to string` | `{}` | more `-o` options; the deck's own, `Port`, `IdentityFile`, `ProxyJump`, program-running, library-loading and known-hosts keywords refused |
| `control as string` | `""` | a running ControlMaster's socket, `""` for none |
| `hostKeys as string` | `"yes"` | `"yes"` or `"accept-new"` |
| `config as string` | `""` | config file for `-F`, `""` for `~/.ssh/config`, `"/dev/null"` for none |
| `timeoutMs as int` | `0` | deadline of commands, 0 the default, `math.MAX_INT` none |
| `transferTimeoutMs as int` | `0` | deadline of transfers, 0 the default, `math.MAX_INT` none |
| `maxOutput as int` | `0` | cap on each output stream, 0 the default, `math.MAX_INT` for `MAX_READ` |
| `maxFetch as int` | `0` | cap on `get` and `download`, 0 the default, `math.MAX_INT` none (`MAX_READ` on `download`) |

### `LocalOptions`

| Field | Default | Meaning |
|---|---|---|
| `input as bytes` | empty | stdin of the program, empty for none |
| `timeoutMs as int` | `0` | deadline, 0 the default, `math.MAX_INT` none |
| `maxOutput as int` | `0` | cap on each output stream, 0 the default, `math.MAX_INT` for `MAX_READ` |

### `SshError`

| Field | Meaning |
|---|---|
| `kind as string` | always `"ssh"` |
| `message as string` | `ssh: ` and what went wrong |
| `reason as string` | `"input"`, `"start"`, `"ssh"`, `"exit"`, `"data"` or `"local"` |
| `exitCode as int` | exit code for `"ssh"` and `"exit"`, else 0 |
| `stderr as string` | the failed program's error output, at most 4096 characters |

### `Master`

| Field | Meaning |
|---|---|
| `host as Host` | the host with `control` set; pass it to the calls |
| `socket as string` | the socket path |
| `dir as string` | its private directory, `""` for a master opened elsewhere |

### `Workspace`

| Field | Meaning |
|---|---|
| `host as Host` | the host it is on |
| `path as string` | absolute path ending in `jennifer-ssh.` and ten random characters |
