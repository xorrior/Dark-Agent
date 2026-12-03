#!/bin/bash

# Color definitions for logging
log_info() {
    echo -e "\033[0;34m[*] $1\033[0m"  # Blue for info
}

log_error() {
    echo -e "\033[0;31m[ERROR] $1\033[0m"  # Red for errors
}

log_success() {
    echo -e "\033[0;32m[+] $1\033[0m"  # Green for success
}

log_action() {
    echo -e "\033[0;33m[-] $1\033[0m"  # Yellow for actions
}

# Create output directories
setup_directories() {
    mkdir -p output
    mkdir -p output/bofs
    log_info "Created output directories"
}

# Build C BOF object files
build_bofs() {
    log_info "Building BOF object files..."
    build_error=0

    # Find all .c files recursively in src/bofs directory
    find src/bofs -name "*.c" | while read c_file; do
        base_name=$(basename "$c_file")
        output_name="${base_name%.c}.o"
        log_action "Compiling $base_name from $c_file"
        gcc -fPIC -c "$c_file" -o "output/bofs/$output_name" -I src/bofs/includes -w

        if [ $? -eq 0 ]; then
            log_success "Built $output_name"
        else
            log_error "Failed to build $output_name"
            build_error=1
        fi
    done

    # Exit with error if any BOF failed to build
    if [ $build_error -eq 1 ]; then
        log_error "One or more BOFs failed to build"
        exit 1
    fi
}

# Resolve macOS architecture settings from MACOS_ARCH env var (default: aarch64)
resolve_macos_arch() {
    local arch="${MACOS_ARCH:-aarch64}"
    case "$arch" in
        aarch64)
            MACOS_CRYSTAL_TARGET="aarch64-apple-macosx12.0"
            MACOS_ZIG_TARGET="aarch64-macos-none"
            MACOS_BOF_ZIG_TARGET="aarch64-linux-none"
            MACOS_ARCH_TRIPLE="aarch64-apple-darwin"
            MACOS_ARCH_DEFINES="-D__aarch64__=1 -D__arm64__=1"
            ;;
        x86_64)
            MACOS_CRYSTAL_TARGET="x86_64-apple-macosx12.0"
            MACOS_ZIG_TARGET="x86_64-macos-none"
            MACOS_BOF_ZIG_TARGET="x86_64-linux-none"
            MACOS_ARCH_TRIPLE="x86_64-apple-darwin"
            MACOS_ARCH_DEFINES="-D__x86_64__=1 -D__amd64__=1"
            ;;
        *)
            log_error "Unsupported macOS architecture: $arch. Use 'aarch64' or 'x86_64'"
            exit 1
            ;;
    esac
    MACOS_PREFIX="/opt/multiarch-libs/${MACOS_ARCH_TRIPLE}"
    MACOS_SDK="/opt/macos-sdk/MacOSX12.3.sdk"
    log_info "macOS target architecture: ${arch}"
}

# Build C BOF object files for macOS using Zig cross-compiler
build_bofs_macos() {
    resolve_macos_arch
    local arch="${MACOS_ARCH:-aarch64}"
    log_info "Building BOF object files for macOS (${arch})..."
    local build_error=0

    mkdir -p output/bofs/macos

    find src/bofs -name "*.c" | while read c_file; do
        base_name=$(basename "$c_file")
        output_name="${base_name%.c}.o"
        log_action "Compiling ${base_name} for macOS ${arch}"
        /opt/zig/zig cc \
            -target "${MACOS_BOF_ZIG_TARGET}" \
            -I "${MACOS_SDK}/usr/include" \
            ${MACOS_ARCH_DEFINES} \
            -DTARGET_MACOS=1 \
            -D_FORTIFY_SOURCE=0 \
            -fPIC -c "${c_file}" \
            -o "output/bofs/macos/${output_name}" \
            -I src/bofs/includes -w

        if [ $? -eq 0 ]; then
            log_success "Built ${output_name} (macOS ${arch})"
        else
            log_error "Failed to build ${output_name}"
            build_error=1
        fi
    done

    if [ $build_error -eq 1 ]; then
        log_error "One or more macOS BOFs failed to build"
        exit 1
    fi
}

