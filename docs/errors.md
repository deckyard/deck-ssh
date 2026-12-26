<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# Errors

Every error of kind `"ssh"` is an `ssh.SshError`: `kind`, `message`
(starting `ssh: `), then `reason`, `exitCode` and `stderr`. Read the fields
once the kind matches; never the message.

| `reason` | When | `exitCode` |
|---|---|---|
| `"input"` | a value refused before anything ran: a bad destination or option, a word the quoting cannot carry, a download pattern that could leave the directory, a local program named with a `/`, a missing local file, a missing control socket | 0 |
| `"start"` | `ssh`, `scp` or `tar` (`runLocal`: the program) is not on `PATH` or cannot start | 0 |
| `"ssh"` | OpenSSH failed: exit 255 from `ssh` or `scp` (no connection, refused login or host key, a dead master) | 255 |
| `"exit"` | a program exited non-zero where the call needs success: `output`, the remote or local `tar`, `scp`, `mktemp`, `rm` | its code |
| `"data"` | what came back is unusable: output not UTF-8 (`run`; use `runBytes`), a stream that is not tar, a link, device or FIFO or a control character in it, an odd `mktemp` answer | 0 |
| `"local"` | a local file or directory could not be made, written, read or renamed: a scratch directory, a stream file, `get`'s target, a `download` file (the files that call wrote are removed again) | 0 |

`stderr` holds the failed program's error output, cut to 4096 characters;
the message ends with its last line, where OpenSSH says why:
`ssh: ada@hpc: hostname: ssh failed (exit 255): Host key verification failed.`

`run` and `runBytes` do not throw for a non-zero exit other than 255: it
is the remote program's result.

Other kinds pass through unchanged:

| Kind | When |
|---|---|
| `"timeout"` | the host's deadline passed; `ssh` was stopped |
| `"limit"` | an output stream, a fetched file or stream passed its cap, or a `download` passed `MAX_FILES` |
| `"cancelled"` | the task running the call was cancelled; `ssh` was stopped |

```jennifer
use io;

try {
    ssh.output($h, ["sbatch", "--parsable", "job.sh"]);
} catch (e) {
    if ($e.kind == "ssh" and $e.reason == "ssh") {
        io.printf("cannot reach the cluster: %s\n", $e.message);
    } elseif ($e.kind == "ssh" and $e.reason == "exit") {
        io.printf("sbatch refused the job (exit %d)\n", $e.exitCode);
    } else {
        throw $e;
    }
}
```

A helper that takes a caught error declares it `ssh.SshError`, not `Error`:
a struct is not accepted where `Error` is declared. Match the kind first.
