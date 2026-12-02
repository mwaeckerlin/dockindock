#!/usr/bin/env bash
# Ownership contract of tests/stack.sh and tests/run-e2e.sh, with a fake
# `docker` first in PATH: a stack is changed only when its containers were
# listed and every one of them carries this checkout's owner label, only while
# the lock of the stack is free, and a failed removal stops the runner before
# it starts anything. The fake docker records its calls; no stack is started.
#
# Usage: tests/stack-ownership.sh

set -uo pipefail
ROOT="$(dirname "$(dirname "$(realpath "$0")")")"
OWNER="$(printf '%s' "${ROOT}" | sha256sum | cut -c1-8)"
STACK=dockindock-e2e
RUNNER=run-e2e.sh

PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

WORK=$(mktemp -d)
trap 'rm -rf "${WORK}"' EXIT
mkdir "${WORK}/bin"
cat > "${WORK}/bin/docker" << 'FAKE'
#!/usr/bin/env bash
echo "$* [project=${COMPOSE_PROJECT_NAME:-}]" >> "${FAKE_DOCKER_LOG}"
# a compose build, create or up that fails, as the case sets it
if [[ "$1" == compose && -n "${FAKE_COMPOSE_FAIL:-}" && " $* " == *" ${FAKE_COMPOSE_FAIL} "* ]]; then
    echo "Error: docker compose ${FAKE_COMPOSE_FAIL} failed" >&2
    exit 1
fi
# compose refuses a file whose ${VAR:?message} variable is unset or empty
if [[ "$1" == compose ]]; then
    args=("$@")
    for ((i = 0; i < ${#args[@]}; i++)); do
        [[ "${args[i]}" == -f ]] || continue
        for var in $(grep -o -E '\$\{[A-Za-z_][A-Za-z0-9_]*:\?' "${args[i+1]}" 2> /dev/null | tr -d '${:?'); do
            if [[ -z "${!var:-}" ]]; then
                echo "required variable ${var} is missing a value" >&2
                exit 1
            fi
        done
    done
fi
if [[ "$1" == ps ]]; then
    case "${FAKE_PS}" in
        fail) exit 1 ;;
        empty) ;;
        own) echo "c1 ${FAKE_OWNER}" ;;
        foreign) echo "c1 ffffffff" ;;
        unlabelled) echo "c1 " ;;
        mixed) echo "c1 ${FAKE_OWNER}"; echo "c2 ${FAKE_OWNER}"; echo "c3 " ;;
    esac
fi
if [[ "$1" == compose && " $* " == *" down "* && "${FAKE_DOWN:-ok}" == fail ]]; then
    exit 1
fi
[[ "$1 $2" == "image rm" && -n "${FAKE_RM_SLEEP:-}" ]] && { sleep "${FAKE_RM_SLEEP}"; echo "removal finished" >> "${FAKE_DOCKER_LOG}"; }
if [[ "$1 $2" == "image rm" && "${FAKE_RM:-ok}" == fail ]]; then
    exit 1
fi
# the images a build is asked to make, as the variables of the wrapper name them
if [[ "$1" == compose && " $* " == *" build "* ]]; then
    echo "built ${E2E_IMAGE:-} ${E2E_SYSBOX_IMAGE:-} ${E2E_BASE_IMAGE:-} ${E2E_CLIENT_IMAGE:-}" >> "${FAKE_DOCKER_LOG}.builds"
fi
# a build that takes its time, for the signal that arrives while it runs
if [[ "$1" == compose && " $* " == *" build "* && -n "${FAKE_BUILD_SLEEP:-}" ]]; then
    sleep "${FAKE_BUILD_SLEEP}"
fi
# the commands of the contract scripts: create, remove, run and inspect
case "$1" in
    create)
        case "${FAKE_CREATE:-ok}" in
            fail) echo "Error response from daemon: create failed" >&2; exit 1 ;;
            conflict) echo 'Conflict. The container name "/fixed" is already in use by container "abc"' >&2; exit 1 ;;
            *) printf '%064d\n' 0 ;;
        esac ;;
    rm) [[ "${FAKE_CONTAINER_RM:-ok}" == fail ]] && { echo "Error: cannot remove" >&2; exit 1; } ;;
    run)
        [[ -n "${FAKE_RUN_SLEEP:-}" ]] && sleep "${FAKE_RUN_SLEEP}"
        [[ "${FAKE_RUN:-ok}" == failwithoutput ]] && { printf '%s\n' "${FAKE_RUN_OUTPUT:-}"; exit 1; } ;;
    volume | network)
        if [[ "$2" == ls ]]; then
            mode="${FAKE_VOLUMES:-absent}"
            [[ "$1" == network ]] && mode="${FAKE_NETWORKS:-absent}"
            # the query is `--filter label=...` or `--filter name=...`; FAKE_VIA names the one that answers,
            # the other one is listed successfully and empty
            query="${4%%=*}"
            [[ "${FAKE_VIA:-both}" != both && "${FAKE_VIA}" != "${query}" ]] && exit 0
            case "${mode}" in
                fail) exit 1 ;;
                substring) echo "other-${COMPOSE_PROJECT_NAME}_x ffffffff" ;;
                own) echo "${COMPOSE_PROJECT_NAME}_x ${FAKE_OWNER}" ;;
                foreign) echo "${COMPOSE_PROJECT_NAME}_x ffffffff" ;;
                unlabelled) echo "${COMPOSE_PROJECT_NAME}_x " ;;
                mixed) echo "${COMPOSE_PROJECT_NAME}_x ${FAKE_OWNER}"; echo "${COMPOSE_PROJECT_NAME}_y " ;;
            esac
        fi ;;
    image)
        if [[ "$2" == inspect && " $* " == *" --format "* || "$2" == inspect && " $* " == *" -f "* ]]; then
            [[ "${FAKE_INSPECT:-ok}" == failwithoutput ]] && { printf '%s\n' "${FAKE_INSPECT_OUTPUT:-}"; exit 1; }
        fi
        if [[ "$2" == ls ]]; then
            # FAKE_IMAGES lists the images that exist: a lookup by reference finds only those
            if [[ -n "${FAKE_IMAGES:-}" ]]; then
                reference=""
                for argument in "$@"; do [[ "${argument}" == reference=* ]] && reference="${argument#reference=}"; done
                [[ " ${FAKE_IMAGES} " == *" ${reference} "* ]] && echo "0123456789ab"
                exit 0
            fi
            case "${FAKE_IMAGE_LS:-present}" in
                fail) exit 1 ;;
                absent) ;;
                *) echo "0123456789ab" ;;
            esac
        fi ;;
