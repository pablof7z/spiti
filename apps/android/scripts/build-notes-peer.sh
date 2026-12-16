#!/usr/bin/env bash
set -euo pipefail

cd "$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)"
root=$(pwd)
android_dir="$root/apps/android"
core_peer_dir="$android_dir/core-peer"
jni_libs_dir="$core_peer_dir/src/main/jniLibs"
generated_kotlin_dir="$core_peer_dir/build/generated/uniffi/main/kotlin"
tmp_jni_dir="$root/target/android-jnilibs-tmp"

# Resolve valid ANDROID_HOME (handle broken ~/Library/Android symlink on macOS)
resolve_android_home() {
    if [[ -n "${ANDROID_HOME:-}" && -d "$ANDROID_HOME/ndk" ]]; then
        printf '%s\n' "$ANDROID_HOME"
        return 0
    fi
    if [[ -n "${ANDROID_SDK_ROOT:-}" && -d "$ANDROID_SDK_ROOT/ndk" ]]; then
        printf '%s\n' "$ANDROID_SDK_ROOT"
        return 0
    fi
    for candidate in \
        "/opt/homebrew/share/android-commandlinetools" \
        "$HOME/Library/Android/sdk" \
        "$HOME/Android/Sdk"; do
        if [[ -d "$candidate/ndk" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    echo "ERROR: Could not find Android SDK with NDK installed. Set ANDROID_HOME." >&2
    return 1
}

export ANDROID_HOME
ANDROID_HOME="$(resolve_android_home)"
export ANDROID_SDK_ROOT="$ANDROID_HOME"

if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
    latest_ndk="$(ls -1 "$ANDROID_HOME/ndk" | sort -V | tail -n 1)"
    export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/$latest_ndk"
fi

echo "Using ANDROID_HOME=$ANDROID_HOME"
echo "Using ANDROID_NDK_HOME=$ANDROID_NDK_HOME"

# 1. Build host cdylib for UniFFI metadata inspection & generate Kotlin bindings
mkdir -p "$generated_kotlin_dir"
cargo build --locked -p notes-peer --lib

host_ext="dylib"
if [[ "$(uname -s)" == "Linux" ]]; then
    host_ext="so"
fi
host_lib="$root/target/debug/libnotes_peer.$host_ext"
if [[ ! -f "$host_lib" ]]; then
    echo "ERROR: Expected host cdylib at $host_lib" >&2
    exit 1
fi

cargo run --locked -p notes-peer --features bindgen --bin notes-peer-bindgen -- \
    generate "$host_lib" \
    --library \
    --language kotlin \
    --out-dir "$generated_kotlin_dir"

# 2. Cross-compile Android .so targets via cargo-ndk (arm64-v8a + x86_64)
ABIS="${SPITI_ANDROID_ABIS:-arm64-v8a,x86_64}"
rm -rf "$tmp_jni_dir"
mkdir -p "$tmp_jni_dir"

ndk_args=()
IFS=',' read -ra abi_list <<< "$ABIS"
for abi in "${abi_list[@]}"; do
    ndk_args+=(-t "$abi")
done

cargo ndk "${ndk_args[@]}" -P 29 -o "$tmp_jni_dir" build --release --locked -p notes-peer --lib

# 3. Copy ONLY libnotes_peer.so into jniLibs/<abi>/ (discard extraneous libiroh*.so)
rm -rf "$jni_libs_dir"
for abi in "${abi_list[@]}"; do
    src_so="$tmp_jni_dir/$abi/libnotes_peer.so"
    if [[ ! -f "$src_so" ]]; then
        echo "ERROR: Missing expected Android library $src_so" >&2
        exit 1
    fi
    mkdir -p "$jni_libs_dir/$abi"
    cp "$src_so" "$jni_libs_dir/$abi/libnotes_peer.so"
done

rm -rf "$tmp_jni_dir"
echo "Built Android libnotes_peer.so for ABIs ($ABIS) and Kotlin UniFFI bindings in $generated_kotlin_dir"
