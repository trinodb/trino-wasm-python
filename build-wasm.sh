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

# CPython already contains these frozen modules. Keep their source for tracebacks.
rm -f "${TARGET_DIR}"/python/{_collections_abc,codecs,ntpath,os,posixpath,runpy,site,zipimport}.pyc

cp /work/trino.py ${TARGET_DIR}/python/site-packages/

# Imports fail in asyncio.base_events (no concurrent) and ctypes (no _ctypes).
# Keep bytecode up to those failures to avoid compiling source under memory pressure.
find "${TARGET_DIR}"/python/{asyncio,ctypes} -name '*.pyc' ! -name __init__.pyc ! -name base_events.pyc -delete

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
