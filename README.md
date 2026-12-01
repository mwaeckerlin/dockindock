# Docker in Docker

**Give a CI job or development environment its own Docker daemon.**

[mwaeckerlin/dockindock] packages Docker and its supporting tools for nested containers. The Docker CLI has `DOCKER_HOST` and `PATH` configured, so commands use the inner daemon without access to the host's Docker socket.

| Image | Runtime | Daemon user | Data directory |
| --- | --- | --- | --- |
| `mwaeckerlin/dockindock` | Privileged container | `somebody`, rootless Docker | `/docker-data` |
| `mwaeckerlin/dockindock:sysbox` | Sysbox | Root inside the container's user namespace | `/var/lib/docker` |

The default tag runs the daemon and workloads as an unprivileged user. It requires a privileged outer container, which grants broad host access. Read [Security trade-offs](#security-trade-offs) before deployment. The `sysbox` tag uses the isolation supplied by [Sysbox] and requires that runtime on the host.

## Administration

### Rootless daemon

The default tag needs `--privileged` for namespace creation and mounts, plus a named volume on `/docker-data`:

```bash
docker run -d --privileged -v dockindock-data:/docker-data --name dockindock mwaeckerlin/dockindock
```

With the bundled Compose file, select the default service explicitly:

```bash
docker compose up --build dockindock
```

For a background service, use `docker compose up -d --build dockindock`. Inspect it with `docker compose exec dockindock docker info` and run an inner container with `docker compose exec dockindock docker run --rm alpine echo hello`. Stop with `Ctrl+C`, or `npm stop` for the background stack.

`npm start` and `npm run start:daemon` start both services in the Compose file without selecting separate runtimes. The default tag needs its rootless runtime conditions, while `dockindock-sysbox` requires Sysbox; the latter is declared privileged in this Compose file. Use the targeted default-service command above or the explicit Sysbox command below for the chosen variant. `npm run build` builds both images without starting them.

### Configuration

- **`DOCKER_DATA_ROOT`** (default `/docker-data`) — where the inner daemon stores images and containers. **Always mount a named volume on `/docker-data`**: besides persistence, the inner overlay mounts cannot sit on the container's own overlayfs (the kernel rejects overlay-on-overlay). Never mount over `/docker` (that would mask the toolchain).
- **`DOCKER_TCP_PORT`** (default: unset) — when set (e.g. `2375`), the docker API is additionally published on `tcp://0.0.0.0:<port>`, so the container can serve as a shared docker-in-docker service for sibling containers that point `DOCKER_HOST=tcp://<service>:<port>` at it. Malformed values abort startup with a clear error.
- **`DOCKER_REGISTRY_MIRROR`** (default: unset) — registry mirrors of the inner daemon, separated by commas or spaces, for example `http://dockerhub-cache:5000`, so the inner daemon does not pull from Docker Hub anonymously. Each entry becomes one `--registry-mirror` option.
- **`DOCKER_INSECURE_REGISTRIES`** (default: unset) — registries the inner daemon reaches over plain HTTP or with an unverified certificate, separated by commas or spaces, for example `dockerhub-cache:5000` or `10.0.0.0/8`. Each entry becomes one `--insecure-registry` option.

  An entry of either list may contain letters, digits and `.:/_-` and must not start with `-`; any other entry aborts startup with an error that names it. Both lists add to the same options given as daemon options below.

  ```sh
  docker run -d --privileged -v dockindock-data:/docker-data -e DOCKER_REGISTRY_MIRROR=http://dockerhub-cache:5000 -e DOCKER_INSECURE_REGISTRIES=dockerhub-cache:5000 mwaeckerlin/dockindock
  ```

- **Additional daemon options** — when the first argument of the container command starts with `-`, all arguments go to the inner `dockerd`, after the image's own options. A registry mirror, so the inner daemon does not pull from Docker Hub anonymously:

  ```sh
  docker run -d --privileged -v dockindock-data:/docker-data mwaeckerlin/dockindock --registry-mirror=http://dockerhub-cache:5000 --insecure-registry=dockerhub-cache:5000
  ```

  In a compose file the same options stand under `command:`. Storage and listeners stay with `DOCKER_DATA_ROOT` and `DOCKER_TCP_PORT`: `--data-root`, `-H` and `--host` as options abort startup. A command whose first argument does not start with `-` runs instead of the daemon, unchanged.

The daemon runs as `somebody` (uid 100, gid 1000), and the inner containers use the subordinate ids 31072 to 96607. A host directory mounted on `/docker-data` belongs to uid 100.

### Sysbox

Under [Sysbox] the default tag cannot start: Sysbox gives each container 65536 ids, which the subordinate ids up to 96607 exceed (`newuidmap … Operation not permitted`), and it provides no `/dev/net/tun`, which the rootless network driver slirp4netns needs. The tag `mwaeckerlin/dockindock:sysbox` therefore starts `dockerd` directly as root of the container, without rootlesskit, and keeps its data at `/var/lib/docker`, where Sysbox expects the data of an inner docker. Under Sysbox, root of the container is root of a user namespace of its own, mapped to ids of the host that have no rights there, so the container needs neither `--privileged` nor a capability:

```bash
docker run -d --runtime=sysbox-runc -v dockindock-data:/var/lib/docker mwaeckerlin/dockindock:sysbox
```

`DOCKER_TCP_PORT`, `DOCKER_REGISTRY_MIRROR`, `DOCKER_INSECURE_REGISTRIES` and the additional daemon options work as in the default tag; `DOCKER_DATA_ROOT` defaults to `/var/lib/docker`. Use the `sysbox` tag only under Sysbox: started `--privileged` on a host without Sysbox, root of the container is root of the host.

### Security trade-offs

- **`--privileged` is required**: the flag grants the container broad access to the host — run the image only on hosts where that is acceptable. Inside the container, everything still runs as an unprivileged user (rootless daemon).
- **The rootlesskit supervisor carries a `CAP_SYS_ADMIN` file capability**: current Ubuntu hosts block user-namespace creation for capability-less processes; the capability is the documented exemption and keeps the image independent of any host configuration. Only the small supervisor gains it — inside a container that must be `--privileged` anyway — while the daemon and every workload keep running as the unprivileged user.
- **The toolchain directory `/docker/bin` precedes the system `PATH`**: the rootless binaries exist nowhere else, and the directory belongs to the same unprivileged user the daemon runs as — a process able to write there already runs as that user, so nothing is gained by shadowing.
- **The `sysbox` tag runs the daemon as root of the container**: the boundary to the host is the user namespace Sysbox creates, plus the kernel the host shares with every container. Without Sysbox, the same image started `--privileged` gives the inner daemon root on the host.
- **The optional TCP endpoint has no TLS or authentication.** Anyone who reaches it controls the inner daemon, its containers and their data. The daemon's user and the outer container's runtime determine its privileges; the default tag's privileged outer container remains a host-security risk. Enable `DOCKER_TCP_PORT` only on an isolated container network dedicated to its consumers, as the hermes and openclaw stacks do. Keep it off host ports and shared networks.
- **Insecure registries are not verified**: for the registries `DOCKER_INSECURE_REGISTRIES` names, the inner daemon accepts plain HTTP or any certificate, so whoever can intercept that traffic can hand it a different image. By default the list is empty and every registry is verified; name only a mirror on the same isolated container network.

## Development

### Tests

`npm test` runs the docs contract (every feature in [FEATURES.md](FEATURES.md) has a test in [TESTS.md](TESTS.md), no skipped tests, every setting has a default and an entry above), the config contract (client, rootless launcher, subordinate ids, unprivileged user, preconfigured environment, rejected and misspelt options, a command that runs unchanged, registry mirrors and insecure registries from their variables, rejected list entries, the `sysbox` tag as root starting `dockerd` without rootlesskit) and the end to end suite, which starts the daemon privileged, runs a real inner container, pulls through a registry mirror given as daemon options, and starts both tags inside the daemon, whose containers have 65537 ids as under Sysbox: the default tag is refused there, and the `sysbox` tag, without `/dev/net/tun` as under Sysbox, runs `dockerd` as root and a container of its own:

```bash
npm test
```

### Image build

The image is built from [mwaeckerlin/very-base] (build stage) and ships on [mwaeckerlin/scratch]; the rootless toolchain is installed by the official `get.docker.com/rootless` script into `/docker`.

[FEATURES.md](FEATURES.md) lists the supported behaviour, and [TESTS.md](TESTS.md) maps it to tests. [ARCHITECTURE.md](ARCHITECTURE.md) explains the components and startup of each tag; `npm run build:doc` renders its PlantUML diagrams.

[mwaeckerlin/dockindock]: https://hub.docker.com/r/mwaeckerlin/dockindock "get the image from docker hub"
[mwaeckerlin/very-base]: https://github.com/mwaeckerlin/very-base "build-only base image, never for production"
[mwaeckerlin/scratch]: https://github.com/mwaeckerlin/scratch "minimalistic runtime base image"
[Sysbox]: https://github.com/nestybox/sysbox "container runtime that runs system software such as docker in an unprivileged container"
