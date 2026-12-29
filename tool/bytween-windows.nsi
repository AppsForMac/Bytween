!ifdef X86_STUB
Target x86-unicode
!else
Target amd64-unicode
!endif
Unicode true
; Per-machine install. Elevation lets setup add the Windows Firewall rules
; itself and lets the uninstaller remove them. Program Files is
; admin-protected, so the path in the rules stays valid and cannot be swapped.
; See docs/INSTALL.md.
RequestExecutionLevel admin
Name "Bytween Free ${VERSION}"
OutFile "${OUTPUT}"
InstallDir "$PROGRAMFILES64\Bytween"
InstallDirRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\Bytween" "InstallLocation"
SetCompressor /SOLID lzma
VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "Bytween"
VIAddVersionKey "CompanyName" "GoodReco"
VIAddVersionKey "FileDescription" "Bytween Setup"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" "Copyright 2026 GoodReco"

!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Bytween"
!define RULE_TCP "Bytween (TCP-In)"
!define RULE_UDP "Bytween (UDP-In)"
!define RULE_INFO "Lets devices on private and work networks send files to Bytween."

!include "MUI2.nsh"
!define MUI_ICON "${APP_ICON}"
; Setup runs elevated. Starting the app from it directly would run Bytween
; as administrator, where Windows blocks drag and drop and Send To from
; Explorer. LaunchAsUser starts it with the signed-in user's normal rights.
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_FUNCTION LaunchAsUser
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

; Removes every inbound rule for one copy of bytween.exe, including the
; Block rules Windows creates when someone cancels the Windows Security prompt.
!macro DeleteFirewallRules EXE
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall delete rule name=all dir=in program="${EXE}"'
  Pop $1
!macroend

!macro RequireAdmin
  UserInfo::GetAccountType
  Pop $0
  StrCmp $0 "Admin" admin_ok
    IfSilent +2
    MessageBox MB_OK|MB_ICONSTOP "Bytween Setup needs administrator permission to install for all users and allow Bytween through Windows Firewall."
    Abort
  admin_ok:
!macroend

; Waits until Bytween is closed so its files can be replaced or removed.
!macro RequireAppClosed ACTION
  check_window:
    FindWindow $0 "FLUTTER_RUNNER_WIN32_WINDOW" "Bytween"
    IntCmp $0 0 done
    IfSilent cancel
    MessageBox MB_RETRYCANCEL|MB_ICONINFORMATION "Close Bytween before ${ACTION}. After closing the app, select Retry." IDRETRY check_window
  cancel:
    SetErrorLevel 2
    Abort
  done:
!macroend

; Free and Enterprise share the machine-wide registration and shortcuts.
; Keep setup and removal mutually exclusive, even in unattended installs.
!macro LockSetup
  System::Call 'kernel32::CreateMutexW(p 0, i 0, w "Global\GoodReco.Bytween.Setup") p .r0 ?e'
  Pop $1
  StrCmp $0 0 busy
  StrCmp $1 183 busy ready
  busy:
    IfSilent +2
    MessageBox MB_OK|MB_ICONSTOP "Another Bytween setup may be active. Close it before trying again."
    SetErrorLevel 4
    Abort
  ready:
!macroend

!define EDITION "Free"
!macro CheckEdition
  ReadRegStr $0 HKLM "${UNINSTALL_KEY}" "Edition"
  StrCmp $0 "" legacy
  StrCmp $0 "${EDITION}" compatible conflict
  legacy:
    ; Older installers did not record the edition. Check the registered
    ; location too, since silent installs can override the destination.
    ReadRegStr $1 HKLM "${UNINSTALL_KEY}" "InstallLocation"
    StrCmp $1 "" destination
    !insertmacro CheckLegacy "$1" destination
  destination:
    !insertmacro CheckLegacy "$INSTDIR" compatible
  conflict:
    IfSilent +2
    MessageBox MB_OK|MB_ICONSTOP "Setup found a different Bytween edition. Keep your existing installation or back up your files and uninstall that edition before switching to Bytween ${EDITION}."
    SetErrorLevel 3
    Abort
  compatible:
!macroend

!macro CheckLegacy DIR NEXT
  IfFileExists "${DIR}\mdk.dll" conflict
  IfFileExists "${DIR}\data\flutter_assets\assets\web\guest\index.html" conflict ${NEXT}
!macroend

Function .onInit
!ifdef ARM_PAYLOAD
  ; The installer itself uses the 32-bit stub. Check the native machine.
  System::Call 'kernel32::IsWow64Process2(p -1, *i .r0, *i .r1) i.r2'
  IntCmp $2 0 wrong_arch
  IntOp $1 $1 & 0xffff
  IntCmp $1 0xAA64 arm_ok
  wrong_arch:
    IfSilent +2
    MessageBox MB_ICONSTOP "This installer requires Windows on ARM64."
    SetErrorLevel 5
    Abort
  arm_ok:
!endif
  !insertmacro RequireAdmin
  ; CI builds with the x86 stub. Keep HKLM keys in the 64-bit view, where
  ; a 64-bit app's uninstall entry belongs, whichever stub built setup.
  SetRegView 64
  !insertmacro LockSetup
  !insertmacro CheckEdition
  !insertmacro RequireAppClosed "updating"
FunctionEnd

Function un.onInit
  !insertmacro RequireAdmin
  SetRegView 64
  !insertmacro LockSetup
  !insertmacro CheckEdition
  !insertmacro RequireAppClosed "uninstalling"
FunctionEnd

Function LaunchAsUser
  Exec '"$WINDIR\explorer.exe" "$INSTDIR\bytween.exe"'
FunctionEnd

Section "Bytween"
  SectionIn RO
  SetOutPath "$INSTDIR"
  SetOverwrite on
  File /r "${BUNDLE}\*.*"
  WriteUninstaller "$INSTDIR\Uninstall.exe"

  SetShellVarContext current
  ; Send To is per user; Windows has no shared Send To folder.
  CreateShortcut "$SENDTO\Send with Bytween.lnk" "$INSTDIR\bytween.exe" "--share"
  SetShellVarContext all
  CreateShortcut "$SMPROGRAMS\Bytween.lnk" "$INSTDIR\bytween.exe"

  ; Inbound rules for this copy only, on Private and Domain networks. Public
  ; networks stay closed; Settings -> Network check explains how to change it.
  DetailPrint "Allowing Bytween through Windows Firewall"
  !insertmacro DeleteFirewallRules "$INSTDIR\bytween.exe"
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall add rule name="${RULE_TCP}" dir=in action=allow program="$INSTDIR\bytween.exe" enable=yes profile=private,domain protocol=TCP edge=no description="${RULE_INFO}"'
  Pop $0
  StrCmp $0 "0" +2
    DetailPrint "Windows Firewall did not accept the TCP rule ($0). Open Bytween -> Settings -> Network check."
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall add rule name="${RULE_UDP}" dir=in action=allow program="$INSTDIR\bytween.exe" enable=yes profile=private,domain protocol=UDP localport=5353,47438 edge=no description="${RULE_INFO}"'
  Pop $0
  StrCmp $0 "0" +2
    DetailPrint "Windows Firewall did not accept the UDP rule ($0). Open Bytween -> Settings -> Network check."

  WriteRegStr HKLM "${UNINSTALL_KEY}" "Edition" "${EDITION}"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "DisplayName" "Bytween ${EDITION}"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "Publisher" "GoodReco"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\bytween.exe"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegDWORD HKLM "${UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKLM "${UNINSTALL_KEY}" "NoRepair" 1
SectionEnd

; Only the pinned app listener and discovery. Do not
; change the profile for the rest of the machine on a shared network.
Section /o "Allow nearby app transfers on Public Wi-Fi (local subnet only)"
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall add rule name="Bytween Public LAN (TCP-In)" dir=in action=allow program="$INSTDIR\bytween.exe" enable=yes profile=public remoteip=localsubnet protocol=TCP localport=47437 edge=no'
  Pop $0
  StrCmp $0 "0" +2
    DetailPrint "Public LAN transfers unavailable ($0)."
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall add rule name="Bytween Public LAN (UDP-In)" dir=in action=allow program="$INSTDIR\bytween.exe" enable=yes profile=public remoteip=localsubnet protocol=UDP localport=5353,47438 edge=no'
  Pop $0
  StrCmp $0 "0" +2
    DetailPrint "Public LAN discovery unavailable ($0)."
SectionEnd

Section "Uninstall"
  !insertmacro DeleteFirewallRules "$INSTDIR\bytween.exe"
  SetShellVarContext all
  Delete "$SMPROGRAMS\Bytween.lnk"
  SetShellVarContext current
  Delete "$SMPROGRAMS\Bytween.lnk"
  Delete "$SENDTO\Send with Bytween.lnk"
  Delete "$INSTDIR\bytween_lanes.dll"
  Delete "$INSTDIR\bytween.exe"
  ; Leave files from other software alone.
  Delete "$INSTDIR\dartjni.dll"
  Delete "$INSTDIR\desktop_drop_plugin.dll"
  Delete "$INSTDIR\file_selector_windows_plugin.dll"
  Delete "$INSTDIR\flutter_local_notifications_windows.dll"
  Delete "$INSTDIR\flutter_secure_storage_windows_plugin.dll"
  Delete "$INSTDIR\flutter_windows.dll"
  Delete "$INSTDIR\msvcp140.dll"
  Delete "$INSTDIR\nsd_windows_plugin.dll"
  Delete "$INSTDIR\vcruntime140.dll"
  Delete "$INSTDIR\vcruntime140_1.dll"
  RMDir /r "$INSTDIR\data\flutter_assets"
  Delete "$INSTDIR\data\app.so"
  Delete "$INSTDIR\data\icudtl.dat"
  RMDir "$INSTDIR\data"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  DeleteRegKey HKLM "${UNINSTALL_KEY}"
SectionEnd