esac
exit 0
FAKE
chmod +x "${WORK}/bin/docker"
export PATH="${WORK}/bin:${PATH}"
export FAKE_DOCKER_LOG="${WORK}/docker.log"
export FAKE_OWNER="${OWNER}"
export E2E_LOCK_DIR="${WORK}/locks"

# a command of the fake log that changes a stack
_changed() { grep -q -E '^(compose .* )?(down|up|run|build|rm|kill|start|restart|exec|tag|save|image)( |$)' "${FAKE_DOCKER_LOG}"; }

# _helper <listing> <down>: stack_down of the helper under the fake listing
_helper() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS="$1" FAKE_DOWN="$2" bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); stack_down' _ "${ROOT}" "${STACK}" 2>&1)
    STATUS=$?
}

echo "==> Ownership contract: tests/stack.sh and tests/${RUNNER}"

# the own stack, and a successfully listed empty one, are removed under the project of the checkout
for listing in own empty; do
    _helper "${listing}" ok
    if [[ ${STATUS} -eq 0 ]] && grep -q "^compose -f x.yml down --volumes --remove-orphans \[project=${STACK}-${OWNER}\]" "${FAKE_DOCKER_LOG}"; then
        _pass "${listing}_stack_is_removed_under_the_project_of_the_checkout"
    else
        _fail "${listing}_stack_is_removed_under_the_project_of_the_checkout" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
    fi
done

# a failing removal fails the helper
_helper own fail
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"failed"* ]]; then
    _pass "failed_removal_fails_the_helper"
else
    _fail "failed_removal_fails_the_helper" "exit ${STATUS}: ${OUTPUT}"
fi

# the final cleanup of a runner: it keeps the status of the work, and a green
# run turns red when the removal of the stack or of an image fails
# _finish <work-status> <down> <image-rm>: a runner trap around work that exits with <work-status>
_finish() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own FAKE_DOWN="$2" FAKE_RM="$3" bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); cleanup() { stack_down && stack_image_rm img:1; }; STACK_CLEANUP=cleanup; trap stack_finish EXIT; exit "$3"' _ "${ROOT}" "${STACK}" "$1" 2>&1)
    STATUS=$?
}
_finish 0 ok ok
if [[ ${STATUS} -eq 0 ]]; then _pass "green_run_stays_green_after_a_clean_cleanup"; else _fail "green_run_stays_green_after_a_clean_cleanup" "exit ${STATUS}: ${OUTPUT}"; fi
_finish 0 fail ok
if [[ ${STATUS} -ne 0 ]]; then _pass "green_run_turns_red_when_the_stack_removal_fails"; else _fail "green_run_turns_red_when_the_stack_removal_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_finish 0 ok fail
if [[ ${STATUS} -ne 0 ]]; then _pass "green_run_turns_red_when_the_image_removal_fails"; else _fail "green_run_turns_red_when_the_image_removal_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_finish 3 fail fail
if [[ ${STATUS} -eq 3 ]]; then _pass "red_run_keeps_its_status_when_the_cleanup_fails"; else _fail "red_run_keeps_its_status_when_the_cleanup_fails" "exit ${STATUS}: ${OUTPUT}"; fi

# the runner keeps a stack it cannot list, one with a container of another
# owner, and one with a container without an owner label, also at the end of a list
for listing in fail foreign unlabelled mixed; do
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS="${listing}" bash "${ROOT}/tests/${RUNNER}" 2>&1)
    STATUS=$?
    if [[ ${STATUS} -ne 0 ]] && ! _changed && [[ "${OUTPUT}" == *"could not be listed"* || "${OUTPUT}" == *"another owner or without an owner label"* ]]; then
        _pass "runner_keeps_the_stack_on_a_${listing}_listing"
    else
        _fail "runner_keeps_the_stack_on_a_${listing}_listing" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
    fi
done

# _direct_run: the runner under the fake docker, with the listing of the own stack
_direct_run() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_PS=own bash "${ROOT}/tests/${RUNNER}" 2>&1)
    STATUS=$?
}
# a build, a creation or a start of the stack that fails stops the run before any
# test starts; the stack is removed by the exit trap, and the run is red
FAKE_COMPOSE_FAIL=build _direct_run
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"no test runs"* ]] \
        && ! grep -q -E '^compose .* (exec|logs) ' "${FAKE_DOCKER_LOG}" \
        && [[ $(grep -c -E '^compose .* down ' "${FAKE_DOCKER_LOG}") -ge 2 ]]; then
    _pass "run_stops_before_any_test_when_the_stack_build_fails"
else
    _fail "run_stops_before_any_test_when_the_stack_build_fails" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
fi
FAKE_COMPOSE_FAIL=up _direct_run
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"no test runs"* ]] \
        && ! grep -q -E '^compose .* (exec|logs) ' "${FAKE_DOCKER_LOG}" \
        && [[ $(grep -c -E '^compose .* down ' "${FAKE_DOCKER_LOG}") -ge 2 ]]; then
    _pass "run_stops_before_any_test_when_the_stack_up_fails"
else
    _fail "run_stops_before_any_test_when_the_stack_up_fails" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
fi

# a removal that fails at the start stops the runner before it builds or starts anything
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(FAKE_PS=own FAKE_DOWN=fail bash "${ROOT}/tests/${RUNNER}" 2>&1)
STATUS=$?
if [[ ${STATUS} -ne 0 ]] && ! grep -q -E '^(compose .* )?(up|run|build|exec|tag|save|image)( |$)' "${FAKE_DOCKER_LOG}" && [[ "${OUTPUT}" == *"failed, so it may still stand"* ]]; then
    _pass "runner_does_not_start_after_a_failed_removal"
else
    _fail "runner_does_not_start_after_a_failed_removal" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
fi

