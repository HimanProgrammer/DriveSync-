; DriveSync for Windows — installer (Inno Setup 6).
; Built by tool\release.ps1:
;   ISCC /DAppVersion=1.4.0 /DSourceDir=<Release folder> /DRedist=<vc_redist.x64.exe> drivesync.iss
;
; Installs for the current user only (no admin needed) into
; %LOCALAPPDATA%\Programs\DriveSync, so the in-app updater can replace it
; silently later. Installs the Microsoft Visual C++ runtime first if the PC
; doesn't have it — without it DriveSync can't start (blank/white window).

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\build\windows\x64\runner\Release"
#endif
#ifndef Redist
  #define Redist "..\..\build\installer-deps\vc_redist.x64.exe"
#endif

[Setup]
AppId={{6F1C2B7E-5D3A-4E8B-9C1D-D51E5A9C0011}
AppName=DriveSync
AppVersion={#AppVersion}
AppVerName=DriveSync {#AppVersion}
AppPublisher=Creative Mind IT Solutions
DefaultDirName={localappdata}\Programs\DriveSync
DefaultGroupName=DriveSync
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputBaseFilename=DriveSync-{#AppVersion}-Setup
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\DriveSync.exe
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no
MinVersion=10.0

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Shortcuts:"
Name: "startup"; Description: "Start DriveSync when I sign in to Windows"; GroupDescription: "Shortcuts:"; Flags: unchecked

[InstallDelete]
; Old builds shipped the exe as drivesync.exe, and stale engine data.
Type: files; Name: "{app}\drivesync.exe"
Type: filesandordirs; Name: "{app}\data"

[Files]
; The whole app folder: exe, flutter_windows.dll, plugins and data\ (all subfolders).
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Redist}"; DestDir: "{tmp}"; Flags: deleteafterinstall; Check: NeedsVCRedist

[Icons]
Name: "{autoprograms}\DriveSync"; Filename: "{app}\DriveSync.exe"
Name: "{autodesktop}\DriveSync"; Filename: "{app}\DriveSync.exe"; Tasks: desktopicon
Name: "{userstartup}\DriveSync"; Filename: "{app}\DriveSync.exe"; Tasks: startup

[Run]
Filename: "{tmp}\vc_redist.x64.exe"; Parameters: "/install /quiet /norestart"; StatusMsg: "Installing Microsoft Visual C++ runtime..."; Flags: waituntilterminated; Check: NeedsVCRedist
Filename: "{app}\DriveSync.exe"; Description: "Open DriveSync"; Flags: nowait postinstall skipifsilent
; After a silent in-app update, start the new version straight away.
Filename: "{app}\DriveSync.exe"; Flags: nowait; Check: WizardSilent

[Code]
function NeedsVCRedist: Boolean;
var
  Installed: Cardinal;
begin
  Result := not (RegQueryDWordValue(HKLM64,
    'SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64', 'Installed', Installed)
    and (Installed = 1));
end;
