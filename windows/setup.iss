; Build with package.py. Keep this identity stable across versions.
#ifdef TestId
  #define Identity TestId
  #define Programs "{app}\TestStart"
  #define Desktop "{app}\TestDesktop"
  #define Registry "Software\" + TestId + "\"
#else
  #define Identity "3digitdev.LudicrousPDF"
  #define Programs "{userprograms}"
  #define Desktop "{userdesktop}"
  #define Registry "Software\"
#endif
#define Product "Ludicrous PDF"
#define Exe "LudicrousPDF.exe"
#define Build GetVersionNumbersString(Stage + "\" + Exe)
#if Pos(Version + ".", Build) != 1
  #error Executable file version does not match the release
#endif
#define Project "https://github.com/3digitdev/ludicrous-pdf"

[Setup]
AppId={#Identity}
AppName={#Product}
AppVersion={#Version}
AppVerName={#Product} {#Version} Windows Preview
AppPublisher=Max Bussiere
AppPublisherURL={#Project}
AppUpdatesURL={#Project}/releases
AppSupportURL={#Project}/issues
VersionInfoVersion={#Build}
VersionInfoDescription=Ludicrous PDF Setup
VersionInfoCompany=Max Bussiere
VersionInfoProductName={#Product}
SetupIconFile=LudicrousPDF.ico
UninstallDisplayIcon={app}\{#Exe}
UninstallDisplayName={#Product}
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.22000
#ifdef TestDestination
  #ifndef FilesOnly
    #error A test destination requires FilesOnly
  #endif
DefaultDirName={#TestDestination}
#else
DefaultDirName={localappdata}\Programs\Ludicrous PDF
#endif
DisableDirPage=yes
DisableProgramGroupPage=yes
WizardStyle=modern dynamic
Compression=lzma2
SolidCompression=yes
CloseApplications=no
RestartApplications=no
#ifdef FilesOnly
  #ifndef TestId
    #error FilesOnly requires the disposable test identity
  #endif
CreateUninstallRegKey=no
#else
ChangesAssociations=yes
#endif
OutputBaseFilename=LudicrousPDF-{#Version}-Setup

[Tasks]
Name: desktopicon; Description: "Create a &desktop shortcut"; Flags: unchecked
Name: pdf; Description: "Show Ludicrous PDF in &Open with for PDF files (keep my default)"

[Files]
Source: "{#Stage}\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{#Programs}\Ludicrous PDF"; Filename: "{app}\{#Exe}"; WorkingDir: "{app}"
Name: "{#Desktop}\Ludicrous PDF"; Filename: "{app}\{#Exe}"; WorkingDir: "{app}"; Tasks: desktopicon

#ifndef FilesOnly
[Registry]
; Only register a candidate. Windows owns UserChoice and the default .pdf value.
Root: HKCU; Subkey: "{#Registry}Classes\LudicrousPDF.Document"; ValueType: string; ValueData: "PDF Document"; Flags: uninsdeletekey; Tasks: pdf
Root: HKCU; Subkey: "{#Registry}Classes\LudicrousPDF.Document\DefaultIcon"; ValueType: string; ValueData: """{app}\{#Exe}"",0"; Tasks: pdf
Root: HKCU; Subkey: "{#Registry}Classes\LudicrousPDF.Document\shell\open\command"; ValueType: string; ValueData: """{app}\{#Exe}"" ""%1"""; Tasks: pdf
Root: HKCU; Subkey: "{#Registry}Classes\.pdf\OpenWithProgids"; ValueType: string; ValueData: ""; ValueName: "LudicrousPDF.Document"; Flags: uninsdeletevalue uninsdeletekeyifempty; Tasks: pdf
Root: HKCU; Subkey: "{#Registry}LudicrousPDF\Capabilities"; ValueType: string; ValueName: "ApplicationName"; ValueData: "{#Product}"; Flags: uninsdeletekey; Tasks: pdf
Root: HKCU; Subkey: "{#Registry}LudicrousPDF\Capabilities"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "Read, search and annotate PDF documents side by side."; Tasks: pdf
Root: HKCU; Subkey: "{#Registry}LudicrousPDF\Capabilities\FileAssociations"; ValueType: string; ValueName: ".pdf"; ValueData: "LudicrousPDF.Document"; Tasks: pdf
Root: HKCU; Subkey: "{#Registry}RegisteredApplications"; ValueType: string; ValueName: "Ludicrous PDF"; ValueData: "{#Registry}LudicrousPDF\Capabilities"; Flags: uninsdeletevalue; Tasks: pdf

#endif

[Run]
Filename: "{app}\{#Exe}"; Description: "Launch Ludicrous PDF"; Flags: nowait postinstall skipifsilent

Filename: "{app}\{#Exe}"; WorkingDir: "{app}"; Flags: nowait skipifnotsilent; Check: Updating

[Code]
function Updating: Boolean;
begin
  Result := StrToIntDef(ExpandConstant('{param:LUDICROUSUPDATEPID|0}'), 0) > 0;
end;

function OpenProcess(Access: Cardinal; Inherit: Boolean; ProcessID: Cardinal): THandle;
  external 'OpenProcess@kernel32.dll stdcall';
function WaitForSingleObject(Handle: THandle; Timeout: Cardinal): Cardinal;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function CloseHandle(Handle: THandle): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';

function DirIsEmpty(const Path: String): Boolean;
var
  Entry: TFindRec;
begin
  Result := True;
  if FindFirst(AddBackslash(Path) + '*', Entry) then
  try
    repeat
      if (Entry.Name <> '.') and (Entry.Name <> '..') then begin
        Result := False;
        exit;
      end;
    until not FindNext(Entry);
  finally
    FindClose(Entry);
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Current, Incoming: Int64;
  Folder, Previous: String;
  Parent: THandle;
begin
  Result := '';
  if Updating then begin
    { Request synchronization only. Never terminate another process. }
    Parent := OpenProcess($00100000, False, StrToIntDef(ExpandConstant('{param:LUDICROUSUPDATEPID|0}'), 0));
    if Parent <> 0 then begin
      try
        if WaitForSingleObject(Parent, 30000) <> 0 then begin
          Result := 'Ludicrous PDF is still running. Close it before updating.';
          exit;
        end;
      finally
        CloseHandle(Parent);
      end;
    end;
#ifndef TestId
    if CheckForMutexes('Local\3digitdev.LudicrousPDF.Viewer') then begin
      Result := 'Close all other Ludicrous PDF windows before updating.';
      exit;
    end;
#endif
  end;
  Folder := ExpandConstant('{app}');
  if DirExists(Folder) and not DirIsEmpty(Folder) then begin
#ifdef FilesOnly
    if not FileExists(AddBackslash(Folder) + 'unins000.dat') then begin
#else
    if not RegQueryStringValue(HKCU,
      'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#Identity}_is1',
      'Inno Setup: App Path', Previous) or (CompareText(Previous, Folder) <> 0) then begin
#endif
      Result := 'This folder already contains files from outside this installation. ' +
        'Move them to a safe location before running Setup again.';
      exit;
    end;
    if GetPackedVersion(ExpandConstant('{app}\{#Exe}'), Current) and
       StrToVersion('{#Build}', Incoming) and (ComparePackedVersion(Current, Incoming) > 0) then
      Result := 'A newer version of Ludicrous PDF is already installed.';
  end;
end;
