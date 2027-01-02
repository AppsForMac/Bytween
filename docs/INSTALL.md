# Install Bytween

Start at [Releases](https://github.com/AppsForMac/Bytween/releases/latest). Download the package for each device and its checksum list. Use `SHA256SUMS-ARM64.txt` for the Linux and Windows ARM64 builds of 1.2.1. Use `SHA256SUMS.txt` for all downloads, including Android and macOS. Source archives are for building the app. Use the same release on both devices.

## Updating to 1.2.1

Keep the existing installation and its data. Back up important files first. Use the same package type as before. If Android reports a signature conflict, stop and check the download. Uninstalling can remove your inbox and device identity.

Regular file transfers still work with 1.0.2. On Windows and Mac, the desktop notch starts off after the update. You can opt in under **Settings → Desktop notch (Experimental)**.

Install this version manually if you have 1.2.0 or earlier. For Windows Portable, close Bytween, extract the ZIP to a new folder and move the existing **BytweenData** folder there before starting. Keep a backup. Never run two copies of the same profile. The PortableUpdate executable is only for the in-app updater.

## App lock

On first launch, start without a lock or create a passphrase of at least 12 characters. Change that choice in **Settings → App lock**. Existing locked portable profiles keep their passphrase and device identity. Unlock the app, then confirm the current passphrase when turning the lock off. There is no passphrase recovery.

App lock controls startup. Installed editions keep device credentials in OS storage. On Windows Portable the lock also encrypts the device key. Without it anyone who can read the folder can copy that key. Protect your folder, history, backups and received files separately.

## Future updates

Choose **Settings → Check for updates**. You can enable a startup check. The app contacts bytween.app for a signed list and selects a newer version for the current platform. After you select Download it gets the package from GitHub and verifies its size and SHA-256. Finish transfers and exports before choosing Install.

| Build | Finish the update |
| --- | --- |
| Android and TV | Allow installation from Bytween if Android asks. Return to the app, select Install again and confirm the system prompt. Revoke that permission afterward if desired. The universal APK supports all three architectures. |
| Windows installed | Confirm Setup and administrator access. Close Bytween when asked. |
| Windows Portable | Confirm the folder and close the app. The helper updates files in place and keeps BytweenData. |
| Mac | Open the disk image, quit Bytween and drag the app into Applications to replace the old copy. Check the signing notes below. |
| Debian | Open the verified package with the system package installer. |
| Linux AppImage or extracted Bytween folder | Standard writable layouts retain a backup beside the app. Restart after installation. For custom or read-only layouts use the verified download manually. |

The iOS simulator and F-Droid variant do not self-update. Opening About requests dated GitHub counts from bytween.app. Transfers themselves work offline.

## Receiving files

Installed Windows, macOS and Linux builds use **Downloads → Bytween** for new transfers unless you selected a folder. When the system Downloads folder is missing or the Bytween path is occupied by a file or link, the private inbox stays in use. Portable Windows keeps its folder-local default. Check **Settings → Receiving files** for the active location.

In Settings → Receiving files, select **Choose folder** on Windows, Linux or Android. Existing files stay where they are. A paused desktop transfer resumes in its original folder, so reconnect that drive before resuming. A custom folder outside the portable Windows app stays on its original drive.

On new Android 10+ profiles, completed transfers export automatically to Downloads/Bytween. Existing profiles keep their folder or private inbox. On Android, choose a writable subfolder and grant access, or select **Use Downloads** on Android 10 or later. TVs without a system folder picker can use the Downloads option. The app keeps its private inbox original and copies future completed batches, which requires space for both. Check Transfers for the copy result. If access is lost, export the original manually and choose the folder again. **Inbox only** stops new copies.

Under **Auto-accept**, compare the saved device code with the other screen and switch on only your own trusted devices. This allows encrypted incoming files without prompting, and could fill storage. Switch it off or remove the saved device to revoke access. No existing device is opted in on upgrade.

## Package options

- Android and TV users can choose arm64-v8a for a 64-bit ARM OS, armeabi-v7a for a 32-bit ARM OS or x86_64 for Intel/AMD Android. Choose Android-and-TV if unsure. Install one APK. Android extracts compressed libraries during installation, so allow more free space than the download size.
- Windows x64 and ARM64 users can extract the portable ZIP to a writable private folder. Read [PORTABLE.txt](../tool/PORTABLE.txt) before moving or updating. App lock is optional.
- Linux x86-64 and ARM64 users can make the AppImage executable and run it on a compatible GTK desktop with libsecret and an unlocked keyring. Compatible updaters use the matching .zsync from the latest stable release. Keep backups and verify downloads.

## Check your download

Run the appropriate command in the download directory and compare the full result with the line for your file. Change the filename if you chose another package.

```sh
# macOS
shasum -a 256 Bytween-1.2.1-macOS.dmg
# Linux
sha256sum Bytween-1.2.1-Linux-amd64.deb
```

```powershell
Get-FileHash .\Bytween-1.2.1-Windows-x64-Setup.exe -Algorithm SHA256
```

A matching hash detects a changed download. It cannot authenticate the publisher if someone has replaced both files. This community release lacks Apple notarization and a Windows publisher signature. Follow your organization's software policy. Stop if the checksum differs or a security product reports a threat.

## Android phone or tablet

1. Download **Android-and-TV.apk** on a device running Android 7 or newer. The single package contains ARMv7, ARM64 and x86-64 builds.
2. Open the APK in your file manager. If your device permits installation from this source, approve it for this installation only. Select **Install**. Remove that permission after installation.
3. Open Bytween. Grant local network access where prompted. Camera access is only needed to scan a QR. Notifications help track active transfers.
4. Check the automatic copy in Transfers. For a manual copy, select a completed batch in **Transfers → Export files** and choose a folder in the system picker. Keep a separate copy before uninstalling or clearing app data.

## Android TV, Google TV and compatible Fire TV devices

1. Use the same signed APK. Copy it to a USB drive or download it using a trusted file manager on the TV. Check that the TV supports Android APKs and Android 7 or later. This release does not run on webOS, Tizen, tvOS or non-Android Fire TV systems.
2. Open the APK using the TV file manager, allow the installer temporarily if permitted, install and launch **Bytween** from Apps. Disable the installer permission afterward.
3. Navigate with the directional pad, OK and Back. Enable **Receive** in Settings. Send from the other device, check the sender and file list on the TV and choose **Accept**.
4. **Transfers** opens automatically. Check the copy result. For a manual copy use **Export files**. Android 10+ exports files under `Download/Bytween/<batch>`. Older TVs use app-specific Downloads storage which may disappear on uninstall. The TV export copies files and their parent paths. Standalone empty directories remain in the original inbox.
5. If the TV lacks a file picker, use **From inbox** to forward a received batch. Otherwise choose local files as on a phone. A video transfers as a file. Use your own player after export.

For an installation error, check free storage, OS version, APK support and package signature. An existing development build may use another key. Export your files before removing it.

## macOS

Open the **macOS.dmg** on macOS 12 or later, drag **Bytween** to Applications and open it from there. If Gatekeeper cannot verify the developer, review the source and hash first. On a Mac where local policy permits, use the app-specific **Open Anyway** entry in System Settings → Privacy & Security. Leave system-wide protection enabled. Allow Local Network when prompted. Use **Transfers → Show files** to find a received batch.

## Windows

Use one installed edition at a time. Free and Enterprise share the Windows installation folder and shortcuts. Updated installers stop if they detect another edition. Older setup files can overwrite an existing installation. To switch, first export any files you need and back up your data, then uninstall the current edition from Installed apps. A change of edition does not migrate Enterprise settings.

Close running copies. Open **Windows-x64-Setup.exe** on Windows 10 or 11 x64. On Windows 11 with an ARM processor, use **Windows-arm64-Setup.exe**. Setup requires an administrator to install into Program Files and configure inbound firewall rules on private/domain networks. The optional public-network component is off by default. Leave it off on shared Wi-Fi. When publisher verification is required, ask your administrator to build and sign the [source](BUILD.md). Start Bytween from the Start menu. Right-click a file in Explorer and use **Send to → Send with Bytween** to prepare a draft. **Show files** opens a completed batch.

## Linux

Use an x86-64 or ARM64 graphical desktop with a running Secret Service keyring. The package is built on Ubuntu 24.04. Check `uname -m`. For `aarch64`, choose the aarch64 AppImage or archive, or replace `amd64` with `arm64` in the command below. For `x86_64` on a compatible Debian-based desktop, run

```sh
sudo apt install ./Bytween-1.2.1-Linux-amd64.deb
bytween
```

The 1.2 Debian package adds **Send with Bytween** to the Dolphin context menu and **Send To → Send with Bytween** in Thunar. Select local files or folders to prepare a draft in the current desktop session. Review the list and choose the recipient before sending. Other file managers can use a custom action that passes each absolute local path separately to `/usr/bin/bytween --share`. The AppImage and portable archive do not install menu entries.

For the portable build, keep the extracted directory together. Start it as your regular desktop user.

```sh
tar -xzf Bytween-1.2.1-Linux-x86_64.tar.gz
./Bytween/Bytween
```

The archive needs GTK 3, libsecret, EGL/GLES and a compatible C++ runtime. Unlock your keyring before launch. Avahi helps nearby discovery. On older distributions, [build locally](BUILD.md). Select **Show files** to open the saved folder.

## iPhone and iPad

The release ZIP runs in Xcode's **iOS Simulator** on a compatible Mac. It cannot be installed on an iPhone or iPad. Unzip it, boot a compatible simulator in Xcode and drag `Runner.app` onto it. To run on a physical iOS 15+ device, follow [signing and build steps](BUILD.md#ios). There is no App Store or TestFlight distribution in this release.

Allow Local Network, keep Bytween in the foreground and open completed files in **Files → On My iPhone/iPad → Bytween → Received**. A Share Sheet selection creates a draft. Open Bytween to review and send it.

## Pair and verify

Start with a small folder containing two files in different subdirectories. Open both apps on the same trusted network. Enable receiving. Pick the destination, compare the pairing code directly or use a fresh QR, then send and explicitly accept. Confirm the names, folder structure and file contents before removing any originals.

- **No device appears**. Check local network permissions and guest network isolation. Try Add device with the address and port displayed on the receiver. A VPN or a separate VLAN may prevent direct connections.
- **Connection refused**. Check Receive is on and the receiver is awake. The usual listener is TCP 47437. UDP 5353 and 47438 support discovery. If the port is occupied, check the actual address shown. Never forward these ports from the internet.
- **Request expired**. Start a new offer with both screens awake. On a phone sending to a computer, use My QR → Show receive QR on the computer and scan it from the phone.
- **Interrupted**. Leave the source in place, check destination space, reconnect and resume. A picker permission or QR may need renewing. A changed device code requires a fresh identity check.
- **Changing installations**. First export all wanted files and verify those copies. A different app ID or signing key can create a separate installation with its own inbox and identity. Pair again. The app does not import other installations' private keys or erase their files.

[Back to the project](../README.md) · [Report a security concern](../SECURITY.md)
