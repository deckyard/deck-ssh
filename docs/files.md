<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# Files and workspaces

| Function | How | Names |
|---|---|---|
| `put(h, local, remotePath)` | `scp` | remote path from a safe set (below) |
| `get(h, remotePath, local)` | `scp` | remote path from a safe set |
| `upload(h, localDir, remoteDir)` | local `tar -c`, `ssh` to `tar -x` | any |
| `download(h, remoteDir, localDir, patterns)` | `ssh` to `tar -c`, unpacked here | any |

A relative remote path is under the remote home directory (a `CDPATH` set
there is not used); a remote path is quoted, so `~` is not expanded (write `results`, not `~/results`). A relative
local path is made absolute against the working directory, so `scp` never
reads a `:` in it as a host. Transfers have the host's transfer deadline
(`transferTimeoutMs`, one hour by default).

## Single files: put and get

```jennifer
ssh.put($h, "job.sh", "jobs/job.sh");
ssh.get($h, "jobs/slurm-42.out", "slurm-42.out");
```

`scp` runs with the host's options (the port as `-P`), `-q` and `--`. It
speaks SFTP since OpenSSH 9.0; older ones, and `scp -O`, run `scp` on the
host through the remote shell. A remote path is limited to what both read
alike: letters, digits and `. _ / + = @ % , -`, not starting with `-` (no
spaces, quotes, globs or `~`). `upload` and `download` take any name.

`get` writes to a temporary file beside the target and renames it into
place once complete, so a failed or stopped copy leaves the target as it
was. A copy growing past the host's fetch cap (`maxFetch`, 64 MiB by
default; `math.MAX_INT` for none) is stopped and throws `"limit"`. A
target that cannot be written is reason `"local"`.

## Directories: upload and download

```jennifer
ssh.upload($h, "inputs", "runs/42");
def got as list of string init ssh.download($h, "runs/42", "results", ["*.out", "logs"]);
```

`upload` packs the local directory's contents with the local `tar` into a
file in a private temporary directory, then feeds that file to the stdin
of one `ssh` running

```text
sh -c 'mkdir -p -- "$1" && cd -- "$1" && exec tar -xof -' sh <remoteDir>
```

(a relative directory as `./<remoteDir>`).

The remote directory is created with its parents; `-o` makes the remote
user own what is unpacked. Modes, empty directories and symbolic links go
as `tar` carries them.

`download` runs `tar -c` in the remote directory over the files its
patterns match, through one `ssh`, and unpacks the stream here:

| Pattern | Fetches |
|---|---|
| `"."` | the whole directory |
| `"*.out"` | the matching files (remote `sh` globbing, no field splitting) |
| `"results"` | a subdirectory and everything in it |

A pattern that matches nothing is skipped; nothing matched returns an empty
list. Patterns may overlap: a file several of them match is fetched once. A download never reads outside the remote directory:

| Refused or skipped | Where | Why |
|---|---|---|
| an absolute pattern, a `..` segment | here, reason `"input"` | it names a path outside |
| a segment that is a glob able to match `.` or `..` (`.?`, `.*`, `.[.]`, `[.][.]`) | here, reason `"input"` | dash expands `.?` to `..`; for dot files write `.[a-zA-Z0-9_]*` |
| a name with a `..` component, or a `.` component a glob made | on the host, skipped | the remote shell's globbing, whatever it is |
| a name under a symbolic link (`link/file`) | on the host, skipped | `tar` would read through the link |

The stream is capped at the host's fetch cap (`math.MAX_INT`: `MAX_READ`,
as it is held in memory) and at `MAX_FILES` members, and is unpacked by
Jennifer's `archive` library, which refuses absolute names and `..`. A
symbolic link, device or FIFO anywhere in it is refused (reason `"data"`),
so is a name with a control character. Regular files are written with
their mode plus owner read and write; empty directories are not created. A
local write that fails is reason `"local"`; then, and in a cancelled task,
the files the call wrote are removed again. The result lists the files written, relative to the
local directory, sorted.

## Workspaces

```jennifer
def ws as ssh.Workspace init ssh.workspace($h, "$SCRATCH");
defer ssh.cleanup($ws);
ssh.upload($ws.host, "inputs", $ws.path);
```

`workspace(h, base)` runs `mktemp -d` on the host and returns its path in a
`Workspace`. The directory has mode 0700 and is named `jennifer-ssh.` and
ten random characters.

| `base` | Directory under |
|---|---|
| `""` | the remote `$TMPDIR`, else `/tmp` |
| `"$NAME"` | the directory the remote variable `NAME` holds (`printenv`); unset or empty throws reason `"exit"` |
| an absolute path | that path |

A variable comes from the environment of a non-interactive remote command,
which may not have read the login profile: a cluster that sets `$SCRATCH`
in `/etc/profile.d` alone shows it only to a login shell. Read it then
with `ssh.output($h, ["bash", "-lc", "printenv SCRATCH"])` and pass the
path.

`cleanup(ws)` runs `rm -rf -- <path>`. It accepts only an absolute path
whose last part is `jennifer-ssh.` and ten letters or digits, as
`workspace` makes; one already gone is not an error.
