Unit AssistantCodexProfile;

{ Derived Codex runtime profile. CODEX_HOME is not a settings store.
  config.toml is rewritten from a fixed policy on every launch.
  Model, effort, approval and runtime credentials are not written here. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils;
Procedure CodexProfileEnvironment(Const ProfileDir: String; Values: TStrings);
Function PrepareCodexProfile(Const ProfileDir: String; Out ErrorText: String): Boolean;
/// True when ProfileDir is `<config>/codex/<connection-id>` and not a symbolic link.
Function CodexProfilePathIsDerived(Const ProfileDir: String): Boolean;
/// Delete that directory only. Does not create it, and refuses every other path.
Function DeleteCodexProfileDirectory(Const ProfileDir: String; Out ErrorText: String): Boolean;
Function FindCodexExecutable: String;
Function ResolveCodexExecutable(Const SavedPath: String): String;
Function CompareCodexExtensionVersions(Const Left, Right: String): Integer;

Implementation

Uses
  FileUtil, LazFileUtils, DirectoryListing, SafeFileAccess
  {$IFDEF WINDOWS}, AssistantCodexQualification{$ENDIF};

Procedure CodexProfileEnvironment(Const ProfileDir: String; Values: TStrings);
Var
  I: Integer;
Begin
  Values.Clear;
  For I := 1 To GetEnvironmentVariableCount Do Values.Add(GetEnvironmentString(I));
  Values.Values['CODEX_HOME'] := ExpandFileName(ProfileDir);
  Values.Values['OPENAI_API_KEY'] := '';
  Values.Values['CODEX_API_KEY'] := '';
  Values.Values['OPENAI_BASE_URL'] := '';
End;

Function PrepareCodexProfile(Const ProfileDir: String; Out ErrorText: String): Boolean;
Var
  Config: TStringList;
  Path: String;
Begin
  Result := False;
  ErrorText := '';
  Try
    If Not ForceDirectories(ProfileDir) Then Raise Exception.Create('Cannot create runtime profile');
    If Not ProtectOwnerOnlyDirectory(ProfileDir) Then Raise Exception.Create('Cannot protect runtime profile');
    Path := IncludeTrailingPathDelimiter(ProfileDir) + 'config.toml';
    { Dedicated profile, never the user's CLI home. Rewrite the fixed policy on
      every launch. Leave runtime auth files untouched; do not record model,
      effort, approval or credentials in this file. }
    Config := TStringList.Create;
    Try
      Config.Add('forced_login_method = "chatgpt"');
      Config.Add('model_provider = "openai"');
      Config.Add('approval_policy = "on-request"');
      Config.Add('sandbox_mode = "read-only"');
      Config.Add('web_search = "disabled"');
      Config.Add('[features]');
      Config.Add('apps = false');
      Config.Add('shell_tool = false');
      Config.Add('unified_exec = false');
      Config.Add('skill_mcp_dependency_install = false');
      Config.SaveToFile(Path);
      ProtectOwnerOnlyFile(Path);
    Finally
      Config.Free;
    End;
    Result := True;
  Except On E: Exception Do ErrorText := E.Message;
  End;
End;

{ Same identifier rules as AssistantConnections.SafeId. }
Function ConnectionIdIsSafe(Const Value: String): Boolean;
Var
  C: Char;
Begin
  Result := (Value <> '') And (Length(Value) <= 80);
  If Not Result Then Exit;
  For C In Value Do
    If Not (C In ['a'..'z', 'A'..'Z', '0'..'9', '-', '_']) Then Exit(False);
End;

Function IsSymbolicLink(Const Path: String): Boolean;
Begin
  Result := FileIsSymlink(Path);
End;

Function CodexProfilePathIsDerived(Const ProfileDir: String): Boolean;
Var
  Expanded, Leaf, ParentPath: String;
Begin
  Result := False;
  If Trim(ProfileDir) = '' Then Exit;
  Expanded := ExcludeTrailingPathDelimiter(ExpandFileName(Trim(ProfileDir)));
  Leaf := ExtractFileName(Expanded);
  If Not ConnectionIdIsSafe(Leaf) Then Exit;
  ParentPath := ExcludeTrailingPathDelimiter(ExtractFilePath(Expanded));
  If ExtractFileName(ParentPath) <> 'codex' Then Exit;
  If IsSymbolicLink(Expanded) Or IsSymbolicLink(ParentPath) Then Exit;
  Result := True;
End;

Function RemovePlainDirectory(Const Directory: String): Boolean;
Var
  Info: TDirectoryScan;
  Child: String;
  Found: Integer;
Begin
  Result := False;
  If IsSymbolicLink(Directory) Then Exit;
  Found := StartDirectoryScan(IncludeTrailingPathDelimiter(Directory) + '*', faAnyFile Or faSymLink, Info);
  If Found = 0 Then
    Begin
      Try
        Repeat
          If (Info.Name = '.') Or (Info.Name = '..') Then Continue;
          Child := IncludeTrailingPathDelimiter(Directory) + Info.Name;
          If ((Info.Attr And faSymLink) <> 0) Or IsSymbolicLink(Child) Then
            Begin
              If Not DeleteFile(Child) Then Exit;
            End
          Else If (Info.Attr And faDirectory) <> 0 Then
            Begin
              If Not RemovePlainDirectory(Child) Then Exit;
            End
          Else If Not DeleteFile(Child) Then Exit;
        Until AdvanceDirectoryScan(Info) <> 0;
      Finally
        CloseDirectoryScan(Info);
      End;
    End;
  Result := RemoveDir(Directory);
End;

Function DeleteCodexProfileDirectory(Const ProfileDir: String; Out ErrorText: String): Boolean;
Var
  Expanded, ParentPath: String;
Begin
  Result := False;
  ErrorText := '';
  If Not CodexProfilePathIsDerived(ProfileDir) Then
    Begin
      ErrorText := 'Refusing to delete a path that is not a derived Codex profile directory.';
      Exit;
    End;
  Expanded := ExcludeTrailingPathDelimiter(ExpandFileName(Trim(ProfileDir)));
  ParentPath := ExcludeTrailingPathDelimiter(ExtractFilePath(Expanded));
  If IsSymbolicLink(Expanded) Or IsSymbolicLink(ParentPath) Then
    Begin
      ErrorText := 'Refusing to delete a profile path that is a symbolic link.';
      Exit;
    End;
  If Not DirectoryExists(Expanded) Then
    Begin
      If FileExists(Expanded) Then
        Begin
          ErrorText := 'Refusing to delete a profile path that is not a plain directory.';
          Exit;
        End;
      Result := True;
      Exit;
    End;
  If Not RemovePlainDirectory(Expanded) Or DirectoryExists(Expanded) Then
    ErrorText := 'Could not delete the Codex profile directory.'
  Else
    Result := True;
End;

Function CompareCodexExtensionVersions(Const Left, Right: String): Integer;
Var
  L, R, A, B: String;
  I, J: Integer;
  Function Number(Var Text: String): String;
  Begin
    While (Text <> '') And Not (Text[1] In ['0'..'9']) Do Delete(Text, 1, 1);
    Result := '';
    While (Text <> '') And (Text[1] In ['0'..'9']) Do
      Begin
        Result := Result + Text[1];
        Delete(Text, 1, 1);
      End;
    While (Length(Result) > 1) And (Result[1] = '0') Do Delete(Result, 1, 1);
  End;
Begin
  L := Left;
  R := Right;
  For I := 1 To 3 Do
    Begin
      A := Number(L);
      B := Number(R);
      J := Length(A) - Length(B);
      If J <> 0 Then Exit(J);
      J := CompareStr(A, B);
      If J <> 0 Then Exit(J);
    End;
  Result := 0;
End;

Function CodexCliInsideChatGptApp(Const AppBundle: String): String;
Const
  { Current builds use Resources/codex-cli/bin/codex. Older builds put the binary at Resources/codex. }
  Relative: Array[0..2] Of String = (
    'Contents/Resources/codex-cli/bin/codex',
    'Contents/Resources/codex',
    'Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex');
Var
  RelativePath, Candidate: String;
Begin
  Result := '';
  For RelativePath In Relative Do
    Begin
      Candidate := IncludeTrailingPathDelimiter(AppBundle) + RelativePath;
      If FileIsExecutable(Candidate) Then
        Exit(Candidate);
    End;
End;

Function FindCodexInChatGptApps: String;
Const
  Bundles: Array[0..3] Of String = (
    '/Applications/ChatGPT.app',
    '/Applications/ChatGPT Desktop.app',
    'Applications/ChatGPT.app',
    'Applications/ChatGPT Desktop.app');
Var
  Bundle, Path: String;
Begin
  Result := '';
  For Bundle In Bundles Do
    Begin
      If Bundle[1] = '/' Then
        Path := Bundle
      Else
        Path := IncludeTrailingPathDelimiter(GetUserDir) + Bundle;
      Result := CodexCliInsideChatGptApp(Path);
      If Result <> '' Then
        Exit;
    End;
End;

Function NormalizedPath(Const Path: String): String;
Begin
  Result := StringReplace(ExpandFileName(Trim(Path)), '\', '/', [rfReplaceAll]);
End;

Function IsEditorExtensionCodex(Const Path: String): Boolean;
Var
  Normal: String;
Begin
  Normal := NormalizedPath(Path);
  Result := (Pos('/.vscode/extensions/openai.chatgpt-', Normal) > 0) Or
    (Pos('/.vscode-insiders/extensions/openai.chatgpt-', Normal) > 0) Or
    (Pos('/.cursor/extensions/openai.chatgpt-', Normal) > 0);
End;

Function IsDesktopAppCodex(Const Path: String): Boolean;
Var
  Normal: String;
Begin
  Normal := NormalizedPath(Path);
  Result := (Pos('/ChatGPT.app/', Normal) > 0) Or (Pos('/ChatGPT Desktop.app/', Normal) > 0) Or
    (Pos('/OpenAI/Codex/bin/', Normal) > 0) Or (Pos('/chatgpt/resources/codex', Normal) > 0);
  {$IFDEF WINDOWS}
  Normal := LowerCase(Normal);
  Result := Result Or (Pos('/windowsapps/openai.codex_', Normal) > 0) Or
    (Pos('/node_modules/@openai/codex/node_modules/@openai/codex-win32-', Normal) > 0);
  {$ENDIF}
End;

{$IFDEF WINDOWS}
Function FindCodexInWindowsDesktop: String;
Var
  Root, Candidate, BestVersion: String;
  Search: TDirectoryScan;
  Procedure Consider(Const Path: String);
  Var
    Version, Reason: String;
    Order: Integer;
  Begin
    If Not FileIsExecutable(Path) Or Not ReadCodexVersion(Path, Nil, Version, Reason) Or
      (Version = 'unknown') Then Exit;
    Order := CompareCodexExtensionVersions(Version, BestVersion);
    If (BestVersion = '') Or (Order > 0) Or ((Order = 0) And
      CodexVersionIsRelease(Version) And Not CodexVersionIsRelease(BestVersion)) Then
      Begin
        BestVersion := Version;
        Result := Path;
      End;
  End;
Begin
  Result := '';
  BestVersion := '';
  Candidate := FindDefaultExecutablePath('codex.exe');
  If (Candidate <> '') And IsDesktopAppCodex(Candidate) Then Consider(Candidate);
  { TProcess needs the native binary behind npm's .cmd and .ps1 shims. }
  Root := GetEnvironmentVariable('APPDATA');
  If Root <> '' Then
    Consider(IncludeTrailingPathDelimiter(Root) + 'npm\node_modules\@openai\codex\node_modules\@openai\' +
      {$IFDEF CPUAARCH64}'codex-win32-arm64\vendor\aarch64-pc-windows-msvc\bin\codex.exe'
      {$ELSE}'codex-win32-x64\vendor\x86_64-pc-windows-msvc\bin\codex.exe'{$ENDIF});
  Root := GetEnvironmentVariable('LOCALAPPDATA');
  If Root = '' Then Exit;
  Root := IncludeTrailingPathDelimiter(Root) + 'OpenAI' + PathDelim + 'Codex' + PathDelim + 'bin' + PathDelim;
  Consider(Root + 'codex.exe');
  If StartDirectoryScan(Root + '*', faDirectory, Search) <> 0 Then Exit;
  Try
    Repeat
      If (Search.Name = '.') Or (Search.Name = '..') Then Continue;
      Candidate := Root + Search.Name + PathDelim + 'codex.exe';
      Consider(Candidate);
    Until AdvanceDirectoryScan(Search) <> 0;
  Finally
    CloseDirectoryScan(Search);
  End;
End;
{$ENDIF}

Function CodexBesideChatGptInstall(Const InstallDir: String): String;
Begin
  Result := IncludeTrailingPathDelimiter(InstallDir) + 'resources' + PathDelim + 'codex';
  If Not FileIsExecutable(Result) Then Result := '';
End;

{$IFDEF LINUX}
Function FindCodexInLinuxDesktop: String;
Const
  Roots: Array[0..3] Of String = ('/usr/lib/chatgpt', '/usr/lib64/chatgpt', '/usr/local/lib/chatgpt', '/opt/chatgpt');
Var
  Root, Launcher, Physical: String;
Begin
  Result := '';
  For Root In Roots Do
    Begin
      Result := CodexBesideChatGptInstall(Root);
      If Result <> '' Then Exit;
    End;
  { A package may install the chatgpt command as a symlink into its own directory. }
  Launcher := FindDefaultExecutablePath('chatgpt');
  If Launcher = '' Then Exit;
  Physical := GetPhysicalFilename(Launcher, pfeOriginal);
  Result := CodexBesideChatGptInstall(ExtractFilePath(ExcludeTrailingPathDelimiter(Physical)));
End;
{$ENDIF}

Function FindCodexInDesktopApp: String;
Begin
  Result := FindCodexInChatGptApps;
  {$IFDEF WINDOWS}
  If Result = '' Then Result := FindCodexInWindowsDesktop;
  {$ENDIF}
  {$IFDEF LINUX}
  If Result = '' Then Result := FindCodexInLinuxDesktop;
  {$ENDIF}
End;

Function FindCodexInEditorExtensions: String;
Const
  Roots: Array[0..2] Of String = ('.vscode/extensions/', '.vscode-insiders/extensions/', '.cursor/extensions/');
  { Extension package layout differs by host OS and CPU. Try every known bin. }
  BinRel: Array[0..7] Of String = (
    'bin/linux-x86_64/codex',
    'bin/linux-aarch64/codex',
    'bin/darwin-x86_64/codex',
    'bin/darwin-arm64/codex',
    'bin/macos-x86_64/codex',
    'bin/macos-aarch64/codex',
    'bin/win32-x64/codex.exe',
    'bin/win32-arm64/codex.exe');
Var
  Root, Relative, Candidate, BestName, Rel: String;
  Search: TDirectoryScan;
Begin
  Result := '';
  BestName := '';
  For Relative In Roots Do
    Begin
      Root := IncludeTrailingPathDelimiter(GetUserDir) + Relative;
      If StartDirectoryScan(Root + 'openai.chatgpt-*', faDirectory, Search) <> 0 Then
        Continue;
      Try
        Repeat
          For Rel In BinRel Do
            Begin
              Candidate := Root + Search.Name + PathDelim + Rel;
              If FileIsExecutable(Candidate) And ((BestName = '') Or
                (CompareCodexExtensionVersions(Search.Name, BestName) > 0)) Then
                Begin
                  BestName := Search.Name;
                  Result := Candidate;
                End;
            End;
        Until AdvanceDirectoryScan(Search) <> 0;
      Finally
        CloseDirectoryScan(Search);
      End;
    End;
End;

Function FindCodexExecutable: String;
Begin
  { Official desktop app before anything else. A VS Code extension on PATH must not hide it. }
  Result := FindCodexInDesktopApp;
  If Result <> '' Then
    Exit;
  Result := FindDefaultExecutablePath('codex');
  If IsEditorExtensionCodex(Result) Then
    Result := '';
  If Result <> '' Then
    Exit;
  Result := FindCodexInEditorExtensions;
End;

Function ResolveCodexExecutable(Const SavedPath: String): String;
Var
  Path, App: String;
Begin
  Result := Trim(SavedPath);
  If Result = '' Then
    Exit(FindCodexExecutable);
  Path := ExpandFileName(Result);
  { A saved extension path is the fallback. Replace it when the official app is installed, even if the
    extension binary is still there. A missing custom executable stays an error. }
  If IsEditorExtensionCodex(Path) Or IsDesktopAppCodex(Path) Then
    Begin
      App := FindCodexInDesktopApp;
      If App <> '' Then
        Exit(App);
      If FileIsExecutable(Path) Then
        Exit(Path);
      Exit(FindCodexExecutable);
    End;
  If FileIsExecutable(Path) Then
    Exit(Path);
  Result := Path;
End;
End.
