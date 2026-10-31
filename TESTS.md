# Tests

Register of all tests, grouped by kind and sorted by the [FEATURES.md](FEATURES.md) number each test covers. `npm test` runs everything; the guard `tests/docs-contract.sh` fails when a feature has no test entry here or when any test carries a skip/xfail marker — tests are never skipped.

## End-to-end

The suite starts a real privileged container and exercises it with `docker exec`.

- **F1** `tests/run-e2e.sh` › daemon_answers_docker_info — the rootless daemon comes up and answers `docker info`.
- **F2** `tests/run-e2e.sh` › inner_container_runs — an inner container is pulled and runs (`docker run --rm alpine` prints its marker).
- **F3** `tests/run-e2e.sh` › client_env_preconfigured — `docker version` succeeds with the shipped default environment.
- **F4** `tests/run-e2e.sh` › data_root_effective — the running daemon really stores under `/docker-data`.
- **F5** `tests/run-e2e.sh` › tcp_endpoint_reachable — a second daemon with `DOCKER_TCP_PORT` answers the API over the container network.
- **F7** `tests/run-e2e.sh` › daemon_options_applied — a daemon given `--registry-mirror` and `--insecure-registry` as its command lists the mirror in `docker info`.
- **F7** `tests/run-e2e.sh` › pull_through_mirror — a pull in that daemon succeeds and appears in the request log of the pull-through cache in the stack (docker falls back to Docker Hub silently, so the pull alone proves nothing).
- **F9** `tests/run-e2e.sh` › sysbox_tag_runs_without_tun_in_65537_ids — the `sysbox` tag started inside the rootless daemon, whose containers have 65537 ids as under Sysbox, with an empty `/dev/net` so that `/dev/net/tun` is missing as under Sysbox, runs an inner container of its own.
- **F9** `tests/run-e2e.sh` › sysbox_tag_daemon_is_root_dockerd — in that container process 1 is `dockerd`, it runs as uid 0, and it stores under `/var/lib/docker`.
- **F9** `tests/run-e2e.sh` › default_ranges_refused_in_65537_ids — the default tag started there stops with the `newuidmap` error that Sysbox gives (negative check).

## Image contract

- **F1** `tests/config-contract.sh` › rootless_launcher, subordinate_ids — dockerd-rootless.sh is shipped and the subordinate id ranges exist.
- **F9** `tests/config-contract.sh` › runs_as_root_of_the_container — the default user of the `sysbox` tag is root.
- **F9** `tests/config-contract.sh` › starts_dockerd_without_rootlesskit, tcp_port_applied — with launchers in place of `dockerd` and `dockerd-rootless.sh`, the `sysbox` tag starts `dockerd` on the socket and `/var/lib/docker`, with and without `DOCKER_TCP_PORT`; starts_rootless — the default tag starts `dockerd-rootless.sh` (negative check).
- **F1** `tests/config-contract.sh` › unprivileged_user — the default user is not root.
- **F3** `tests/config-contract.sh` › docker_client, docker_host_env — the client binary runs and `DOCKER_HOST` is preconfigured.
- **F4** `tests/config-contract.sh` › data_dir_writable — `/docker-data` exists and is writable for the daemon user.
- **F5** `tests/config-contract.sh` › invalid_tcp_port_rejected, invalid_data_root_rejected — malformed option values abort startup with a clear error (negative checks).
- **F7** `tests/config-contract.sh` › owned_data_root_option_rejected, owned_host_option_rejected — `--data-root` and `-H` given as options abort startup and name the setting to use instead (negative checks).
- **F7** `tests/config-contract.sh` › misspelt_option_stops_daemon — a misspelt option stops the daemon with an error naming the option (negative check).
- **F7** `tests/config-contract.sh` › command_runs_unchanged — a command that is no option runs unchanged, as images built on this one need.
- **F8** `tests/config-contract.sh` › registry_variables_default_empty — without the two settings the daemon command line carries the given option and neither `--registry-mirror` nor `--insecure-registry` (default case).
- **F8** `tests/config-contract.sh` › registry_variables_applied — two mirrors separated by a comma and two insecure registries separated by a space give exactly one option each, in order, after the option given as command (override case).
- **F8** `tests/config-contract.sh` › option_in_registry_mirror_rejected, newline_in_insecure_registries_rejected — an entry that reads as an option and an entry with a newline abort startup with an error naming the setting (negative checks).

## Documentation contract

- **F8** `tests/docs-contract.sh` › every_setting_documented — every `DOCKER_*` setting the entrypoint reads (`DOCKER_DATA_ROOT`, `DOCKER_TCP_PORT`, `DOCKER_REGISTRY_MIRROR`, `DOCKER_INSECURE_REGISTRIES`) has a default in the Dockerfile and an entry under Configuration in the README.

## Workflow contract

- **F6** `tests/workflow-contract.sh` of `mwaeckerlin/scratch` — the reusable workflow selects exactly the images a repository publishes; this repository calls it from `.github/workflows/docker.yml`.
