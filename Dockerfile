FROM mwaeckerlin/very-base AS build
ENV XDG_RUNTIME_DIR="/docker"
RUN $PKG_INSTALL shadow-uidmap fuse-overlayfs slirp4netns iproute2 iptables ip6tables libcap-setcap libcap-getcap
# the subordinate id ranges of the daemon user, "start:count" separated by
# spaces; they are fixed at build time, because whoever can change them at
# run time chooses which ids of the host the inner containers get. The
# default suits a privileged container on a plain host
ARG DOCKER_SUBID_RANGES="31072:65536"
RUN for range in ${DOCKER_SUBID_RANGES}; do echo ${RUN_USER}:${range} >> /etc/subuid; echo ${RUN_USER}:${range} >> /etc/subgid; done
RUN mkdir -p ${XDG_RUNTIME_DIR}
RUN ${ALLOW_USER} ${XDG_RUNTIME_DIR}
# separate data directory: persistence volumes mount here, never on
# ${XDG_RUNTIME_DIR} (that would mask the toolchain with stale binaries)
RUN mkdir -p /docker-data
RUN ${ALLOW_USER} /docker-data
USER ${RUN_USER}
# SKIP_IPTABLES only skips the installer's build-host kernel-module check
# (iptables itself is installed above); the exec_setuptool call is removed
# because it starts rootlesskit — impossible inside a build container (no
# user namespaces). Only the downloaded binaries are needed here, the
# daemon function is verified at runtime by tests/run-e2e.sh
RUN wget -qO- https://get.docker.com/rootless | sed -e 's/curl .*-o /wget -qO/' -e 's/^[[:space:]]*exec_setuptool .*/true/' | SKIP_IPTABLES=1 HOME=${XDG_RUNTIME_DIR} sh
USER root

FROM mwaeckerlin/scratch AS common
ENV CONTAINERNAME="dockindock"
ENV XDG_RUNTIME_DIR="/docker"
# ${XDG_RUNTIME_DIR}/bin holds the rootless docker toolchain; it precedes the
# system paths deliberately — the binaries exist nowhere else, and the whole
# directory belongs to the same unprivileged user the daemon runs as
ENV PATH="${XDG_RUNTIME_DIR}/bin:$PATH"
ENV DOCKER_HOST="unix://${XDG_RUNTIME_DIR}/docker.sock"
ENV DOCKER_DATA_ROOT="/docker-data"
ENV DOCKER_TCP_PORT=""
ENV DOCKER_REGISTRY_MIRROR=""
ENV DOCKER_INSECURE_REGISTRIES=""
COPY --from=build / /
ADD --chmod=755 files/entrypoint.sh /entrypoint.sh
# the arguments are additional daemon options or a command of their own
# (see files/entrypoint.sh); without any, the daemon starts as configured
ENTRYPOINT ["/entrypoint.sh"]
WORKDIR /home/${RUN_USER}

# the tag "sysbox": under Sysbox, root of the container is root of its own
# user namespace and holds no right on the host, so the daemon runs as that
# root, without rootlesskit, which needs /dev/net/tun that Sysbox does not
# provide; Sysbox expects the inner data at /var/lib/docker
FROM common AS sysbox
ENV DOCKER_DATA_ROOT="/var/lib/docker"
USER root

# the default tag: the rootless daemon as the unprivileged user
FROM common AS rootless
USER root
# CAP_SYS_ADMIN file capability on the rootlesskit supervisor: current
# Ubuntu hosts block user-namespace creation for capability-less processes
# (kernel.apparmor_restrict_unprivileged_userns) — the capability is the
# documented exemption and keeps the image independent of any host
# AppArmor/sysctl configuration. Only the small supervisor carries it
# (inside an already privileged container); the daemon and all workloads
# still run as the unprivileged user. Set in the final stage so it is
# guaranteed to survive into the shipped image.
RUN setcap cap_sys_admin+ep ${XDG_RUNTIME_DIR}/bin/rootlesskit
USER ${RUN_USER}
