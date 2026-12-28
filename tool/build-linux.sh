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
test -x "$bundle/bytween"
if [[ ${2:-} != --from-bundle ]]; then
  bash tool/build-lanes.sh linux "$bundle/lib"
fi
version=$(awk '/^version:/{sub(/\+.*/, "", $2); print $2}' pubspec.yaml)
mkdir -p "$output"
output=$(realpath "$output")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

mkdir -p "$work/Bytween"
cp -a "$bundle/." "$work/Bytween/"
chmod -R a+rX "$work/Bytween"
printf '#!/usr/bin/env sh\nexec "$(dirname "$0")/bytween" "$@"\n' > "$work/Bytween/Bytween"
chmod 755 "$work/Bytween/Bytween"
tar -czf "$output/Bytween-$version-Linux-x86_64.tar.gz" -C "$work" Bytween

package=$work/debian
mkdir -p "$package/DEBIAN" "$package/opt" "$package/usr/bin" \
  "$package/usr/share/applications" "$package/usr/share/pixmaps"
mv "$work/Bytween" "$package/opt/bytween"
ln -s /opt/bytween/bytween "$package/usr/bin/bytween"
install -m 644 assets/brand/mark.png "$package/usr/share/pixmaps/bytween.png"
cat > "$package/usr/share/applications/io.github.appsformac.bytween.desktop" <<'DESKTOP'
[Desktop Entry]
Name=Bytween
Type=Application
Exec=bytween
Icon=bytween
Terminal=false
Categories=Network;FileTransfer;
DESKTOP
# Local file manager actions. %F passes individual file arguments directly.
mkdir -p "$package/usr/share/Thunar/sendto" "$package/usr/share/kio/servicemenus"
cat > "$package/usr/share/Thunar/sendto/bytween.desktop" <<'THUNAR'
[Desktop Entry]
Type=Application
Name=Send with Bytween
Icon=bytween
Exec=/usr/bin/bytween --share %F
Terminal=false
THUNAR
cat > "$package/usr/share/kio/servicemenus/bytween.desktop" <<'DOLPHIN'
[Desktop Entry]
Type=Service
MimeType=application/octet-stream;inode/directory;
X-KDE-Protocol=file
Actions=bytweenShare;

[Desktop Action bytweenShare]
Name=Send with Bytween
Icon=bytween
Exec=/usr/bin/bytween --share %F
DOLPHIN
cat > "$package/DEBIAN/control" <<CONTROL
Package: bytween
Version: $version
Section: net
Priority: optional
Architecture: amd64
Depends: libc6 (>= 2.34), libstdc++6, libgtk-3-0t64 | libgtk-3-0, libsecret-1-0, libegl1, libgles2, xdg-utils
Recommends: gnome-keyring, avahi-daemon
Maintainer: Bytween contributors <noreply@github.com>
Description: Direct local-network file transfer
 Send files and folders over the local network with verified pairing.
CONTROL
dpkg-deb --root-owner-group --build "$package" "$output/Bytween-$version-Linux-amd64.deb"
