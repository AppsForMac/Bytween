#!/usr/bin/env bash
set -euo pipefail
source tool/linux-arch.sh
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
curl -fsSL --retry 3 https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-$arch.AppImage -o appimagetool
curl -fsSL --retry 3 https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-$arch -o runtime
if [[ $arch == aarch64 ]]; then
  sha256sum -c <<'SUMS'
d6a061996de690434996c2a523eafedd0a23780aaf02d69ce364537e71607e94  appimagetool
9a72a744d221576c9347ec074243acc5c3c7568896b12714e0e82e9f0bf47900  runtime
SUMS
else
  sha256sum -c <<'SUMS'
e8c1169c4af66c3184d7ee110713d4be04befe671fa358e2c1591ee840553b03  appimagetool
617aa77314d57c8b8e4fae9c3f0b35af7b30d5529cb69e98f64f92510ed98a46  runtime
SUMS
fi
chmod +x appimagetool runtime
cd - >/dev/null
export APPIMAGE_EXTRACT_AND_RUN=1 APPIMAGETOOL="$work/appimagetool" APPIMAGE_RUNTIME="$work/runtime"
bash tool/build-appimage.sh
unset APPIMAGE_EXTRACT_AND_RUN
version=$(awk '/^version:/{sub(/\+.*/,"",$2);print $2}' pubspec.yaml)
name="Bytween-$version-Linux-$arch.AppImage"
image="$PWD/build/packages/$name"
deb="build/packages/Bytween-$version-Linux-$deb_arch.deb"
test "$(dpkg-deb -f "$deb" Architecture)" = "$deb_arch"
dpkg-deb -x "$deb" "$work/deb"
tar -xzf "build/packages/Bytween-$version-Linux-$arch.tar.gz" -C "$work"
check_linux_arch "$image"
share="$work/deb/usr/share"
desktop-file-validate "$share/Thunar/sendto/bytween.desktop"
for menu in Thunar/sendto kio/servicemenus; do
  grep -Fx 'Exec=/usr/bin/bytween --share %F' "$share/$menu/bytween.desktop"
  grep -Fx 'Name=Send with Bytween' "$share/$menu/bytween.desktop"
done
cd "$work"
"$image" --appimage-updateinformation | grep -Fx "gh-releases-zsync|AppsForMac|Bytween|latest|Bytween-*-Linux-$arch.AppImage.zsync"
"$image" --appimage-extract >/dev/null
grep -Fx "X-AppImage-Version=$version" squashfs-root/bytween.desktop
grep -Fx "X-AppImage-Arch=$arch" squashfs-root/bytween.desktop
grep -Fx 'X-AppImage-Name=Bytween' squashfs-root/bytween.desktop
for field in Homepage UpdateURL; do
  grep -Fx "X-AppImage-$field=https://github.com/AppsForMac/Bytween" squashfs-root/bytween.desktop
done
grep -axF "URL: https://github.com/AppsForMac/Bytween/releases/download/v$version/$name" "$image.zsync"
grep -axF "SHA-1: $(sha1sum "$image" | cut -d' ' -f1)" "$image.zsync"
test -s squashfs-root/usr/lib/libbytween_lanes.so
for binary in bytween lib/libapp.so lib/libflutter_linux_gtk.so lib/libbytween_lanes.so; do
  cmp "squashfs-root/usr/$binary" "deb/opt/bytween/$binary"
  cmp "squashfs-root/usr/$binary" "Bytween/$binary"
done
dbus-run-session -- xvfb-run -a bash -ec '
  printf test | gnome-keyring-daemon --unlock --components=secrets
  ./squashfs-root/AppRun &
  app=$!
  trap "kill $app || true" EXIT
  for i in {1..25}; do
    kill -0 "$app"
    if xdotool search --onlyvisible --name "[Bb]ytween"; then
      sleep 4
      mkdir "sample folder"
      touch -- "file with spaces.txt" "--literal.txt"
      timeout 10 ./squashfs-root/AppRun --share "$PWD/file with spaces.txt" \
        "$PWD/sample folder" "$PWD/--literal.txt"
      kill -0 "$app"
      if timeout 10 ./squashfs-root/AppRun --share relative.txt; then
        exit 1
      else
        test "$?" -eq 1
      fi
      echo "PASS Linux menu entries and running instance handoff"
      exit 0
    fi
    sleep 1
  done
  exit 1'
