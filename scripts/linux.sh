# Common cross-compilation settings for prepare.sh and build.sh.
zig_release=zig-aarch64-macos-0.14.1
zig_directory="$PWD/.build/v7-core/$zig_release"
linux_architectures=(x86_64 aarch64)

prepare_linux() {
    rustup target add x86_64-unknown-linux-musl aarch64-unknown-linux-musl
    if [[ -x "$zig_directory/zig" ]]; then
        return
    fi
    mkdir -p .build/v7-core
    local archive=".build/v7-core/$zig_release.tar.xz"
    local checksum=39f3dc5e79c22088ce878edc821dedb4ca5a1cd9f5ef915e9b3cc3053e8faefa
    curl -fSL "https://ziglang.org/download/0.14.1/$zig_release.tar.xz" -o "$archive"
    echo "$checksum  $archive" | shasum -a 256 -c -
    tar -xf "$archive" -C .build/v7-core
    rm "$archive"
}

build_linux() (
    local manifest=$1
    local directory=$2
    local version=$3
    local architecture target binary checksum
    if [[ ! -x "$zig_directory/zig" ]]; then
        echo "Run ./scripts/prepare.sh to install the Linux build tools." >&2
        exit 1
    fi

    export PATH="$zig_directory:$PATH"
    export ZIG_GLOBAL_CACHE_DIR="$PWD/.build/v7-core/zig-cache"
    export CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER=rust-lld
    export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER=rust-lld
    # cc-rs passes Rust's target triple to Clang by default. Zig accepts its own
    # triple for the bundled SQLite C build, while Rust links its static musl libc.
    export CRATE_CC_NO_DEFAULTS=1
    export TARGET_CFLAGS="-O2 -fPIC"
    export TARGET_AR="zig ar"

    mkdir -p "$directory"
    local metadata="$directory/manifest.json"
    plutil -create xml1 "$metadata"
    plutil -insert version -string "$version" "$metadata"
    plutil -insert sha256 -dictionary "$metadata"
    for architecture in "${linux_architectures[@]}"; do
        target="$architecture-unknown-linux-musl"
        export TARGET_CC="zig cc -target $architecture-linux-musl"
        cargo build --release --locked --target "$target" --manifest-path "$manifest"
        mkdir -p "$directory/linux-$architecture"
        binary="$directory/linux-$architecture/pulse-core"
        cp "$CARGO_TARGET_DIR/$target/release/pulse-core" "$binary"
        file -b "$binary" | grep -E 'ELF 64-bit.*static(ally|-pie) linked'
        checksum=$(shasum -a 256 "$binary")
        plutil -insert "sha256.$architecture" -string "${checksum%% *}" "$metadata"
    done
    plutil -convert json "$metadata"
)
