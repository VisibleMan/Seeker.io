#!/usr/bin/env bash
# Installs an official Node.js build from nodejs.org on a Linux machine (x86_64 or arm64), checks its SHA-256
# against nodejs.org's SHASUMS256.txt, and points /usr/local/bin/{node,npm,npx} at it. The old install is left in
# /usr/local/lib/nodejs, so going back is one `ln -sfn`. Servers run Node 26 (the current LTS, "Lithium").
#
#   scripts/install-node.sh                 # the default below
#   scripts/install-node.sh v26.15.1
#
# Restart what runs on Node afterwards (a running process keeps the Node it started with).
set -euo pipefail
V="${1:-v26.15.1}"; V="v${V#v}"
case "$(uname -m)" in x86_64) A=x64 ;; aarch64 | arm64) A=arm64 ;; *) echo "unsupported CPU $(uname -m)" >&2; exit 1 ;; esac
N="node-$V-linux-$A"
if [ "$(node -p process.version 2>/dev/null || true)" = "$V" ]; then echo "Node $V is already the one in use"; exit 0; fi
SUDO=""; [ "$(id -u)" = 0 ] || SUDO=sudo
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/$N.tar.xz" "https://nodejs.org/dist/$V/$N.tar.xz"
curl -fsSL -o "$tmp/SHASUMS256.txt" "https://nodejs.org/dist/$V/SHASUMS256.txt"
(cd "$tmp" && grep " $N.tar.xz\$" SHASUMS256.txt | sha256sum -c -)
$SUDO mkdir -p /usr/local/lib/nodejs
$SUDO tar -xJf "$tmp/$N.tar.xz" -C /usr/local/lib/nodejs
$SUDO chown -R root:root "/usr/local/lib/nodejs/$N"
$SUDO restorecon -R "/usr/local/lib/nodejs/$N" 2>/dev/null || true
for b in node npm npx; do $SUDO ln -sfn "/usr/local/lib/nodejs/$N/bin/$b" "/usr/local/bin/$b"; done
echo "Node $(node -v) installed ($N)"
