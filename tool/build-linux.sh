#!/usr/bin/env bash
set -euo pipefail
umask 022

cd "$(dirname "$0")/.."
if [[ $(uname -s) != Linux || $(uname -m) != x86_64 ]]; then
  printf '%s\n' 'Build these packages on x86-64 Linux.' >&2
  exit 1
fi

output=${1:-build/packages}
if [[ ${2:-} != --from-bundle ]]; then
  flutter build linux --release
fi
bundle=build/linux/x64/release/bundle
test -x "$bundle/datadash_open"
version=$(awk '/^version:/{sub(/\+.*/, "", $2); print $2}' pubspec.yaml)
mkdir -p "$output"
output=$(realpath "$output")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

mkdir -p "$work/Datadash"
cp -a "$bundle/." "$work/Datadash/"
chmod -R a+rX "$work/Datadash"
printf '#!/usr/bin/env sh\nexec "$(dirname "$0")/datadash_open" "$@"\n' > "$work/Datadash/Datadash"
chmod 755 "$work/Datadash/Datadash"
tar -czf "$output/Datadash-$version-Linux-x86_64.tar.gz" -C "$work" Datadash

package=$work/debian
mkdir -p "$package/DEBIAN" "$package/opt" "$package/usr/bin" \
  "$package/usr/share/applications" "$package/usr/share/pixmaps"
mv "$work/Datadash" "$package/opt/datadash"
ln -s /opt/datadash/datadash_open "$package/usr/bin/datadash"
install -m 644 assets/brand/mark.png "$package/usr/share/pixmaps/datadash.png"
cat > "$package/usr/share/applications/io.github.appsformac.datadash.desktop" <<'DESKTOP'
[Desktop Entry]
Name=Datadash
Type=Application
Exec=datadash
Icon=datadash
Terminal=false
Categories=Network;FileTransfer;
DESKTOP
cat > "$package/DEBIAN/control" <<CONTROL
Package: datadash
Version: $version
Section: net
Priority: optional
Architecture: amd64
Depends: libc6 (>= 2.34), libstdc++6, libgtk-3-0t64 | libgtk-3-0, libsecret-1-0, libegl1, libgles2, xdg-utils
Recommends: gnome-keyring, avahi-daemon
Maintainer: Datadash contributors <noreply@github.com>
Description: Direct local-network file transfer
 Send files and folders over the local network with verified pairing.
CONTROL
dpkg-deb --root-owner-group --build "$package" "$output/Datadash-$version-Linux-amd64.deb"
