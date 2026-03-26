FROM ubuntu

RUN <<EOF
apt-get update
apt-get install -y curl build-essential python3-pip git cmake pkg-config busybox
EOF

ARG TARGETARCH

ENV WASI_SDK_VERSION=34
ENV WASI_SDK_PATH=/opt/wasi-sdk
ENV WASI_SDK_SYSROOT=${WASI_SDK_PATH}/share/wasi-sysroot
ENV WASI_SDK_LIBDIR=${WASI_SDK_SYSROOT}/lib/wasm32-wasip1
ENV WASMTIME_VERSION=48.0.1
ENV WIZER_VERSION=11.0.3
ENV WASI_VFS_VERSION=0.6.3
ENV PYTHON_PATH=/opt/wasi-python
ENV PYTHON_PYLIB=${PYTHON_PATH}/lib/python3.15
ENV PYTHON_SITE=${PYTHON_PYLIB}/site-packages

RUN <<EOF
mkdir ${WASI_SDK_PATH}
WASI_SDK_ARCH=$(echo ${TARGETARCH} | sed 's/amd64/x86_64/')
curl -L https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-${WASI_SDK_VERSION}/wasi-sdk-${WASI_SDK_VERSION}.0-${WASI_SDK_ARCH}-linux.tar.gz | \
    tar -xz --strip-components 1 -C ${WASI_SDK_PATH}
EOF

RUN <<EOF
WASMTIME_ARCH=$(echo ${TARGETARCH} | sed -e 's/amd64/x86_64/' -e 's/arm64/aarch64/')
WASMTIME_NAME=wasmtime-v${WASMTIME_VERSION}-${WASMTIME_ARCH}-linux
curl -L https://github.com/bytecodealliance/wasmtime/releases/download/v${WASMTIME_VERSION}/${WASMTIME_NAME}.tar.xz | \
    tar -xJ --strip-components 1 -C /usr/local/bin ${WASMTIME_NAME}/wasmtime
EOF

RUN <<EOF
WIZER_ARCH=$(echo ${TARGETARCH} | sed -e 's/amd64/x86_64/' -e 's/arm64/aarch64/')
WIZER_NAME=wizer-v${WIZER_VERSION}-${WIZER_ARCH}-linux
curl -L https://github.com/bytecodealliance/wizer/releases/download/v${WIZER_VERSION}/${WIZER_NAME}.tar.xz | \
    tar -xJ --strip-components 1 -C /usr/local/bin ${WIZER_NAME}/wizer
EOF

RUN <<EOF
WASI_VFS_ARCH=$(echo ${TARGETARCH} | sed -e 's/amd64/x86_64/' -e 's/arm64/aarch64/')
curl -L https://github.com/kateinoigakukun/wasi-vfs/releases/download/v${WASI_VFS_VERSION}/wasi-vfs-cli-${WASI_VFS_ARCH}-unknown-linux-gnu.zip | \
    busybox unzip -d /usr/local/bin -
chmod +x /usr/local/bin/wasi-vfs
curl -L https://github.com/kateinoigakukun/wasi-vfs/releases/download/v${WASI_VFS_VERSION}/libwasi_vfs-wasm32-unknown-unknown.zip | \
    busybox unzip -d ${WASI_SDK_LIBDIR} -
EOF

RUN <<EOF
mkdir -p /build/zlib
curl -L https://www.zlib.net/zlib-1.4.tar.gz | \
  tar -xz --strip-components 1 -C /build/zlib
EOF

RUN <<EOF
cd /build/zlib
prefix=${WASI_SDK_SYSROOT} \
libdir=${WASI_SDK_LIBDIR} \
pkgconfigdir=${WASI_SDK_SYSROOT}/lib/pkgconfig \
CC="${WASI_SDK_PATH}/bin/clang --sysroot=${WASI_SDK_SYSROOT}" \
AR="${WASI_SDK_PATH}/bin/ar" \
./configure
make install
EOF

RUN <<EOF
mkdir -p /build/cpython
curl -L https://www.python.org/ftp/python/3.15.2/Python-3.15.2.tgz | \
    tar -xz --strip-components 1 -C /build/cpython
EOF

RUN <<'EOF'
cd /build/cpython
sed -i '/!_Py__has_attribute(preserve_none)/,/#   endif/{
  s/#       if !_Py__has_attribute(preserve_none) || !_Py__has_attribute(musttail)/#       if !_Py__has_attribute(musttail)/
}' Python/ceval_macros.h
sed -i 's/^#\( *\)define Py_PRESERVE_NONE_CC __attribute__((preserve_none))/#\1if _Py__has_attribute(preserve_none)\n#       define Py_PRESERVE_NONE_CC __attribute__((preserve_none))\n#   else\n#       define Py_PRESERVE_NONE_CC\n#\1endif/' Python/ceval_macros.h
EOF

RUN <<EOF
cd /build/cpython
python3 Platforms/WASI configure-build-python
python3 Platforms/WASI make-build-python
EOF

RUN <<EOF
cd /build/cpython
python3 Platforms/WASI configure-host -- \
    CFLAGS='-Os -mtail-call' --prefix=${PYTHON_PATH} --disable-test-modules --with-tail-call-interp --without-system-libmpdec
python3 Platforms/WASI make-host
make -C cross-build/wasm32-wasip1 install COMPILEALL_OPTS='-j0 -b'
EOF

RUN <<EOF
cd /build/cpython/cross-build/wasm32-wasip1
${WASI_SDK_PATH}/bin/ar -M <<AR
create ${PYTHON_PATH}/lib/libpython3.15.a
addlib libpython3.15.a
addlib Modules/expat/libexpat.a
addlib Modules/_decimal/libmpdec/libmpdec.a
addlib Modules/_hacl/libHacl_Hash_BLAKE2.a
addlib Modules/_hacl/libHacl_Hash_MD5.a
addlib Modules/_hacl/libHacl_Hash_SHA1.a
addlib Modules/_hacl/libHacl_Hash_SHA2.a
addlib Modules/_hacl/libHacl_Hash_SHA3.a
addlib Modules/_hacl/libHacl_HMAC.a
addlib ${WASI_SDK_LIBDIR}/libz.a
save
end
AR
EOF

RUN <<EOF
cd ${PYTHON_PYLIB}
find . -name __pycache__ -exec rm -rf {} \;
rm -rf config-3.15-wasm32-wasi
rm -rf _*_support* _pyrepl bdb concurrent curses ensurepip doctest* idlelib
rm -rf multiprocessing pdb pydoc* socketserver* sqlite3 ssl* subprocess*
rm -rf tkinter turtle* unittest venv webbrowser* wsgiref xmlrpc
EOF

RUN pip3 install --target ${PYTHON_SITE} \
    --no-compile --platform wasi-wasm32 --only-binary :all: \
    attrs bleach charset-normalizer defusedxml idna jmespath jsonschema \
    pyasn1 pyparsing python-dateutil rsa tomli ua-parser

RUN <<EOF
cd ${PYTHON_SITE}
find . -name '*.dist-info' -exec rm -rf {} \;
rm -rf bin
/build/cpython/cross-build/$(python3 -c 'import sysconfig; print(sysconfig.get_config_var("BUILD_GNU_TYPE"))')/python -m compileall -b .
EOF
