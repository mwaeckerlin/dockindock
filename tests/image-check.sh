#!/usr/bin/env bash
# Runs the image check against the image that this run builds for this
# checkout, under a tag of its own, so another checkout that builds the product
# tag in between cannot change what is checked. The production build of the npm
# script before it stays as it is; the tag of this check is removed afterwards.
#
# Usage: tests/image-check.sh

set -uo pipefail
cd "$(dirname "$0")/.."

source tests/stack.sh
stack_use dockindock-e2e
export E2E_IMAGE="dockindock-test:${E2E_OWNER}" E2E_SYSBOX_IMAGE="dockindock-test:sysbox-${E2E_OWNER}"
COMPOSE=(docker compose -f tests/e2e/docker-compose.yml)

# the lock of the stack is held from the build to the removal of the tags
STATUS=0
"${COMPOSE[@]}" build --quiet dockindock dockindock-sysbox || STATUS=1
if [[ ${STATUS} -eq 0 ]]; then
    bash tests/config-contract.sh "${E2E_IMAGE}" "${E2E_SYSBOX_IMAGE}"
    STATUS=$?
fi
if ! stack_image_rm "${E2E_IMAGE}" "${E2E_SYSBOX_IMAGE}"; then
    echo "the images of this check could not be removed" >&2
    [[ ${STATUS} -eq 0 ]] && STATUS=1
fi
exit "${STATUS}"
