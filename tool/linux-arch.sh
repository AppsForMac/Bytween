# Sourced by the Linux packaging and verification scripts.
[[ $(uname -s) == Linux ]] || { echo 'Build on Linux.' >&2; exit 1; }
arch=$(uname -m)
case "$arch" in
  x86_64) flutter_arch=x64; deb_arch=amd64; elf_machine='Advanced Micro Devices X86-64' ;;
  aarch64) flutter_arch=arm64; deb_arch=arm64; elf_machine=AArch64 ;;
  *) echo "Unsupported Linux architecture: $arch" >&2; exit 1 ;;
esac

check_linux_arch() {
  local binary
  for binary in "$@"; do
    LC_ALL=C readelf -h "$binary" | grep -E "Machine: +$elf_machine$" >/dev/null ||
      { echo "Expected $arch binary: $binary" >&2; exit 1; }
  done
}
