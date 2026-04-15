#!/usr/bin/env bash
# Build medcoupling from source against pixi-provided deps.
# Usage: pixi run build
set -euo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd)"
PREFIX="${CONDA_PREFIX:?run inside pixi}"
NCPU="$(sysctl -n hw.ncpu 2>/dev/null || nproc)"
BUILD_DIR="${SRC}/build"

# ── SALOME configuration cmake module ─────────────────────────────────
CFG_DIR="${SRC}/deps/config"
if [ ! -d "${CFG_DIR}/cmake" ]; then
    echo "==> fetching SALOME configuration module"
    mkdir -p "${CFG_DIR}"
    curl -fsSL "https://github.com/SalomePlatform/configuration/archive/refs/heads/master.tar.gz" \
        | tar xz --strip-components=1 -C "${CFG_DIR}"
fi

# ── patch HDF5 cmake finder ──────────────────────────────────────────
HDFCMAKE="${CFG_DIR}/cmake/FindSalomeHDF5.cmake"
if [ -f "${HDFCMAKE}" ] && ! grep -q "_first_hdf5_lib" "${HDFCMAKE}"; then
    echo "==> patching FindSalomeHDF5.cmake"
    python -c "
import pathlib
p = pathlib.Path('${HDFCMAKE}')
old = p.read_text()
new = old.replace(
    'GET_PROPERTY(_lib_lst SOURCE \${HDF5_LIBRARIES} PROPERTY IMPORTED_LINK_INTERFACE_LIBRARIES_NOCONFIG)',
    '''SET(_lib_lst \"\")
  LIST(GET HDF5_LIBRARIES 0 _first_hdf5_lib)
  IF(TARGET \${_first_hdf5_lib})
    GET_PROPERTY(_lib_lst TARGET \${_first_hdf5_lib} PROPERTY IMPORTED_LINK_INTERFACE_LIBRARIES_NOCONFIG)
  ENDIF()''')
p.write_text(new)
"
fi

# ── ensure python-config exists ───────────────────────────────────────
if [ ! -e "${PREFIX}/bin/python-config" ] && [ -e "${PREFIX}/bin/python3-config" ]; then
    ln -sf python3-config "${PREFIX}/bin/python-config"
fi

# ── ARM64 macOS: patch long vs long long ──────────────────────────────
ARM64_FLAGS=""
if [ "$(uname -m)" = "arm64" ]; then
    echo "==> patching int64_t types for ARM64 compatibility"
    git -C "${SRC}" checkout -- src/ 2>/dev/null || true

    sed -i.bak 's/typedef std::int64_t mcIdType;/typedef long mcIdType;  \/\/ ARM64: match med_int/' \
        "${SRC}/src/INTERP_KERNEL/MCIdType.hxx"

    sed -i.bak 's/using Int64 = std::int64_t;/using Int64 = long;  \/\/ ARM64: match med_int/' \
        "${SRC}/src/MEDCoupling/MCType.hxx"

    find "${SRC}/src" -name "*.cxx" -exec \
        sed -i.bak 's/std::int64_t/long/g' {} +
    find "${SRC}/src" -name "*.bak" -delete

    ARM64_FLAGS="-Wno-sign-conversion"
fi

# ── configure ─────────────────────────────────────────────────────────
echo "==> configuring in ${BUILD_DIR}"
cmake -B "${BUILD_DIR}" -S "${SRC}" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -DPYTHON_ROOT_DIR="${PREFIX}" \
    -DPYTHON_EXECUTABLE="$(which python)" \
    -Wno-dev \
    -DCONFIGURATION_ROOT_DIR="${CFG_DIR}" \
    -DMED_INT_IS_LONG=ON \
    -DMEDCOUPLING_BUILD_TESTS=OFF \
    -DMEDCOUPLING_BUILD_PY_TESTS=OFF \
    -DMEDCOUPLING_BUILD_DOC=OFF \
    -DMEDCOUPLING_USE_64BIT_IDS=ON \
    -DMEDCOUPLING_ENABLE_PARTITIONER=OFF \
    -DMEDCOUPLING_ENABLE_RENUMBER=OFF \
    -DMEDCOUPLING_ENABLE_SHAPERECOGN=OFF \
    -DSALOME_USE_MPI=OFF \
    -DMEDCOUPLING_USE_MPI=OFF \
    -DMEDCOUPLING_MEDLOADER_USE_XDR=OFF \
    -DXDR_INCLUDE_DIRS="" \
    -DCMAKE_CXX_FLAGS="${ARM64_FLAGS}" \
    -DCMAKE_SHARED_LINKER_FLAGS="-undefined dynamic_lookup" \
    -DCMAKE_MODULE_LINKER_FLAGS="-undefined dynamic_lookup"

# ── build + install ───────────────────────────────────────────────────
echo "==> building (${NCPU} cores)"
cmake --build "${BUILD_DIR}" -j"${NCPU}"

echo "==> installing into ${PREFIX}"
cmake --install "${BUILD_DIR}"

echo "==> verifying"
python -c "import medcoupling; print('medcoupling OK')"
