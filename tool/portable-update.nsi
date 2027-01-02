Unicode true
RequestExecutionLevel user
Name "Bytween Portable ${VERSION}"
OutFile "${OUTPUT}"
Icon "${APP_ICON}"
SetCompressor /SOLID lzma
!include "MUI2.nsh"
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  ; Avoid NSIS /D quoting ambiguities in portable folder names.
  ReadEnvStr $INSTDIR "BYTWEEN_PORTABLE_DIR"
  StrCmp $INSTDIR "" invalid
  IfFileExists "$INSTDIR\portable.flag" 0 invalid
  IfFileExists "$INSTDIR\bytween.exe" 0 invalid
  IfFileExists "$INSTDIR\mdk.dll" invalid
  IfSilent waitForExit
  MessageBox MB_OKCANCEL "Update Bytween Portable in $INSTDIR? Close Bytween first. Your BytweenData folder will stay in place." IDOK waitForExit
  Abort
  invalid:
    IfSilent +2
    MessageBox MB_ICONSTOP "Start this update inside Bytween Portable."
    SetErrorLevel 3
    Abort
  waitForExit:
    FindWindow $0 "FLUTTER_RUNNER_WIN32_WINDOW" "Bytween"
    IntCmp $0 0 ready
    IfSilent cancel
    MessageBox MB_RETRYCANCEL "Close Bytween before updating, then select Retry." IDRETRY waitForExit
  cancel:
    SetErrorLevel 2
    Abort
  ready:
FunctionEnd
Section
  SetOutPath "$INSTDIR"
  File /r "${BUNDLE}\*"
SectionEnd
