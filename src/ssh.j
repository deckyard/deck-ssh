# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0
# pragma-jennifer-capability: exec

/**
 * A driver for the system OpenSSH client (`ssh`, `scp`), not an SSH
 * implementation: keys, the agent, `~/.ssh/config`, `ProxyJump`,
 * certificates, FIDO keys and Kerberos all come from OpenSSH unchanged.
 *
 * A remote argument list is quoted for the remote POSIX shell word by word;
 * a word the quoting cannot carry safely (a control character, `\`, `!`) is
 * refused. `BatchMode=yes` and `StrictHostKeyChecking=yes` by default, so a
 * prompt fails instead of hanging and a host key is never accepted
 * silently. Every call has a deadline and a cap on what it reads; exit 255,
 * OpenSSH's own failure, is an `SshError` apart from the remote program's
 * exit code.
 *
 * | topic | covers |
 * | --- | --- |
 * | `core` | `Host`, the checks, quoting, the `ssh` command line, `run`, `output`, errors |
 * | `master` | ControlMaster: `openMaster`, `checkMaster`, `closeMaster` |
 * | `files` | `put` / `get` (scp), `upload` / `download` (tar), `workspace` / `cleanup` |
 *
 * @module ssh
 * @see https://man.openbsd.org/ssh
 * @example
 *   def h as ssh.Host init ssh.Host{destination: "ada@login.example.org"};
 *   def r as os.Result init ssh.run($h, ["uname", "-a"]);
 *   io.printf("%d %s", $r.exitCode, $r.stdout);
 */
use archive;
use convert;
use encoding;
use fs;
use lists;
use maps;
use math;
use os;
use path;
use regex;
use strings;
use time;

include "topics/core.j";
include "topics/master.j";
include "topics/files.j";