# the variables the compose files require are defined before the first compose
# call, with none of them in the environment of the runner; the fake compose
# refuses a missing one like compose does
for variable in E2E_OWNER E2E_IMAGE E2E_BASE_IMAGE E2E_CLIENT_IMAGE E2E_SYSBOX_IMAGE; do unset "${variable}"; done
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(FAKE_PS=own FAKE_DOWN=fail bash "${ROOT}/tests/${RUNNER}" 2>&1)
if [[ "${OUTPUT}" != *"required variable"* ]] && grep -q -E '^compose .* down ' "${FAKE_DOCKER_LOG}"; then
    _pass "runner_defines_the_required_variables_before_the_first_compose_call"
else
    _fail "runner_defines_the_required_variables_before_the_first_compose_call" "${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
fi
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(FAKE_PS=own bash "${ROOT}/tests/image-check.sh" 2>&1)
if [[ "${OUTPUT}" != *"required variable"* ]] && grep -q -E '^compose .* build ' "${FAKE_DOCKER_LOG}"; then
    _pass "image_check_defines_the_required_variables_before_the_build"
else
    _fail "image_check_defines_the_required_variables_before_the_build" "${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
fi

# the lock of the stack is held: the runner touches nothing
mkdir -p "${E2E_LOCK_DIR}"
exec 8> "${E2E_LOCK_DIR}/e2e-${STACK}.lock"
flock -n 8
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(FAKE_PS=own bash "${ROOT}/tests/${RUNNER}" 2>&1)
STATUS=$?
if [[ ${STATUS} -ne 0 ]] && [[ ! -s "${FAKE_DOCKER_LOG}" ]] && [[ "${OUTPUT}" == *"another command of the stack ${STACK}"* ]]; then
    _pass "runner_changes_nothing_while_the_lock_is_held"
else
    _fail "runner_changes_nothing_while_the_lock_is_held" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
fi
# the image check takes the same lock before it builds anything
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(FAKE_PS=own bash "${ROOT}/tests/image-check.sh" 2>&1)
STATUS=$?
if [[ ${STATUS} -ne 0 ]] && [[ ! -s "${FAKE_DOCKER_LOG}" ]] && [[ "${OUTPUT}" == *"another command of the stack ${STACK}"* ]]; then
    _pass "image_check_builds_nothing_while_the_lock_is_held"
else
    _fail "image_check_builds_nothing_while_the_lock_is_held" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"
fi
exec 8>&-

# _contract <name> <script> <image>...: the real contract script under the fake docker
# (environment of the call: FAKE_*); its output in OUTPUT, its status in STATUS
_contract() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(bash "${ROOT}/tests/$1" "${@:2}" 2>&1)
    STATUS=$?
}
# _expect_fail <case> <name-in-the-output>: the contract exits red and names the failed case
_expect_fail() {
    if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"FAIL  $2"* ]]; then
        _pass "$1"
    else
        _fail "$1" "exit ${STATUS}, no FAIL for $2: ${OUTPUT: -400}"
    fi
}

# a successful-looking output of a failed `docker run` or inspect is no pass
FAKE_RUN=failwithoutput FAKE_RUN_OUTPUT=root _contract config-contract.sh img:1 img:sysbox
_expect_fail "failed_run_with_root_output_fails_the_sysbox_user_case" "img:sysbox_runs_as_root_of_the_container"
FAKE_RUN=failwithoutput FAKE_RUN_OUTPUT=somebody _contract config-contract.sh img:1 img:sysbox
_expect_fail "failed_run_with_user_output_fails_the_unprivileged_user_case" "img:1_unprivileged_user"
FAKE_RUN=failwithoutput FAKE_RUN_OUTPUT=COMMAND-OK _contract config-contract.sh img:1 img:sysbox
_expect_fail "failed_run_with_command_output_fails_the_command_case" "img:1_command_runs_unchanged"
FAKE_INSPECT=failwithoutput FAKE_INSPECT_OUTPUT='[DOCKER_HOST=unix:///docker/docker.sock]' _contract config-contract.sh img:1 img:sysbox
_expect_fail "failed_inspect_with_env_output_fails_the_env_case" "img:1_docker_host_env"

# the check of unprivileged helpers, on fixtures of its own
_fixture() {
    rm -rf "${WORK}/fx" && mkdir -p "${WORK}/fx/$1"
    printf '%b' "$2" > "${WORK}/fx/$1/$3"
}
_unprivileged() {
    OUTPUT=$(bash "${ROOT}/tests/unprivileged-contract.sh" "${WORK}/fx" 2>&1)
    STATUS=$?
}
_fixture a 'FROM python:3.12-slim\nRUN true\n' Dockerfile
_unprivileged
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"FAIL  dockerfile_a_Dockerfile_ends_with_a_non_root_user"* ]]; then _pass "dockerfile_without_user_fails"; else _fail "dockerfile_without_user_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'FROM python:3.12-slim\nUSER root\n' Dockerfile
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "dockerfile_with_root_user_fails"; else _fail "dockerfile_with_root_user_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'FROM python:3.12-slim\nUSER app:app\n' Dockerfile
_unprivileged
if [[ ${STATUS} -eq 0 ]]; then _pass "dockerfile_with_non_root_user_passes"; else _fail "dockerfile_with_non_root_user_passes" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  helper:\n    image: alpine\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"FAIL  compose_a_docker-compose.yml_helper_sets_user"* ]]; then _pass "compose_foreign_image_without_user_fails"; else _fail "compose_foreign_image_without_user_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  helper:\n    image: alpine\n    user: "10001:10001"\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -eq 0 ]]; then _pass "compose_foreign_image_with_user_passes"; else _fail "compose_foreign_image_with_user_passes" "exit ${STATUS}: ${OUTPUT}"; fi

