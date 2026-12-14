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
Name "Datadash Open ${VERSION}"
OutFile "${OUTPUT}"
InstallDir "$PROGRAMFILES64\Datadash Open"
InstallDirRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\DatadashOpen" "InstallLocation"
SetCompressor /SOLID lzma
VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "Datadash Open"
VIAddVersionKey "CompanyName" "GoodReco"
VIAddVersionKey "FileDescription" "Datadash Open Setup"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" "Copyright 2026 GoodReco"

!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\DatadashOpen"
!define RULE_TCP "Datadash Open (TCP-In)"
!define RULE_UDP "Datadash Open (UDP-In)"
!define RULE_INFO "Lets devices on private and work networks send files to Datadash Open."

!include "MUI2.nsh"
!define MUI_ICON "${APP_ICON}"
; Setup runs elevated. Starting the app from it directly would run Datadash Open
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

; Removes every inbound rule for one copy of datadash_open.exe, including the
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
    MessageBox MB_OK|MB_ICONSTOP "Datadash Open Setup needs administrator permission to install for all users and allow Datadash Open through Windows Firewall."
    Abort
  admin_ok:
!macroend

; Waits until Datadash Open is closed so its files can be replaced or removed.
!macro RequireAppClosed ACTION
  check_window:
    FindWindow $0 "FLUTTER_RUNNER_WIN32_WINDOW" "Datadash Open"
    IntCmp $0 0 done
    IfSilent cancel
    MessageBox MB_RETRYCANCEL|MB_ICONINFORMATION "Close Datadash Open before ${ACTION}. After closing the app, select Retry." IDRETRY check_window
  cancel:
    SetErrorLevel 2
    Abort
  done:
!macroend

Function .onInit
  !insertmacro RequireAdmin
  ; CI builds with the x86 stub. Keep HKLM keys in the 64-bit view, where
  ; a 64-bit app's uninstall entry belongs, whichever stub built setup.
  SetRegView 64
  !insertmacro RequireAppClosed "updating"
FunctionEnd

Function un.onInit
  !insertmacro RequireAdmin
  SetRegView 64
  !insertmacro RequireAppClosed "uninstalling"
FunctionEnd

Function LaunchAsUser
  Exec '"$WINDIR\explorer.exe" "$INSTDIR\datadash_open.exe"'
FunctionEnd

Section "Datadash Open"
  SectionIn RO
  SetOutPath "$INSTDIR"
  SetOverwrite on
  File /r "${BUNDLE}\*.*"
  WriteUninstaller "$INSTDIR\Uninstall.exe"

  SetShellVarContext current
  ; Send To is per user; Windows has no shared Send To folder.
  CreateShortcut "$SENDTO\Send with Datadash Open.lnk" "$INSTDIR\datadash_open.exe" "--share"
  SetShellVarContext all
  CreateShortcut "$SMPROGRAMS\Datadash Open.lnk" "$INSTDIR\datadash_open.exe"

  ; Inbound rules for this copy only, on Private and Domain networks. Public
  ; networks stay closed; Settings -> Network check explains how to change it.
  DetailPrint "Allowing Datadash Open through Windows Firewall"
  !insertmacro DeleteFirewallRules "$INSTDIR\datadash_open.exe"
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall add rule name="${RULE_TCP}" dir=in action=allow program="$INSTDIR\datadash_open.exe" enable=yes profile=private,domain protocol=TCP edge=no description="${RULE_INFO}"'
  Pop $0
  StrCmp $0 "0" +2
    DetailPrint "Windows Firewall did not accept the TCP rule ($0). Open Datadash Open -> Settings -> Network check."
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall add rule name="${RULE_UDP}" dir=in action=allow program="$INSTDIR\datadash_open.exe" enable=yes profile=private,domain protocol=UDP localport=5353,47438 edge=no description="${RULE_INFO}"'
  Pop $0
  StrCmp $0 "0" +2
    DetailPrint "Windows Firewall did not accept the UDP rule ($0). Open Datadash Open -> Settings -> Network check."

  WriteRegStr HKLM "${UNINSTALL_KEY}" "DisplayName" "Datadash Open"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "Publisher" "GoodReco"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\datadash_open.exe"
  WriteRegStr HKLM "${UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegDWORD HKLM "${UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKLM "${UNINSTALL_KEY}" "NoRepair" 1
SectionEnd

; Only the pinned app listener and discovery. Do not
; change the profile for the rest of the machine on a shared network.
Section /o "Allow nearby app transfers on Public Wi-Fi (local subnet only)"
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall add rule name="Datadash Open Public LAN (TCP-In)" dir=in action=allow program="$INSTDIR\datadash_open.exe" enable=yes profile=public remoteip=localsubnet protocol=TCP localport=47437 edge=no'
  Pop $0
  StrCmp $0 "0" +2
    DetailPrint "Public LAN transfers unavailable ($0)."
  nsExec::ExecToLog '"$SYSDIR\netsh.exe" advfirewall firewall add rule name="Datadash Open Public LAN (UDP-In)" dir=in action=allow program="$INSTDIR\datadash_open.exe" enable=yes profile=public remoteip=localsubnet protocol=UDP localport=5353,47438 edge=no'
  Pop $0
  StrCmp $0 "0" +2
    DetailPrint "Public LAN discovery unavailable ($0)."
SectionEnd

Section "Uninstall"
  !insertmacro DeleteFirewallRules "$INSTDIR\datadash_open.exe"
  SetShellVarContext all
  Delete "$SMPROGRAMS\Datadash Open.lnk"
  SetShellVarContext current
  Delete "$SMPROGRAMS\Datadash Open.lnk"
  Delete "$SENDTO\Send with Datadash Open.lnk"
  Delete "$INSTDIR\datadash_open.exe"
  Delete "$INSTDIR\*.dll"
  RMDir /r "$INSTDIR\data\flutter_assets"
  Delete "$INSTDIR\data\app.so"
  Delete "$INSTDIR\data\icudtl.dat"
  RMDir "$INSTDIR\data"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  DeleteRegKey HKLM "${UNINSTALL_KEY}"
SectionEnd