# Unified build function for Dark Agent
build_agent() {
    local mode="$1"          # debug, release, or socks-debug
    local output_file="$2"   # output filename
    local extra_flags="$3"   # additional crystal build flags
    local description="$4"   # human-readable description

    log_info "Building Dark Agent in $description..."

    # Print Crystal version
    log_info "Crystal version info: "
    crystal --version

    if [ -z "$DARK_AGENT_CONFIG_PATH" ]; then
        log_error "Dark agent config JSON path not provided (DARK_AGENT_CONFIG_PATH environment variable)"
        exit 1
    fi

    log_info "Building for profile type: $PROFILE_TYPE"

    # Build base flags
    local base_flags="src/dark/dark-agent.cr"
    local profile_flags=""
    local debug_socks_flags="${DEBUG_SOCKS:+-D debug_socks}"

    # Add profile-specific flags
    if [ "$PROFILE_TYPE" = "httpx" ]; then
        profile_flags="-D httpx_profile"
    fi

    # Static OpenSSL 3 baked into the binary with no target libssl dependency.
    # --as-needed prevents pkg-config's subsequent dynamic -lssl from adding a NEEDED
    # entry once the symbols are already resolved by the static archive.
    export PKG_CONFIG_PATH="/opt/openssl-3/lib64/pkgconfig"

    # Execute crystal build with combined flags (including multi-threading support)
    echo "$base_flags $profile_flags $debug_socks_flags $extra_flags -Dpreview_mt -o $output_file"
    crystal build $base_flags $profile_flags $debug_socks_flags $extra_flags \
      --link-flags "-Wl,--as-needed -Wl,-Bstatic -L/opt/openssl-3/lib64 -lssl -lcrypto -Wl,-Bdynamic" \
      -Dpreview_mt -o "$output_file"

    if [ $? -eq 0 ]; then
        log_success "Built Dark Agent ($description) for $PROFILE_TYPE profile"
    else
        log_error "Failed to build Dark Agent in $description"
        exit 1
    fi
}

# Build Dark Agent in debug mode
build_debug() {
    build_agent "debug" "output/dark-agent-debug" "" "debug mode"
}

# Build Dark Agent in release mode
build_release() {
    build_agent "release" "output/dark-agent" "--release --no-debug" "release mode"
    strip output/dark-agent
    log_success "Stripped release binary ($(du -sh output/dark-agent | cut -f1))"
}

# Build Dark Agent in direct mode (COFF loader only)
build_direct_mode() {
    log_info "Building Dark Agent in direct mode (COFF loader only)..."

    crystal build src/dark/dark-agent-direct.cr --debug -o output/dark-agent-direct -D debugmem -Dpreview_mt

    if [ $? -eq 0 ]; then
        log_success "Built Dark Agent (direct mode)"
    else
        log_error "Failed to build Dark Agent in direct mode"
        exit 1
    fi
}

# Build standalone SOCKS server for testing
build_socks_server() {
    log_info "Building standalone SOCKS server..."

    crystal build src/socks-server.cr -o output/socks-server --release --error-trace -Dpreview_mt

    if [ $? -eq 0 ]; then
        log_success "Built standalone SOCKS server"
    else
        log_error "Failed to build SOCKS server"
        exit 1
    fi
}

# Build Dark Agent with SOCKS debugging enabled
build_socks_debug() {
    build_agent "socks-debug" "output/dark-agent-socks-debug" "-D debug -D debug_socks" "SOCKS debug mode"
}

# Build C BOF object files for Linux aarch64 using Zig cross-compiler
build_bofs_linux_cross() {
    log_info "Building BOF object files for Linux aarch64..."
    local LINUX_ZIG_TARGET="aarch64-linux-gnu"
    local build_error=0

    mkdir -p output/bofs

    find src/bofs -name "*.c" | while read c_file; do
        base_name=$(basename "$c_file")
        output_name="${base_name%.c}.o"
        log_action "Compiling ${base_name} for Linux aarch64"
        /opt/zig/zig cc \
            -target "${LINUX_ZIG_TARGET}" \
            -D__aarch64__=1 -D__arm64__=1 \
            -D_FORTIFY_SOURCE=0 \
            -fPIC -c "${c_file}" \
            -o "output/bofs/${output_name}" \
            -I src/bofs/includes -w

        if [ $? -eq 0 ]; then
            log_success "Built ${output_name} (Linux aarch64)"
        else
            log_error "Failed to build ${output_name}"
            build_error=1
        fi
    done

    if [ $build_error -eq 1 ]; then
        log_error "One or more Linux aarch64 BOFs failed to build"
        exit 1
    fi
}

