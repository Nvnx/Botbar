; BotBar-Setup.exe, built by exe\build-exe.ps1 with Inno Setup 6:
;   ISCC.exe /DAppVersion=1.2.0 installer.iss
; It installs BotBar for the current user only, so it never asks for admin
; rights. BotBar's own updater runs it with /VERYSILENT, and it starts BotBar
; again when it is done. Needs dist\BotBar.exe (the launcher) built first.

#ifndef AppVersion
  #error Pass the version: ISCC.exe /DAppVersion=1.2.3 installer.iss
#endif

[Setup]
; Never change AppId: it is how a new version finds the one it replaces
AppId={{9001FDD2-EF27-4DB2-8A21-E21E4DD76925}
AppName=BotBar
AppVersion={#AppVersion}
AppVerName=BotBar {#AppVersion}
AppPublisher=Nvnx
AppPublisherURL=https://github.com/Nvnx/Botbar
AppSupportURL=https://github.com/Nvnx/Botbar
AppUpdatesURL=https://github.com/Nvnx/Botbar/releases
VersionInfoVersion={#AppVersion}
; The folder BotBar.exe has always unpacked to, so an earlier copy is replaced
DefaultDirName={localappdata}\Programs\BotBar
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
PrivilegesRequired=lowest
OutputDir=dist
OutputBaseFilename=BotBar-Setup
SetupIconFile=exe\BotBar.ico
UninstallDisplayIcon={app}\BotBar.exe
UninstallDisplayName=BotBar
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
; BotBar is closed in PrepareToInstall below; the restart manager would only ask again
CloseApplications=no

[Tasks]
Name: "startup"; Description: "Start BotBar when I sign in"

[Files]
Source: "dist\BotBar.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "BotBar.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "BotBar.vbs"; DestDir: "{app}"; Flags: ignoreversion
Source: "CodexHook.ps1"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{userprograms}\BotBar"; Filename: "{app}\BotBar.exe"; WorkingDir: "{app}"
; The same shortcut BotBar's Start with Windows makes, so the two agree. That
; setting owns it from then on, so an update leaves it however the user set it
Name: "{userstartup}\BotBar"; Filename: "{sys}\wscript.exe"; Parameters: """{app}\BotBar.vbs"""; WorkingDir: "{app}"; IconFilename: "{app}\BotBar.exe"; Tasks: startup; Check: IsFreshInstall

[Run]
Filename: "{app}\BotBar.exe"; Description: "Start BotBar"; Flags: nowait postinstall skipifsilent
; An update from inside BotBar is silent: start the new version straight away
Filename: "{app}\BotBar.exe"; Flags: nowait; Check: WizardSilent

[UninstallRun]
; Takes BotBar's hooks back out of ~/.codex/hooks.json if Track Codex sessions was on
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\BotBar.ps1"" -Uninstall"; Flags: runhidden waituntilterminated; RunOnceId: "RemoveCodexHooks"

[UninstallDelete]
; Made by BotBar's Start with Windows
Type: files; Name: "{userstartup}\BotBar.lnk"
; Settings and the error log live next to the script
Type: files; Name: "{app}\BotBar.settings.json"
Type: files; Name: "{app}\BotBar.settings.json.tmp"
Type: files; Name: "{app}\BotBar.log"

[Code]
var
  FreshInstall: Boolean;

function InitializeSetup(): Boolean;
begin
  // Read before this setup writes its own entry
  FreshInstall := not RegKeyExists(HKCU,
    'Software\Microsoft\Windows\CurrentVersion\Uninstall\{9001FDD2-EF27-4DB2-8A21-E21E4DD76925}_is1');
  Result := True;
end;

function IsFreshInstall(): Boolean;
begin
  Result := FreshInstall;
end;

// BotBar runs as powershell.exe, so it is found by the script in its command line
procedure CloseBotBar();
var
  Code: Integer;
  Script: String;
begin
  Script := ExpandConstant('{app}') + '\BotBar.ps1';
  // Quoted for PowerShell: a user name, and so the folder, can have an apostrophe in it
  StringChangeEx(Script, '''', '''''', True);
  Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -ExecutionPolicy Bypass -Command "$s = ''' + Script + '''; ' +
    'Get-CimInstance Win32_Process -Filter \"Name=''powershell.exe''\" | ' +
    'Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -and $_.CommandLine.IndexOf($s, [StringComparison]::OrdinalIgnoreCase) -ge 0 } | ' +
    'ForEach-Object { Stop-Process -Id $_.ProcessId -Force }"',
    '', SW_HIDE, ewWaitUntilTerminated, Code);
  Sleep(800);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  CloseBotBar();
  Result := '';
end;

function InitializeUninstall(): Boolean;
begin
  CloseBotBar();
  Result := True;
end;
