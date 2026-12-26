#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
#
# The deck's own check: run the deck against a real OpenSSH server
# (tools/sshd-gate.j) in a throwaway container.
#
# Optional: it runs only with SSH_GATE=1, a working Docker, and `ssh`, `scp`
# and `ssh-keygen` on PATH, and skips otherwise, so CI passes without it.
# The gate program runs on the local interpreter ($JENNIFER, default
# `jennifer`), not CI's container shim, because it drives the local OpenSSH
# client. The image (SSH_GATE_BASE, default debian:trixie-slim, plus
# openssh-server from apt) has the users ada (login shell /bin/sh, which is
# dash), bob (bash) and carol (no key); the container listens on a loopback
# port and is removed afterwards, with the keys made for the run.
#
# Usage: SSH_GATE=1 tools/check-extra.sh
set -euo pipefail
cd "$(dirname "$0")/.."

JENNIFER="${JENNIFER:-jennifer}"
base="${SSH_GATE_BASE:-debian:trixie-slim}"
image="jennifer-deck-ssh-sshd:gate"

if [[ "${SSH_GATE:-}" != 1 ]]; then
    echo "sshd gate: skipped (set SSH_GATE=1 to run it against an sshd container)"
    exit 0
fi
if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
    echo "sshd gate: skipped (no working docker)"
    exit 0
fi
for p in ssh scp ssh-keygen; do
    if ! command -v "$p" >/dev/null 2>&1; then
        echo "sshd gate: skipped (no $p on PATH)"
        exit 0
    fi
done

work="$(mktemp -d)"
name="jennifer-deck-ssh-gate-$$"
trap 'docker rm -f "$name" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT

docker build -q -t "$image" - >/dev/null <<EOF
FROM ${base}
RUN apt-get update \\
 && apt-get install -y --no-install-recommends openssh-server bash tar coreutils \\
 && rm -rf /var/lib/apt/lists/* \\
 && mkdir -p /run/sshd \\
 && useradd -m -s /bin/sh -p '*' ada \\
 && useradd -m -s /bin/bash -p '*' bob \\
 && useradd -m -s /bin/sh -p '*' carol \\
 && printf '%s\\n' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' \\
      'AuthorizedKeysFile /keys/%u' 'StrictModes no' > /etc/ssh/sshd_config.d/gate.conf
CMD ["/usr/sbin/sshd", "-D", "-e"]
EOF

ssh-keygen -q -t ed25519 -N '' -C gate -f "$work/key"
ssh-keygen -q -t ed25519 -N '' -C other -f "$work/other"
mkdir "$work/keys"
cp "$work/key.pub" "$work/keys/ada"
cp "$work/key.pub" "$work/keys/bob"
chmod 755 "$work/keys"
chmod 644 "$work/keys/ada" "$work/keys/bob"
: > "$work/known_hosts"
# The jump host's own ssh gets only -F from the command line, so what it
# needs is in the config too.
cat > "$work/config" <<EOF
Host *
    IdentityFile $work/key
    IdentitiesOnly yes
    IdentityAgent none
    UserKnownHostsFile $work/known_hosts
    GlobalKnownHostsFile /dev/null
    BatchMode yes
    StrictHostKeyChecking yes
    ConnectTimeout 10
EOF

docker run -d --name "$name" -p 127.0.0.1::22 -v "$work/keys:/keys:ro" "$image" >/dev/null
port="$(docker port "$name" 22/tcp | head -1 | sed 's/.*://')"
for _ in $(seq 1 100); do
    if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
        break
    fi
    sleep 0.1
done
sleep 0.5

echo "sshd gate: $("$JENNIFER" version), $(ssh -V 2>&1), server $(docker exec "$name" sh -c 'dpkg-query -W -f "\${Version}" openssh-server')"
"$JENNIFER" run tools/sshd-gate.j "$port" "$work"
