<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# One login: ControlMaster

Each `run` logs in anew. A ControlMaster keeps one authenticated connection
open on a Unix socket, and every call that names the socket runs as a
session inside it: no new login, no new key exchange (ten `true` calls took
85 ms through a master and 1.3 s without, against a local `sshd`). A
cluster that asks for a one-time password at every login asks once.

## Opening one

```jennifer
use io;

def m as ssh.Master init ssh.openMaster(ssh.Host{destination: "ada@hpc.example.org"}, true);
defer ssh.closeMaster($m);
io.printf("%s", ssh.output($m.host, ["hostname"]));
io.printf("%s", ssh.output($m.host, ["squeue", "--me"]));
```

`openMaster(h, prompt)` makes a private directory (mode 0700) in the local
temporary directory, then runs

```text
ssh <host options> -o ControlMaster=yes -o ControlPath=<dir>/s \
    -o ControlPersist=no -f -N -T -- <destination>
```

`-f` sends the master to the background once the login is done; the call
returns when it is, after `-O check` confirms the master answers. Use
`$m.host` (the host with `control` set) for every call that should share
the login: `run`, `output`, `put`, `get`, `upload`, `download`,
`workspace`, `cleanup`.

| `prompt` | Login |
|---|---|
| `false` | `BatchMode=yes`, as every other call: keys, agent, Kerberos |
| `true` | `BatchMode=no`: OpenSSH may ask for a password, passphrase or one-time code, on the terminal (`/dev/tty`) or through `SSH_ASKPASS`, never on the program's stdin. The login then runs in the program's own process group, the one that can read the terminal |

The login has the host's command deadline (`timeoutMs`, 60 s by default);
raise it for a login that waits for a code from a phone. A socket path is
limited to 86 bytes (a Unix socket holds 104 on macOS™, and `ssh` binds a
name 17 bytes longer first); a longer temporary directory is refused, so
set `TMPDIR` shorter.

## A socket the user opened

The master can come from outside the program, for instance one the user
opened before running it:

```sh
ssh -M -S ~/.ssh/hpc.sock -fN ada@hpc.example.org
```

```jennifer
use os;

def h as ssh.Host init ssh.Host{
    destination: "ada@hpc.example.org",
    control: os.homeDir() + "/.ssh/hpc.sock"
};
def r as os.Result init ssh.run($h, ["sinfo"]);
```

A host with `control` set passes `ControlMaster=no` and the `ControlPath`,
so a call never turns into a master itself. A call refuses to run while the
socket file is missing (reason `"input"`): OpenSSH would otherwise log in
again on its own, which a one-time-password host cannot answer under
`BatchMode`. A master that died and left its socket behind makes the call
fail with exit 255 (reason `"ssh"`). `checkMaster(h)` asks the master
(`-O check`) and returns false for a missing socket or no answer.

## Closing

`closeMaster(m)` sends `-O exit` and removes the directory the deck made.
A master that is already gone is no error, so it fits a `defer`; it also
runs to its end when the task is cancelled. A
`Master` the deck did not open (`dir` `""`, as in
`ssh.Master{host: $h, socket: $sock, dir: ""}`) is stopped and nothing is
removed; a `Master` whose `dir` is not the socket's own `jssh-` directory
is refused. A master still answering after `-O exit` throws reason
`"ssh"` and keeps its directory.

A master the program never closes runs on until the connection drops or
the host ends it; its socket directory stays in the temporary directory.
