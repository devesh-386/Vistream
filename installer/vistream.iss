; Inno Setup script for ViStream — builds a traditional signed setup.exe that
; installs to Program Files (requires admin/UAC), adds Start Menu + desktop
; shortcuts, and registers a proper uninstaller in Add/Remove Programs.
;
; Build with:  installer\build_installer.ps1  (signs the app, compiles this,
; then signs the resulting setup.exe).

#define AppName "ViStream"
#define AppVersion "1.0.0"
#define AppPublisher "ViStream"
#define AppExeName "vistream.exe"
#define ReleaseDir "..\build\windows\x64\runner\Release"

[Setup]
AppId={{FA81AD68-FC89-439D-96E7-3E871C63E342}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppPublisher}
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
UninstallDisplayIcon={app}\{#AppExeName}
UninstallDisplayName={#AppName}
; Force the classic UAC "allow this app to make changes?" prompt so we can
; install into Program Files for all users.
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=output
OutputBaseFilename=ViStream-Setup-{#AppVersion}
SetupIconFile=..\windows\runner\resources\app_icon.ico
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
DisableProgramGroupPage=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: checkedonce

[Files]
; Bundle the entire Release output, but skip the stray MSIX artifact that
; sometimes sits alongside the exe (it's a different packaging format, not
; something the traditional installer should ship).
Source: "{#ReleaseDir}\*"; DestDir: "{app}"; Excludes: "*.msix"; Flags: recursesubdirs createallsubdirs ignoreversion
; Visual C++ runtime, deployed app-local so ViStream launches on a clean PC
; that has never had the VC++ redistributable installed. Staged by
; build_installer.ps1 from the VS redist folder.
Source: "vcredist\*.dll"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{group}\{cm:UninstallProgram,{#AppName}}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
