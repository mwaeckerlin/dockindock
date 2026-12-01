# dockindock Architecture

- **Subject:** the image `mwaeckerlin/dockindock` with its tags `latest` and `sysbox`, as the repository builds and publishes it
- **Audience:** operators who run the image, developers who change it or build on it
- **Basis:** `Dockerfile`, `files/entrypoint.sh`, `docker-compose.yml`, `tests/`, `.github/workflows/docker.yml`, [FEATURES.md](FEATURES.md), [README.md](README.md)
- **Date:** 2026-10-30

## 1. Introduction and Goals

`mwaeckerlin/dockindock` runs a complete [container engine](#container-engine) inside a container, for CI jobs, sandboxes and tools that need an engine of their own. In the default tag the inner engine runs in [rootless mode](#rootless-mode) as the unprivileged user `somebody`; the tag `sysbox` runs it as root of the container, for hosts with the [isolating container runtime](#isolating-runtime).

### 1.1 Requirements Overview

The operator starts a separate engine for nested containers. The default tag runs its daemon as an unprivileged user, while the outer container requires `--privileged`. That outer privilege remains a host-security risk; rootless mode does not remove it. The `sysbox` tag uses the host's Sysbox runtime for isolation. The startup paths correspond to [FEATURES.md](FEATURES.md):

![User story](dockindock-user-story.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml dockindock-user-story
hide empty description
state "Image chosen" as chosen
state "Container started" as started : default tag privileged,\nvolume on /docker-data
state "Container started under the isolating runtime" as sysbox : tag sysbox, no privileged,\nvolume on /var/lib/docker
state "Start refused" as refused : the error names the setting
state "Engine answers" as up : docker info over the socket,\noptionally over TCP
state "Inner containers run" as inner : pulled from the registry\nor through a mirror
[*] --> chosen
chosen --> started : docker run
chosen --> sysbox : docker run --runtime=sysbox-runc
started --> refused : invalid setting or option
sysbox --> refused : invalid setting or option
started --> up : settings valid
sysbox --> up : settings valid
up --> inner : docker run inside
inner --> [*] : container stopped
refused --> chosen : setting corrected
@enduml
```

</details>

| Feature | Requirement |
| --- | --- |
| F1 | The engine runs as an unprivileged user and needs no configuration of the host. |
| F2 | Images are pulled and containers run inside the inner engine. |
| F3 | The client works without setup: `DOCKER_HOST` and `PATH` are set. |
| F4 | Images and containers of the inner engine persist in `/docker-data`. |
| F5 | `DOCKER_TCP_PORT` publishes the API over plain TCP; an invalid value stops the start. |
| F6 | The image is published for amd64 and arm64. |
| F7 | Options of the inner engine are given as the container command; a command that is no option runs unchanged. |
| F8 | `DOCKER_REGISTRY_MIRROR` and `DOCKER_INSECURE_REGISTRIES` set [registry mirrors](#registry-mirror) and insecure registries. |
| F9 | The tag `sysbox` starts `dockerd` as root of the container under the [isolating container runtime](#isolating-runtime). |

### 1.2 Quality Goals

| Priority | Goal | Measure |
| --- | --- | --- |
| 1 | Isolation | In the default tag no process of the inner engine runs as root of the container; in the tag `sysbox` root of the container is root of a [user namespace](#user-namespace) without rights on the host. |
| 2 | Independence of the host | The default tag starts on a host without a changed security profile or sysctl. |
| 3 | Predictable configuration | Every setting has one source, a default and a whitelist check; a wrong value stops the start with its name. |
| 4 | Two architectures | Every push publishes amd64 and arm64 under one tag. |

### 1.3 Stakeholders

| Role | Expectation |
| --- | --- |
| Operator | A container that starts with `docker run` or `docker compose`, configured by environment variables. |
| Developer of a derived image | A command that does not start with `-` runs unchanged, so a derived image starts with a command of its own. |
| Maintainer | One build, one test run and one publication for both tags and both architectures. |

## 2. Architecture Constraints

| Constraint | Source |
| --- | --- |
| The build stage builds on `mwaeckerlin/very-base`, the final stages on `mwaeckerlin/scratch`. | `Dockerfile`, rules of the image family |
| The default tag needs a container started `--privileged`: [rootless mode](#rootless-mode) creates namespaces and mounts. | README, «Security Trade-Offs» |
| The [subordinate ids](#subordinate-ids) are fixed at build time (`ARG DOCKER_SUBID_RANGES`, default `31072:65536`). | `Dockerfile` |
| No version number of the engine stands in the repository; the build downloads the current release. | `Dockerfile` |
| Builds and tests run through the npm scripts of `package.json`, which call `docker compose`. | `package.json` |
| The workflow runs on `master` only. | `.github/workflows/docker.yml` |

## 3. Context and Scope

### 3.1 Business Context

![Business context](dockindock-context.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml dockindock-context
skinparam componentStyle rectangle
actor "Operator" as op
actor "Client in a sibling container" as client
rectangle "mwaeckerlin" {
  component "mwaeckerlin/dockindock" as img
}
component "[[#container-engine Container engine]] of the host" as host
component "[[#isolating-runtime Isolating container runtime]]" as iso
component "[[#image-registry Image registry]]" as reg
component "[[#registry-mirror Registry mirror]]" as mirror
op --> host : docker run
host --> img : starts, default tag
iso --> img : starts, tag sysbox
client --> img : API over TCP
img --> reg : pulls images
img --> mirror : pulls images
@enduml
```

</details>

| Partner | Exchange |
| --- | --- |
| Operator | Starts the container, sets the environment variables, runs `docker` inside with `docker exec`. |
| [Container engine](#container-engine) of the host | Starts the default tag `--privileged`, with a named volume on `/docker-data`. |
| [Isolating container runtime](#isolating-runtime) | Starts the tag `sysbox` with `--runtime=sysbox-runc`, with a named volume on `/var/lib/docker`. |
| Client in a sibling container | Reaches the API at `tcp://<service>:<DOCKER_TCP_PORT>` when the port is set. |
| [Image registry](#image-registry) | Serves the images the inner engine pulls. |
| [Registry mirror](#registry-mirror) | Serves the same images when `DOCKER_REGISTRY_MIRROR` or `--registry-mirror` names it. |

### 3.2 Technical Context

| Interface | Channel | Detail |
| --- | --- | --- |
| Client socket | Unix socket | `unix:///docker/docker.sock`, preset as `DOCKER_HOST` |
| Network API | TCP without TLS | `tcp://0.0.0.0:<DOCKER_TCP_PORT>`, only when the variable is set; `--tls=false` declares it |
| Storage | Volume | `/docker-data` in the default tag, `/var/lib/docker` in the tag `sysbox` (`DOCKER_DATA_ROOT`) |
| Registry access | HTTPS, or HTTP for an insecure registry | `--registry-mirror` and `--insecure-registry` per entry of the two lists |
| Container command | Arguments of `ENTRYPOINT` | options of `dockerd` when the first argument starts with `-`, otherwise a command |

## 4. Solution Strategy

| Decision | Reason | Feature |
| --- | --- | --- |
| The build downloads the toolchain of [rootless mode](#rootless-mode) with the installer of the [engine release download](#engine-release-download) into `/docker`. | The installer is the supplier's own way; no version stands in the repository. | F1 |
| The final stage copies the whole file system of the build stage onto `mwaeckerlin/scratch`. | `dockerd-rootless.sh` is a shell script and the toolchain needs the userland of the build stage. | F1 |
| `rootlesskit` carries the file capability `cap_sys_admin+ep`. | Current hosts block the creation of a [user namespace](#user-namespace) for processes without a capability; the capability is the exemption that needs no host configuration. | F1 |
| One `ENTRYPOINT` script decides between engine options and a command. | The convention of the engine supplier's own image; derived images keep their command. | F7 |
| Storage and listeners have one variable each, and the same option as an argument stops the start. | An option given twice would silently win over the variable. | F4, F5, F7 |
| A separate stage `sysbox` sets `USER root` and `DOCKER_DATA_ROOT=/var/lib/docker`. | The [isolating container runtime](#isolating-runtime) gives a container 65536 ids and no `/dev/net/tun`; [rootless mode](#rootless-mode) needs more ids and that device. | F9 |

## 5. Building Block View

### 5.1 Image Level

![Building blocks](dockindock-blocks.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml dockindock-blocks
skinparam componentStyle rectangle
rectangle "mwaeckerlin" {
  rectangle "mwaeckerlin/very-base" as vb
  rectangle "mwaeckerlin/scratch" as sc
  rectangle "mwaeckerlin/dockindock" {
    component "stage build" as build
    component "stage common" as common
    component "stage rootless\n(tag latest)" as rootless
    component "stage sysbox\n(tag sysbox)" as sysbox
    component "files/entrypoint.sh" as entry
  }
}
vb --> build : FROM
sc --> common : FROM
build --> common : COPY --from=build / /
entry --> common : ADD
common --> rootless : FROM
common --> sysbox : FROM
@enduml
```

</details>

| Building block | Responsibility |
| --- | --- |
| Stage `build` | Installs `shadow-uidmap`, `fuse-overlayfs`, `slirp4netns`, `iproute2`, `iptables`, `ip6tables` and the capability tools from the [Linux distribution](#linux-distribution), writes the [subordinate ids](#subordinate-ids) of `somebody` into `/etc/subuid` and `/etc/subgid`, creates `/docker` and `/docker-data` for `somebody`, and runs the installer of the [engine release download](#engine-release-download) as `somebody` with `HOME=/docker`. |
| Stage `common` | Copies the build stage onto `mwaeckerlin/scratch`, adds `files/entrypoint.sh` as `ENTRYPOINT`, and sets `XDG_RUNTIME_DIR=/docker`, `PATH=/docker/bin:$PATH`, `DOCKER_HOST=unix:///docker/docker.sock`, `DOCKER_DATA_ROOT=/docker-data` and the empty defaults of `DOCKER_TCP_PORT`, `DOCKER_REGISTRY_MIRROR`, `DOCKER_INSECURE_REGISTRIES`. |
| Stage `rootless` | The default tag: sets `cap_sys_admin+ep` on `/docker/bin/rootlesskit` and switches to `somebody`. It is the last stage, so `docker compose build` builds it for the service `dockindock`. |
| Stage `sysbox` | The tag `sysbox`: `USER root` and `DOCKER_DATA_ROOT=/var/lib/docker`; the service `dockindock-sysbox` builds it with `target: sysbox`. |
| `files/entrypoint.sh` | Checks the arguments and the settings and starts the engine, see 6.1 and 6.2. |

### 5.2 Toolchain

`/docker/bin` holds the toolchain the installer downloaded, owned by `somebody`, and stands first in `PATH`. The sources name `docker` (the client), `dockerd` (the engine), `dockerd-rootless.sh` (the launcher of [rootless mode](#rootless-mode)) and `rootlesskit` (the supervisor that creates the [user namespace](#user-namespace)). The packages of the build stage add `newuidmap` and `newgidmap` for the [subordinate ids](#subordinate-ids), `slirp4netns` for the network of [rootless mode](#rootless-mode), `fuse-overlayfs`, and `iptables` with `ip6tables` for the port publishing of inner containers.

## 6. Runtime View

### 6.1 Start of the Default Tag

![Start of the default tag](dockindock-start-rootless.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml dockindock-start-rootless
participant "[[#container-engine Container engine]]\nof the host" as host
participant "entrypoint.sh" as entry
participant "dockerd-rootless.sh" as launcher
participant "rootlesskit" as kit
participant "dockerd" as engine
host -> entry : start as somebody, privileged
entry -> entry : first argument: option or command
entry -> entry : refuse --data-root, -H, --host
entry -> entry : check DOCKER_DATA_ROOT, DOCKER_TCP_PORT,\nmirror and insecure lists
entry -> launcher : exec with --data-root and the options
launcher -> kit : start
kit -> kit : map the ids of /etc/subuid,\nnetwork of the inner containers through slirp4netns
kit -> engine : start
engine -> engine : listen on /docker/docker.sock,\noptionally tcp://0.0.0.0:<port>
@enduml
```

</details>

The script builds the option list in this order: `--data-root "${DOCKER_DATA_ROOT}"`, the options of the container command in their order, one `--registry-mirror=` per entry of `DOCKER_REGISTRY_MIRROR`, one `--insecure-registry=` per entry of `DOCKER_INSECURE_REGISTRIES`. With `DOCKER_TCP_PORT` set, `-H unix:///docker/docker.sock -H tcp://0.0.0.0:<port> --tls=false` go in front. A first argument that does not start with `-` runs as a command with `exec`, before any check.

### 6.2 Start of the Tag sysbox

![Start of the tag sysbox](dockindock-start-sysbox.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml dockindock-start-sysbox
participant "[[#isolating-runtime Isolating container runtime]]" as iso
participant "entrypoint.sh" as entry
participant "dockerd" as engine
iso -> entry : start as uid 0 of the container
entry -> entry : the same checks and options as in 6.1
entry -> entry : uid 0: add -H unix:///docker/docker.sock\nunless DOCKER_TCP_PORT set it
entry -> engine : exec /docker/bin/dockerd\n--data-root /var/lib/docker
engine -> engine : listen on /docker/docker.sock
@enduml
```

</details>

`dockerd` runs as process 1 of the container with uid 0, without `rootlesskit`. The client finds the engine on the same socket as in the default tag.

### 6.3 Refused Start

Every check of 6.1 writes one line to the error output and ends the script with status 1 before the engine starts: `invalid daemon option '<option>': set DOCKER_DATA_ROOT instead` or `… set DOCKER_TCP_PORT instead`, `invalid DOCKER_DATA_ROOT: '<value>'`, `invalid DOCKER_TCP_PORT: '<value>'`, `invalid DOCKER_REGISTRY_MIRROR entry: '<entry>'`, `invalid DOCKER_INSECURE_REGISTRIES entry: '<entry>'`. An option `dockerd` does not know stops the engine with its own error that names the option.

## 7. Deployment View

### 7.1 Build and Publication

Architecture tags include the GitHub run ID: `latest-run<run-id>-amd64` and `latest-run<run-id>-arm64`. Other image variants use the same pattern. These staging tags remain in the registry after publication; the published runtime tags keep their existing names.

![Build and publication](dockindock-publish.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml dockindock-publish
left to right direction
node "CI service" [[#ci-service]] {
  node "runner amd64" as amd
  node "runner arm64" as arm
  node "job deploy" as deploy
}
node "[[#image-registry Image registry]]" as reg
amd --> reg : push latest-run<run-id>-amd64, sysbox-run<run-id>-amd64
arm --> reg : push latest-run<run-id>-arm64, sysbox-run<run-id>-arm64
deploy --> reg : join into all tags
@enduml
```

</details>

`.github/workflows/docker.yml` calls the shared workflow `mwaeckerlin/scratch/.github/workflows/docker-image.yml@master` on pushes to `master`, hourly at minute 17 and on a manual start. The hourly check builds when a parent image or a download changed or the published image is a week old. Native runners build, test and push each architecture; once both pass, `deploy` joins them. With the version read from `package.json`, `dockindock` receives `latest`, `YYYYMMDD`, `<version>` and `<version>-YYYYMMDD`. The Sysbox image receives `sysbox`, `sysbox-YYYYMMDD`, `sysbox-<version>` and `sysbox-<version>-YYYYMMDD`. Publication uses the repository secret `DOCKERHUB_TOKEN`.

### 7.2 Operation

![Operation](dockindock-deploy.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml dockindock-deploy
node "Host" {
  node "[[#container-engine Container engine]]" {
    node "container mwaeckerlin/dockindock\n(privileged)" as c {
      component "dockerd in [[#rootless-mode rootless mode]]" as d
      node "inner containers" as inner
    }
    database "volume dockindock-data\n/docker-data" as vol
  }
}
d --> inner : runs
d --> vol : images, containers, volumes
@enduml
```

</details>

`docker-compose.yml` runs the service `dockindock` privileged with the volume `dockindock-data` on `/docker-data`, and the service `dockindock-sysbox` with the volume `dockindock-sysbox-data` on `/var/lib/docker`. The compose file sets `privileged: true` on both services; under the [isolating container runtime](#isolating-runtime) the tag `sysbox` needs neither that flag nor a capability. The daemon user `somebody` has uid 100 and gid 1000, and the inner containers use the [subordinate ids](#subordinate-ids) 31072 to 96607.

## 8. Cross-cutting Concepts

### 8.1 Security

- **User:** in the default tag the engine and every inner container run as `somebody` or as one of its [subordinate ids](#subordinate-ids); in the tag `sysbox` as root of the [user namespace](#user-namespace) the [isolating container runtime](#isolating-runtime) creates.
- **Capability:** only `/docker/bin/rootlesskit` carries `cap_sys_admin+ep`, inside a container that is privileged anyway.
- **Ids:** the ranges in `/etc/subuid` and `/etc/subgid` are written at build time; a process at run time cannot choose which ids of the host the inner containers get.
- **Path:** `/docker/bin` precedes the system paths; the directory belongs to the same user the engine runs as.
- **Network API:** plain TCP without authentication; whoever reaches the port controls the inner engine.
- **Insecure registries:** the registries `DOCKER_INSECURE_REGISTRIES` names are reached over HTTP or without certificate check.

### 8.2 Configuration

Every setting is an environment variable with a default in the `Dockerfile` and an entry in the README: `DOCKER_DATA_ROOT`, `DOCKER_TCP_PORT`, `DOCKER_REGISTRY_MIRROR`, `DOCKER_INSECURE_REGISTRIES`. Values that reach a command line pass a whitelist: the data root letters, digits and `/._-`, the port digits only, a list entry letters, digits and `.:/_-` and no leading `-`. The lists are split at commas and spaces with globbing switched off. Further engine options are arguments of the container command.

### 8.3 Persistence

The data root is a named volume. Without it the overlay mounts of the inner engine would sit on the overlay file system of the container, which the kernel refuses. A volume on `/docker` would hide the toolchain with an older copy, so the data root is a directory of its own.

### 8.4 Tests

`npm test` runs `tests/docs-contract.sh`, `tests/config-contract.sh` against the built image and `tests/run-e2e.sh`. The end-to-end stack `tests/e2e/docker-compose.yml` starts the image privileged as `dockindock`, as `dind-tcp` with `DOCKER_TCP_PORT=2375`, and as `dind-mirror` with mirror options pointing at a [registry mirror](#registry-mirror) of its own (`registry:2`). Inside the rootless engine, whose containers have 65537 ids, it starts both tags: the default tag stops with the `newuidmap` error, the tag `sysbox` with an empty `/dev/net` runs `dockerd` as uid 0 and an inner container.

## 9. Architecture Decisions

| Decision | Alternatives | Reason |
| --- | --- | --- |
| [Rootless mode](#rootless-mode) in the default tag | Engine as root of the container | The daemon runs as `somebody` and maps inner-container users through subordinate ids; the outer container's privileged mode remains a separate security risk. |
| `cap_sys_admin+ep` on `rootlesskit` | A security profile or a sysctl change on the host | The image stays independent of the host configuration. |
| [Subordinate ids](#subordinate-ids) at build time | Ranges from an environment variable | Whoever sets the ranges at run time chooses the ids of the host. |
| Data root separate from `/docker` | Volume on `/docker` | A volume on the toolchain directory masks newer binaries. |
| Tag `sysbox` with `dockerd` as root | [Rootless mode](#rootless-mode) under the [isolating container runtime](#isolating-runtime) | The runtime gives 65536 ids, the default ranges reach 96607, and `slirp4netns` finds no `/dev/net/tun`. |
| `--data-root`, `-H` and `--host` refused as options | Accept them after the variables | Two sources for one value, and the option would win without a message. |
| `--tls=false` with `DOCKER_TCP_PORT` | Plain TCP without the flag | Without it `dockerd` delays the start by 15 seconds and announces that a later release refuses to start. |

## 10. Quality Requirements

### 10.1 Quality Scenarios

| Scenario | Expected result | Test |
| --- | --- | --- |
| The default tag starts privileged on a host without extra configuration. | `docker info` answers within 90 seconds. | `tests/run-e2e.sh` › daemon_answers_docker_info |
| An inner container runs. | `docker run --rm alpine echo` prints its marker. | `tests/run-e2e.sh` › inner_container_runs |
| `DOCKER_TCP_PORT=2375` is set. | A sibling container reaches the API. | `tests/run-e2e.sh` › tcp_endpoint_reachable |
| Mirror options are given. | The pull appears in the request log of the mirror. | `tests/run-e2e.sh` › pull_through_mirror |
| `--data-root` is given as an option. | The start stops and names `DOCKER_DATA_ROOT`. | `tests/config-contract.sh` › owned_data_root_option_rejected |
| A list entry carries a newline. | The start stops and names the setting. | `tests/config-contract.sh` › newline_in_insecure_registries_rejected |
| The tag `sysbox` runs in 65537 ids without `/dev/net/tun`. | Process 1 is `dockerd` with uid 0 on `/var/lib/docker`, and an inner container runs. | `tests/run-e2e.sh` › sysbox_tag_daemon_is_root_dockerd |

[TESTS.md](TESTS.md) lists every test with its feature.

## 11. Risks and Technical Debt

| Risk | Consequence | State |
| --- | --- | --- |
| The default tag needs `--privileged`. | The container holds broad rights on the host; the README names the trade-off. | Accepted for hosts where that is acceptable. |
| Under a [container orchestrator](#container-orchestrator) without privileged containers and devices, `rootlesskit` stops with «Operation not permitted»; with `CAP_SYS_ADMIN` it starts and `slirp4netns` then needs `/dev/net/tun`. | The default tag does not run there. | On hosts whose default runtime is the [isolating container runtime](#isolating-runtime), the orchestrator runs the tag `sysbox`, which needs neither. |
| The tag `sysbox` started `--privileged` on a host without the [isolating container runtime](#isolating-runtime). | The inner engine is root on the host. | The README limits the tag to that runtime. |
| The final stage carries the userland of the build stage. | The image is not headless; a shell is present. | Recorded as an open decision of the workspace: `dockerd-rootless.sh` needs a shell. |
| The network API has no authentication. | Whoever reaches the port controls the inner engine. | Off by default; the README limits it to an isolated network. |

## 12. Glossary

### 12.1 Terms

| Term | Definition |
| --- | --- |
| <a id="rootless-mode"></a>Rootless mode | The engine and its containers run as an unprivileged user inside a [user namespace](#user-namespace) that `rootlesskit` creates; the network of the containers goes through `slirp4netns`. |
| <a id="subordinate-ids"></a>Subordinate ids | The user and group ids in `/etc/subuid` and `/etc/subgid` that `somebody` may map into a [user namespace](#user-namespace); here 65536 ids from 31072. |
| <a id="user-namespace"></a>User namespace | A kernel feature that maps the ids inside a group of processes to other ids outside, so root inside holds no rights of root outside. |

### 12.2 Logical Designations

<table>
<tr><th>Logical designation</th><th>Description</th><th>Company in the UK</th><th>Company in Switzerland</th></tr>
<tr><td><a id="container-engine"></a>Container engine</td><td>Runs containers on the host and inside this image; Docker Engine with <code>dockerd</code> and the <code>docker</code> client</td><td colspan="2">Docker, Inc.</td></tr>
<tr><td><a id="container-orchestrator"></a>Container orchestrator</td><td>Runs services over several hosts without privileged containers and device nodes; Docker Swarm</td><td colspan="2">Docker, Inc.</td></tr>
<tr><td><a id="engine-release-download"></a>Engine release download</td><td>The installer of the rootless toolchain at <code>https://get.docker.com/rootless</code> and the release archives it fetches</td><td colspan="2">Docker, Inc.</td></tr>
<tr><td><a id="isolating-runtime"></a>Isolating container runtime</td><td>A runtime that gives every container a user namespace of its own, so system software such as an engine runs without <code>--privileged</code>; Sysbox, <code>sysbox-runc</code></td><td colspan="2">Docker, Inc. (Nestybox)</td></tr>
<tr><td><a id="image-registry"></a>Image registry</td><td>Serves the images the inner engine pulls and receives the images the workflow publishes; Docker Hub</td><td colspan="2">Docker, Inc.</td></tr>
<tr><td><a id="registry-mirror"></a>Registry mirror</td><td>A pull-through cache of the image registry that the inner engine pulls through; in the test stack the image <code>registry:2</code> of the Distribution project</td><td colspan="2">Cloud Native Computing Foundation</td></tr>
<tr><td><a id="ci-service"></a>CI service</td><td>Runs the workflow on native amd64 and arm64 runners; GitHub Actions</td><td colspan="2">GitHub, Inc.</td></tr>
<tr><td><a id="linux-distribution"></a>Linux distribution</td><td>The packages the build stage installs through <code>mwaeckerlin/very-base</code>; Alpine Linux</td><td colspan="2">Alpine Linux project</td></tr>
</table>