# Build Dark Agent for Linux aarch64 via two-phase Crystal cross-compile + Zig link
build_linux_cross() {
    local crystal_flags="$1"   # extra crystal flags (e.g. "-D debug")
    local output_file="$2"
    local description="$3"
    local link_flags="${4:-}"   # extra linker flags (e.g. "-Wl,--strip-debug")

    local LINUX_CRYSTAL_TARGET="aarch64-linux-gnu"
    local LINUX_ZIG_TARGET="aarch64-linux-gnu"
    local LINUX_PREFIX="/opt/multiarch-libs/aarch64-linux-gnu"
    local OBJ_FILE="${output_file}.o"

    log_info "Building Dark Agent for Linux aarch64 (${description}) via cross-compile..."

    if [ -z "$DARK_AGENT_CONFIG_PATH" ]; then
        log_error "DARK_AGENT_CONFIG_PATH not set"
        exit 1
    fi

    # Add profile-specific flags
    local profile_flags=""
    if [ "$PROFILE_TYPE" = "httpx" ]; then
        profile_flags="-D httpx_profile"
    fi

    log_info "Phase 1: Crystal → object file (target: ${LINUX_CRYSTAL_TARGET})"
    PKG_CONFIG_LIBDIR="${LINUX_PREFIX}/lib/pkgconfig" \
    crystal build \
        --cross-compile \
        --target "${LINUX_CRYSTAL_TARGET}" \
        --static \
        -Dpreview_mt \
        ${profile_flags} \
        ${crystal_flags} \
        -o "${output_file}" \
        src/dark/dark-agent.cr

    if [ $? -ne 0 ]; then
        log_error "Crystal cross-compile failed"
        exit 1
    fi

    log_info "Phase 2: Zig → ELF binary (aarch64)"
    # Note: host `strip` (x86_64 binutils) cannot process aarch64 ELF, so
    # release builds strip at link time via --strip-debug instead.
    # Note: -lunwind is required — Crystal's raise.cr calls the Itanium ABI
    # unwinding API (_Unwind_GetRegionStart, _Unwind_RaiseException, ...).
    # On Linux these symbols are not in libc (they live in libgcc/libunwind),
    # so without -lunwind the link fails / dlopen reports "undefined symbol".
    # Zig bundles a static libunwind for the target, so it stays self-contained.
    /opt/zig/zig cc \
        -target "${LINUX_ZIG_TARGET}" \
        "${OBJ_FILE}" \
        -o "${output_file}" \
        ${link_flags} \
        -L"${LINUX_PREFIX}/lib" \
        -L"${LINUX_PREFIX}/lib64" \
        -Wl,--as-needed \
        -Wl,-Bstatic \
        -lssl -lcrypto \
        -lpcre2-8 \
        -lgc \
        -levent \
        -lz \
        -lunwind \
        -Wl,-Bdynamic \
        -lpthread \
        -ldl \
        -lm

    if [ $? -ne 0 ]; then
        log_error "Zig link failed"
        exit 1
    fi

    rm -f "${OBJ_FILE}"

    log_success "Built Dark Agent (${description}) for Linux aarch64"
}

