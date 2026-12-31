# Design

## Scope

`@deckyard/ssh` drives the system OpenSSH client: remote commands, a shared
login through ControlMaster, single files with `scp`, directories as tar
streams, and remote `mktemp -d` workspaces. It is a driver, not an SSH
implementation, so authentication (keys, the agent, certificates, FIDO
keys, Kerberos), `~/.ssh/config`, `ProxyJump` and host-key handling are
OpenSSH's, unchanged.

It is the layer other decks reach a host through: the `slurm` deck (a
command layer over `ssh`, a user-opened master for one-time-password
clusters, workspaces under `$SCRATCH`, fetching results by pattern), then
`virtualbox`'s `remote` prefix and `docker`'s `ssh://` addresses.

Not in scope:

- **An SSH implementation in Jennifer.** OpenSSH is everywhere the deck
  runs and carries the authentication methods users already set up.
- **Interactive sessions, terminals, port forwarding, `ssh -W`.** A
  child's streams as a connection need `os.spawn` with a socket pair
  (M33.16); `commandFor` gives such a caller the argument list.
- **Non-POSIX login shells** (fish, csh): the quoting assumes POSIX `sh`
  on the far end.
- **`jennifer-tiny`.** It has no `exec` capability.

## Decisions

- **One quoted line.** `ssh` joins its arguments after the destination with
  spaces and hands the result to the remote login shell, so the deck sends
  one argument: every word in single quotes, `'` as `'\''`. A word with a
  control character, `\` or `!` is refused: NUL cannot be in an argument,
  csh ends a quoted word at a newline, fish reads `\` and csh `!` inside
  single quotes. These are `virtualbox`'s `remote` rules (it also refuses
  control characters in every argument), so moving `remote` onto this deck
  changes nothing its callers see. Shell syntax stays available as a word
  of `sh -c`, with values as positional parameters. The deck's own remote
  scripts (unpack, pack, `mktemp`) are written without `\` and `!`, so
  they pass the same check.
- **Safe defaults that cannot be overridden.** `BatchMode=yes` and
  `StrictHostKeyChecking=yes` come first on the command line, and OpenSSH
  keeps the first value it reads, so neither a `-o` from the caller nor
  `~/.ssh/config` can loosen them. `options` refuses those keywords, the
  others the deck manages (control socket, terminal, forking,
  `RemoteCommand`), the ones a field carries with its own check (`Port`,
  `IdentityFile` and its old name `IdentityFile2`, `ProxyJump`), those that
  run a local program (`ProxyCommand`, `LocalCommand`, `PermitLocalCommand`,
  `KnownHostsCommand`, `XAuthLocation`) or load a local library
  (`PKCS11Provider`, its old name `SmartcardDevice`, `SecurityKeyProvider`)
  and those that change the trusted host keys (`UserKnownHostsFile`,
  `GlobalKnownHostsFile`, `HostKeyAlias`, `VerifyHostKeyDNS`,
  `NoHostAuthenticationForLocalhost`), in any case spelling. Options that
  only start OpenSSH's own helpers (`ForwardX11`, `AddKeysToAgent`) are
  allowed. `accept-new` is the only other host-key policy: nothing in the
  deck accepts a changed key. A config file (`config`, or `~/.ssh/config`)
  is the user's and may name other known-hosts files; the deck does not read
  it, so the guarantee covers what the deck passes, not what that file says.
- **Exit 255 is OpenSSH's.** `run` returns any other exit code as the
  remote program's result and throws reason `"ssh"` for 255. A remote
  program that exits 255 cannot be told apart; the convention is
  OpenSSH's own.
- **Streams to files, polled.** `ssh` runs through `os.spawn` with
  stdout and stderr redirected to files (mode 0600) in a private temporary
  directory (mode 0700), as a process group leader. The call polls (1 to 64 ms backoff) for the
  exit, the deadline and the size of each file. Files, rather than the
  in-memory capture, let a cap other than the library's 16 MiB stop the
  program while it writes, and let a ControlMaster that forks into the
  background keep its descriptors without holding the call. At a deadline,
  a cap or any error the group gets SIGTERM and, once the leader ended or
  two seconds later, SIGKILL whatever the leader did: a member that ignores
  SIGTERM (a `ProxyJump` child, a background job) does not outlive the
  call.
- **Cancellation.** A cancelled task throws `"cancelled"` at every loop
  checkpoint and sleep, except that loops in deferred calls run on. A poll
  whose sleep throws therefore waits on a short `sleep` child instead
  (`os.run` is no checkpoint): the loop then ends a normal call, while the
  stop of a process group and a deferred `closeMaster` or `cleanup` poll on
  to their end. `openMaster` stops the master it logged in when it fails or
  is cancelled afterwards, so none runs on without its socket.
- **A login that asks stays in the foreground group.** Only the terminal's
  foreground process group can read it; `ssh` in a group of its own would be
  stopped (SIGTTIN) at the prompt. `openMaster` with `prompt` therefore runs
  it in the program's group, and a deadline signals that one process.
- **Stdin through a pipe.** `os.SpawnOptions.input` feeds the bytes to
  `ssh`; `upload` gives the packed tar file as `stdin`. Nothing is written
  to disk for a command's input. A program is a bare name looked up on
  `PATH` first, so a missing `ssh` is reason `"start"`, never an exit 127
  that could be the remote shell's; a name with a `/` is refused.
- **ControlMaster in a private directory.** `openMaster` makes a 0700
  directory and binds `<dir>/s` with `ssh -fN`, waits for the login and
  confirms with `-O check`. Calls through any socket pass
  `ControlMaster=no`, so a call never becomes a master, and refuse to run
  while the socket is missing, since OpenSSH would otherwise log in again
  by itself. `closeMaster` removes only a directory whose name and socket
  match what `openMaster` made.
- **`scp` for single files, with a narrow path set.** OpenSSH 9.0 made
  `scp` speak SFTP; older clients and `scp -O` pass the remote path
  through the remote shell. A path of letters, digits and
  `. _ / + = @ % , -` reads the same in both, so the deck neither quotes
  nor guesses the protocol. Anything else goes through `upload` and
  `download`. `get` writes beside the target and renames, so the target is
  either the old file or the whole new one.
- **Tar streams, unpacked by Jennifer.** `upload` uses the local and the
  remote `tar` (`-o`, so the remote user owns the files). `download`
  unpacks with the `archive` library instead of the local `tar`: it
  refuses absolute names, `..` and links, takes size and count caps, and
  behaves the same whatever `tar` the host has. Download patterns are
  globbed by the remote `sh` with an empty `IFS`, so a name with spaces
  is one name; unmatched patterns are skipped. The `archive` library
  refuses a name that occurs twice, so with several patterns the script
  drops a name another pattern, or a directory another pattern gave, already
  covers.
- **A relative remote directory starts with `./`.** `cd` would look a bare
  name up in an exported `CDPATH` and print the directory it found into the
  tar stream, and would read `-` as the previous directory.
- **A download stays in its directory.** dash expands `.?` to `..`, and
  GNU `tar` strips a leading `../` from a member name but still reads the
  file, so a pattern could fetch the directory's parent or `/`. Patterns
  with a `..` segment, or a segment that is a glob able to match `.` or
  `..`, are refused before anything runs, and the remote script skips any
  name with a `..` component, a `.` component a glob made, or a parent
  that is a symbolic link, whatever the shell's globbing does.
- **A download writes only what was asked for.** The host makes the tar
  stream, so a wrong or compromised one could add any file (a `.bashrc`, a
  script beside the results). Every member must match a pattern, or lie
  below a name that does, or the whole stream is refused before a file is
  written. The match is a little wider than a shell's, so no honest transfer
  fails over a locale: `?` and a bracket expression pass any one character.
  The pattern `.` asks for everything.
- **Workspaces.** `mktemp -d` under a literal absolute path, the remote
  `$TMPDIR`, or a variable read with `printenv` in the remote shell. The
  name has a fixed shape (`jennifer-ssh.` and ten characters), which
  `workspace` checks on the answer and `cleanup` checks before `rm -rf`.
- **A struct with defaults, no builders.** Every `Host` field but
  `destination` declares its default (0.31.0), so a literal names only
  what it changes, and every call checks the whole struct. `runLocal`
  takes an optional `LocalOptions`. Deadlines and caps live on the `Host`
  (0 the default, `math.MAX_INT` none or the largest the deck holds); a
  call that needs other limits takes a changed copy.
- **The machinery is exported.** `runLocal` runs a local program through
  the same deadline, caps and process-group stop as `ssh`, and `checkHost`
  is the check every call makes, so a deck with a local and a remote
  backend (`slurm`) needs no copy of either.
- **Topics layout.** `src/ssh.j` includes `core`, `master` and `files`,
  each with its overlay.

## Errors

- Every error of kind `"ssh"` is an `SshError` with `reason` `"input"`,
  `"start"`, `"ssh"`, `"exit"`, `"data"` or `"local"`, the exit code and the failed
  program's error output (4096 characters at most). The message ends with
  the last line of that output, where OpenSSH states the cause; the deck
  never parses it.
- The deck's deadlines throw `"timeout"` and its caps `"limit"`, plain
  `Error`s. A cap reached inside the `archive` library keeps kind
  `"limit"`; any other `archive` error becomes reason `"data"`. A local
  file the deck cannot make, read, write or rename is reason `"local"`; a
  `download` that fails writing removes the files it wrote. No other kind
  of a library (`"runtime"` from `fs`, say) leaves the deck. A cancelled
  task stays `"cancelled"`.

## Security and limits

- Every value is checked before anything runs: the destination and every
  jump host against a fixed character set (older OpenSSH writes a jump
  host unquoted into a `ProxyCommand` for the local shell), options for
  control characters, identity files and
  control paths for `${` (OpenSSH expands it; `%` is escaped instead),
  every remote word for control characters, `\` and `!`, the command line
  at `MAX_COMMAND` (64 KiB, half of what Linux™ allows in one argument).
- Output streams are capped at 16 MiB by default and `MAX_READ` (256 MiB,
  what `fs.readBytes` reads) at most; `download` holds its stream in memory
  and takes the same ceiling, plus `MAX_FILES` members. `get` writes to
  disk and may be uncapped.
- Error output in a message is cut to 300 characters with control and bidi
  characters replaced.
- Stdin goes through a pipe and never appears on disk or on a command
  line; the output files are mode 0600 in a 0700 directory, removed after
  the call.
- A deadline ends the local client only. Without a terminal the remote
  program is not signalled and may run on until it writes to the closed
  connection.

## Testing and validation

- `src/ssh_test.j` includes the three topic overlays (94 tests). A fake
  `ssh` and `scp` (POSIX sh) log their arguments and either replay a canned
  answer (stdout, stderr, exit code, a delay, ignoring SIGTERM) or act on
  this machine: the fake `ssh` hands the command line to `sh -c` with stdin,
  creates and removes a stand-in socket for the master commands; the fake
  `scp` copies with `cp`. Quoting, stdin, both tar ends, `mktemp` and `rm`
  therefore run for real in the suite.
- The quoting is checked against every POSIX shell on `PATH` (sh, dash,
  bash, zsh, ksh, mksh, yash, posh, as present) with words that hold
  quotes, expansions, globs, operators, white space at the ends, an empty
  word, option-like words and text outside ASCII.
- The fixtures are constants in `src/topics/fixtures/fake_test.j`, because
  the publish gate runs the overlays from a copy of `src/` alone.
- Each check was shown to fail with the code it guards changed, from
  dropping the quote escape to skipping SIGKILL after a leader that ended,
  polling the grace period in a cancelled task, or a pack script that
  follows `..` and linked directories.
- `tools/check-extra.sh` with `SSH_GATE=1` runs `tools/sshd-gate.j`
  against OpenSSH's `sshd` in a Docker™ container (Debian, users with dash
  and bash as login shells): host keys under both policies, the quoting,
  exit codes, stdin, bytes, BatchMode, a deadline, a cap, a jump host, a
  master with `ssh` and `scp` through it, workspaces, both transfers, the
  cap on `get`, a refused link, download patterns that dash would expand
  to `..` and a linked directory, and the refused command-running and
  known-hosts options. It skips without the variable or
  Docker, so CI does not run it.

## Known limitations and open questions

- A remote exit code of 255 reads as OpenSSH's failure.
- Output is buffered in files; streaming either way waits for M33.16.
- `download` holds the stream in memory, at most 256 MiB.
- `scp` paths are limited to a safe character set.
- A master the program never closes outlives it, with its socket directory.

## Dependencies on the interpreter

- Floor `jennifer >=0.31.0`, the default binary (capability `exec`), for
  struct field defaults, optional parameters and `os.spawn` input
  (M32.12, M32.13, M32.34). 0.31.0 is not tagged yet: CI runs on the
  `jennifer:dev` image until it is, and the deck is published only after
  Jennifer 0.31.0 is tagged.
- `os.spawn` with file redirection, `stdin` / `input` and `group`;
  `os.signal` for the process group; `fs.makeTempDir` (mode 0700);
  `archive.unpack` with caps; `encoding.lenBytes`; thrown structs
  classified by kind.