# the images of this checkout are found by reference first; an absent one is left alone,
# a listing or a removal that fails fails, and nothing is pruned
_image_rm() {
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(FAKE_IMAGE_LS="$1" FAKE_RM="$2" bash -c 'source "$1/tests/stack.sh"; stack_image_rm img:1' _ "${ROOT}" 2>&1)
    STATUS=$?
}
_image_rm present ok
if [[ ${STATUS} -eq 0 ]] && grep -q "^image ls --quiet --filter reference=img:1" "${FAKE_DOCKER_LOG}" && grep -q "^image rm img:1" "${FAKE_DOCKER_LOG}" && ! grep -q "prune" "${FAKE_DOCKER_LOG}"; then _pass "image_is_listed_by_reference_then_removed"; else _fail "image_is_listed_by_reference_then_removed" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"; fi
_image_rm absent ok
if [[ ${STATUS} -eq 0 ]] && ! grep -q "^image rm" "${FAKE_DOCKER_LOG}"; then _pass "absent_image_is_not_removed"; else _fail "absent_image_is_not_removed" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"; fi
_image_rm fail ok
if [[ ${STATUS} -ne 0 ]] && ! grep -q "^image rm" "${FAKE_DOCKER_LOG}"; then _pass "failed_image_listing_fails_and_removes_nothing"; else _fail "failed_image_listing_fails_and_removes_nothing" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"; fi
_image_rm present fail
if [[ ${STATUS} -ne 0 ]]; then _pass "failed_image_removal_fails"; else _fail "failed_image_removal_fails" "exit ${STATUS}: ${OUTPUT}"; fi

# an explicit user: decides over the Dockerfile and the image; a later USER decides in a Dockerfile
_fixture a 'FROM python:3.12-slim\nUSER app\nUSER root\n' Dockerfile
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "dockerfile_with_a_later_root_user_fails"; else _fail "dockerfile_with_a_later_root_user_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'FROM mwaeckerlin/product\nUSER root\n' Dockerfile
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "product_dockerfile_with_root_user_fails"; else _fail "product_dockerfile_with_root_user_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  helper:\n    build: .\n    user: root\n' docker-compose.yml
printf 'FROM python:3.12-slim\nUSER tester\n' > "${WORK}/fx/a/Dockerfile"
_unprivileged
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"FAIL  compose_a_docker-compose.yml_helper_sets_user"* ]]; then _pass "built_helper_with_user_tester_and_user_root_fails"; else _fail "built_helper_with_user_tester_and_user_root_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  helper:\n    image: alpine\n    user: "0:0"\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -ne 0 && "${OUTPUT}" == *"FAIL  compose_a_docker-compose.yml_helper_sets_user"* ]]; then _pass "foreign_image_with_user_0_0_fails"; else _fail "foreign_image_with_user_0_0_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  helper:\n    image: ${E2E_IMAGE}\n    user: 0\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -ne 0 ]]; then _pass "product_image_with_user_0_fails"; else _fail "product_image_with_user_0_fails" "exit ${STATUS}: ${OUTPUT}"; fi
_fixture a 'services:\n  helper:\n    build: .\n    user: "10001:10001"\n' docker-compose.yml
_unprivileged
if [[ ${STATUS} -eq 0 ]]; then _pass "built_helper_with_user_10001_passes"; else _fail "built_helper_with_user_10001_passes" "exit ${STATUS}: ${OUTPUT}"; fi

# the volumes and networks of the project are owner-checked as the containers are: with no
# container listed, a missing, foreign or mixed owner or a failed listing keeps everything
for kind in volume network; do
    var=FAKE_VOLUMES
    [[ "${kind}" == network ]] && var=FAKE_NETWORKS
    for state in unlabelled foreign mixed fail; do
        : > "${FAKE_DOCKER_LOG}"
        OUTPUT=$(env FAKE_PS=empty "${var}=${state}" bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); stack_down' _ "${ROOT}" "${STACK}" 2>&1)
        STATUS=$?
        if [[ ${STATUS} -ne 0 ]] && ! grep -q -E '^compose .* down ' "${FAKE_DOCKER_LOG}" && [[ "${OUTPUT}" == *"another owner or without an owner label"* || "${OUTPUT}" == *"could not be listed"* ]]; then
            _pass "empty_containers_with_${state}_${kind}s_keep_the_stack"
        else
            _fail "empty_containers_with_${state}_${kind}s_keep_the_stack" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
        fi
    done
done
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(env FAKE_PS=empty FAKE_VOLUMES=own FAKE_NETWORKS=own bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); stack_down' _ "${ROOT}" "${STACK}" 2>&1)
STATUS=$?
if [[ ${STATUS} -eq 0 ]] && grep -q "^compose -f x.yml down --volumes --remove-orphans \[project=${STACK}-${OWNER}\]" "${FAKE_DOCKER_LOG}" && grep -q "^volume ls --filter name=${STACK}-${OWNER}_" "${FAKE_DOCKER_LOG}" && grep -q "^network ls --filter label=com.docker.compose.project=${STACK}-${OWNER}" "${FAKE_DOCKER_LOG}"; then _pass "owned_volumes_and_networks_are_removed_with_the_stack"; else _fail "owned_volumes_and_networks_are_removed_with_the_stack" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"; fi
for var in FAKE_VOLUMES FAKE_NETWORKS; do
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(env FAKE_PS=empty "${var}=foreign" bash "${ROOT}/tests/${RUNNER}" 2>&1)
    STATUS=$?
    if [[ ${STATUS} -ne 0 ]] && ! _changed && [[ "${OUTPUT}" == *"another owner or without an owner label"* ]]; then _pass "runner_keeps_a_stack_with_foreign_${var#FAKE_}"; else _fail "runner_keeps_a_stack_with_foreign_${var#FAKE_}" "exit ${STATUS}: ${OUTPUT: -300}; $(cat "${FAKE_DOCKER_LOG}")"; fi
done

