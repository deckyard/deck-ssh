# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

/**
 * White-box tests: jennifer test src/ssh_test.j (from the deck root)
 *
 * No test needs a network or an SSH server. A fake `ssh` and `scp` (POSIX
 * sh) stand in: they record each argument list and either replay a canned
 * answer or act on this machine (the fake `ssh` hands the remote command
 * line to `sh -c`, the fake `scp` copies with `cp`), so quoting, stdin, tar
 * streams and `mktemp` run for real. The quoting is also checked against
 * every POSIX shell found on PATH. Both fakes live in
 * `topics/fixtures/fake_test.j`, inside src/, because jvc runs the overlays
 * from a copy of src/ alone. The topic overlays are fragments spliced in
 * here, not standalone suites.
 */
use task;
use testing;

include "topics/core_test.j";
include "topics/master_test.j";
include "topics/files_test.j";
