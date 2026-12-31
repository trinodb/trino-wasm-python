#!/usr/bin/env bash

set -eu -o pipefail

BUILD_TYPE=$([[ "${1:-}" == "--debug" ]] && echo "Debug" || echo "Release")

WASI_SDK_PATH="${WASI_SDK_PATH:-/opt/wasi-sdk}"
WIZER="${WIZER:-/usr/local/bin/wizer}"
PYTHON_PATH="${PYTHON_PATH:-/opt/wasi-python}"

TARGET_DIR=target/wasm

export CMAKE_EXTRA_ARGS="
    -DCMAKE_BUILD_TYPE=${BUILD_TYPE}
    -DWASI_SDK_PREFIX=${WASI_SDK_PATH}
    -DCMAKE_TOOLCHAIN_FILE=${WASI_SDK_PATH}/share/cmake/wasi-sdk-p1.cmake
    -DCMAKE_PREFIX_PATH=/opt/wasi-python
    -DPython_INCLUDE_DIR=/opt/wasi-python/include/python3.15
    -DPython_LIBRARY=/opt/wasi-python/lib/libpython3.15.a"

cmake -B ${TARGET_DIR} ${CMAKE_EXTRA_ARGS} .
cmake --build ${TARGET_DIR} --verbose

rm -rf "${TARGET_DIR}"/python

cp -a ${PYTHON_PATH}/lib/python3.15 ${TARGET_DIR}/python

# Drop redundant bytecode for modules frozen into WASI Python. Keep sources for tracebacks.
wasmtime --dir "${TARGET_DIR}/python::/opt/wasi-python/lib/python3.15" "${PYTHON_PATH}/bin/python3.wasm" -IBS - <<'PY'
import _imp
import sys
from pathlib import Path

for name in _imp._frozen_module_names():
    Path(sys._stdlib_dir, name.replace(".", "/") + ".pyc").unlink(missing_ok=True)
PY

cp /work/trino.py ${TARGET_DIR}/python/site-packages/

# The Dockerfile removes concurrent and subprocess, and WASI Python lacks _ctypes.
# Keep source for tracebacks and bytecode to avoid compiling it before imports fail.
# Recheck these import paths when updating Python or the build image.
find "${TARGET_DIR}"/python/{asyncio,ctypes} \( -name '*.py' -o -name '*.pyc' \) \
    ! -name '__init__.py*' ! -name 'base_events.py*' -delete

wasi-vfs pack ${TARGET_DIR}/python-host.wasm \
    --dir ${TARGET_DIR}/python::/opt/wasi-python/lib/python3.15 \
    --output ${TARGET_DIR}/python-host-packed.wasm

rm -rf "${TARGET_DIR}"/empty
mkdir ${TARGET_DIR}/empty

env - TERM=dumb PYTHONDONTWRITEBYTECODE=1 ${WIZER} \
    --wasm-bulk-memory=true \
    --allow-wasi \
    --inherit-stdio=true \
    --inherit-env=true \
    --init-func _start \
    --keep-init-func=false \
    --mapdir /guest::${TARGET_DIR}/empty \
    -o ${TARGET_DIR}/python-host-opt.wasm \
    ${TARGET_DIR}/python-host-packed.wasm

rm -rf "${TARGET_DIR}"/python/site-packages/__pycache__
