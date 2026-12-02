- 2026-12-01 **1.0.9**
    - `npm test` no longer builds the product image before its checks, which build their own private test image; the extra build resolved the parent images again and could build the whole image a second time in the pipeline
    - Signal controls check both private variants during runner cleanup. Their documentation distinguishes successful image lookup from a lookup failure that prevents removal.

- 2026-12-01 **1.0.8**
    - E2E cleanup now finishes despite further INT or TERM signals, retaining the original result and checkout lock until removal ends. Controlled runner and image-check cases cover both signals and the two private variants.

- 2026-12-01 **1.0.7**
    - Image-check cleanup now finishes despite a second interruption, retaining its original status and checkout lock until removal completes.
    - Interrupted image checks clean up both private variants while retaining the interruption status. The test register covers exact image references, the retained lock during cleanup, foreign-tag preservation and INT interruption checks.

- 2026-12-01 **1.0.6**
    - Test cleanup also verifies ownership of idle volumes and networks. Resources without matching ownership are retained and make the test run fail.
    - Failed daemon or Sysbox builds and startup now stop the E2E runner before later runtime tests and still perform checked cleanup.
    - Publication diagrams show the run-specific architecture tags and explain that these staging tags remain in the registry. Runtime tags keep their existing names.
    - Test runners use private image tags and ownership-checked stacks, preserve foreign resources and report cleanup failures. Helper-user checks reject root overrides; the registry fixture runs without root while the product daemon and Sysbox variants retain their runtime requirements.
    - The guide distinguishes the default rootless daemon from the Sysbox variant and explains their runtime requirements, data paths and security trade-offs.

- 2026-10-30 **1.0.5**
    - The architecture of the image and its two tags is documented in `ARCHITECTURE.md`, with diagrams
    - Changed: the tag `mwaeckerlin/dockindock:sysbox` starts `dockerd` as root of the container, without rootlesskit, with its data at `/var/lib/docker`; under Sysbox the rootless daemon stopped at its start, because slirp4netns found no `/dev/net/tun`. Mount a volume of this tag on `/var/lib/docker` instead of `/docker-data`

- 2026-10-27 **1.0.4**
    - New: the tag `mwaeckerlin/dockindock:sysbox` runs under Sysbox, which gives each container 65536 ids; there the default tag stopped at its start with `newuidmap … Operation not permitted`, because its subordinate ids reach 96607

- 2026-10-15 **1.0.3**
    - New: registry mirrors and insecure registries of the inner daemon as settings (`DOCKER_REGISTRY_MIRROR`, `DOCKER_INSECURE_REGISTRIES`), each a list separated by commas or spaces; both are empty by default, so nothing changes without them, and the same options given as the container command keep working and add to the lists
    - An entry that would read as a daemon option or carries any other character than letters, digits and `.:/_-` aborts startup with an error naming the setting

- 2026-10-15 **1.0.2**
    - New: additional options for the inner docker daemon, given as the container command — for example a registry mirror, so the inner daemon no longer pulls from Docker Hub anonymously; options that would override `DOCKER_DATA_ROOT` or `DOCKER_TCP_PORT` abort startup with a clear error
    - A command that is no option still runs unchanged, so derived images such as `mwaeckerlin/vscode` keep working

- 2026-09-26 **1.0.1**
    - The image is published for amd64 and arm64 under one tag, built and published automatically on every change and every week

- 2026-07-28 **1.0.0**
    - Image updated to the current base images and the current rootless docker release after four years without maintenance
        - rebuilding on the current base also fixes derived images that merge this image with other current images (file type conflicts such as `/var/lock` no longer occur)
    - Port publishing works out of the box: the packet filter tools are now included in the image
    - New: persistent storage in a dedicated data directory (always mount a named volume on `/docker-data` — it also keeps the inner overlay mounts off the container's own overlayfs) without ever masking the toolchain
    - New: optional network endpoint (`DOCKER_TCP_PORT`) so the image can serve as a shared docker-in-docker service for sibling containers (used by the hermes and openclaw stacks); malformed option values abort startup with a clear error
    - No host configuration needed: current Ubuntu hosts block user-namespace creation for capability-less processes — the rootlesskit supervisor now carries the documented capability exemption inside the image, so neither an AppArmor profile nor a sysctl change is required on the host (trade-off in the README)
    - Test suite added: contract checks (client, rootless launcher, subordinate ids, unprivileged user, preconfigured environment) and an end to end test that starts the daemon and runs a real inner container
    - Feature and test registers added (FEATURES.md, TESTS.md) with an automatic guard: every feature must have a test, and no test may be skipped
    - Standard build and test commands added (`npm run build`, `npm test`)