# Build Dark Agent as Linux x86_64 .so via two-phase Crystal cross-compile + link
build_linux_so() {
    local crystal_flags="$1"   # extra crystal flags (e.g. "-D debug")
    local output_file="$2"
    local description="$3"

    # Crystal base name (without .so) — Crystal appends .o to this
    local CRYSTAL_OUT="${output_file%.so}"
    local OBJ_FILE="${CRYSTAL_OUT}.o"
    local INIT_C="src/dark/crystal_dylib_init.c"
    local INIT_OBJ="output/crystal_so_init.o"

    log_info "Building Dark Agent .so for Linux x86_64 (${description})..."

    if [ -z "$DARK_AGENT_CONFIG_PATH" ]; then
        log_error "DARK_AGENT_CONFIG_PATH not set"
        exit 1
    fi

    # Add profile-specific flags
    local profile_flags=""
    if [ "$PROFILE_TYPE" = "httpx" ]; then
        profile_flags="-D httpx_profile"
    fi

    log_info "Phase 1: Crystal → object file (native x86_64)"
    PKG_CONFIG_PATH="/opt/openssl-3/lib64/pkgconfig" \
    crystal build \
        --cross-compile \
        --target "x86_64-linux-gnu" \
        --static \
        -Dpreview_mt \
        ${profile_flags} \
        ${crystal_flags} \
        -o "${CRYSTAL_OUT}" \
        src/dark/dark-agent-dylib.cr

    if [ $? -ne 0 ]; then
        log_error "Crystal cross-compile failed"
        exit 1
    fi

    log_info "Phase 2: Compile Crystal runtime constructor stub"
    gcc -fPIC -c "${INIT_C}" -o "${INIT_OBJ}"

    if [ $? -ne 0 ]; then
        log_error "Failed to compile Crystal .so init stub"
        exit 1
    fi

    log_info "Phase 3: Link → ELF shared object"
    gcc -shared -fPIC \
        "${OBJ_FILE}" \
        "${INIT_OBJ}" \
        -o "${output_file}" \
        -Wl,--as-needed \
        -Wl,-Bstatic \
        -L/opt/openssl-3/lib64 -lssl -lcrypto \
        -lpcre2-8 \
        -lgc \
        -levent \
        -lz \
        -Wl,-Bdynamic \
        -lpthread \
        -ldl \
        -lm

    if [ $? -ne 0 ]; then
        log_error "Shared object link failed"
        exit 1
    fi

    rm -f "${OBJ_FILE}" "${INIT_OBJ}"

    log_success "Built Dark Agent .so (${description}) for Linux x86_64"
}

build_linux_so_release() {
    build_linux_so "--release --no-debug" "output/dark-agent.so" "release mode"
    strip output/dark-agent.so
    log_success "Stripped release .so ($(du -sh output/dark-agent.so | cut -f1))"
}

build_linux_so_debug() {
    build_linux_so "-D debug" "output/dark-agent-debug.so" "debug mode"
}