# the name query alone: the label query is listed successfully and empty, and only the name
# query (the prefix `<project>_`) names a resource of another owner, without one, mixed or fails
for kind in volume network; do
    var=FAKE_VOLUMES
    [[ "${kind}" == network ]] && var=FAKE_NETWORKS
    for via in name label; do
        for state in unlabelled foreign mixed fail; do
            : > "${FAKE_DOCKER_LOG}"
            OUTPUT=$(env FAKE_PS=empty FAKE_VIA="${via}" "${var}=${state}" bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); stack_down' _ "${ROOT}" "${STACK}" 2>&1)
            STATUS=$?
            if [[ ${STATUS} -ne 0 ]] && ! grep -q -E '^compose .* down ' "${FAKE_DOCKER_LOG}" && [[ "${OUTPUT}" == *"another owner or without an owner label"* || "${OUTPUT}" == *"could not be listed"* ]]; then
                _pass "via_${via}_${state}_${kind}s_keep_the_stack"
            else
                _fail "via_${via}_${state}_${kind}s_keep_the_stack" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"
            fi
        done
    done
    # green control: a name that only contains the project name is no resource of the project
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(env FAKE_PS=empty FAKE_VIA=name "${var}=substring" bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); stack_down' _ "${ROOT}" "${STACK}" 2>&1)
    STATUS=$?
    if [[ ${STATUS} -eq 0 ]] && grep -q -E '^compose .* down ' "${FAKE_DOCKER_LOG}"; then _pass "unrelated_substring_${kind}_name_does_not_block_the_removal"; else _fail "unrelated_substring_${kind}_name_does_not_block_the_removal" "exit ${STATUS}: ${OUTPUT}; $(cat "${FAKE_DOCKER_LOG}")"; fi
done

# negative in a copy: without the volume and network check, the same foreign volume is removed with the stack
mkdir -p "${WORK}/idle/tests"
IDLE=$(<"${ROOT}/tests/stack.sh")
LOOP='for kind in volume network; do'
NOLOOP='for kind in; do'
IDLE="${IDLE/"${LOOP}"/"${NOLOOP}"}"
if [[ "${IDLE}" != *"${LOOP}"* ]]; then
    printf '%s\n' "${IDLE}" > "${WORK}/idle/tests/stack.sh"
    : > "${FAKE_DOCKER_LOG}"
    OUTPUT=$(env FAKE_PS=empty FAKE_VOLUMES=foreign bash -c 'source "$1/tests/stack.sh"; stack_use "$2"; COMPOSE=(docker compose -f x.yml); stack_down' _ "${WORK}/idle" "${STACK}" 2>&1)
    STATUS=$?
    if [[ ${STATUS} -eq 0 ]] && grep -q -E '^compose .* down ' "${FAKE_DOCKER_LOG}"; then _pass "mutant_without_the_volume_and_network_check_removes_the_foreign_volume"; else _fail "mutant_without_the_volume_and_network_check_removes_the_foreign_volume" "exit ${STATUS}: ${OUTPUT}"; fi
else
    _fail "mutant_of_the_volume_check_was_built" "the loop of stack_owned has another form"
fi

# the wrapper removes its private tags on every way out: a signal while the build or the contract still
# runs in the foreground ends it with 143 and leaves no tag, also when the lookup or the removal fails;
# a copy without the exit trap leaves the tags behind
OWN_TAGS=("dockindock-test:${OWNER}" "dockindock-test:sysbox-${OWNER}")
# _both_tags <log line prefix>: the log holds a line of that prefix for each of the two private tags of the wrapper
_both_tags() {
    local tag
    for tag in "${OWN_TAGS[@]}"; do
        grep -q -E "^$1${tag}( |$)" "${FAKE_DOCKER_LOG}" || return 1
    done
}
for phase in build contract; do
    for failure in none rm ls; do
        : > "${FAKE_DOCKER_LOG}"
        sleeper=FAKE_RUN_SLEEP=5
        [[ "${phase}" == build ]] && sleeper=FAKE_BUILD_SLEEP=5
        injected=FAKE_UNUSED=1
        [[ "${failure}" == rm ]] && injected=FAKE_RM=fail
        [[ "${failure}" == ls ]] && injected=FAKE_IMAGE_LS=fail
        env "${sleeper}" "${injected}" timeout --preserve-status --signal=TERM 2 bash "${ROOT}/tests/image-check.sh"  > "${WORK}/interrupted.out" 2>&1
        STATUS=$?
        if [[ ${STATUS} -eq 143 ]] && _both_tags "image ls --quiet --filter reference=" && { [[ "${failure}" == ls ]] || _both_tags "image rm "; }; then
            _pass "signal_during_the_${phase}_removes_the_tags_and_keeps_143_with_failing_${failure}"
        else
            _fail "signal_during_the_${phase}_removes_the_tags_and_keeps_143_with_failing_${failure}" "exit ${STATUS}: $(cat "${FAKE_DOCKER_LOG}")"
        fi
    done
done
mkdir -p "${WORK}/leakywrapper/tests"
LEAKY=$(<"${ROOT}/tests/image-check.sh")
TRAP='trap finish EXIT'
NOTRAP='trap : EXIT'
LEAKY="${LEAKY/"${TRAP}"/"${NOTRAP}"}"
if [[ "${LEAKY}" == *"${NOTRAP}"* ]]; then
    cp "${ROOT}/tests/stack.sh" "${WORK}/leakywrapper/tests/stack.sh"
    mkdir -p "${WORK}/leakywrapper/tests/e2e"
    cp "${ROOT}/tests/e2e/docker-compose.yml" "${WORK}/leakywrapper/tests/e2e/docker-compose.yml"
    printf '%s\n' "${LEAKY}" > "${WORK}/leakywrapper/tests/image-check.sh"
    : > "${FAKE_DOCKER_LOG}"
    env FAKE_BUILD_SLEEP=5 timeout --preserve-status --signal=TERM 2 bash "${WORK}/leakywrapper/tests/image-check.sh"  > "${WORK}/leaky.out" 2>&1
    if ! grep -q -E "^image rm .*-test:" "${FAKE_DOCKER_LOG}"; then _pass "mutant_wrapper_without_the_exit_trap_leaves_the_tags_behind"; else _fail "mutant_wrapper_without_the_exit_trap_leaves_the_tags_behind" "$(cat "${FAKE_DOCKER_LOG}")"; fi
else
    _fail "mutant_of_the_wrapper_trap_was_built" "the trap of tests/image-check.sh has another form"
fi

