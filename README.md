# @deckyard/ssh

[![test](https://github.com/deckyard/deck-ssh/actions/workflows/test.yml/badge.svg)](https://github.com/deckyard/deck-ssh/actions/workflows/test.yml)
[![Documentation](https://img.shields.io/badge/docs-github%20pages-blue)](https://deckyard.github.io/deck-ssh/)
[![release](https://img.shields.io/github/v/release/deckyard/deck-ssh)](https://github.com/deckyard/deck-ssh/releases/latest)

Remote commands and files for a [Jennifer](https://jennifer-lang.dev/)
program through the system OpenSSH client (`ssh`, `scp`): an argument list
quoted for the remote shell word by word, stdin, deadlines and output caps,
exit 255 told apart from the remote program's exit, `BatchMode=yes` and
strict host keys by default, one login shared through ControlMaster, files
with `scp`, directories as tar streams, and remote `mktemp -d` workspaces.
Keys, the agent, `~/.ssh/config`, `ProxyJump`, certificates, FIDO keys and
Kerberos come from OpenSSH unchanged.

**[Documentation](https://deckyard.github.io/deck-ssh/)**

## Install

```sh
jvc add @deckyard/ssh
```

This vendors the deck to `vendor/deckyard/ssh/`. Without `jvc`, unpack the
`src/` subtree of a release archive (`deckyard-ssh-<version>.tar.gz`) there.

## Usage

```jennifer
use io;
use os;

import "@deckyard/ssh/" as ssh;

def m as ssh.Master init ssh.openMaster(ssh.Host{destination: "ada@hpc.example.org"}, true);
defer ssh.closeMaster($m);
def ws as ssh.Workspace init ssh.workspace($m.host, "$HOME");
defer ssh.cleanup($ws);
ssh.upload($m.host, "inputs", $ws.path);
def r as os.Result init ssh.run($m.host, ["sh", "-c", 'cd "$1" && ./run.sh > out.txt', "sh",
    $ws.path]);
io.printf("exit %d\n", $r.exitCode);
def got as list of string init ssh.download($m.host, $ws.path, "results", ["*.txt"]);
```

## Requirements

Jennifer 0.31.0 or newer, the default binary (capability `exec`; not
`jennifer-tiny`). `ssh` and `scp` from OpenSSH and `tar` on `PATH` here; a POSIX login shell, `tar` and `mktemp` on the host. Linux™, macOS™
or another Unix. Logins without a prompt (keys, agent, Kerberos), except
`openMaster` with `prompt`, and the host's key in `known_hosts`.

## Development

```sh
tools/check-all.sh                   # the full gate, as CI runs it
jennifer test src/ssh_test.j         # the test overlays (a fake ssh and scp)
SSH_GATE=1 tools/check-extra.sh      # against a real sshd in Docker
tools/check-docs.sh                  # docs against the code
tools/pack.sh dist                   # build the release archive
```

## Licence

LGPL-3.0-only, see [LICENSE](LICENSE). Copyright (C) 2026 mplx &lt;mplx@jennifer-lang.dev&gt;.

`tools/check-headers.sh` checks every source file's SPDX header against
`deck.toml`.

## Trademarks

Linux™ is the registered trademark of Linus Torvalds. macOS™ is a trademark
of Apple Inc. Docker™ is a trademark of Docker, Inc. Other product and
company names may be trademarks of their respective owners. They are used
only to identify the products this deck works with. This deck is an
independent project, not affiliated with, sponsored or endorsed by them.