# Build Dark Agent as Linux aarch64 .so via Crystal cross-compile + Zig link
build_linux_cross_so() {
    local crystal_flags="$1"   # extra crystal flags (e.g. "-D debug")
    local output_file="$2"
    local description="$3"
    local link_flags="${4:-}"   # extra linker flags (e.g. "-Wl,--strip-debug")

    local LINUX_CRYSTAL_TARGET="aarch64-linux-gnu"
    local LINUX_ZIG_TARGET="aarch64-linux-gnu"
    local LINUX_PREFIX="/opt/multiarch-libs/aarch64-linux-gnu"
    # Crystal base name (without .so) — Crystal appends .o to this
    local CRYSTAL_OUT="${output_file%.so}"
    local OBJ_FILE="${CRYSTAL_OUT}.o"
    local INIT_C="src/dark/crystal_dylib_init.c"
    local INIT_OBJ="output/crystal_so_init.o"

    log_info "Building Dark Agent .so for Linux aarch64 (${description}) via cross-compile..."

    if [ -z "$DARK_AGENT_CONFIG_PATH" ]; then
        log_error "DARK_AGENT_CONFIG_PATH not set"
        exit 1
    fi

    # Add profile-specific flags
    local profile_flags=""
    if [ "$PROFILE_TYPE" = "httpx" ]; then
        profile_flags="-D httpx_profile"
    fi

    log_info "Phase 1: Crystal → object file (target: ${LINUX_CRYSTAL_TARGET})"
    PKG_CONFIG_LIBDIR="${LINUX_PREFIX}/lib/pkgconfig" \
    crystal build \
        --cross-compile \
        --target "${LINUX_CRYSTAL_TARGET}" \
        --static \
        -Dpreview_mt \
        ${profile_flags} \
        ${crystal_flags} \
        -o "${CRYSTAL_OUT}" \
        src/dark/dark-agent-dylib.cr

    if [ $? -ne 0 ]; then
        log_error "Crystal cross-compile failed"
        exit 1
    fi

    log_info "Phase 2: Compile Crystal runtime constructor stub"
    /opt/zig/zig cc -target "${LINUX_ZIG_TARGET}" \
        -fPIC \
        -c "${INIT_C}" \
        -o "${INIT_OBJ}"

    if [ $? -ne 0 ]; then
        log_error "Failed to compile Crystal .so init stub"
        exit 1
    fi

    log_info "Phase 3: Zig → ELF shared object (aarch64)"
    # Note: host `strip` (x86_64 binutils) cannot process aarch64 ELF, and
    # `zig objcopy --strip-*` is unimplemented for ARM64 in this Zig version —
    # so release builds strip at link time via --strip-debug instead. This keeps
    # the .dynsym table (dark_agent_init stays exported) while removing debug
    # sections (the ~28 MB of debug info comes from the static libs built with
    # default -g flags).
    # Note: -lunwind is required — Crystal's raise.cr calls the Itanium ABI
    # unwinding API (_Unwind_GetRegionStart, _Unwind_RaiseException, ...).
    # On Linux these symbols are not in libc (they live in libgcc/libunwind),
    # so without -lunwind dlopen fails with "undefined symbol". Zig bundles a
    # static libunwind for the target, so the .so stays self-contained.
    /opt/zig/zig cc \
        -target "${LINUX_ZIG_TARGET}" \
        -shared \
        "${OBJ_FILE}" \
        "${INIT_OBJ}" \
        -o "${output_file}" \
        ${link_flags} \
        -L"${LINUX_PREFIX}/lib" \
        -L"${LINUX_PREFIX}/lib64" \
        -Wl,--as-needed \
        -Wl,-Bstatic \
        -lssl -lcrypto \
        -lpcre2-8 \
        -lgc \
        -levent \
        -lz \
        -lunwind \
        -Wl,-Bdynamic \
        -lpthread \
        -ldl \
        -lm

    if [ $? -ne 0 ]; then
        log_error "Zig shared object link failed"
        exit 1
    fi

    rm -f "${OBJ_FILE}" "${INIT_OBJ}"

    log_success "Built Dark Agent .so (${description}) for Linux aarch64"
}

build_linux_cross_so_release() {
    build_linux_cross_so "--release --no-debug" "output/dark-agent-linux-aarch64.so" "release mode" "-Wl,--strip-debug"
    log_success "Stripped release .so ($(du -sh output/dark-agent-linux-aarch64.so | cut -f1))"
}

build_linux_cross_so_debug() {
    build_linux_cross_so "-D debug" "output/dark-agent-linux-aarch64-debug.so" "debug mode"
}

build_linux_cross_release() {
    build_linux_cross "--release --no-debug" "output/dark-agent-linux-aarch64" "release mode" "-Wl,--strip-debug"
    log_success "Stripped release binary ($(du -sh output/dark-agent-linux-aarch64 | cut -f1))"
}

build_linux_cross_debug() {
    build_linux_cross "-D debug" "output/dark-agent-linux-aarch64-debug" "debug mode"
}

