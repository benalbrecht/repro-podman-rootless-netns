# Podman Rootless-NetNS Creator-Crash Teardown Reproducer (`--uidmap` / `UIDMap=`)

Minimal, standalone reproducer for a rootless Podman 5.4+ Quadlet bug where abruptly killing (`SIGKILL` / `podman kill` / OOM) the **first** bridge-networked container that uses a custom **`UIDMap=` / `GIDMap=`** (the container that created `rootless-netns`) causes `conmon`'s `podman container cleanup --stopped-only --rm` to tear down and unmount `rootless-netns` (`ref-count` deleted) even while sibling bridge containers are still running.

## Tested Environments (100% Reproducible on All)
- Debian 13 (`podman 5.4.2`, kernel `6.12.118`)
- Ubuntu 26.04 (`podman 5.4+`)
- Fedora 44 (`podman 5.8.9`, kernel `7.2.9`)
- Fedora 44 + `rhcontainerbot/podman-next` (`podman 6.3.0-dev` upstream `main`, kernel `7.2.9`)

## Usage

Run as a rootless user with a lingering/active `systemd --user` session (and at least `11000` subordinate IDs in `/etc/subuid`/`/etc/subgid`) and no other bridge-networked containers running:

```sh
./repro.sh
# Or with a local image:
IMAGE=docker.io/library/alpine:latest ./repro.sh
```

## Expected vs Actual Behavior

- **Expected:** When `repro-a` (started first, `ref-count = 1`) and `repro-b` (started second, `ref-count = 2`) are running on `repro-net` with `UIDMap=0:1000:10000`, sending `SIGKILL` to `repro-a` decrements `ref-count` from `2` to `1` and leaves `rootless-netns` intact for `repro-b`.
- **Actual:**
  - **Case 1 (killing creator `repro-a` with `UIDMap=`):** `ref-count` disappears (`ENOENT`) and `rootless-netns` is torn down while `systemd-repro-b` is still running. Stopping `repro-b.service` then fails with:
    - `[ERROR netavark::dns::aardvark] aardvark-dns runs in a different netns`
    - `Error: cleaning up container ... network: netavark: failed to get bridge interface: Netlink error: No such device (os error 19)`
  - **Case 2 (control — killing non-creator `repro-b`):** `ref-count` cleanly decrements `2 -> 1`, `rootless-netns` stays intact, and `repro-a` continues cleanly.

## Bisect Notes
- **Without `UIDMap=`/`GIDMap=`:** `ref-count` cleanly decrements `2 -> 1` (bug does **not** reproduce).
- **With `PublishPort=` or `Rootfs=` (no `UIDMap=`):** `ref-count` cleanly decrements `2 -> 1` (bug does **not** reproduce).
- **With `UIDMap=`/`GIDMap=` on the `rootless-netns` creator:** reproduces 100% on both `podman kill` and `kill -9 <PID1>`.
- Clearing `ExecStopPost=` on `repro-a.service` does **not** prevent the bug; the teardown occurs inside `conmon`'s `--exit-command` (`podman container cleanup --stopped-only --rm`) before `ExecStopPost` runs.
- Clean `systemctl --user stop` / `restart` of `repro-a.service` does **not** trigger the bug.
- Workaround: keep a dedicated idle anchor container (without `UIDMap=`) on `--network podman` started before `UIDMap=` app containers so no `UIDMap=` container ever becomes the `rootless-netns` creator.
