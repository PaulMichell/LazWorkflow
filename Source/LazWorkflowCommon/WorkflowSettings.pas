Unit WorkflowSettings;

{ IDE-wide LazWorkflow.json. One section is replaced at a time; other keys are kept.
  Legacy settings filenames are not read. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils, fpjson;

Const
  WorkflowSettingsFileName = 'LazWorkflow.json';

Function IsRejectedSettingsFileName(Const FileName: String): Boolean;
{ Deletes obsolete settings files in the current directory. Does not read them. }
Procedure RemoveObsoleteSettingsFiles;
{$IFDEF TEST_PRIVATE_SAVE}
Var
  OnSettingsLockBusy: Procedure;
{$ENDIF}

Procedure SetWorkflowSettingsDirectory(Const ConfigDirectory: String);
Function WorkflowSettingsDirectory: String;
Function WorkflowSettingsPath: String;
{ Nil when the section is absent or the document is missing or invalid. Caller frees. }
Function ReadWorkflowSection(Const SectionName: String): TJSONObject;
Function WriteWorkflowSection(Const SectionName: String; Section: TJSONObject; Out ErrorText: String): Boolean;

Implementation

Uses
  {$IFDEF UNIX}BaseUnix, Unix,{$ENDIF}
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  Classes, jsonparser, jsonscanner, LazFileUtils, DirectoryListing, SafeFileAccess;

Type
  TSettingsState = (ssMissing, ssValid, ssInvalid, ssUnreadable);

Var
  SettingsDirectory: String;

Function IsRejectedSettingsFileName(Const FileName: String): Boolean;
Var
  Name: String;
Begin
  Name := LowerCase(ExtractFileName(FileName));
  Result := (Name = 'lazassistanttools.xml') Or (Name = 'lazgrokchat.xml') Or
    (Name = 'lazrepositorytools.xml') Or (Name = 'lazgitmanager.xml') Or
    (Name = 'lazworkflowspell.xml') Or (Name = 'assistant-connections.ini') Or
    (Name = 'assistant-backend.ini');
End;

Procedure DeletePlainFile(Const Path: String);
Begin
  If (Path = '') Or FileIsSymlink(Path) Then Exit;
  If FileExistsUTF8(Path) Then
    DeleteFileUTF8(Path);
End;

Function RemovePlainDirectory(Const Directory: String): Boolean;
Var
  Info: TDirectoryScan;
  Child: String;
  Found: Integer;
Begin
  Result := False;
  If (Directory = '') Or FileIsSymlink(Directory) Or (Not DirectoryExistsUTF8(Directory)) Then Exit;
  Found := StartDirectoryScan(IncludeTrailingPathDelimiter(Directory) + '*', faAnyFile Or faSymLink, Info);
  If Found = 0 Then
    Begin
      Try
        Repeat
          If (Info.Name = '.') Or (Info.Name = '..') Then Continue;
          Child := IncludeTrailingPathDelimiter(Directory) + Info.Name;
          If FileIsSymlink(Child) Or ((Info.Attr And faSymLink) <> 0) Then
            Begin
              If Not DeleteFileUTF8(Child) Then Exit;
            End
          Else If (Info.Attr And faDirectory) <> 0 Then
            Begin
              If Not RemovePlainDirectory(Child) Then Exit;
            End
          Else If Not DeleteFileUTF8(Child) Then Exit;
        Until AdvanceDirectoryScan(Info) <> 0;
      Finally
        CloseDirectoryScan(Info);
      End;
    End;
  Result := RemoveDir(Directory);
End;

Procedure RemoveObsoleteSettingsFiles;
Var
  Dir, Name, Tests, Child: String;
  Info: TDirectoryScan;
  Found: Integer;
Const
  ObsoleteNames: Array[0..20] Of String = (
    'LazAssistantTools.xml', 'LazAssistantTools.xml.bak', 'LazAssistantTools.xml~',
    'LazGrokChat.xml', 'LazGrokChat.xml.bak', 'LazGrokChat.xml~',
    'LazRepositoryTools.xml', 'LazRepositoryTools.xml.bak', 'LazRepositoryTools.xml~',
    'LazGitManager.xml', 'LazGitManager.xml.bak', 'LazGitManager.xml~',
    'LazWorkflowSpell.xml', 'LazWorkflowSpell.xml.bak', 'LazWorkflowSpell.xml~',
    'assistant-connections.ini', 'assistant-connections.ini.tmp', 'assistant-connections.ini.bak',
    'assistant-backend.ini', 'assistant-backend.ini.tmp', 'assistant-backend.ini.bak');
Begin
  Dir := SettingsDirectory;
  If Dir = '' Then Exit;
  For Name In ObsoleteNames Do
    DeletePlainFile(Dir + Name);
  DeletePlainFile(Dir + 'LazWorkflowPersonal.dic');
  DeletePlainFile(Dir + 'LazWorkflowPersonal.dic.bak');
  Tests := Dir + 'assistant-tests';
  If DirectoryExistsUTF8(Tests) And (Not FileIsSymlink(Tests)) Then
    Begin
      Found := StartDirectoryScan(IncludeTrailingPathDelimiter(Tests) + '*', faAnyFile, Info);
      If Found = 0 Then
        Begin
          Try
            Repeat
              If (Info.Name = '.') Or (Info.Name = '..') Then Continue;
              Child := IncludeTrailingPathDelimiter(Tests) + Info.Name;
              If FileIsSymlink(Child) Then Continue;
              Name := LowerCase(ExtractFileExt(Info.Name));
              If (Name = '.ini') Or (Name = '.tmp') Or (Name = '.bak') Then
                DeleteFileUTF8(Child);
            Until AdvanceDirectoryScan(Info) <> 0;
          Finally
            CloseDirectoryScan(Info);
          End;
        End;
      RemoveDir(Tests);
    End;
  { Old Codex homes. The current profile is codex/<connection-id>/ and is not removed. }
  If Not FileIsSymlink(Dir + 'assistant-codex-preview') Then
    RemovePlainDirectory(Dir + 'assistant-codex-preview');
  If Not FileIsSymlink(Dir + 'assistant-codex-connections') Then
    RemovePlainDirectory(Dir + 'assistant-codex-connections');
End;

Procedure SetWorkflowSettingsDirectory(Const ConfigDirectory: String);
Begin
  SettingsDirectory := Trim(ConfigDirectory);
  If SettingsDirectory <> '' Then
    SettingsDirectory := IncludeTrailingPathDelimiter(SettingsDirectory);
  RemoveObsoleteSettingsFiles;
End;

Function WorkflowSettingsDirectory: String;
Begin
  Result := SettingsDirectory;
End;

Function WorkflowSettingsPath: String;
Begin
  If SettingsDirectory = '' Then
    Result := ''
  Else
    Result := SettingsDirectory + WorkflowSettingsFileName;
End;

Function SettingsMissing(Const Path: String): Boolean;
Begin
  If PathEntryExists(Path) Then
    Exit(False);
  {$IFDEF WINDOWS}
  Result := GetLastOSError In [ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND];
  {$ELSE}
    {$IFDEF UNIX}
    Result := fpGetErrno = ESysENOENT;
    {$ELSE}
    Result := False;
    {$ENDIF}
  {$ENDIF}
End;

Function LoadDocument(Const Path: String; Out Document: TJSONObject; Out ErrorText: String): TSettingsState;
Var
  Lines: TStringList;
  Parser: TJSONParser;
  Data: TJSONData;
Begin
  Document := Nil;
  ErrorText := '';
  If (Path = '') Or IsRejectedSettingsFileName(Path) Then
    Begin
      ErrorText := 'Workflow settings directory is not set.';
      Exit(ssUnreadable);
    End;
  If SettingsMissing(Path) Then
    Exit(ssMissing);
  Lines := TStringList.Create;
  Try
    Try
      {$IFDEF TEST_PRIVATE_SAVE}
      If SaveFailure = sfRead Then
        Raise EReadError.Create('Injected settings read failure');
      {$ENDIF}
      Lines.LoadFromFile(Path);
    Except
      On E: Exception Do
        Begin
          ErrorText := 'Cannot read workflow settings "' + Path + '". ' + E.Message;
          Exit(ssUnreadable);
        End;
    End;
    Try
      Parser := TJSONParser.Create(Lines.Text, [joUTF8, joStrict]);
      Try
        Data := Parser.Parse;
      Finally
        Parser.Free;
      End;
      If Not (Data Is TJSONObject) Then
        Begin
          Data.Free;
          ErrorText := 'Workflow settings "' + Path + '" must contain a JSON object.';
          Exit(ssInvalid);
        End;
      Document := TJSONObject(Data);
      Result := ssValid;
    Except
      On E: Exception Do
        Begin
          ErrorText := 'Invalid JSON in workflow settings "' + Path + '". ' + E.Message;
          Result := ssInvalid;
        End;
    End;
  Finally
    Lines.Free;
  End;
End;

Function SaveDocument(Const Path: String; Document: TJSONObject; Out ErrorText: String): Boolean;
Var
  Lines: TStringList;
Begin
  Result := False;
  Lines := TStringList.Create;
  Try
    Try
      Lines.Text := Document.FormatJSON;
      Result := SavePrivateFile(Path, Lines.Text, ErrorText);
    Except
      On E: Exception Do
        ErrorText := E.Message;
    End;
  Finally
    Lines.Free;
  End;
End;

Function ReadWorkflowSection(Const SectionName: String): TJSONObject;
Var
  Document: TJSONObject;
  Node: TJSONData;
  ErrorText: String;
Begin
  Result := Nil;
  If Trim(SectionName) = '' Then
    Exit;
  If LoadDocument(WorkflowSettingsPath, Document, ErrorText) <> ssValid Then
    Exit;
  Try
    Node := Document.Find(SectionName);
    If Node Is TJSONObject Then
      Result := TJSONObject(Node.Clone);
  Finally
    Document.Free;
  End;
End;

{ Keep the sibling in place. Unlinking it could split waiters across different files.
  Each writer opens a separate handle, even within the same process. }
Function AcquireSettingsLock(Const Path: String; Out Handle: THandle; Out ErrorText: String): Boolean;
Const
  WaitMilliseconds = 2000;
Var
  LockPath: String;
  Started: QWord;
  FailureCode: Integer;
Begin
  Result := False;
  LockPath := Path + '.lock';
  Started := GetTickCount64;
  Repeat
    {$IFDEF WINDOWS}
    Handle := CreateFileW(PWideChar(UTF8Decode(LockPath)), GENERIC_WRITE, 0, Nil, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
    If Handle <> INVALID_HANDLE_VALUE Then
      Exit(True);
    FailureCode := GetLastOSError;
    If FailureCode <> ERROR_SHARING_VIOLATION Then
      Break;
    {$ELSE}
      {$IFDEF UNIX}
      Handle := fpOpen(PChar(LockPath), O_RDWR Or O_CREAT, &600);
      If Handle = THandle(-1) Then
        Begin
          FailureCode := fpGetErrno;
          Break;
        End;
      { FD_CLOEXEC keeps spawned tools from holding the lock after an IDE crash. }
      If fpFcntl(Handle, F_SETFD, 1) = -1 Then
        Begin
          FailureCode := fpGetErrno;
          FileClose(Handle);
          Break;
        End;
      If fpFlock(Handle, LOCK_EX Or LOCK_NB) = 0 Then
        Exit(True);
      FailureCode := fpGetErrno;
      FileClose(Handle);
      If FailureCode <> ESysEAGAIN Then
        Break;
      {$ELSE}
      ErrorText := 'Workflow settings locking is unavailable on this platform.';
      Exit;
      {$ENDIF}
    {$ENDIF}
    If GetTickCount64 - Started >= WaitMilliseconds Then
      Begin
        ErrorText := 'Workflow settings "' + Path + '" are busy. Wait for the other save to finish and retry.';
        Exit;
      End;
    {$IFDEF TEST_PRIVATE_SAVE}
    If Assigned(OnSettingsLockBusy) Then
      OnSettingsLockBusy;
    {$ENDIF}
    Sleep(20);
  Until False;
  ErrorText := 'Cannot lock workflow settings "' + Path + '". ' + SysErrorMessage(FailureCode);
End;

Function WriteWorkflowSection(Const SectionName: String; Section: TJSONObject; Out ErrorText: String): Boolean;
Var
  Document: TJSONObject;
  Path: String;
  Handle: THandle;
Begin
  Result := False;
  ErrorText := '';
  If (Trim(SectionName) = '') Or (Not Assigned(Section)) Then
    Begin
      ErrorText := 'A settings section is required.';
      Exit;
    End;
  Path := WorkflowSettingsPath;
  If (Path = '') Or IsRejectedSettingsFileName(Path) Then
    Begin
      ErrorText := 'Workflow settings directory is not set.';
      Exit;
    End;
  Path := ExpandFileName(Path);
  If Not ForceDirectoriesUTF8(ExtractFileDir(Path)) Then
    Begin
      ErrorText := 'Could not create the workflow settings directory.';
      Exit;
    End;
  If Not AcquireSettingsLock(Path, Handle, ErrorText) Then
    Exit;
  Try
    Case LoadDocument(Path, Document, ErrorText) Of
      ssMissing: Document := TJSONObject.Create;
      ssValid: ;
    Else
      Exit;
    End;
    Try
      If Assigned(Document.Find(SectionName)) Then
        Document.Delete(SectionName);
      Document.Add(SectionName, TJSONObject(Section.Clone));
      Result := SaveDocument(Path, Document, ErrorText);
    Finally
      Document.Free;
    End;
  Finally
    {$IFDEF UNIX}
    fpFlock(Handle, LOCK_UN);
    {$ENDIF}
    FileClose(Handle);
  End;
End;

End.
