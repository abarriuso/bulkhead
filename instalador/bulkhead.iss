; Instalador de bulkhead para Windows (Inno Setup).
; Instala para el usuario actual, sin pedir permisos de administrador, en
; %LOCALAPPDATA%\Programs\bulkhead, con accesos directos en Inicio y (si se quiere) en el
; escritorio. Al actualizar se instala encima: .env y la carpeta proyectos\ se conservan.
; Al desinstalar tampoco se borran: los proyectos viven en Docker y no se tocan.
;   iscc /DVersion=9 instalador\bulkhead.iss   ->   dist\bulkhead-setup.exe

#ifndef Version
  #define Version "0-dev"
#endif

[Setup]
AppId={{6F1C7B52-2B0E-4C9A-9E64-5B2F0B7A1D3E}
AppName=bulkhead
AppVersion={#Version}
AppVerName=bulkhead {#Version}
AppPublisher=abarriuso
AppPublisherURL=https://github.com/abarriuso/bulkhead
AppSupportURL=https://github.com/abarriuso/bulkhead/issues
DefaultDirName={localappdata}\Programs\bulkhead
DisableProgramGroupPage=yes
DisableDirPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Windows 10 22H2 o posterior, como Docker Desktop.
MinVersion=10.0.19045
LicenseFile=..\LICENSE
SetupIconFile=bulkhead.ico
UninstallDisplayIcon={app}\bulkhead.ico
UninstallDisplayName=bulkhead
WizardStyle=modern
Compression=lzma2
SolidCompression=yes
OutputDir=..\dist
OutputBaseFilename=bulkhead-setup
CloseApplications=no

[Languages]
Name: "es"; MessagesFile: "compiler:Languages\Spanish.isl"

[Tasks]
Name: "escritorio"; Description: "Crear un acceso directo en el escritorio"; GroupDescription: "Accesos directos:"

[Files]
Source: "..\iniciar.cmd";         DestDir: "{app}"; Flags: ignoreversion
Source: "..\iniciar.ps1";         DestDir: "{app}"; Flags: ignoreversion
Source: "..\docker-compose.yml";  DestDir: "{app}"; Flags: ignoreversion
Source: "..\Dockerfile";          DestDir: "{app}"; Flags: ignoreversion
Source: "..\.env.example";        DestDir: "{app}"; Flags: ignoreversion
Source: "..\LICENSE";             DestDir: "{app}"; Flags: ignoreversion
Source: "..\README.md";           DestDir: "{app}"; Flags: ignoreversion
Source: "..\INSTALL.md";          DestDir: "{app}"; Flags: ignoreversion
Source: "..\MANUAL.md";           DestDir: "{app}"; Flags: ignoreversion
Source: "..\AGENTS-GUIDE.md";     DestDir: "{app}"; Flags: ignoreversion
Source: "..\scripts\*";           DestDir: "{app}\scripts";    Flags: ignoreversion
Source: "..\plantillas\*";        DestDir: "{app}\plantillas"; Flags: ignoreversion
Source: "..\docs\*";              DestDir: "{app}\docs";       Flags: ignoreversion recursesubdirs
Source: "bulkhead.ico";           DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\bulkhead"; Filename: "{app}\iniciar.cmd"; WorkingDir: "{app}"; IconFilename: "{app}\bulkhead.ico"; Comment: "Claude y la IA local en un entorno aislado de tu PC"
Name: "{autodesktop}\bulkhead";  Filename: "{app}\iniciar.cmd"; WorkingDir: "{app}"; IconFilename: "{app}\bulkhead.ico"; Comment: "Claude y la IA local en un entorno aislado de tu PC"; Tasks: escritorio

[Run]
Filename: "{app}\iniciar.cmd"; WorkingDir: "{app}"; Description: "Abrir bulkhead ahora"; Flags: postinstall nowait skipifsilent shellexec
