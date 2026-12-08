PKG_CODE="SSTcmake"
VERSION="4.3.1"
URL="https://github.com/Kitware/CMake/releases/download/v${VERSION}/cmake-${VERSION}.tar.gz"
SHA256="0798f4be7a1a406a419ac32db90c2956936fecbf50db3057d7af47d69a2d7edb"

build_cmake() {
    banner "Building: cmake ${VERSION}"
    local dest="${STAGING}/cmake"
    rm -rf "$dest" "${WORK}/cmake-${VERSION}"

    ensure_deps cmake

    download "${URL}" "${SOURCES}/cmake-${VERSION}.tar.gz"
    verify_sha256 "${SOURCES}/cmake-${VERSION}.tar.gz" "${SHA256}"
    cd "$WORK" && tar xf "${SOURCES}/cmake-${VERSION}.tar.gz"

    cd "${WORK}/cmake-${VERSION}"

    # Patch bundled libuv: Solaris 7 lacks event ports (added in Solaris 10).
    # Replace the sunos backend with the portable poll backend.
    log "  Patching bundled libuv for Solaris 7 (no event ports)..."
    # Remove sunos.c (event-port code) from ALL uv_sources appends —
    # the SunOS block in CMakeLists adds it both unconditionally and in
    # the sunos.c sys_defines block, and we can't compile it on Sol 7.
    sed -i '/src\/unix\/sunos\.c/d' Utilities/cmlibuv/CMakeLists.txt
    sed -i '/uv_headers include\/uv\/sunos.h/d' Utilities/cmlibuv/CMakeLists.txt
    # Add posix-poll/posix-hrtime/no-fsevents backends (replacing sunos.c
    # which required event ports). Inject before the existing
    # "src/unix/no-proctitle.c" line in the SunOS list(APPEND uv_sources).
    sed -i 's|src/unix/no-proctitle.c|src/unix/no-proctitle.c\n    src/unix/no-fsevents.c\n    src/unix/posix-hrtime.c\n    src/unix/posix-poll.c|' \
        Utilities/cmlibuv/CMakeLists.txt

    # uv/sunos.h unconditionally #includes sys/port.h (Solaris 10 event
    # ports) which Solaris 7 lacks. Replace with a stub that keeps the
    # same UV_PLATFORM_LOOP_FIELDS / UV_PLATFORM_FS_EVENT_FIELDS struct
    # members uv.h expects, but without the event-port types.
    cat > Utilities/cmlibuv/include/uv/sunos.h <<'SUNOS_STUB_EOF'
/* Solaris 7 stub: no event ports, no file watching.
   Use posix-poll backend fields instead. */
#ifndef UV_SUNOS_H
#define UV_SUNOS_H
#include <poll.h>
#include <stddef.h>
#define UV_PLATFORM_LOOP_FIELDS                                               \
  struct pollfd* poll_fds;                                                    \
  size_t poll_fds_used;                                                       \
  size_t poll_fds_size;                                                       \
  unsigned char poll_fds_iterating;
#define UV_PLATFORM_FS_EVENT_FIELDS                                           \
  int fd;
#endif /* UV_SUNOS_H */
SUNOS_STUB_EOF

    # src/unix/internal.h also includes sys/port.h + port.h on __sun
    # (with a leading space after #). Drop both — Solaris 7 has neither.
    sed -i 's|# *include <sys/port.h>|/* Solaris 7: no sys/port.h */|g' \
        Utilities/cmlibuv/src/unix/internal.h
    sed -i 's|# *include <port.h>|/* Solaris 7: no port.h */|g' \
        Utilities/cmlibuv/src/unix/internal.h

    # fs.c includes sys/sendfile.h on __sun but Solaris 7 doesn't have it
    # (Solaris 8+). Remove __sun from the conditional so the include is
    # Linux-only. Using @ as delimiter since pattern contains ||.
    sed -i 's@defined(__linux__) || defined(__sun)@defined(__linux__)@g' \
        Utilities/cmlibuv/src/unix/fs.c

    # cmake source uses std::lround which isn't in std:: on this target
    # (GCC 15 libstdc++ config has _GLIBCXX_USE_C99_MATH_FUNCS undef).
    # Replace with ::lround in all cmake source files.
    #
    # `|| true` guard: under common.sh's `set -euo pipefail`, if grep finds
    # no matches (upstream eventually fixes the issue) grep exits 1 and
    # the whole pipeline aborts the package build. This is the same class
    # of silent-kill bomb the audit flagged at common.sh:951-952. Allow
    # the zero-match case so future CMake version bumps don't explode here.
    grep -rl 'std::lround' Source/ 2>/dev/null | xargs -r sed -i 's|std::lround|::lround|g' || true

    # CMSG_SPACE/CMSG_LEN: previously stubbed inline here.  Removed —
    # the sysroot sys/socket.h now provides both macros (POSIX.1-2001)
    # via libsolcompat's sysroot-prep/sys/socket.h.append, installed at
    # toolchain bootstrap time. cmake's #include <sys/socket.h> picks
    # them up from the sysroot directly.

    # futimesat: previously stubbed inline here.  Removed — libsolcompat
    # now provides futimesat() (declared in solcompat/filesystem.h,
    # implemented in src/filesystem.c as a wrapper over utimensat).
    # cmake's libuv links it from libsolcompat at link time.

    # cmake's libuv CMakeLists sets _XOPEN_SOURCE=600 for __sun, but
    # Solaris 7's feature_tests.h only activates _XPG4_2 (POSIX msghdr
    # fields msg_control/msg_controllen/msg_flags) when _XOPEN_SOURCE=500.
    sed -i 's|_XOPEN_SOURCE=600|_XOPEN_SOURCE=500|' Utilities/cmlibuv/CMakeLists.txt

    # Solaris 7 has no libsendfile (Solaris 8+) or librt (Solaris 9+).
    # Remove them from the SunOS uv_libraries list.
    sed -i '/^    sendfile$/d;/^    rt$/d' Utilities/cmlibuv/CMakeLists.txt

    # Source-specific multicast (IP_ADD_SOURCE_MEMBERSHIP, struct
    # ip_mreq_source, MCAST_JOIN_SOURCE_GROUP, struct group_source_req)
    # is now provided by libsolcompat's override netinet/in.h, which
    # pulls in solcompat/network.h.  No inline stub needed.

    # With _XOPEN_SOURCE=500 from the SunOS CMakeLists branch, Solaris 7's
    # sys/socket.h and pwd.h expose POSIX msghdr + 5-arg getpwuid_r, so
    # core.c compiles as-is. No patches needed here.

    # cmake bootstraps itself — first builds a minimal host cmake,
    # then uses it to configure the real cross build.
    log "  Bootstrapping cmake..."
    # cmake treats ANY warning during try_compile as feature-not-supported.
    # Solaris 7 headers generate warnings that are harmless but fatal to
    # cmake's feature detection. Use -w to suppress all warnings during
    # the cmake build, and pre-seed C++ feature cache variables.
    #
    # Stage 1 bootstrap compiles a HOST x86_64 cmake binary; with CC/CXX
    # inherited from common.sh (the SPARC cross compiler) the stage-1
    # compile produces unrunnable SPARC ELF and bootstrap aborts with
    # "Cannot find appropriate C compiler".  Force stage 1 to use the
    # native /usr/bin/gcc + /usr/bin/g++; -DCMAKE_C_COMPILER=${CC} on
    # the stage-2 cmake invocation still routes the actual cmake build
    # through the cross compiler.
    env CC=gcc CXX=g++ \
    ./bootstrap \
        --prefix="${PREFIX}" \
        --system-curl \
        --system-zlib \
        --no-system-librhash \
        --no-system-cppdap \
        --no-system-jsoncpp \
        --no-system-libuv \
        --parallel="${NPROC}" \
        -- \
        -DCMAKE_SYSTEM_NAME=SunOS \
        -DCMAKE_SYSTEM_VERSION=5.7 \
        -DCMAKE_SYSTEM_PROCESSOR=sparc \
        -DCMAKE_C_COMPILER="${CC}" \
        -DCMAKE_CXX_COMPILER="${CXX}" \
        -DCMAKE_C_FLAGS="${COMMON_CFLAGS} ${COMMON_CPPFLAGS} -w -U__STRICT_ANSI__" \
        -DCMAKE_CXX_FLAGS="${COMMON_CFLAGS} ${COMMON_CPPFLAGS} -w -U__STRICT_ANSI__" \
        -DCMAKE_CXX_EXTENSIONS=ON \
        -DCMAKE_EXE_LINKER_FLAGS="${COMMON_LDFLAGS} -Wl,-u,__cxa_atexit -Wl,--start-group ${COMMON_LIBS} -lposix4 -lstdc++ -Wl,--end-group" \
        -DCMAKE_VERBOSE_MAKEFILE=ON \
        -DCMAKE_PREFIX_PATH="${SYSROOT}${PREFIX}" \
        -DCMAKE_FIND_ROOT_PATH="${SYSROOT};${SYSROOT}${PREFIX}" \
        -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY \
        -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY \
        -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER \
        -DCMake_HAVE_CXX_MAKE_UNIQUE=1 \
        -DCMake_HAVE_CXX_UNIQUE_PTR=1 \
        -DCMake_HAVE_CXX_FILESYSTEM=0 \
        > "${LOGS}/cmake-bootstrap.log" 2>&1 \
    || { log "  cmake bootstrap FAILED:"; tail -50 "${LOGS}/cmake-bootstrap.log"; return 1; }

    log "  Building cmake..."
    logged_make "${LOGS}/cmake-make.log" VERBOSE=1 -j"${NPROC}"

    log "  Installing cmake..."
    logged_make "${LOGS}/cmake-install.log" install DESTDIR="${dest}"

    # Solaris pkginstall splits pkgmap fields by whitespace, so a filename
    # with a literal space (e.g. cmake's `Help/generator/Eclipse CDT4.rst`)
    # is parsed as TWO fields and pkgadd dies with "mode is not numeric".
    # Strip any space-bearing files from the install tree before staging —
    # all such files in the cmake install are reST help pages, dev-facing
    # docs that the package does not need to ship.
    log "  Removing files with spaces in the name (Solaris pkgmap-incompatible)..."
    find "${dest}" -type f -name '* *' -print -delete 2>/dev/null \
        | sed 's|^|    drop: |' || true

    pkg_staging "${PKG_CODE}" "${VERSION}" "${dest}" "${PACKAGES_DIR}/cmake"
}
