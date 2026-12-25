; The installer for Windows, made with Inno Setup 7. The build runs:
;
;   ISCC.exe /DVersion=0.7.0 /DSource=<package.ps1's folder> /DVcRedist=<vc_redist.x64.exe> pinchfork.iss
;
; Everything that can go wrong or needs testing is in pinchfork-host.exe. This asks two questions,
; copies the files and runs it.
;
; Without questions: PinchforkSetup.exe /VERYSILENT /SUPPRESSMSGBOXES /DOWNLOADS="D:\Videos" /PORT=8945 /OTHERDEVICES=1

#ifndef Version
  #error Pass /DVersion=
#endif

[Setup]
AppId={{6F0B6B7E-5D0B-4B0D-9B63-2D7C5B1C7A51}
AppName=Pinchfork
AppVersion={#Version}
AppVerName=Pinchfork {#Version}
AppPublisher=o51r15
AppPublisherURL=https://github.com/o51r15/pinchfork
AppSupportURL=https://github.com/o51r15/pinchfork/wiki
AppUpdatesURL=https://github.com/o51r15/pinchfork/releases
DefaultDirName={autopf}\Pinchfork
DisableDirPage=yes
DisableProgramGroupPage=yes
DefaultGroupName=Pinchfork
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Windows 10 1903, the first with the ICU library that knows time zones
MinVersion=10.0.18362
Compression=lzma2/max
SolidCompression=yes
LZMAUseSeparateProcess=yes
WizardStyle=modern
SetupIconFile=pinchfork.ico
WizardSmallImageFile=pinchfork.png
UninstallDisplayIcon={app}\pinchfork.ico
OutputBaseFilename=PinchforkSetup-{#Version}
CloseApplications=no
SetupLogging=yes

[Messages]
WelcomeLabel2=This installs [name/ver] on your computer.%n%nIt runs quietly in the background, also after a restart, and you use it in your browser.
FinishedLabel=Pinchfork is installed and starting. You use it in your browser: there's a shortcut in the Start menu.
FinishedHeadingLabel=Pinchfork is installed
WizardSelectTasks=Two more things
SelectTasksDesc=Both are fine as they are.
SelectTasksLabel2=Take the check mark away if you don't want one of these.
ReadyMemoTasks=Also:

[Tasks]
Name: desktopicon; Description: "Put a Pinchfork shortcut on the desktop"
Name: longpaths; Description: "Let Windows use long file names (recommended: video titles can be long)"

[InstallDelete]
; Files of an older version that this one doesn't have would stay behind otherwise
Type: filesandordirs; Name: "{app}\app"
Type: filesandordirs; Name: "{app}\pgsql"
Type: filesandordirs; Name: "{app}\tools"
Type: filesandordirs; Name: "{app}\plugins"
Type: filesandordirs; Name: "{app}\licenses"

[Files]
; First, because it's needed before the rest is unpacked
Source: "{#Source}\pinchfork-host.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Source}\*"; Excludes: "\pinchfork-host.exe"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "pinchfork.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#VcRedist}"; DestName: "vc_redist.x64.exe"; Flags: dontcopy

[Registry]
Root: HKLM; Subkey: "SYSTEM\CurrentControlSet\Control\FileSystem"; ValueType: dword; ValueName: "LongPathsEnabled"; ValueData: 1; Tasks: longpaths

[Icons]
Name: "{group}\Pinchfork"; Filename: "{code:Address}"; IconFilename: "{app}\pinchfork.ico"
Name: "{group}\Pinchfork's videos"; Filename: "{code:Downloads}"
Name: "{group}\Reset a Pinchfork password"; Filename: "{app}\pinchfork-host.exe"; Parameters: "reset-password"; IconFilename: "{app}\pinchfork.ico"
Name: "{group}\Uninstall Pinchfork"; Filename: "{uninstallexe}"
Name: "{autodesktop}\Pinchfork"; Filename: "{code:Address}"; IconFilename: "{app}\pinchfork.ico"; Tasks: desktopicon

[Run]
Filename: "{code:Address}"; Description: "Open Pinchfork in the browser"; Flags: postinstall shellexec nowait skipifsilent

[UninstallRun]
Filename: "{app}\pinchfork-host.exe"; Parameters: "uninstall"; Flags: runhidden; RunOnceId: "service"

[UninstallDelete]
Type: filesandordirs; Name: "{app}"

[Code]
const
  RemoteDrive = 4;

var
  FolderPage: TInputDirWizardPage;
  AccessPage: TInputOptionWizardPage;
  PortEdit: TNewEdit;

function GetDriveType(Root: String): Cardinal;
  external 'GetDriveTypeW@kernel32.dll stdcall setuponly';

{ What was chosen: on the command line, the last time, or by default }
function Choice(const Name, Default: String): String;
begin
  Result := ExpandConstant('{param:' + Name + '|}');
  if Result = '' then
    Result := GetPreviousData(Name, Default);
end;

function Host(const FileName, Parameters: String; var Output: String): Boolean;
var
  Code: Integer;
  Captured: TExecOutput;
begin
  Result := ExecAndCaptureOutput(FileName, Parameters, '', SW_HIDE, ewWaitUntilTerminated, Code, Captured);
  if Result then begin
    Output := Trim(StringJoin(#13#10, Captured.StdOut) + #13#10 + StringJoin(#13#10, Captured.StdErr));
    Result := Code = 0;
  end else
    Output := SysErrorMessage(Code);
  Log('pinchfork-host ' + Parameters + ': ' + Output);
end;

{ The usual port, or the next one that nothing else uses }
function FreePort(): String;
begin
  Result := '8945';
  try
    ExtractTemporaryFile('pinchfork-host.exe');
    if not Host(ExpandConstant('{tmp}\pinchfork-host.exe'), 'free-port 8945', Result) then
      Result := '8945';
  except
    Log(GetExceptionMessage);
  end;
end;

procedure InitializeWizard();
var
  PortLabel: TNewStaticText;
begin
  FolderPage := CreateInputDirPage(wpWelcome, 'Where should your videos go?',
    'Pinchfork saves everything it downloads in this folder.',
    'Pick a folder with plenty of space. It can be on another drive, or one Plex, Jellyfin or Kodi already uses.',
    False, 'Pinchfork');
  FolderPage.Add('');
  FolderPage.Values[0] := Choice('Downloads', ExpandConstant('{%PUBLIC|{sd}\Users\Public}') + '\Videos\Pinchfork');

  AccessPage := CreateInputOptionPage(FolderPage.ID, 'Who should be able to open Pinchfork?',
    'You open Pinchfork in a browser, and sign in with a password that you make up later.',
    '', True, False);
  AccessPage.Add('Only this computer (recommended)');
  AccessPage.Add('Also phones, tablets, TVs and computers on my home network');
  if Choice('OtherDevices', '0') = '1' then
    AccessPage.SelectedValueIndex := 1
  else
    AccessPage.SelectedValueIndex := 0;

  AccessPage.CheckListBox.Height := ScaleY(70);
  PortLabel := TNewStaticText.Create(AccessPage);
  PortLabel.Parent := AccessPage.Surface;
  PortLabel.Top := AccessPage.CheckListBox.Top + AccessPage.CheckListBox.Height + ScaleY(24);
  PortLabel.Caption := 'Port (leave it like this if that means nothing to you):';
  PortEdit := TNewEdit.Create(AccessPage);
  PortEdit.Parent := AccessPage.Surface;
  PortEdit.Top := PortLabel.Top + PortLabel.Height + ScaleY(6);
  PortEdit.Width := ScaleX(80);
  PortEdit.Text := Choice('Port', '');
  if PortEdit.Text = '' then
    PortEdit.Text := FreePort();
end;

{ Why Pinchfork can't use a folder, or nothing }
function FolderProblem(const Folder: String): String;
var
  Root: String;
begin
  Result := '';
  Root := AddBackslash(ExtractFileDrive(Folder));
  if (Copy(Folder, 1, 2) = '\\') or (GetDriveType(Root) = RemoteDrive) then
    Result := 'That folder is on another computer or a NAS. Pinchfork runs in the background as a Windows user of its own, ' +
      'and that user can''t open network folders.' + #13#10#13#10 + 'Please pick a folder on a drive of this computer.'
  else if (Length(Folder) < 3) or (Folder[2] <> ':') or not DirExists(Root) then
    Result := 'That drive doesn''t exist. Please pick another folder.'
  else if Length(RemoveBackslash(Folder)) <= 2 then
    Result := 'Please pick a folder, not a whole drive. For example: ' + Root + 'Pinchfork'
  else if Pos(Lowercase(ExpandConstant('{win}')), Lowercase(Folder)) = 1 then
    Result := 'That folder belongs to Windows. Please pick another one.';
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  Problem, Output: String;
  Port: Integer;
begin
  Result := True;
  Problem := '';

  if CurPageID = FolderPage.ID then
    Problem := FolderProblem(FolderPage.Values[0])
  else if CurPageID = AccessPage.ID then begin
    Port := StrToIntDef(Trim(PortEdit.Text), 0);
    if (Port < 1) or (Port > 65535) then
      Problem := 'The port has to be a number between 1 and 65535.'
    else if (IntToStr(Port) <> GetPreviousData('Port', '')) then begin
      ExtractTemporaryFile('pinchfork-host.exe');
      if Host(ExpandConstant('{tmp}\pinchfork-host.exe'), 'free-port ' + IntToStr(Port), Output)
        and (Output <> IntToStr(Port)) then
        Problem := 'Another program already uses port ' + IntToStr(Port) + '. Port ' + Output + ' is free.';
    end;
  end;

  if Problem <> '' then begin
    SuppressibleMsgBox(Problem, mbError, MB_OK, IDOK);
    Result := False;
  end;
end;

function Address(Param: String): String;
begin
  Result := 'http://localhost:' + Trim(PortEdit.Text);
end;

function Downloads(Param: String): String;
begin
  Result := RemoveBackslashUnlessRoot(FolderPage.Values[0]);
end;

function OtherDevices(): String;
begin
  if AccessPage.SelectedValueIndex = 1 then Result := '1' else Result := '0';
end;

procedure RegisterPreviousData(PreviousDataKey: Integer);
begin
  SetPreviousData(PreviousDataKey, 'Downloads', Downloads(''));
  SetPreviousData(PreviousDataKey, 'Port', Trim(PortEdit.Text));
  SetPreviousData(PreviousDataKey, 'OtherDevices', OtherDevices());
end;

function UpdateReadyMemo(Space, NewLine, MemoUserInfoInfo, MemoDirInfo, MemoTypeInfo, MemoComponentsInfo,
  MemoGroupInfo, MemoTasksInfo: String): String;
begin
  Result := 'Videos go to:' + NewLine + Space + Downloads('') + NewLine + NewLine +
    'You open Pinchfork at:' + NewLine + Space + Address('');
  if OtherDevices() = '1' then
    Result := Result + NewLine + Space + 'or http://' + GetComputerNameString() + ':' + Trim(PortEdit.Text) + ' on other devices';
  if MemoTasksInfo <> '' then
    Result := Result + NewLine + NewLine + MemoTasksInfo;
end;

{ Its files can't be replaced while it runs }
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Output: String;
begin
  Result := '';
  if WizardSilent() then
    Result := FolderProblem(FolderPage.Values[0]);
  if (Result = '') and FileExists(ExpandConstant('{app}\pinchfork-host.exe')) then
    if not Host(ExpandConstant('{app}\pinchfork-host.exe'), 'stop', Output) then
      Result := 'The Pinchfork that''s already installed doesn''t stop. Restart the computer and try again.' + #13#10#13#10 + Output;
end;

{ Microsoft's runtime. When a newer one is there already, it says so and changes nothing. }
procedure InstallRuntime();
var
  Code: Integer;
begin
  ExtractTemporaryFile('vc_redist.x64.exe');
  if not Exec(ExpandConstant('{tmp}\vc_redist.x64.exe'), '/install /quiet /norestart', '', SW_HIDE, ewWaitUntilTerminated, Code) then
    RaiseException('Microsoft''s Visual C++ runtime doesn''t start: ' + SysErrorMessage(Code));
  Log('vc_redist: ' + IntToStr(Code));
  if (Code <> 0) and (Code <> 1638) and (Code <> 3010) and (Code <> 1641) then
    RaiseException('Microsoft''s Visual C++ runtime couldn''t be installed (error ' + IntToStr(Code) + ').');
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Parameters, Output, Path: String;
begin
  if CurStep <> ssPostInstall then
    exit;

  WizardForm.StatusLabel.Caption := 'Setting up Pinchfork...';
  InstallRuntime();

  Path := ExpandConstant('{app}\pinchfork-host.exe');
  Parameters := 'install --downloads "' + Downloads('') + '" --port ' + Trim(PortEdit.Text);
  if OtherDevices() = '1' then
    Parameters := Parameters + ' --other-devices';
  if not Host(Path, Parameters, Output) or not Host(Path, 'start', Output) then
    RaiseException('Pinchfork is copied to this computer, but couldn''t be set up:' + #13#10#13#10 + Output);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Data: String;
begin
  if CurUninstallStep <> usPostUninstall then
    exit;

  Data := ExpandConstant('{commonappdata}\Pinchfork');
  if DirExists(Data) and (SuppressibleMsgBox(
    'Do you also want to delete your list of channels, your settings and your backups?' + #13#10#13#10 +
    'Choose No if you might install Pinchfork again: it then continues where it was.' + #13#10#13#10 +
    'Your videos stay in any case.', mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES) then
    DelTree(Data, True, True, True);
end;
