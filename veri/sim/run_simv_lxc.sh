#!/bin/bash
set -euo pipefail

if [ "$#" -lt 1 ]; then
    echo "Usage: $0 <simv> [simv-args...]" >&2
    exit 2
fi

SIMV="$1"
shift

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
BUILD_ROOT="$(realpath -m "${ROOT}/build")"
case "${BUILD_ROOT}" in
    "${ROOT}"/*) ;;
    *) echo "build directory must remain inside ${ROOT}" >&2; exit 2 ;;
esac
CURRENT_DIR="$(pwd -P)"
case "${CURRENT_DIR}" in
    "${BUILD_ROOT}"|"${BUILD_ROOT}"/*) ;;
    *) echo "Working directory must be inside ${BUILD_ROOT}: ${CURRENT_DIR}" >&2; exit 2 ;;
esac
TMPDIR="$(realpath -m "${TMPDIR:-${BUILD_ROOT}/vcs/tmp}")"
case "${TMPDIR}" in
    "${BUILD_ROOT}"/*) ;;
    *) echo "TMPDIR must be beneath ${BUILD_ROOT}" >&2; exit 2 ;;
esac
mkdir -p "${TMPDIR}"
export TMPDIR TMP="${TMPDIR}" TEMP="${TMPDIR}" PYTHONDONTWRITEBYTECODE=1 PYTHONOPTIMIZE=0

VCS_BIN="${VCS:-vcs}"
if command -v "${VCS_BIN}" >/dev/null 2>&1; then
    VCS_PATH=$(readlink -f "$(command -v "${VCS_BIN}")" 2>/dev/null || command -v "${VCS_BIN}")
    VCS_KIND=$(file -b "${VCS_PATH}" 2>/dev/null || true)
    if [[ "${VCS_KIND}" == *"ELF"* ]]; then
        exec "${SIMV}" "$@"
    fi
fi

CONTAINER_NAME="${VCS_LXC_CONTAINER:-almalinux8}"
CONTAINER_USER="${VCS_LXC_USER:-yusen}"

CONTAINER_STATUS=$(sudo -n lxc-info -n "${CONTAINER_NAME}" -s | awk '{print $2}')
if [ "${CONTAINER_STATUS}" != "RUNNING" ]; then
    sudo -n lxc-start -n "${CONTAINER_NAME}" -d
fi

CURRENT_DIR_QUOTED=$(printf "%q" "${CURRENT_DIR}")
SIMV_QUOTED=$(printf "%q" "${SIMV}")
ARGS_QUOTED=""
if [ "$#" -gt 0 ]; then ARGS_QUOTED=$(printf " %q" "$@"); fi
PYTHON_DEPS="${ROOT}/build/vcs/python_deps"
PYTHON_DEPS_QUOTED=$(printf "%q" "${PYTHON_DEPS}")
TMPDIR_QUOTED=$(printf "%q" "${TMPDIR}")

sudo -n lxc-attach -n "${CONTAINER_NAME}" --clear-env -- /bin/su - "${CONTAINER_USER}" -s /bin/bash -c "
    cd ${CURRENT_DIR_QUOTED} || exit 1
    export TMPDIR=${TMPDIR_QUOTED} TMP=${TMPDIR_QUOTED} TEMP=${TMPDIR_QUOTED}
    export PYTHONDONTWRITEBYTECODE=1 PYTHONOPTIMIZE=0
    if [ -d ${PYTHON_DEPS_QUOTED} ]; then export PYTHONPATH=${PYTHON_DEPS_QUOTED}; fi
    exec ${SIMV_QUOTED}${ARGS_QUOTED}
"
