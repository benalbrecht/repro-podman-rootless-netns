#!/usr/bin/env bash
set -euo pipefail

IMAGE="${IMAGE:-docker.io/library/alpine:latest}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd"
NETNS_DIR="${XDG_RUNTIME_DIR:?XDG_RUNTIME_DIR must be set}/containers/networks/rootless-netns"

cleanup() {
  systemctl --user stop repro-b.service repro-a.service repro-net-network.service 2>/dev/null || true
  rm -f "${UNIT_DIR}/repro-a.container" "${UNIT_DIR}/repro-b.container" "${UNIT_DIR}/repro-net.network"
  systemctl --user daemon-reload 2>/dev/null || true
  podman network rm -f repro-net >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "=== Environment ==="
podman --version
if [[ -r /etc/os-release ]]; then
  . /etc/os-release
  echo "OS: ${PRETTY_NAME:-unknown}"
fi
uname -r

if [[ -f "${NETNS_DIR}/ref-count" ]]; then
  echo "WARNING: rootless-netns already active (ref-count=$(cat "${NETNS_DIR}/ref-count")); stop other rootless bridge containers first for a clean repro." >&2
fi

echo
echo "=== Pulling ${IMAGE} ==="
podman image exists "${IMAGE}" || podman pull -q "${IMAGE}" >/dev/null

mkdir -p "${UNIT_DIR}"
sed "s|__IMAGE__|${IMAGE}|g" "${SCRIPT_DIR}/quadlets/repro-a.container" > "${UNIT_DIR}/repro-a.container"
sed "s|__IMAGE__|${IMAGE}|g" "${SCRIPT_DIR}/quadlets/repro-b.container" > "${UNIT_DIR}/repro-b.container"
cp "${SCRIPT_DIR}/quadlets/repro-net.network" "${UNIT_DIR}/repro-net.network"
systemctl --user daemon-reload

echo
echo "=== Case 1 (BUG): kill -9 on creator container (repro-a) ==="
systemctl --user start repro-a.service repro-b.service
echo "After start: ref-count=$(cat "${NETNS_DIR}/ref-count" 2>&1)"
podman ps --filter "name=systemd-repro-" --format "  {{.Names}}  {{.Status}}"

PID_A="$(podman inspect --format '{{.State.Pid}}' systemd-repro-a)"
echo "Sending SIGKILL to repro-a PID ${PID_A}..."
kill -9 "${PID_A}"
sleep 2

echo "After SIGKILL repro-a:"
if [[ -f "${NETNS_DIR}/ref-count" ]]; then
  echo "  ref-count=$(cat "${NETNS_DIR}/ref-count") (UNEXPECTED: bug did not reproduce)"
else
  echo "  ref-count: MISSING (rootless-netns was torn down while systemd-repro-b is still running!)"
fi
podman ps --filter "name=systemd-repro-" --format "  {{.Names}}  {{.Status}}"

echo "Stopping surviving sibling repro-b.service (expect netavark/aardvark errors in journald):"
systemctl --user stop repro-b.service || true
journalctl --user -u repro-b.service -n 10 --no-pager || true

echo
echo "=== Case 2 (CONTROL): kill -9 on non-creator container (repro-b) ==="
systemctl --user reset-failed repro-a.service repro-b.service 2>/dev/null || true
systemctl --user start repro-a.service repro-b.service
echo "After start: ref-count=$(cat "${NETNS_DIR}/ref-count" 2>&1)"

PID_B="$(podman inspect --format '{{.State.Pid}}' systemd-repro-b)"
echo "Sending SIGKILL to repro-b PID ${PID_B}..."
kill -9 "${PID_B}"
sleep 2

echo "After SIGKILL repro-b:"
echo "  ref-count=$(cat "${NETNS_DIR}/ref-count" 2>&1) (expected: 1)"
podman ps --filter "name=systemd-repro-" --format "  {{.Names}}  {{.Status}}"
