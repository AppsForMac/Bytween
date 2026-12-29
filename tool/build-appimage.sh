#!/usr/bin/env bash
set -euo pipefail
source tool/linux-arch.sh
bundle=${1:-build/linux/$flutter_arch/release/bundle}
out=${2:-build/packages}
version=$(awk '/^version:/{sub(/\+.*/,"",$2);print $2}' pubspec.yaml)
test -n "$version"
test -x "$bundle/bytween"
check_linux_arch "$bundle/bytween" "$bundle"/lib/*.so
mkdir -p "$out"
out=$(realpath "$out")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
app="$work/Bytween.AppDir"
mkdir -p "$app/usr"
cp -a "$bundle/." "$app/usr/"
install -m644 assets/brand/mark.png "$app/bytween.png"
ln -s bytween.png "$app/.DirIcon"
cat >"$app/AppRun" <<'RUN'
#!/bin/sh
base=$(dirname "$(readlink -f "$0")")
export LD_LIBRARY_PATH="$base/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$base/usr/bytween" "$@"
RUN
chmod +x "$app/AppRun"
cat >"$app/bytween.desktop" <<DESKTOP
[Desktop Entry]
Name=Bytween
Type=Application
Exec=bytween
Icon=bytween
Terminal=false
Categories=Network;FileTransfer;
X-AppImage-Homepage=https://github.com/AppsForMac/Bytween
X-AppImage-Name=Bytween
X-AppImage-Version=$version
X-AppImage-Arch=$arch
X-AppImage-UpdateURL=https://github.com/AppsForMac/Bytween
DESKTOP
name="Bytween-$version-Linux-$arch.AppImage"
info="gh-releases-zsync|AppsForMac|Bytween|latest|Bytween-*-Linux-$arch.AppImage.zsync"
args=()
if [[ -n ${APPIMAGE_RUNTIME:-} ]]; then args+=(--runtime-file "$APPIMAGE_RUNTIME"); fi
ARCH=$arch "${APPIMAGETOOL:-appimagetool}" "${args[@]}" -u "$info" "$app" "$out/$name"
(cd "$out" && zsyncmake -u "https://github.com/AppsForMac/Bytween/releases/download/v$version/$name" -o "$name.zsync" "$name")
test -s "$out/$name.zsync"
