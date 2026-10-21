# Open Tasks

One line per task, newest on top: date, status, who asked. An entry is removed when the task is implemented, entered in [FEATURES.md](FEATURES.md), tested green and entered in [TESTS.md](TESTS.md).

## Maintainer orders

- 2026-10-18 · waits for the maintainer's choice after the security analysis · under Docker Swarm (no privileged, no devices) the start fails with «rootlesskit: Operation not permitted». Measured: `CAP_SYS_ADMIN` in the bounding set lets rootlesskit start, then slirp4netns needs `/dev/net/tun`. Ruled out by the maintainer: a bind-mounted host device node and all capabilities; nothing inside may reach the host