# Build Dark Agent for macOS (Mach-O binary) via two-phase Crystal cross-compile + Zig link
build_macos() {
    local crystal_flags="$1"   # extra crystal flags (e.g. "-D debug")
    local output_file="$2"
    local description="$3"

    resolve_macos_arch
    local OBJ_FILE="${output_file}.o"

    log_info "Building Dark Agent for macOS (${description}, ${MACOS_ARCH:-aarch64}) via cross-compile..."

    if [ -z "$DARK_AGENT_CONFIG_PATH" ]; then
        log_error "DARK_AGENT_CONFIG_PATH not set"
        exit 1
    fi

    # Add profile-specific flags (same logic as build_agent)
    local profile_flags=""
    if [ "$PROFILE_TYPE" = "httpx" ]; then
        profile_flags="-D httpx_profile"
    fi

    log_info "Phase 1: Crystal → object file (target: ${MACOS_CRYSTAL_TARGET})"
    PKG_CONFIG_LIBDIR="${MACOS_PREFIX}/lib/pkgconfig" \
    crystal build \
        --cross-compile \
        --target "${MACOS_CRYSTAL_TARGET}" \
        --static \
        -Dpreview_mt \
        -Dgc_none \
        ${profile_flags} \
        ${crystal_flags} \
        -o "${output_file}" \
        src/dark/dark-agent.cr

    if [ $? -ne 0 ]; then
        log_error "Crystal cross-compile failed"
        exit 1
    fi

    log_info "Phase 2: Zig → Mach-O binary"

    # darwin_stop_world.c requires Mach framework internals we can't cross-compile.
    # These stubs satisfy the linker. GC works cooperatively with Crystal fibers and the conservative collector tolerates the lack of explicit world-stop on macOS.
    cat > /tmp/gc_darwin_stubs.c << 'GCEOF'
void GC_push_all_stacks(void) {}
void GC_darwin_register_mach_handler_thread(void *p) { (void)p; }
void GC_start_world(void) {}
void GC_stop_world(void) {}
GCEOF
    /opt/zig/zig cc -target "${MACOS_ZIG_TARGET}" \
        -c /tmp/gc_darwin_stubs.c \
        -o output/gc_darwin_stubs.o

    /opt/zig/zig cc \
        -target "${MACOS_ZIG_TARGET}" \
        "${OBJ_FILE}" \
        output/gc_darwin_stubs.o \
        -o "${output_file}" \
        -L"${MACOS_PREFIX}/lib" \
        -L"${MACOS_SDK}/usr/lib" \
        -isysroot "${MACOS_SDK}" \
        -lssl -lcrypto \
        -lpcre2-8 \
        -lgc \
        -lz \
        -lpthread \
        -levent \
        -liconv \
        -dead_strip

    if [ $? -ne 0 ]; then
        log_error "Zig link failed"
        exit 1
    fi

    rm -f "${OBJ_FILE}"

    # Zig on ubuntu:18.04 (glibc 2.27) produces Mach-O with incorrect ad-hoc page hashes.
    # rcodesign produces SHA-256 CodeDirectory hashes required by macOS 14+; ldid only emits SHA-1.
    rcodesign sign --adhoc "${output_file}"

    log_success "Built Dark Agent (${description}) for macOS"
}

build_macos_release() {
    build_macos "--release --no-debug" "output/dark-agent-macos" "release mode"
}

build_macos_debug() {
    build_macos "-D debug" "output/dark-agent-macos-debug" "debug mode"
}

