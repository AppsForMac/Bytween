#!/usr/bin/env bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
curl -fsSL --retry 3 https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage -o appimagetool
curl -fsSL --retry 3 https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-x86_64 -o runtime
sha256sum -c <<'SUMS'
e8c1169c4af66c3184d7ee110713d4be04befe671fa358e2c1591ee840553b03  appimagetool
617aa77314d57c8b8e4fae9c3f0b35af7b30d5529cb69e98f64f92510ed98a46  runtime
SUMS
chmod +x appimagetool runtime
cd - >/dev/null
export APPIMAGE_EXTRACT_AND_RUN=1 APPIMAGETOOL="$work/appimagetool" APPIMAGE_RUNTIME="$work/runtime"
bash tool/build-appimage.sh
unset APPIMAGE_EXTRACT_AND_RUN
version=$(awk '/^version:/{sub(/\+.*/,"",$2);print $2}' pubspec.yaml)
name="Bytween-$version-Linux-x86_64.AppImage"
image="$PWD/build/packages/$name"
dpkg-deb -x "build/packages/Bytween-$version-Linux-amd64.deb" "$work/deb"
share="$work/deb/usr/share"
desktop-file-validate "$share/Thunar/sendto/bytween.desktop"
for menu in Thunar/sendto kio/servicemenus; do
  grep -Fx 'Exec=/usr/bin/bytween --share %F' "$share/$menu/bytween.desktop"
  grep -Fx 'Name=Send with Bytween' "$share/$menu/bytween.desktop"
done
cd "$work"
"$image" --appimage-updateinformation | grep -Fx 'gh-releases-zsync|AppsForMac|Bytween|latest|Bytween-*-Linux-x86_64.AppImage.zsync'
"$image" --appimage-extract >/dev/null
grep -Fx "X-AppImage-Version=$version" squashfs-root/bytween.desktop
grep -Fx 'X-AppImage-Arch=x86_64' squashfs-root/bytween.desktop
grep -Fx 'X-AppImage-Name=Bytween' squashfs-root/bytween.desktop
for field in Homepage UpdateURL; do
  grep -Fx "X-AppImage-$field=https://github.com/AppsForMac/Bytween" squashfs-root/bytween.desktop
done
grep -axF "URL: https://github.com/AppsForMac/Bytween/releases/download/v$version/$name" "$image.zsync"
grep -axF "SHA-1: $(sha1sum "$image" | cut -d' ' -f1)" "$image.zsync"
test -s squashfs-root/usr/lib/libbytween_lanes.so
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