# the wrapper checks what it built: the image or images given to the contract are exactly those the build was asked for
# (the wrapper runs in a copy of the checkout with a contract that only records its arguments)
mkdir -p "${WORK}/idfix/tests/e2e"
cp "${ROOT}/tests/image-check.sh" "${ROOT}/tests/stack.sh" "${WORK}/idfix/tests/"
cp "${ROOT}/tests/e2e/docker-compose.yml" "${WORK}/idfix/tests/e2e/docker-compose.yml"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s/contract.args"\n' "${WORK}" > "${WORK}/idfix/tests/config-contract.sh"
rm -f "${WORK}/contract.args" "${FAKE_DOCKER_LOG}.builds"
: > "${FAKE_DOCKER_LOG}"
OUTPUT=$(bash "${WORK}/idfix/tests/image-check.sh"  2>&1)
STATUS=$?
BUILT=$(<"${FAKE_DOCKER_LOG}.builds")
IDENTITY_OK=1
[[ -s "${WORK}/contract.args" ]] || IDENTITY_OK=0
while IFS= read -r argument; do
    [[ -n "${argument}" && "${argument}" == *-test:* && " ${BUILT} " == *" ${argument} "* ]] || IDENTITY_OK=0
    COUNTED=$((${COUNTED:-0} + 1))
