set -eu
cd build/wireferry
rustup target add x86_64-linux-android
ndk=$(ls -d "$ANDROID_HOME"/ndk/* | sort -V | tail -1)/toolchains/llvm/prebuilt/linux-x86_64/bin
export CC_x86_64_linux_android="$ndk/x86_64-linux-android30-clang"
export AR_x86_64_linux_android="$ndk/llvm-ar"
export CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER="$CC_x86_64_linux_android"
cargo build --locked --release -p wireferry --target x86_64-linux-android --example phone_lab
cargo build --locked --release -p wireferry --example bench_peer