# Build Dark Agent as macOS dylib via two-phase Crystal cross-compile + Zig link
build_macos_dylib() {
    local crystal_flags="$1"   # extra crystal flags (e.g. "-D debug")
    local output_file="$2"
    local description="$3"

    resolve_macos_arch
    # Crystal cross-compile base name (without .dylib) — Crystal appends .o to this
    local CRYSTAL_OUT="${output_file%.dylib}"
    local OBJ_FILE="${CRYSTAL_OUT}.o"
    local INIT_C="src/dark/crystal_dylib_init.c"
    local INIT_OBJ="output/crystal_dylib_init.o"

    log_info "Building Dark Agent dylib for macOS (${description}, ${MACOS_ARCH:-aarch64}) via cross-compile..."

    if [ -z "$DARK_AGENT_CONFIG_PATH" ]; then
        log_error "DARK_AGENT_CONFIG_PATH not set"
        exit 1
    fi

    # Add profile-specific flags (same logic as build_agent)
    local profile_flags=""
    if [ "$PROFILE_TYPE" = "httpx" ]; then
        profile_flags="-D httpx_profile"
    fi

    log_info "Phase 1: Crystal → object file (target: ${MACOS_CRYSTAL_TARGET})"
    PKG_CONFIG_LIBDIR="${MACOS_PREFIX}/lib/pkgconfig" \
    crystal build \
        --cross-compile \
        --target "${MACOS_CRYSTAL_TARGET}" \
        --static \
        -Dpreview_mt \
        -Dgc_none \
        ${profile_flags} \
        ${crystal_flags} \
        -o "${CRYSTAL_OUT}" \
        src/dark/dark-agent-dylib.cr

    if [ $? -ne 0 ]; then
        log_error "Crystal cross-compile failed"
        exit 1
    fi

    log_info "Phase 2: Compile Crystal runtime constructor stub"
    /opt/zig/zig cc -target "${MACOS_ZIG_TARGET}" \
        -c "${INIT_C}" \
        -o "${INIT_OBJ}"

    if [ $? -ne 0 ]; then
        log_error "Failed to compile Crystal dylib init stub"
        exit 1
    fi

    log_info "Phase 3: Compile GC darwin stubs"
    cat > /tmp/gc_darwin_stubs.c << 'GCEOF'
void GC_push_all_stacks(void) {}
void GC_darwin_register_mach_handler_thread(void *p) { (void)p; }
void GC_start_world(void) {}
void GC_stop_world(void) {}
GCEOF
    /opt/zig/zig cc -target "${MACOS_ZIG_TARGET}" \
        -c /tmp/gc_darwin_stubs.c \
        -o output/gc_darwin_stubs.o

    log_info "Phase 4: Zig → Mach-O dylib"
    /opt/zig/zig cc \
        -target "${MACOS_ZIG_TARGET}" \
        -dynamiclib \
        -install_name @rpath/dark-agent.dylib \
        "${OBJ_FILE}" \
        "${INIT_OBJ}" \
        output/gc_darwin_stubs.o \
        -o "${output_file}" \
        -L"${MACOS_PREFIX}/lib" \
        -L"${MACOS_SDK}/usr/lib" \
        -isysroot "${MACOS_SDK}" \
        -lssl -lcrypto \
        -lpcre2-8 \
        -lgc \
        -lz \
        -lpthread \
        -levent \
        -liconv \
        -dead_strip

    if [ $? -ne 0 ]; then
        log_error "Zig dylib link failed"
        exit 1
    fi

    rm -f "${OBJ_FILE}" "${INIT_OBJ}"

    # Ad-hoc codesign for macOS 14+
    rcodesign sign --adhoc "${output_file}"

    log_success "Built Dark Agent dylib (${description}) for macOS"
}

build_macos_dylib_release() {
    build_macos_dylib "--release --no-debug" "output/dark-agent-macos.dylib" "release mode"
}

build_macos_dylib_debug() {
    build_macos_dylib "-D debug" "output/dark-agent-macos-debug.dylib" "debug mode"
}

