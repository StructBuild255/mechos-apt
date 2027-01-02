#!/usr/bin/env bash
# MechOS Debian 13 (trixie) amd64 Node Bootstrapper
# Supports public GitHub Pages HTTPS or offline field-tether controller mirror (http://10.77.0.1:8080/apt)
# Author: StructBuild255
set -euo pipefail

APT_URL="https://structbuild255.github.io/mechos-apt"
NODE_ID=""
DISABLE_UPSTREAM=0

PINNED_FPR="C711AF7D7D6A8FA1D146EF2C431F28E9FA63A68D"
PINNED_SHA256="103e4c30c4b01035806bc29893ff20c9fc3660c7edd3a346eceb23f668535772"
KEYRING_DST="/usr/share/keyrings/mechos-archive-keyring.gpg"
SOURCES_DST="/etc/apt/sources.list.d/mechos.sources"

usage() {
  cat <<EOF
Usage: sudo $0 [options]

Options:
  --apt-url <URL>             Signed MechOS APT origin (default: ${APT_URL})
                              Example field tether: http://10.77.0.1:8080/apt
  --node-id <name>            Optional stable node_id for /etc/mechos/node.conf
  --disable-debian-upstream   Disable standard Debian upstream APT lists (offline appliance lockdown)
  -h, --help                  Show this help text
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --apt-url)
      [ $# -ge 2 ] || { echo "[BOOTSTRAP] ERROR: --apt-url requires a value" >&2; exit 1; }
      APT_URL="${2%/}"
      shift 2
      ;;
    --apt-url=*)
      APT_URL="${1#*=}"
      APT_URL="${APT_URL%/}"
      shift
      ;;
    --node-id)
      [ $# -ge 2 ] || { echo "[BOOTSTRAP] ERROR: --node-id requires a value" >&2; exit 1; }
      NODE_ID="$2"
      shift 2
      ;;
    --node-id=*)
      NODE_ID="${1#*=}"
      shift
      ;;
    --disable-debian-upstream)
      DISABLE_UPSTREAM=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[BOOTSTRAP] ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [ "${EUID}" -ne 0 ]; then
  echo "[BOOTSTRAP] ERROR: Please run as root (e.g. sudo bash ...)" >&2
  exit 1
fi

echo "=== [1/6] Verifying Debian 13 (trixie) amd64 + x86-64-v2 (SSE4.2) Platform ==="
ARCH="$(dpkg --print-architecture 2>/dev/null || uname -m)"
if [ "${ARCH}" != "amd64" ]; then
  echo "[BOOTSTRAP] ERROR: Unsupported architecture '${ARCH}' (MechOS requires amd64)." >&2
  exit 1
fi
if [ -f /etc/os-release ]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  if [ "${VERSION_CODENAME:-}" != "trixie" ]; then
    echo "[BOOTSTRAP] ERROR: Expected Debian 13 (trixie), detected '${VERSION_CODENAME:-unknown}'." >&2
    exit 1
  fi
fi
if ! grep -qw 'sse4_2' /proc/cpuinfo; then
  echo "[BOOTSTRAP] ERROR: CPU lacks SSE4.2 (x86-64-v2 baseline required)." >&2
  exit 1
fi
echo "[BOOTSTRAP] OK: Debian 13 (trixie) amd64 with SSE4.2 verified."

echo "=== [2/6] Fetching & Verifying Pinned Ed25519 Archive Keyring ==="
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT
KEY_TMP="${TMP_DIR}/mechos-archive-keyring.gpg"

if command -v curl >/dev/null 2>&1; then
  curl -fsSL "${APT_URL}/mechos-archive-keyring.gpg" -o "${KEY_TMP}"
elif command -v wget >/dev/null 2>&1; then
  wget -qO "${KEY_TMP}" "${APT_URL}/mechos-archive-keyring.gpg"
else
  echo "[BOOTSTRAP] ERROR: Neither curl nor wget is installed." >&2
  exit 1
fi

GOT_SHA256="$(sha256sum "${KEY_TMP}" | awk '{print $1}')"
if [ "${GOT_SHA256}" != "${PINNED_SHA256}" ]; then
  echo "[BOOTSTRAP] ERROR: Keyring SHA-256 mismatch!" >&2
  echo "  Expected: ${PINNED_SHA256}" >&2
  echo "  Got:      ${GOT_SHA256}" >&2
  exit 1
