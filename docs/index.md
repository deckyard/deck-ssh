<!-- SPDX-License-Identifier: LGPL-3.0-only -->
<!-- SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev> -->

# @deckyard/ssh

Remote commands and files from a Jennifer program through the system
OpenSSH client (`ssh`, `scp`). The deck is a driver, not an SSH
implementation: keys, the agent, `~/.ssh/config`, `ProxyJump`,
certificates, FIDO keys and Kerberos work as they do for `ssh` itself.

- **Commands**: an argument list quoted for the remote shell word by word,
  stdin, a deadline, caps on the output, the exit code and both streams in
  an `os.Result`; exit 255 (OpenSSH's own failure) as an error.
- **Safe defaults**: `BatchMode=yes` (a prompt fails instead of hanging),
  `StrictHostKeyChecking=yes` (`accept-new` on request; a changed key is
  always refused).
- **One login for many calls**: a ControlMaster the deck opens on a private
  socket, or one the user opened.
- **Files**: single files with `scp`, directories as one tar stream,
  remote `mktemp -d` workspaces.

## Requirements

| Needs | Why |
|---|---|
| Jennifer 0.31.0 or newer, the default binary | the `exec` capability (`jennifer-tiny` has none); struct field defaults, optional parameters, `os.spawn` input |
| `ssh` and `scp` (OpenSSH) on `PATH` | the client |
| `tar` here, a POSIX login shell, `tar` and `mktemp` on the host | transfers, workspaces |
| key, agent or Kerberos login, the host key in `known_hosts` | commands never prompt and no host key is accepted silently; only `openMaster` with `prompt` lets a login ask |

Linux™, macOS™ or another Unix here; the remote login shell must be POSIX
`sh` (sh, dash, bash, ksh, zsh), not fish or csh.

## Conventions

Snippets assume this import, and add the `use` lines they need:

```jennifer
import "@deckyard/ssh/" as ssh;
```

```jennifer
use io;
use os;

def h as ssh.Host init ssh.Host{destination: "ada@login.example.org"};
def r as os.Result init ssh.run($h, ["ls", "-l", "my file.txt"]);
io.printf("exit %d\n%s", $r.exitCode, $r.stdout);
```

## Guides

| Page | What it covers |
|---|---|
| [Hosts and commands](commands.md) | `Host`, quoting, `run`, `output`, stdin, deadlines and caps |
| [One login: ControlMaster](master.md) | `openMaster`, a socket the user opened, `closeMaster` |
| [Files and workspaces](files.md) | `put`, `get`, `upload`, `download`, `workspace`, `cleanup` |
| [Errors](errors.md) | `SshError`, its reasons, the generic kinds |

## Trademarks

Linux™ is the registered trademark of Linus Torvalds. macOS™ is a trademark
of Apple Inc. Docker™ is a trademark of Docker, Inc. Other product and
company names may be trademarks of their respective owners. They are used
only to identify the products this deck works with. This deck is an
independent project, not affiliated with, sponsored or endorsed by them.