# Clean outputs
clean() {
    log_action "Cleaning output directory..."
    rm -f output/dark-agent output/dark-agent-debug output/dark-agent-direct output/dark-agent-direct.ll output/socks-server output/dark-agent-socks-debug output/dark-agent-macos output/dark-agent-macos-debug output/dark-agent-macos*.o
    rm -f output/dark-agent-linux-aarch64 output/dark-agent-linux-aarch64-debug output/dark-agent-linux-aarch64*.o
    rm -f output/dark-agent-macos.dylib output/dark-agent-macos-debug.dylib output/crystal_dylib_init.o
    rm -f output/dark-agent.so output/dark-agent-debug.so output/dark-agent-linux-aarch64.so output/dark-agent-linux-aarch64-debug.so output/crystal_so_init.o
    rm -f output/bofs/*.o output/bofs/macos/*.o 2>/dev/null || true
    log_success "Cleaned Dark Agent builds, dylibs, shared objects, and BOF object files"
}

# Display usage
usage() {
    echo "Usage: $0 [options]"
    echo "Options:"
    echo "  -a    Build both debug and release versions"
    echo "  -b    Build BOF object files only"
    echo "  -d    Build debug version only"
    echo "  -r    Build release version only"
    echo "  -c    Clean Dark Agent builds and BOF object files"
    echo "  -D    Build direct mode version"
    echo "  -s    Build standalone SOCKS server"
    echo "  -S    Build Dark Agent with SOCKS debug mode (suppresses HTTP logs)"
    echo "  -p    Specify profile type (http or httpx)"
    echo "  -B    Build BOF object files for macOS"
    echo "  -e    Build BOF object files for Linux aarch64"
    echo "  -m    Build macOS Mach-O binary (release)"
    echo "  -M    Build macOS Mach-O binary (debug)"
    echo "  -l    Build macOS dylib (release)"
    echo "  -L    Build macOS dylib (debug)"
    echo "  -f    Build Linux aarch64 ELF binary (release)"
    echo "  -F    Build Linux aarch64 ELF binary (debug)"
    echo "  -g    Build Linux x86_64 .so shared object (release)"
    echo "  -G    Build Linux x86_64 .so shared object (debug)"
    echo "  -n    Build Linux aarch64 .so shared object (release)"
    echo "  -N    Build Linux aarch64 .so shared object (debug)"
    echo "  -h    Show this help message"
}

# Default profile type is http
PROFILE_TYPE="http"

# Execute build actions based on provided arguments
execute_build() {
    local action="$1"

    case "$action" in
        "all")
            build_bofs
            build_debug
            build_release
            ;;
        "bofs")
            build_bofs
            ;;
        "bofs-macos")
            build_bofs_macos
            ;;
        "bofs-linux-cross")
            build_bofs_linux_cross
            ;;
        "debug")
            build_debug
            ;;
        "release")
            build_release
            ;;
        "direct")
            build_direct_mode
            ;;
        "socks-server")
            build_socks_server
            ;;
        "socks-debug")
            build_socks_debug
            ;;
        "macos")
            build_macos_release
            ;;
        "macos-debug")
            build_macos_debug
            ;;
        "macos-dylib")
            build_macos_dylib_release
            ;;
        "macos-dylib-debug")
            build_macos_dylib_debug
            ;;
        "linux-so")
            build_linux_so_release
            ;;
        "linux-so-debug")
            build_linux_so_debug
            ;;
        "linux-cross-so")
            build_linux_cross_so_release
            ;;
        "linux-cross-so-debug")
            build_linux_cross_so_debug
            ;;
        "linux-cross")
            build_linux_cross_release
            ;;
        "linux-cross-debug")
            build_linux_cross_debug
            ;;
        "clean")
            clean
            return 0
            ;;
        "help")
            usage
            return 0
            ;;
    esac
}

# Main execution
if [ $# -eq 0 ]; then
    # Default to building both versions and BOFs if no args provided
    setup_directories
    execute_build "all"
    exit 0
fi

while getopts "abdrcDsShjBemMlLfFgGnNp:x:" opt; do
    case $opt in
        a) BUILD_ACTION="all" ;;
        b) BUILD_ACTION="bofs" ;;
        d) BUILD_ACTION="debug" ;;
        r) BUILD_ACTION="release" ;;
        c) BUILD_ACTION="clean" ;;
        D) BUILD_ACTION="direct" ;;
        s) BUILD_ACTION="socks-server" ;;
        S) BUILD_ACTION="socks-debug" ;;
        h) BUILD_ACTION="help" ;;
        B) BUILD_ACTION="bofs-macos" ;;
        e) BUILD_ACTION="bofs-linux-cross" ;;
        m) BUILD_ACTION="macos" ;;
        M) BUILD_ACTION="macos-debug" ;;
        l) BUILD_ACTION="macos-dylib" ;;
        L) BUILD_ACTION="macos-dylib-debug" ;;
        f) BUILD_ACTION="linux-cross" ;;
        F) BUILD_ACTION="linux-cross-debug" ;;
        g) BUILD_ACTION="linux-so" ;;
        G) BUILD_ACTION="linux-so-debug" ;;
        n) BUILD_ACTION="linux-cross-so" ;;
        N) BUILD_ACTION="linux-cross-so-debug" ;;
        p)
            PROFILE_TYPE="$OPTARG"
            if [ "$PROFILE_TYPE" != "http" ] && [ "$PROFILE_TYPE" != "httpx" ]; then
                log_error "Invalid profile type: $PROFILE_TYPE. Must be 'http' or 'httpx'"
                exit 1
            fi
            log_info "Using profile type: $PROFILE_TYPE"
            ;;
        x)
            DEBUG_SOCKS=1
            log_info "SOCKS debug mode enabled"
            ;;
        \?)
            usage
            exit 1
            ;;
    esac
done

# Execute the build action if one was specified
if [ -n "$BUILD_ACTION" ]; then
    # Only setup directories if we're not just cleaning or showing help
    if [ "$BUILD_ACTION" != "clean" ] && [ "$BUILD_ACTION" != "help" ]; then
        setup_directories
    fi
    execute_build "$BUILD_ACTION"
fi

exit 0