fi

if command -v gpg >/dev/null 2>&1; then
  if ! gpg --show-keys --with-colons "${KEY_TMP}" 2>/dev/null | grep -q "^fpr:.*:${PINNED_FPR}:$"; then
    echo "[BOOTSTRAP] ERROR: Keyring does not match pinned Ed25519 fingerprint ${PINNED_FPR}!" >&2
    exit 1
  fi
fi

install -d -m 0755 /usr/share/keyrings
install -m 0644 "${KEY_TMP}" "${KEYRING_DST}"
echo "[BOOTSTRAP] OK: Verified Ed25519 keyring (${PINNED_FPR}) installed to ${KEYRING_DST}."

echo "=== [3/6] Writing deb822 APT Source (${APT_URL}) ==="
install -d -m 0755 /etc/apt/sources.list.d
cat > "${SOURCES_DST}" <<EOF
Types: deb
URIs: ${APT_URL}
Suites: mechos
Components: main
Architectures: amd64
Signed-By: ${KEYRING_DST}
EOF
chmod 0644 "${SOURCES_DST}"

if [ "${DISABLE_UPSTREAM}" -eq 1 ]; then
  echo "[BOOTSTRAP] Appliance lockdown: disabling upstream Debian APT source files..."
  if [ -f /etc/apt/sources.list ]; then
    mv /etc/apt/sources.list /etc/apt/sources.list.disabled
  fi
  for f in /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
    [ -e "${f}" ] || continue
    [ "${f}" = "${SOURCES_DST}" ] && continue
    mv "${f}" "${f}.disabled"
  done
fi

echo "=== [4/6] Pre-Seeding Optional Node Identity & Masking Unattended APT Timers ==="
install -d -m 0755 /etc/mechos /etc/mechos/hydrate
if [ -n "${NODE_ID}" ] && [ ! -f /etc/mechos/node.conf ]; then
  CLEAN_ID="$(printf '%s' "${NODE_ID}" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_-]/-/g; s/^[-_]*//; s/[-_]*$//' | cut -c1-48)"
  if [ -n "${CLEAN_ID}" ]; then
    cat > /etc/mechos/node.conf <<EOF
# MechOS Stable Node Identity
node_id=${CLEAN_ID}
created_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF
    chmod 0644 /etc/mechos/node.conf
  fi
fi

if [ -d /run/systemd/system ]; then
  systemctl mask --now apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1 || true
fi

echo "=== [5/6] Installing mechos-node-all & Configuring Pure-RAM Valkey ==="
DEBIAN_FRONTEND=noninteractive apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends valkey-server mechos-node-all

install -d -m 0755 /etc/valkey
cat > /etc/valkey/mechos.conf <<'EOF'
# MechOS Pure-RAM Blackboard Valkey Configuration (Zero Disk Persistence)
bind 127.0.0.1
port 6379
protected-mode yes
tcp-keepalive 15
maxmemory-policy noeviction
save ""
appendonly no
EOF
chmod 0644 /etc/valkey/mechos.conf

if [ -f /etc/valkey/valkey.conf ]; then
  if ! grep -Eq '^[[:space:]]*include[[:space:]]+/etc/valkey/mechos\.conf([[:space:]]|$)' /etc/valkey/valkey.conf; then
    printf '\ninclude /etc/valkey/mechos.conf\n' >> /etc/valkey/valkey.conf
  fi
fi

if [ -w /sys/kernel/mm/transparent_hugepage/enabled ]; then
  echo never > /sys/kernel/mm/transparent_hugepage/enabled || true
fi

if [ -d /run/systemd/system ]; then
  systemctl enable --now valkey-server.service
  systemctl restart valkey-server.service
  systemctl enable --now mech-studiod.service
  systemctl restart mech-studiod.service
  sleep 1
fi

echo "=== [6/6] Bootstrap Complete ==="
FINAL_NODE_ID="$(awk -F= '/^node_id=/{print $2}' /etc/mechos/node.conf 2>/dev/null || hostname)"
PRIMARY_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
PRIMARY_IP="${PRIMARY_IP:-127.0.0.1}"
echo "  Node ID:     ${FINAL_NODE_ID}"
echo "  APT Origin:  ${APT_URL}"
echo "  Studio URL:  http://${PRIMARY_IP}:8080"
echo "  Local URL:   http://127.0.0.1:8080"