done < "${WORK}/contract.args"
[[ "${COUNTED:-0}" -eq "$(wc -w <<< "${BUILT#built }")" ]] || IDENTITY_OK=0
if [[ ${STATUS} -eq 0 && ${IDENTITY_OK} -eq 1 ]]; then _pass "contract_gets_exactly_the_images_the_build_made"; else _fail "contract_gets_exactly_the_images_the_build_made" "exit ${STATUS}, built «${BUILT}», contract args «$(cat "${WORK}/contract.args" 2> /dev/null)»: ${OUTPUT}"; fi
unset COUNTED

# the lock stays held until the cleanup ends: while the removal of the tag runs after the signal, a second process finds the lock taken
LOCKFILE="${E2E_LOCK_DIR}/e2e-${STACK}.lock"
: > "${FAKE_DOCKER_LOG}"
env FAKE_BUILD_SLEEP=5 FAKE_RM_SLEEP=3 timeout --preserve-status --signal=TERM 1 bash "${ROOT}/tests/image-check.sh"  > "${WORK}/lockheld.out" 2>&1 &
WRAPPER=$!
for _ in $(seq 1 100); do grep -q "^image rm " "${FAKE_DOCKER_LOG}" && break; sleep 0.1; done
if flock -n "${LOCKFILE}" true; then DURING=free; else DURING=held; fi
wait "${WRAPPER}"
STATUS=$?
if flock -n "${LOCKFILE}" true; then AFTER=free; else AFTER=held; fi
if [[ "${DURING}" == held && "${AFTER}" == free && ${STATUS} -eq 143 ]]; then _pass "lock_stays_held_while_the_cleanup_removes_the_tag_and_is_free_after"; else _fail "lock_stays_held_while_the_cleanup_removes_the_tag_and_is_free_after" "during ${DURING}, after ${AFTER}, exit ${STATUS}: $(cat "${FAKE_DOCKER_LOG}")"; fi

# the cleanup removes only the tags this wrapper owns: an image of another checkout with a name of the same family stays,
# and it is neither looked up nor removed
: > "${FAKE_DOCKER_LOG}"
OWN_TAGS=("dockindock-test:${OWNER}" "dockindock-test:sysbox-${OWNER}")
env FAKE_BUILD_SLEEP=5 FAKE_IMAGES="${OWN_TAGS[*]} dockindock-test:0000beef" timeout --preserve-status --signal=TERM 2 bash "${ROOT}/tests/image-check.sh"  > "${WORK}/foreign.out" 2>&1
STATUS=$?
REMOVED_OWN=1
for tag in "${OWN_TAGS[@]}"; do grep -q -E "^image rm ${tag}( |$)" "${FAKE_DOCKER_LOG}" || REMOVED_OWN=0; done
if [[ ${STATUS} -eq 143 && ${REMOVED_OWN} -eq 1 ]] && ! grep -q "dockindock-test:0000beef" "${FAKE_DOCKER_LOG}"; then _pass "cleanup_removes_only_the_tags_of_this_wrapper_and_leaves_a_foreign_tag"; else _fail "cleanup_removes_only_the_tags_of_this_wrapper_and_leaves_a_foreign_tag" "exit ${STATUS}: $(cat "${FAKE_DOCKER_LOG}")"; fi

# an interrupt from the keyboard ends the wrapper with 130 and cleans up as a termination does
for phase in build contract; do
    : > "${FAKE_DOCKER_LOG}"
    sleeper=FAKE_RUN_SLEEP=5
    [[ "${phase}" == build ]] && sleeper=FAKE_BUILD_SLEEP=5
    env "${sleeper}" timeout --preserve-status --signal=INT 2 bash "${ROOT}/tests/image-check.sh"  > "${WORK}/interrupted-int.out" 2>&1
    STATUS=$?
    if [[ ${STATUS} -eq 130 ]] && _both_tags "image ls --quiet --filter reference=" && _both_tags "image rm "; then
        _pass "interrupt_during_the_${phase}_ends_with_130_and_removes_the_tags"
    else
        _fail "interrupt_during_the_${phase}_ends_with_130_and_removes_the_tags" "exit ${STATUS}: $(cat "${FAKE_DOCKER_LOG}")"
    fi
done

# a second TERM while the removal of the tag runs does not end the wrapper: the removal is finished, the lock stays
# held until then and is free after, and the status is that of the first signal; a copy that resets INT and TERM
# before the cleanup is ended by the second signal
_twice() {
    : > "${FAKE_DOCKER_LOG}"
    env FAKE_BUILD_SLEEP=2 FAKE_RM_SLEEP=4 timeout --preserve-status --signal=TERM 3 timeout --foreground --preserve-status --signal=TERM 1 bash "${ROOT}/tests/image-check.sh" > "${WORK}/twice.out" 2>&1 &
    local outer=$!
    for _ in $(seq 1 100); do grep -q "^image rm " "${FAKE_DOCKER_LOG}" && break; sleep 0.1; done
    sleep 1.5
    if flock -n "${E2E_LOCK_DIR}/e2e-${STACK}.lock" true; then DURING=free; else DURING=held; fi
    wait "${outer}"
    STATUS=$?
    echo "wrapper ended" >> "${FAKE_DOCKER_LOG}"
    if flock -n "${E2E_LOCK_DIR}/e2e-${STACK}.lock" true; then AFTER=free; else AFTER=held; fi
    if grep -q "^removal finished" "${FAKE_DOCKER_LOG}"; then FINISHED=yes; else FINISHED=no; fi
    FIN_LINE=$(grep -n "^removal finished" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
    END_LINE=$(grep -n "^wrapper ended" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
}
_twice
if [[ "${DURING}" == held && "${AFTER}" == free && "${FINISHED}" == yes && ${STATUS} -eq 143 && -n "${FIN_LINE}" && -n "${END_LINE}" && ${FIN_LINE} -lt ${END_LINE} ]] && _both_tags "image rm " && [[ $(grep -c "^removal finished" "${FAKE_DOCKER_LOG}") -eq 2 ]]; then _pass "second_term_during_the_removal_does_not_end_the_wrapper_and_the_lock_stays_held"; else _fail "second_term_during_the_removal_does_not_end_the_wrapper_and_the_lock_stays_held" "during ${DURING}, after ${AFTER}, removal finished ${FINISHED}, exit ${STATUS}: $(cat "${FAKE_DOCKER_LOG}")"; fi
mkdir -p "${WORK}/twicewrapper"
mkdir -p "${WORK}/twicewrapper/tests/e2e"
cp "${ROOT}/tests/stack.sh" "${WORK}/twicewrapper/tests/stack.sh"
cp "${ROOT}/tests/e2e/docker-compose.yml" "${WORK}/twicewrapper/tests/e2e/docker-compose.yml"
OLDTRAP="trap '' INT TERM"
NEWTRAP="trap - INT TERM"
TWICE=$(<"${ROOT}/tests/image-check.sh")
TWICE="${TWICE/"${OLDTRAP}"/"${NEWTRAP}"}"
if [[ "${TWICE}" == *"${NEWTRAP}"* && "${TWICE}" != *"${OLDTRAP}"* ]]; then
    printf '%s\n' "${TWICE}" > "${WORK}/twicewrapper/tests/image-check.sh"
    _twice_mutant() { :; }
    : > "${FAKE_DOCKER_LOG}"
    env FAKE_BUILD_SLEEP=2 FAKE_RM_SLEEP=4 timeout --preserve-status --signal=TERM 3 timeout --foreground --preserve-status --signal=TERM 1 bash "${WORK}/twicewrapper/tests/image-check.sh" > "${WORK}/twice-mutant.out" 2>&1
    echo "wrapper ended" >> "${FAKE_DOCKER_LOG}"
    # the orphaned removal ends later; the wrapper itself must have ended before it
    sleep 3.5
    FIN_LINE=$(grep -n "^removal finished" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
    END_LINE=$(grep -n "^wrapper ended" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
    if [[ -n "${END_LINE}" && ( -z "${FIN_LINE}" || ${END_LINE} -lt ${FIN_LINE} ) ]]; then _pass "mutant_that_resets_int_and_term_before_the_cleanup_is_ended_by_the_second_signal"; else _fail "mutant_that_resets_int_and_term_before_the_cleanup_is_ended_by_the_second_signal" "$(cat "${FAKE_DOCKER_LOG}")"; fi
else
    _fail "mutant_of_the_signal_reset_was_built" "the reset of the wrapper has another form"
fi

# a second INT while the removal of the tag runs does not end the wrapper: the removal is finished, the lock stays
# held until then and is free after, and the status is that of the first signal; a copy that resets only INT
# before the cleanup is ended by the second signal
_twiceint() {
    : > "${FAKE_DOCKER_LOG}"
    env FAKE_BUILD_SLEEP=2 FAKE_RM_SLEEP=4 timeout --preserve-status --signal=INT 3 timeout --foreground --preserve-status --signal=TERM 1 bash "${ROOT}/tests/image-check.sh" > "${WORK}/twiceint.out" 2>&1 &
    local outer=$!
    for _ in $(seq 1 100); do grep -q "^image rm " "${FAKE_DOCKER_LOG}" && break; sleep 0.1; done
    sleep 1.5
    if flock -n "${E2E_LOCK_DIR}/e2e-${STACK}.lock" true; then DURING=free; else DURING=held; fi
    wait "${outer}"
    STATUS=$?
    echo "wrapper ended" >> "${FAKE_DOCKER_LOG}"
    if flock -n "${E2E_LOCK_DIR}/e2e-${STACK}.lock" true; then AFTER=free; else AFTER=held; fi
    if grep -q "^removal finished" "${FAKE_DOCKER_LOG}"; then FINISHED=yes; else FINISHED=no; fi
    FIN_LINE=$(grep -n "^removal finished" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
    END_LINE=$(grep -n "^wrapper ended" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
}
_twiceint
if [[ "${DURING}" == held && "${AFTER}" == free && "${FINISHED}" == yes && ${STATUS} -eq 143 && -n "${FIN_LINE}" && -n "${END_LINE}" && ${FIN_LINE} -lt ${END_LINE} ]] && _both_tags "image rm " && [[ $(grep -c "^removal finished" "${FAKE_DOCKER_LOG}") -eq 2 ]]; then _pass "second_int_during_the_removal_does_not_end_the_wrapper_and_the_lock_stays_held"; else _fail "second_int_during_the_removal_does_not_end_the_wrapper_and_the_lock_stays_held" "during ${DURING}, after ${AFTER}, removal finished ${FINISHED}, exit ${STATUS}: $(cat "${FAKE_DOCKER_LOG}")"; fi
mkdir -p "${WORK}/twiceintwrapper"
mkdir -p "${WORK}/twiceintwrapper/tests/e2e"
cp "${ROOT}/tests/stack.sh" "${WORK}/twiceintwrapper/tests/stack.sh"
cp "${ROOT}/tests/e2e/docker-compose.yml" "${WORK}/twiceintwrapper/tests/e2e/docker-compose.yml"
OLDTRAP="trap '' INT TERM"
NEWTRAP="trap - INT"$'\n'"    trap '' TERM"
TWICE=$(<"${ROOT}/tests/image-check.sh")
TWICE="${TWICE/"${OLDTRAP}"/"${NEWTRAP}"}"
if [[ "${TWICE}" == *"${NEWTRAP}"* && "${TWICE}" != *"${OLDTRAP}"* ]]; then
    printf '%s\n' "${TWICE}" > "${WORK}/twiceintwrapper/tests/image-check.sh"
    _twiceint_mutant() { :; }
    : > "${FAKE_DOCKER_LOG}"
    env FAKE_BUILD_SLEEP=2 FAKE_RM_SLEEP=4 timeout --preserve-status --signal=INT 3 timeout --foreground --preserve-status --signal=TERM 1 bash "${WORK}/twiceintwrapper/tests/image-check.sh" > "${WORK}/twiceint-mutant.out" 2>&1
    echo "wrapper ended" >> "${FAKE_DOCKER_LOG}"
    # the orphaned removal ends later; the wrapper itself must have ended before it
    sleep 3.5
    FIN_LINE=$(grep -n "^removal finished" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
    END_LINE=$(grep -n "^wrapper ended" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
    if [[ -n "${END_LINE}" && ( -z "${FIN_LINE}" || ${END_LINE} -lt ${FIN_LINE} ) ]]; then _pass "mutant_that_resets_only_int_before_the_cleanup_is_ended_by_the_second_int"; else _fail "mutant_that_resets_only_int_before_the_cleanup_is_ended_by_the_second_int" "$(cat "${FAKE_DOCKER_LOG}")"; fi
else
    _fail "mutant_of_the_int_reset_was_built" "the reset of the wrapper has another form"
fi

# the normal cleanup of the runner, which the EXIT trap starts after a signal, holds the lock and ignores a second INT or
# TERM: the first TERM ends the runner during its build, the second signal arrives while the removal of its image runs;
# the removal is finished before the runner ends, the lock is held until then and free after, and the status is that
# of the first signal; a copy with the old stack_finish is ended by the second signal
_finish_signals() {
    : > "${FAKE_DOCKER_LOG}"
    # a plain `&` starts the job with SIGINT ignored, so the second INT would reach nothing: job control starts it as a terminal does
    set -m
    env FAKE_PS=empty FAKE_BUILD_SLEEP=2 FAKE_RM_SLEEP=4 timeout --preserve-status --signal="$1" 3 timeout --foreground --preserve-status --signal=TERM 1 bash "$2/tests/${RUNNER}" > "${WORK}/finish-$1.out" 2>&1 &
    local outer=$!
    set +m
    for _ in $(seq 1 100); do grep -q "^image rm " "${FAKE_DOCKER_LOG}" && break; sleep 0.1; done
    sleep 1.5
    if flock -n "${E2E_LOCK_DIR}/e2e-dockindock-e2e.lock" true; then DURING=free; else DURING=held; fi
    wait "${outer}"
    STATUS=$?
    echo "runner ended" >> "${FAKE_DOCKER_LOG}"
    if flock -n "${E2E_LOCK_DIR}/e2e-dockindock-e2e.lock" true; then AFTER=free; else AFTER=held; fi
    # the orphaned removal of a runner that was ended early finishes later
    sleep "$3"
    REMOVALS=$(grep -c "^image rm " "${FAKE_DOCKER_LOG}")
    FINISHED=$(grep -c "^removal finished" "${FAKE_DOCKER_LOG}")
    FIN_LINE=$(grep -n "^removal finished" "${FAKE_DOCKER_LOG}" | tail -n 1 | cut -d: -f1)
    END_LINE=$(grep -n "^runner ended" "${FAKE_DOCKER_LOG}" | head -n 1 | cut -d: -f1)
}
# the copy of the checkout with the old stack_finish: the other entries are links, tests/ is a copy
FINISHROOT="${WORK}/finishroot"
mkdir -p "${FINISHROOT}"
for entry in "${ROOT}"/* "${ROOT}"/.[!.]*; do
    [[ -e "${entry}" ]] || continue
    case "${entry##*/}" in tests | build | node_modules | .git) continue ;; esac
    ln -s "${entry}" "${FINISHROOT}/${entry##*/}"
done
cp -r "${ROOT}/tests" "${FINISHROOT}/tests"
OLDFINISH=$(<"${FINISHROOT}/tests/stack.sh")
IGNORING="    trap '' INT TERM"$'\n'
NOTIGNORING=""
OLDFINISH="${OLDFINISH/"${IGNORING}"/"${NOTIGNORING}"}"
FINISH_MUTANT=1
if [[ "${OLDFINISH}" == *"trap '' INT TERM"* ]]; then
    FINISH_MUTANT=0
    _fail "mutant_of_stack_finish_was_built" "stack_finish has another form"
else
    printf '%s\n' "${OLDFINISH}" > "${FINISHROOT}/tests/stack.sh"
fi
for sig in INT TERM; do
    _finish_signals "${sig}" "${ROOT}" 0
    if [[ "${DURING}" == held && "${AFTER}" == free && ${STATUS} -eq 143 && ${REMOVALS} -ge 1 && ${FINISHED} -eq ${REMOVALS} && -n "${FIN_LINE}" && -n "${END_LINE}" && ${FIN_LINE} -lt ${END_LINE} ]] && _both_tags "image rm "; then
        _pass "second_${sig}_during_the_runner_cleanup_does_not_end_it_and_the_lock_stays_held"
    else
        _fail "second_${sig}_during_the_runner_cleanup_does_not_end_it_and_the_lock_stays_held" "during ${DURING}, after ${AFTER}, exit ${STATUS}, removals ${REMOVALS}, finished ${FINISHED}: $(cat "${FAKE_DOCKER_LOG}")"
    fi
    if [[ ${FINISH_MUTANT} -eq 1 ]]; then
        _finish_signals "${sig}" "${FINISHROOT}" 3.5
        if [[ -n "${END_LINE}" && ( -z "${FIN_LINE}" || ${END_LINE} -lt ${FIN_LINE} ) ]]; then
            _pass "mutant_with_the_old_stack_finish_is_ended_by_a_second_${sig}"
        else
            _fail "mutant_with_the_old_stack_finish_is_ended_by_a_second_${sig}" "$(cat "${FAKE_DOCKER_LOG}")"
        fi
    fi
done

echo ""
echo "==> Ownership contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
