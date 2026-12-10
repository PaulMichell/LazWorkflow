Unit AssistantIDEWorkspace;

{ Main-thread adapter for the shared tool broker. Project inspection prefers live buffers. An edit to a file
  that is open in the editor changes that buffer (Undo kept), moves its caret to the change and saves it; the
  tab is not activated. A file that is not open is read and written on disk and never opened as a tab.

  run_command runs as a job in its own session, so the IDE thread only checks, approves and starts it.

  Size note: exceeds the 1000 line preference. Buffer, build, test, command and Git adapters share the run's target
  checks; splitting them would duplicate those checks. Reviewed 2026-11-10; command, run, and open adapters added
  2026-11-22. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, AssistantToolBroker, AssistantBuildJob, AssistantConversation, AssistantImages;

Type
  TAssistantIDEWorkspace = Class(TAssistantWorkspaceAdapter)
  Private
    FBuild, FTests, FCommand: IAssistantBuildJob;
    FTestBuildId, FTestCommand, FTestExecutable, FTestOptions: String;
    FBuildInputs, FBuildRoots: TBuildInputs;
    FDependencyEvidence: String;
    FDefineStep: Integer;
    FBuildGeneration: QWord;
    FBuildIdentity, FBuildMode: String;
    Function EditorAffectsBuild(Editor: TObject): Boolean;
  Protected
    Function BuildExecutable: String; Virtual;
    { Editor is a TSourceEditorInterface. Saves it quietly; a test host replaces this. }
    Function SaveEditor(Editor: TObject; Out ErrorText: String): Boolean; Virtual;
  Public
    Destructor Destroy; Override;
    Function SavesEdits: Boolean; Override;
    Function IsMarkdownPath(Const Path: String): Boolean; Override;
    Function CanInspectFiles: Boolean; Override;
    Function CanChangeSets: Boolean; Override;
    Function ReadChangeBuffer(Const Path: String; Out CanonicalPath, Text, Stamp, ErrorText: String): Boolean; Override;
    Function ReadFile(Const Arguments: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function SearchInProject(Const Arguments: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function ListDirectory(Const Arguments: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function OpenBuffer(Const Path: String; Out ErrorText: String): Boolean; Override;
    Function CanCreateFiles: Boolean; Override;
    Function CheckNewFile(Const Path: String; Out CanonicalPath, ErrorText: String): Boolean; Override;
    Function CreateFile(Const Path, Text: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function CanWriteMarkdown: Boolean; Override;
    Function WriteMarkdown(Mode: TAssistantMode; Const Tool, Arguments: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function CanFindDeclaration: Boolean; Override;
    Function CanInspectSymbols: Boolean; Override;
    Function CanPreviewRename: Boolean; Override;
    Function PreviewLocalRename(Const Path: String; Line, Column: Integer; Const NewName: String;
      Out NewText, PreviewText, ErrorText: String): Boolean; Override;
    Function SymbolContext(Const Path: String; Line, Column: Integer; Out ResultText, ErrorText: String): Boolean; Override;
    Function FindReferences(Const Path: String; Line, Column: Integer; SearchPaths: TStrings; MaxResults: Integer; Out ResultText, ErrorText: String): Boolean; Override;
    Function FindDeclaration(Const Path: String; Line, Column: Integer; Out ResultText, ErrorText: String): Boolean; Override;
    Function CanTest: Boolean; Override;
    Function TestCommand(Const BuildId, OptionsJSON: String; Out Command, ErrorText: String): Boolean; Override;
    Function StartTests(Const BuildId, ExpectedCommand, OptionsJSON: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function TestStatus(Out ResultText, ErrorText: String): Boolean; Override;
    Function CanGit: Boolean; Override;
    Function RunGit(Mode: TAssistantMode; Const Arguments: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function StagePatch(Const Patch: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function EnsureFormComponent(Const Arguments: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function DeletePath(Const Arguments, ResolvedPath: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function RenamePath(Const Arguments, ResolvedFrom, ResolvedTo: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function AddUnitToProject(Const Arguments, ResolvedPath: String; AddToUses: Boolean; Out ResultText, ErrorText: String): Boolean; Override;
    Function CanBuild: Boolean; Override;
    Function StartBuild(Const PackagePath: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function BuildStatus(Out ResultText, ErrorText: String; Const Detail: String = ''): Boolean; Override;
    Procedure CancelBuild; Override;
    Function CanRunCommands: Boolean; Override;
    Function CheckRunCommand(Const Arguments: String; MaxTimeoutSeconds: Integer; Out Command, ErrorText: String): Boolean; Override;
    Function StartRunCommand(Const Arguments, ExpectedCommand: String; MaxTimeoutSeconds: Integer;
      Out ResultText, ErrorText: String): Boolean; Override;
    Function RunCommandStatus(Const JobId: String; Out ResultText, ErrorText: String): Boolean; Override;
    Procedure CancelRunCommand; Override;
    Function CanRunProject: Boolean; Override;
    Function RunProject(Out ResultText, ErrorText: String): Boolean; Override;
    Function CanOpenEditors: Boolean; Override;
    Function OpenFile(Const Arguments: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function OpenMarkdown(Const Arguments: String; Out ResultText, ErrorText: String): Boolean; Override;
    Function UsesSharedDispatcher: Boolean; Override;
    Function DispatchCommon(Const Tool, Arguments: String; Mode: TAssistantMode;
      Out ResultText, ErrorText: String; Out ImageRefs: TAssistantImageRefArray): Boolean; Override;
    Function Identity: String; Override;
    Function ReadBuffer(Const Path: String; Out CanonicalPath, Text, ErrorText: String): Boolean; Override;
    Function ReplaceBuffer(Const Path, ExpectedText, NewText: String; Out ErrorText: String): Boolean; Override;
    Function SaveBuffer(Const Path, ExpectedText: String; Out ErrorText: String): Boolean; Override;
    Function Describe: String; Override;
  End;

Implementation

Uses
  SysUtils, Types, md5, Forms, Controls, LazFileUtils, FileUtil, LazIDEIntf, ProjectIntf, SrcEditorIntf, AssistantTools,
  SynEdit, CodeToolManager, AssistantWorkTarget, InterfaceBase, AssistantTestSettings,
  AssistantBuildDependencies, AssistantSymbolTools, AssistantFileCreation, AssistantEditorEdits,
  AssistantIDEContext, AssistantProtocol, AssistantPlan, fpjson, jsonparser, SafeFileAccess;

Type
  { Owned by the editor control, so reopening a file cannot reuse a receipt's
    identity even when the allocator reuses the same object address. }
  TAssistantChangeIdentity = Class(TComponent)
  Public
    ID: String;
  End;

Function TAssistantIDEWorkspace.EditorAffectsBuild(Editor: TObject): Boolean;
Var
  I: Integer;
  Ed: TSourceEditorInterface;
Begin
  Result := False;
  If Not Assigned(Editor) Then Exit;
  Ed := TSourceEditorInterface(Editor);
  { An open log, plan or note is not read by the compiler, even inside the target's folder. }
  If Not IsCompilerInputFile(Ed.FileName) Then Exit;
  If AssistantTarget.Kind = atkProject Then Exit(True);
  If AssistantTarget.ContainsFile(Ed.FileName) Then Exit(True);
  For I := 0 To High(FBuildInputs) Do
    If CompareFilenames(Ed.FileName, FBuildInputs[I].Path) = 0 Then Exit(True);
End;

Function TAssistantIDEWorkspace.CanGit: Boolean;
Begin
  Result := AssistantTarget.Available And (ProjectRootPath <> '');
End;

Function TAssistantIDEWorkspace.RunGit(Mode: TAssistantMode; Const Arguments: String; Out ResultText, ErrorText: String): Boolean;
Begin
  Result := ToolRunGit(Mode, Arguments, ResultText, ErrorText);
End;

Function TAssistantIDEWorkspace.StagePatch(Const Patch: String; Out ResultText, ErrorText: String): Boolean;
Var
  Args: TJSONObject;
Begin
  Args := TJSONObject.Create;
  Try
    Args.Add('patch', Patch);
    Result := ToolStagePatch(Args.AsJSON, ResultText, ErrorText);
  Finally
    Args.Free;
  End;
End;

{ The broker has already required the IDE thread and Build scope. This is the native form edit. }
Function TAssistantIDEWorkspace.EnsureFormComponent(Const Arguments: String; Out ResultText, ErrorText: String): Boolean;
Begin
  Result := ToolEnsureFormComponent(Arguments, ResultText, ErrorText);
End;

Function TAssistantIDEWorkspace.DeletePath(Const Arguments, ResolvedPath: String; Out ResultText, ErrorText: String): Boolean;
Begin
  Result := ToolDeletePath(Arguments, ResultText, ErrorText);
End;

Function TAssistantIDEWorkspace.RenamePath(Const Arguments, ResolvedFrom, ResolvedTo: String;
  Out ResultText, ErrorText: String): Boolean;
Begin
  Result := ToolRenamePath(Arguments, ResultText, ErrorText);
End;

Function TAssistantIDEWorkspace.AddUnitToProject(Const Arguments, ResolvedPath: String; AddToUses: Boolean;
  Out ResultText, ErrorText: String): Boolean;
Begin
  Result := ToolAddUnitToProject(Arguments, ResultText, ErrorText);
End;

Function TAssistantIDEWorkspace.CanWriteMarkdown: Boolean;
Begin
  Result := AssistantTarget.Available And (ProjectRootPath <> '');
End;

{ The assistant's own write_markdown and update_markdown, in the run's mode: the same path defaults, mode refusals,
  structure check and completion rule. The broker has already asked for approval. }
Function TAssistantIDEWorkspace.UsesSharedDispatcher: Boolean;
Begin
  Result := True;
End;

Function TAssistantIDEWorkspace.DispatchCommon(Const Tool, Arguments: String; Mode: TAssistantMode;
  Out ResultText, ErrorText: String; Out ImageRefs: TAssistantImageRefArray): Boolean;
Begin
  Result := DispatchAssistantTool(Tool, Arguments, Mode, ResultText, ErrorText, ImageRefs);
End;

Function TAssistantIDEWorkspace.WriteMarkdown(Mode: TAssistantMode; Const Tool, Arguments: String;
  Out ResultText, ErrorText: String): Boolean;
Var
  ImageRefs: TAssistantImageRefArray;
Begin
  ResultText := '';
  ErrorText := '';
  If (Tool <> 'write_markdown') And (Tool <> 'update_markdown') Then
    Begin
      ErrorText := 'Not a Markdown tool: ' + Tool;
      Exit(False);
    End;
  Result := DispatchAssistantTool(Tool, Arguments, Mode, ResultText, ErrorText, ImageRefs);
End;

Destructor TAssistantIDEWorkspace.Destroy;
Begin
  CancelBuild;
  CancelRunCommand;
  Inherited Destroy;
End;

Function TAssistantIDEWorkspace.CanRunCommands: Boolean;
Begin
  Result := AssistantTarget.Available And (ProjectRootPath <> '');
End;

Function TAssistantIDEWorkspace.CheckRunCommand(Const Arguments: String; MaxTimeoutSeconds: Integer;
  Out Command, ErrorText: String): Boolean;
Var
  Resolved, WorkDir: String;
  List: TStringList;
  TimeoutSeconds, I: Integer;
  Root: TJSONObject;
  Items: TJSONArray;
Begin
  Result := False;
  Command := '';
  ErrorText := '';
  If Assigned(FCommand) And Not FCommand.Snapshot.Done Then
    Begin
      ErrorText := 'A command is already running. Wait for it, or poll command_status.';
      Exit;
    End;
  List := TStringList.Create;
  Try
    If Not AssistantCheckRunCommand(Arguments, MaxTimeoutSeconds, Resolved, WorkDir, List, TimeoutSeconds, ErrorText) Then
      Exit;
    { The job refuses an empty argument; say so before the approval rather than after it. }
    For I := 0 To List.Count - 1 Do
      If List[I] = '' Then
        Begin
          ErrorText := 'Empty arguments are not supported.';
          Exit;
        End;
    Root := TJSONObject.Create;
    Try
      Root.Add('program', Resolved);
      Items := TJSONArray.Create;
      For I := 0 To List.Count - 1 Do
        Items.Add(List[I]);
      Root.Add('arguments', Items);
      Root.Add('working_directory', WorkDir);
      Root.Add('timeout_seconds', TimeoutSeconds);
      Command := Root.AsJSON;
    Finally
      Root.Free;
    End;
    Result := True;
  Finally
    List.Free;
  End;
End;

Function TAssistantIDEWorkspace.StartRunCommand(Const Arguments, ExpectedCommand: String; MaxTimeoutSeconds: Integer;
  Out ResultText, ErrorText: String): Boolean;
Var
  Command: String;
  Data, Items: TJSONData;
  List: TStringList;
  I: Integer;
Begin
  Result := False;
  ResultText := '';
  If Not CheckRunCommand(Arguments, MaxTimeoutSeconds, Command, ErrorText) Then
    Exit;
  If Command <> ExpectedCommand Then
    Begin
      ErrorText := 'The command changed during approval.';
      Exit;
    End;
  Data := GetJSON(Command);
  List := TStringList.Create;
  Try
    Items := Data.FindPath('arguments');
    For I := 0 To Items.Count - 1 Do
      List.Add(Items.Items[I].AsString);
    Try
      FCommand := StartAssistantCommand(Data.FindPath('program').AsString, Data.FindPath('working_directory').AsString,
        List, Cardinal(Data.FindPath('timeout_seconds').AsInteger) * 1000);
    Except
      On E: Exception Do
        Begin
          ErrorText := 'The command could not start: ' + E.Message;
          Exit;
        End;
    End;
    ResultText := '{"started":true,"job_id":"' + JsonEscapeText(FCommand.Snapshot.JobId) + '"}';
    Result := True;
  Finally
    List.Free;
    Data.Free;
  End;
End;

Function TAssistantIDEWorkspace.RunCommandStatus(Const JobId: String; Out ResultText, ErrorText: String): Boolean;
Var
  Value: TBuildJobSnapshot;
Begin
  Result := False;
  ResultText := '';
  ErrorText := '';
  If Not Assigned(FCommand) Then
    Begin
      ErrorText := 'No command has been started.';
      Exit;
    End;
  Value := FCommand.Snapshot;
  If JobId <> Value.JobId Then
    Begin
      ErrorText := 'That job_id is not the latest command.';
      Exit;
    End;
  ResultText := AssistantCommandStatusJSON(Value);
  Result := True;
End;

Procedure TAssistantIDEWorkspace.CancelRunCommand;
Begin
  { The job stays, so command_status can still report it as cancelled. }
  If Assigned(FCommand) Then
    FCommand.Cancel;
End;

Function TAssistantIDEWorkspace.CanRunProject: Boolean;
Begin
  Result := AssistantTarget.Available;
End;

Function TAssistantIDEWorkspace.RunProject(Out ResultText, ErrorText: String): Boolean;
Begin
  Result := ToolRunProject(ResultText, ErrorText);
End;

Function TAssistantIDEWorkspace.CanOpenEditors: Boolean;
Begin
  Result := AssistantTarget.Available And (ProjectRootPath <> '');
End;

Function TAssistantIDEWorkspace.OpenFile(Const Arguments: String; Out ResultText, ErrorText: String): Boolean;
Begin
  Result := ToolOpenFile(Arguments, ResultText, ErrorText);
End;

Function TAssistantIDEWorkspace.OpenMarkdown(Const Arguments: String; Out ResultText, ErrorText: String): Boolean;
Begin
  Result := ToolOpenMarkdown(Arguments, ResultText, ErrorText);
End;

Procedure TAssistantIDEWorkspace.CancelBuild;
Begin
  Inc(FBuildGeneration);
  If Assigned(FTests) Then FTests.Cancel;
  FTests := Nil;
  If Assigned(FBuild) Then FBuild.Cancel;
  FBuild := Nil;
  SetLength(FBuildInputs, 0);
  SetLength(FBuildRoots, 0);
  FDependencyEvidence := '';
End;

Function TAssistantIDEWorkspace.IsMarkdownPath(Const Path: String): Boolean;
Var
  PhysicalPath, Resolved, ErrorText: String;
Begin
  Result := False;
  If Not Inherited IsMarkdownPath(Path) Then Exit;
  { A Markdown-named symlink must not permit changing a source file. Check
    again after approval, since a link may have changed while the dialog ran. }
  If Not ResolveProjectPath(Path, Resolved, ErrorText) Then Exit;
  PhysicalPath := GetPhysicalFilename(Resolved, pfeOriginal);
  If PhysicalPath = '' Then Exit;
  Result := Inherited IsMarkdownPath(PhysicalPath);
End;

Function TAssistantIDEWorkspace.CanChangeSets: Boolean;
Begin
  Result := Assigned(SourceEditorManagerIntf);
End;

Function TAssistantIDEWorkspace.ReadChangeBuffer(Const Path: String; Out CanonicalPath, Text, Stamp, ErrorText: String): Boolean;
Var
  Editor: TSourceEditorInterface;
  Physical: String;
  Control: TCustomSynEdit;
  Token: TAssistantChangeIdentity;
  I: Integer;
  Guid: TGuid;
  Function Supported(Const Name: String): Boolean;
  Var
    Ext: String;
  Begin
    Ext := LowerCase(ExtractFileExt(Name));
    Result := (Ext = '.pas') Or (Ext = '.pp') Or (Ext = '.lpr') Or (Ext = '.dpr') Or (Ext = '.inc') Or
      (Ext = '.md') Or (Ext = '.markdown') Or (Ext = '.mdown') Or (Ext = '.txt');
  End;
Begin
  Result := False;
  Stamp := '';
  If Not ReadBuffer(Path, CanonicalPath, Text, ErrorText) Then Exit;
  If Not AssistantTarget.AllowsWrite(CanonicalPath) Then
    Begin
      ErrorText := 'Path is outside the selected target write scope.';
      Exit;
    End;
  Physical := GetPhysicalFilename(CanonicalPath, pfeOriginal);
  If (Physical = '') Or Not Supported(Path) Or Not Supported(CanonicalPath) Or Not Supported(Physical) Then
    Begin
      ErrorText := 'Change sets support Pascal, Markdown and .txt buffers; project/designer metadata is excluded.';
      Exit;
    End;
  Editor := SourceEditorManagerIntf.SourceEditorIntfWithFilename(CanonicalPath);
  If Not Assigned(Editor) Then
    Begin
      { A file that is not open: the stamp follows its disk bytes. }
      If Not FileIsWritable(Physical) Then
        Begin
          ErrorText := 'Change set requires a writable file.';
          Exit;
        End;
      Stamp := 'disk:' + IntToStr(Length(Text)) + ':' + MD5Print(MD5String(Text));
      Exit(True);
    End;
  If Editor.ReadOnly Or Not (Editor.EditorControl Is TCustomSynEdit) Then
    Begin
      ErrorText := 'Change set requires a writable SynEdit buffer.';
      Exit;
    End;
  Control := TCustomSynEdit(Editor.EditorControl);
  Token := Nil;
  For I := 0 To Control.ComponentCount - 1 Do
    If Control.Components[I] Is TAssistantChangeIdentity Then Token := TAssistantChangeIdentity(Control.Components[I]);
  If Not Assigned(Token) Then
    Begin
      If CreateGUID(Guid) <> 0 Then
        Begin
          ErrorText := 'Cannot create editor identity.';
          Exit;
        End;
      Token := TAssistantChangeIdentity.Create(Control);
      Token.ID := GUIDToString(Guid);
    End;
  Stamp := Token.ID + ':' + IntToStr(Control.ChangeStamp);
  Result := True;
End;

Function TAssistantIDEWorkspace.CanInspectFiles: Boolean;
Begin
  Result := True;
End;

Function CheckInspectableFile(Const Path: String; Out ErrorText: String): Boolean;
Var
  Stream: TFileStream;
  Buffer: Array[0..8191] Of Byte;
  I, Count, Remaining: Integer;
Begin
  Result := False;
  ErrorText := '';
  If Not IsRegularFile(Path, -1) Then
    Begin
      ErrorText := 'An existing regular project file is required.';
      Exit;
    End;
  If Not IsRegularFile(Path, 1048576) Then
    Begin
      ErrorText := 'Project file exceeds the 1 MiB inspection limit.';
      Exit;
    End;
  Stream := TFileStream.Create(Path, fmOpenRead Or fmShareDenyNone);
  Try
    If Stream.Size > 1048576 Then
      Begin
        ErrorText := 'Project file exceeds the 1 MiB inspection limit.';
        Exit;
      End;
    Remaining := 1048576;
    Repeat
      Count := Stream.Read(Buffer, SizeOf(Buffer));
      Dec(Remaining, Count);
      For I := 0 To Count - 1 Do
        If Buffer[I] = 0 Then
          Begin
            ErrorText := 'Binary or UTF-16 files are not supported by the text inspection tools.';
            Exit;
          End;
    Until (Count = 0) Or (Remaining <= 0);
  Finally
    Stream.Free;
  End;
  Result := True;
End;

Function TAssistantIDEWorkspace.ReadFile(Const Arguments: String;
    Out ResultText, ErrorText: String): Boolean;
Var
  Data: TJSONData;
  Path: String;
  Editor: TSourceEditorInterface;
Begin
  Result := False;
  ResultText := '';
  Data := GetJSON(Arguments);
  Try
    If Not ResolveProjectPath(TJSONObject(Data).Get('path', ''), Path, ErrorText) Then Exit;
    Editor := Nil;
    If Assigned(SourceEditorManagerIntf) Then Editor := SourceEditorManagerIntf.SourceEditorIntfWithFilename(Path);
    If Assigned(Editor) Then
      Begin
        If Length(Editor.SourceText) > 1048576 Then
          Begin
            ErrorText := 'Buffer exceeds the 1 MiB inspection limit.';
            Exit;
          End;
      End
        Else If Not CheckInspectableFile(Path, ErrorText) Then Exit;
    Result := ToolReadFile(Arguments, ResultText, ErrorText);
  Finally
    Data.Free;
  End;
End;

Function TAssistantIDEWorkspace.SearchInProject(Const Arguments: String; Out ResultText, ErrorText: String): Boolean;
Begin
  Result := ToolSearchInProject(Arguments, ResultText, ErrorText);
End;

Function TAssistantIDEWorkspace.ListDirectory(Const Arguments: String;
    Out ResultText, ErrorText: String): Boolean;
Begin
  Result := ToolListDirectory(Arguments, ResultText, ErrorText);
End;

Function TAssistantIDEWorkspace.OpenBuffer(Const Path: String; Out ErrorText: String): Boolean;
Var
  Resolved: String;
  Editor: TSourceEditorInterface;
  Note: String;
Begin
  Result := False;
  If Not ResolveProjectPath(Path, Resolved, ErrorText) Then Exit;
  { Extension check, not the write-scope symlink test: a .md name never becomes a source tab. }
  If AssistantPlan.IsMarkdownPath(Resolved) Then
    Begin
      OpenEditorReuse(Resolved, Note);
      ErrorText := Note;
      Exit;
    End;
  If Not Assigned(SourceEditorManagerIntf) Then
    Begin
      ErrorText := 'Source editor manager is unavailable.';
      Exit;
    End;
  Editor := SourceEditorManagerIntf.SourceEditorIntfWithFilename(Resolved);
  If Assigned(Editor) Then Exit(True);
  { A file that is not open stays closed. The revision tools read and write it on disk. }
  Result := CheckInspectableFile(Resolved, ErrorText);
End;

Function TAssistantIDEWorkspace.SavesEdits: Boolean;
Begin
  Result := True;
End;

Function TAssistantIDEWorkspace.SaveEditor(Editor: TObject; Out ErrorText: String): Boolean;
Begin
  ErrorText := '';
  Result := Assigned(LazarusIDE) And
    (LazarusIDE.DoSaveEditorFile(TSourceEditorInterface(Editor), [sfQuietUnitCheck]) = mrOk);
  If Not Result Then ErrorText := 'The editor was changed (Undo is available) but could not be saved.';
End;

{ Raw bytes, so line endings and an encoding mark come back exactly as stored. }
Function ReadDiskText(Const Path: String; Out Text, ErrorText: String): Boolean;
Var
  Stream: TFileStream;
Begin
  Result := False;
  Text := '';
  If Not CheckInspectableFile(Path, ErrorText) Then Exit;
  Try
    Stream := TFileStream.Create(Path, fmOpenRead Or fmShareDenyNone);
    Try
      SetLength(Text, Stream.Size);
      If Text <> '' Then Stream.ReadBuffer(Text[1], Length(Text));
    Finally
      Stream.Free;
    End;
    Result := True;
  Except
    On E: Exception Do
      ErrorText := 'Could not read ' + Path + ': ' + E.Message;
  End;
End;

{ Writes a sibling file and renames it over the target, so a failed write never leaves half a file. The physical
  path keeps a symlinked file a symlink. }
Function WriteDiskText(Const Path, Text: String; Out ErrorText: String): Boolean;
Var
  Physical, Temp: String;
  Handle: THandle;
  Guid: TGuid;
Begin
  Result := False;
  ErrorText := '';
  Physical := GetPhysicalFilename(Path, pfeOriginal);
  If Physical = '' Then Physical := Path;
  If CreateGUID(Guid) <> 0 Then
    Begin
      ErrorText := 'Could not name a temporary file.';
      Exit;
    End;
  Temp := Physical + '.' + Copy(GUIDToString(Guid), 2, 8) + '.assistant-tmp';
  If Not TryExclusiveCreate(Temp, Handle, ErrorText) Then
    Begin
      ErrorText := 'Could not write ' + Path + ': ' + ErrorText;
      Exit;
    End;
  Try
    If (Text <> '') And (FileWrite(Handle, Text[1], Length(Text)) <> Length(Text)) Then
      Begin
        FileClose(Handle);
        DeleteFile(Temp);
        ErrorText := 'Could not write ' + Path + '.';
        Exit;
      End;
    FileClose(Handle);
  Except
    On E: Exception Do
      Begin
        DeleteFile(Temp);
        ErrorText := 'Could not write ' + Path + ': ' + E.Message;
        Exit;
      End;
  End;
  If Not ReplaceWithExclusiveFile(Temp, Physical, ErrorText) Then
    Begin
      DeleteFile(Temp);
      ErrorText := 'Could not replace ' + Path + ': ' + ErrorText;
      Exit;
    End;
  Result := True;
End;

{ The IDE owns its project, session and package files. Its own save would overwrite a disk edit to them. }
Function IDEOwnedFile(Const Path: String): Boolean;
Var
  Ext: String;
Begin
  Ext := LowerCase(ExtractFileExt(Path));
  Result := (Ext = '.lpi') Or (Ext = '.lps') Or (Ext = '.lpk');
End;

Function TAssistantIDEWorkspace.CanCreateFiles: Boolean;
Begin
  Result := CanCreateNewText;
End;

Function TAssistantIDEWorkspace.CheckNewFile(Const Path: String; Out CanonicalPath, ErrorText: String): Boolean;
Begin
  Result := False;
  CanonicalPath := '';
  ErrorText := '';
  If (Trim(Path) = '') Or (Pos(#0, Path) > 0) Or (Length(Path) > 4096) Then
    Begin
      ErrorText := 'A new project file path is required.';
      Exit;
    End;
  If Not ResolveProjectPath(Path, CanonicalPath, ErrorText) Then Exit;
  If Not AssistantTarget.AllowsWrite(CanonicalPath) Then
    Begin
      ErrorText := 'Path is outside the selected target write scope.';
      Exit;
    End;
  If Not Assigned(SourceEditorManagerIntf) Then
    Begin
      ErrorText := 'Source editor manager is unavailable.';
      Exit;
    End;
  If Assigned(SourceEditorManagerIntf.SourceEditorIntfWithFilename(CanonicalPath)) Then
    Begin
      ErrorText := 'An editor buffer already owns this path; use its revision tools.';
      Exit;
    End;
  If PathEntryExists(CanonicalPath) Then
    Begin
      ErrorText := 'Destination already exists; new-file creation never overwrites.';
      Exit;
    End;
  Result := True;
End;

Function TAssistantIDEWorkspace.CreateFile(Const Path, Text: String; Out ResultText, ErrorText: String): Boolean;
Var
  Resolved, Root, RelativePath: String;
Begin
  Result := False;
  ResultText := '';
  { Repeat all IDE checks after approval: an unsaved editor or a disk file may
    have appeared while the review dialog was open. }
  If Not CheckNewFile(Path, Resolved, ErrorText) Then Exit;
  { Do not open a viewer here. Plans and documents are written only by
    WriteMarkdownFile and ReplaceInMarkdownFile. }
  If AssistantPlan.IsMarkdownPath(Resolved) Then
    Begin
      ErrorText := 'A plan or document is written with write_markdown or update_markdown, not by creating a source file.';
      Exit;
    End;
  Root := IncludeTrailingPathDelimiter(ExpandFileName(ProjectRootPath));
  RelativePath := Copy(Resolved, Length(Root) + 1, MaxInt);
  If Not CreateNewProjectText(Root, RelativePath, Text, ErrorText) Then Exit;
  ResultText := '{"created":true,"saved":true,"opened":false,"addedToProject":false,"path":"' +
    JsonEscapeText(Resolved) + '","bytes":' + IntToStr(Length(Text)) + '}';
  Result := True;
End;

Function TAssistantIDEWorkspace.CanFindDeclaration: Boolean;
Begin
  Result := Assigned(LazarusIDE) And Assigned(CodeToolBoss) And Assigned(SourceEditorManagerIntf);
End;

Function TAssistantIDEWorkspace.CanInspectSymbols: Boolean;
Begin
  Result := CanFindDeclaration;
End;

Function TAssistantIDEWorkspace.CanPreviewRename: Boolean;
Begin
  Result := CanInspectSymbols;
End;

Function TAssistantIDEWorkspace.PreviewLocalRename(Const Path: String; Line, Column: Integer;
    Const NewName: String; Out NewText, PreviewText, ErrorText: String): Boolean;
Var
  Resolved, Text, Reply: String;
  Data: TJSONData;
Begin
  Result := False;
  NewText := '';
  PreviewText := '';
  If Not ReadBuffer(Path, Resolved, Text, ErrorText) Then Exit;
  If Not QueryAssistantSymbol(Resolved, Text, Line, Column, sqLocalRename, Nil, 0, Reply, ErrorText, NewName) Then Exit;
  Data := GetJSON(Reply);
  Try
    NewText := TJSONObject(Data).Get('text', '');
    TJSONObject(Data).Delete('text');
    PreviewText := Data.AsJSON;
    Result := True;
  Finally
    Data.Free;
  End;
End;

Function TAssistantIDEWorkspace.FindDeclaration(Const Path: String; Line, Column: Integer;
    Out ResultText, ErrorText: String): Boolean;
Var
  Resolved, Text: String;
Begin
  Result := False;
  ResultText := '';
  If Not ReadBuffer(Path, Resolved, Text, ErrorText) Then Exit;
  Result := QueryAssistantSymbol(Resolved, Text, Line, Column, sqDeclaration, Nil, 0, ResultText, ErrorText);
End;

Function TAssistantIDEWorkspace.SymbolContext(Const Path: String; Line, Column: Integer;
    Out ResultText, ErrorText: String): Boolean;
Var
  Resolved, Text: String;
Begin
  Result := False;
  ResultText := '';
  If Not ReadBuffer(Path, Resolved, Text, ErrorText) Then Exit;
  Result := QueryAssistantSymbol(Resolved, Text, Line, Column, sqContext, Nil, 0, ResultText, ErrorText);
End;

Function TAssistantIDEWorkspace.FindReferences(Const Path: String; Line, Column: Integer;
    SearchPaths: TStrings; MaxResults: Integer; Out ResultText, ErrorText: String): Boolean;
Var
  Resolved, Text: String;
Begin
  Result := False;
  ResultText := '';
  If Not ReadBuffer(Path, Resolved, Text, ErrorText) Then Exit;
  Result := QueryAssistantSymbol(Resolved, Text, Line, Column, sqReferences, SearchPaths, MaxResults, ResultText, ErrorText);
End;

Function TAssistantIDEWorkspace.CanTest: Boolean;
Begin
  Result := True;
End;

Function TAssistantIDEWorkspace.TestCommand(Const BuildId, OptionsJSON: String; Out Command, ErrorText: String): Boolean;
Var
  Status: String;
  Data: TJSONData;
  Settings: TAssistantTestSettings;
  Fingerprint, BaseCommand: String;
Begin
  Result := False;
  Command := '';
  ErrorText := '';
  If Assigned(FTests) And Not FTests.Snapshot.Done Then
    Begin
      ErrorText := 'A test command is already running.';
      Exit;
    End;
  If Not BuildStatus(Status, ErrorText) Then Exit;
  Data := GetJSON(Status);
  Try
    If (BuildId = '') Or (Data.FindPath('job_id').AsString <> BuildId) Or
      (Data.FindPath('outcome').AsString <> 'compile_passed') Then
        Begin
          ErrorText := 'Tests require a successful current build with unchanged observed inputs.';
          Exit;
        End;
  Finally
    Data.Free;
  End;
  Settings := TAssistantTestSettings.Create(AssistantTarget.StoreDirectory, AssistantTarget.Manifest);
  Try
    Settings.Load;
    If Not Settings.Enabled Then
      Begin
        ErrorText := 'Configure and enable the runner in Settings > Target tests.';
        Exit;
      End;
    If Not Settings.Validate(ErrorText) Then Exit;
    If Not ExecutableFingerprint(Settings.ResolvedExecutable, Fingerprint, ErrorText) Then Exit;
    { Include the reviewed binary identity, so changing it during approval also
      invalidates this command even when its path and arguments stay the same. }
    Data := GetJSON(Settings.CommandJSON);
    Try
      TJSONObject(Data).Add('executableFingerprint', Fingerprint);
      TJSONObject(Data).Add('build_job_id', BuildId);
      BaseCommand := Data.AsJSON;
    Finally
      Data.Free;
    End;
    { Not ApplyTestOptions(Command, ..., Command): the Out parameter is cleared on entry, and the Const one, which holds
      no reference of its own, would then read an empty or freed string. }
    If Not ApplyTestOptions(BaseCommand, ProjectRootPath, OptionsJSON, Command, ErrorText) Then Exit;
    Result := True;
  Finally
    Settings.Free;
  End;
End;

Function TAssistantIDEWorkspace.StartTests(Const BuildId, ExpectedCommand, OptionsJSON: String; Out ResultText, ErrorText: String): Boolean;
Var
  Command: String;
  Data: TJSONData;
  Args: TStringList;
  I: Integer;
  Value: TBuildJobSnapshot;
  Job: IAssistantBuildJob;
Begin
  Result := False;
  ResultText := '';
  If Not TestCommand(BuildId, OptionsJSON, Command, ErrorText) Then Exit;
  If Command <> ExpectedCommand Then
    Begin
      ErrorText := 'Test configuration, executable or build changed during approval.';
      Exit;
    End;
  Data := GetJSON(Command);
  Args := TStringList.Create;
  Try
    For I := 0 To Data.FindPath('arguments').Count - 1 Do Args.Add(Data.FindPath('arguments').Items[I].AsString);
    Job := StartAssistantTest(Data.FindPath('executable').AsString, Data.FindPath('workingDirectory').AsString,
      BuildId, Args, FBuildInputs, Data.FindPath('timeoutSeconds').AsInteger * 1000, Data.FindPath('executableFingerprint').AsString, Data.FindPath('reportFormat').AsString, Data.FindPath('minimumTests').AsInteger);
    FTests := Job;
    FTestBuildId := BuildId;
    FTestCommand := Command;
    FTestOptions := OptionsJSON;
    FTestExecutable := Data.FindPath('executable').AsString;
    Value := FTests.Snapshot;
    ResultText := '{"started":true,"job_id":"' + JsonEscapeText(Value.JobId) + '","build_job_id":"' + JsonEscapeText(BuildId) + '"}';
    Result := True;
  Finally
    Args.Free;
    Data.Free;
  End;
End;

Function TAssistantIDEWorkspace.TestStatus(Out ResultText, ErrorText: String): Boolean;
Var
  Value: TBuildJobSnapshot;
  Status, Note, Fingerprint, StaleReason, Current: String;
  Data: TJSONData;
  Stale: Boolean;
  Settings: TAssistantTestSettings;
Begin
  Result := False;
  ResultText := '';
  ErrorText := '';
  If Not Assigned(FTests) Then
    Begin
      ErrorText := 'No test command has been started.';
      Exit;
    End;
  Value := FTests.Snapshot;
  Stale := False;
  StaleReason := '';
  If Value.Done And Not Value.InputsUnchanged Then
    Begin
      Stale := True;
      StaleReason := 'Observed test inputs changed.';
    End;
  If Not BuildStatus(Status, Note) Then
    Begin
      Stale := True;
      If StaleReason = '' Then StaleReason := 'The parent build is unavailable.';
    End
  Else
    Begin
      Data := GetJSON(Status);
      Try
        If Data.FindPath('job_id').AsString <> FTestBuildId Then
          Begin
            Stale := True;
            If StaleReason = '' Then StaleReason := 'The parent build is not the build these tests ran against.';
          End;
        If Data.FindPath('outcome').AsString <> 'compile_passed' Then
          Begin
            Stale := True;
            If StaleReason = '' Then StaleReason := 'The parent build did not pass.';
          End;
      Finally
        Data.Free;
      End;
    End;
  If Not Stale Then
    Begin
      If Not ExecutableFingerprint(FTestExecutable, Fingerprint, Note) Or (Fingerprint <> Value.ExecutableFingerprint) Then
        Begin
          Stale := True;
          If StaleReason = '' Then StaleReason := 'The test executable changed.';
        End;
      Settings := TAssistantTestSettings.Create(AssistantTarget.StoreDirectory, AssistantTarget.Manifest);
      Try
        Settings.Load;
        Data := GetJSON(Settings.CommandJSON);
        Try
          TJSONObject(Data).Add('executableFingerprint', Fingerprint);
          TJSONObject(Data).Add('build_job_id', FTestBuildId);
          { FTestCommand carries the option and --output-dir arguments, so apply the same options before comparing. }
          If Not ApplyTestOptions(Data.AsJSON, ProjectRootPath, FTestOptions, Current, Note) Or (Current <> FTestCommand) Then
            Begin
              Stale := True;
              If StaleReason = '' Then StaleReason := 'The configured test command changed.';
            End;
        Finally
          Data.Free;
        End;
      Finally
        Settings.Free;
      End;
    End;
  ResultText := AssistantBuildStatusJSON(Value, Stale, StaleReason);
  Result := True;
End;

Function TAssistantIDEWorkspace.CanBuild: Boolean;
Begin
  Result := True;
End;

Function TAssistantIDEWorkspace.BuildExecutable: String;
Begin
  Result := FindLazbuildExecutable;
End;

Function TAssistantIDEWorkspace.StartBuild(Const PackagePath: String; Out ResultText, ErrorText: String): Boolean;
Var
  Editor: TSourceEditorInterface;
  I: Integer;
  Exe, ProjectFile, Path, Resource: String;
  Inputs, Roots: TBuildInputs;
  Evidence, ProjectIdentity, RequestedMode: String;
  Generation: QWord;
  DefineStep: Integer;
  Files: TStringList;
  Value: TBuildJobSnapshot;
  Job: IAssistantBuildJob;
Begin
  Result := False;
  ResultText := '';
  ErrorText := '';
  If Assigned(FTests) And Not FTests.Snapshot.Done Then
    Begin
      ErrorText := 'A test command is already running.';
      Exit;
    End;
  If Assigned(FBuild) And Not FBuild.Snapshot.Done Then
    Begin
      ErrorText := 'A build is already running.';
      Exit;
    End;
  If Not Assigned(LazarusIDE) Or Not AssistantTarget.Available Or
    Not Assigned(SourceEditorManagerIntf) Then
      Begin
        ErrorText := 'No available Assistant work target.';
        Exit;
      End;
  Generation := FBuildGeneration;
  ProjectIdentity := Identity;
  RequestedMode := AssistantTarget.ConfigurationStamp;
  If AssistantTarget.Modified Then
    Begin
      ErrorText := 'Save target and dependency settings explicitly before building.';
      Exit;
    End;
  If (Trim(PackagePath) <> '') And (AssistantTarget.Kind <> atkFolder) Then
    Begin
      ErrorText := 'package applies only to a folder target.';
      Exit;
    End;
  ProjectFile := AssistantTarget.Manifest;
  Exe := BuildExecutable;
  If Not FileExistsUTF8(Exe) Then
    Begin
      ErrorText := 'lazbuild was not found.';
      Exit;
    End;
  Inputs := Nil;
  Files := TStringList.Create;
  Try
    If AssistantTarget.Kind = atkFolder Then
      Begin
        If Not ResolveFolderPackages(AssistantTarget.Root, PackagePath, Files, ErrorText) Then Exit;
        For I := 0 To Files.Count - 1 Do
          If Not AddBuildInput(Inputs, Files[I], ErrorText) Then Exit;
      End
    Else If Not AddBuildInput(Inputs, ProjectFile, ErrorText) Then
      Exit;
  Finally
    Files.Free;
  End;
  { Target members seed the CodeTools closure; dependency manifests also form
    saved evidence, without granting write access to dependency source trees. }
  Files := TStringList.Create;
  Try
    AssistantTarget.Members(Files);
    For I := 0 To Files.Count - 1 Do
      Begin
        Path := Files[I];
        If Not AddBuildInput(Inputs, Path, ErrorText) Then Exit;
        Resource := ChangeFileExt(Path, '.lfm');
        If FileExistsUTF8(Resource) And Not AddBuildInput(Inputs, Resource, ErrorText) Then Exit;
        Resource := ChangeFileExt(Path, '.lrs');
        If FileExistsUTF8(Resource) And Not AddBuildInput(Inputs, Resource, ErrorText) Then Exit;
      End;
    AssistantTarget.Dependencies(Files);
    For I := 0 To Files.Count - 1 Do If Not AddBuildInput(Inputs, Files[I], ErrorText) Then Exit;
  Finally
    Files.Free;
  End;
  For I := 0 To SourceEditorManagerIntf.SourceEditorCount - 1 Do
    Begin
      Editor := SourceEditorManagerIntf.SourceEditors[I];
      If Not Assigned(Editor) Then Continue;
      { Only files the compiler reads. An open .assistant events log changes on disk under its tab while the
        assistant writes it, and used to stop every build with "Editor text differs from saved build input". }
      If Not IsCompilerInputFile(Editor.FileName) Then Continue;
      If (AssistantTarget.Kind <> atkProject) And Not AssistantTarget.ContainsFile(Editor.FileName) Then Continue;
      If Editor.Modified Or Editor.ModifiedDesign Then
        Begin
          ErrorText := 'Save changed editor buffers and designer resources explicitly before building.';
          Exit;
        End;
      If Editor.FileName = '' Then Continue;
      If Not AddBuildInput(Inputs, Editor.FileName, ErrorText) Then Exit;
    End;
  Roots := Copy(Inputs);
  CaptureAssistantDependencies(Inputs, Evidence, DefineStep);
  If (FBuildGeneration <> Generation) Or (Identity <> ProjectIdentity) Then
    Begin
      ErrorText := 'Build cancelled or project changed during dependency discovery.';
      Exit;
    End;
  If AssistantTarget.Modified Or (AssistantTarget.ConfigurationStamp <> RequestedMode) Or Not Assigned(SourceEditorManagerIntf) Then
    Begin
      ErrorText := 'Target settings changed during dependency discovery.';
      Exit;
    End;
  For I := 0 To SourceEditorManagerIntf.SourceEditorCount - 1 Do
    Begin
      Editor := SourceEditorManagerIntf.SourceEditors[I];
      If Assigned(Editor) And EditorAffectsBuild(Editor) And (Editor.Modified Or Editor.ModifiedDesign) Then
        Begin
          ErrorText := 'Editor changed during dependency discovery.';
          Exit;
        End;
    End;
  { Check actual buffer text too: Modified=False alone is not evidence that
    editor bytes match what the external compiler will read. }
  For I := 0 To High(Inputs) Do
    Begin
      Editor := SourceEditorManagerIntf.SourceEditorIntfWithFilename(Inputs[I].Path);
      If Assigned(Editor) And (Editor.SourceText <> Inputs[I].Text) Then
        Begin
          ErrorText := 'Editor text differs from saved build input: ' + Inputs[I].Path;
          Exit;
        End;
    End;
  If AssistantTarget.Kind = atkFolder Then
    Begin
      Files := TStringList.Create;
      Try
        If Not ResolveFolderPackages(AssistantTarget.Root, PackagePath, Files, ErrorText) Then Exit;
        Job := StartAssistantFolderBuild(Exe, AssistantTarget.Root, Files, Inputs, 600000, LazarusIDE.GetPrimaryConfigPath,
          GetLCLWidgetTypeName);
      Finally
        Files.Free;
      End;
    End
  Else If AssistantTarget.Kind = atkPackage Then
    Job := StartAssistantBuild(Exe, ProjectFile, '', Inputs, 600000, LazarusIDE.GetPrimaryConfigPath, GetLCLWidgetTypeName)
  Else Job := StartAssistantBuild(Exe, ProjectFile, AssistantTarget.BuildMode, Inputs);
  FBuildIdentity := Identity;
  FBuildMode := AssistantTarget.ConfigurationStamp;
  Inc(FBuildGeneration);
  FBuildInputs := Inputs;
  FBuildRoots := Roots;
  FDependencyEvidence := Evidence;
  FDefineStep := DefineStep;
  FBuild := Job;
  Value := FBuild.Snapshot;
  ResultText := '{"started":true,"job_id":"' + JsonEscapeText(Value.JobId) + '","savedBuffers":false}';
  Result := True;
End;

Function TAssistantIDEWorkspace.BuildStatus(Out ResultText, ErrorText: String; Const Detail: String): Boolean;
Var
  Value: TBuildJobSnapshot;
  I, J, DefineStep: Integer;
  Editor: TSourceEditorInterface;
  Stale, Found: Boolean;
  Note, Evidence, StaleReason: String;
  CurrentInputs: TBuildInputs;
  Root, Dependency: TJSONObject;
  Generation: QWord;
  Procedure NoteStale(Const Reason: String);
  Begin
    Stale := True;
    If StaleReason = '' Then StaleReason := Reason;
  End;
Begin
  Result := False;
  ResultText := '';
  ErrorText := '';
  If Not Assigned(FBuild) Then
    Begin
      ErrorText := 'No build has been started.';
      Exit;
    End;
  Value := FBuild.Snapshot;
  Stale := False;
  StaleReason := '';
  If Identity <> FBuildIdentity Then NoteStale('The work target changed.');
  If Value.Done And Not Value.InputsUnchanged Then NoteStale('Observed build inputs changed before the build finished.');
  If Not Stale Then
    Begin
      If Not Assigned(LazarusIDE) Or Not AssistantTarget.Available Then NoteStale('The IDE target is unavailable.')
      Else If Not Assigned(SourceEditorManagerIntf) Then NoteStale('The source editor is unavailable.');
      If Not Stale Then
        Begin
          If AssistantTarget.Modified Then NoteStale('The project or package was modified.');
          If AssistantTarget.ConfigurationStamp <> FBuildMode Then NoteStale('The build configuration changed.');
          { Recheck disk at observation time as well as worker completion: an
            earlier successful build must not validate subsequent saved edits. }
          If Value.Done And Not BuildInputsMatch(FBuildInputs, Note) Then NoteStale(Note);
          For I := 0 To SourceEditorManagerIntf.SourceEditorCount - 1 Do
            Begin
              Editor := SourceEditorManagerIntf.SourceEditors[I];
              If Assigned(Editor) And EditorAffectsBuild(Editor) And (Editor.Modified Or Editor.ModifiedDesign) Then
                NoteStale('An editor that affects the build has unsaved changes.');
            End;
          For I := 0 To High(FBuildInputs) Do
            Begin
              Editor := SourceEditorManagerIntf.SourceEditorIntfWithFilename(FBuildInputs[I].Path);
              If Assigned(Editor) And (Editor.SourceText <> FBuildInputs[I].Text) Then
                NoteStale('Editor text differs from the saved build input.');
            End;
        End;
    End;
  { Rediscover when observing a completed build: a new higher-priority unit or
    newly created paired resource must also invalidate previous evidence. }
  Evidence := FDependencyEvidence;
  Generation := FBuildGeneration;
  If Value.Done And Not Stale Then
    Begin
      CurrentInputs := Copy(FBuildRoots);
      CaptureAssistantDependencies(CurrentInputs, Evidence, DefineStep);
      If Generation <> FBuildGeneration Then
        Begin
          ErrorText := 'Build changed during dependency discovery.';
          Exit;
        End;
      If DefineStep <> FDefineStep Then NoteStale('CodeTools defines changed.');
      If Length(CurrentInputs) <> Length(FBuildInputs) Then NoteStale('The saved input set changed.');
      For I := 0 To High(CurrentInputs) Do
        Begin
          Found := False;
          For J := 0 To High(FBuildInputs) Do
            If (CurrentInputs[I].Path = FBuildInputs[J].Path) And (CurrentInputs[I].Text = FBuildInputs[J].Text) Then
              Begin
                Found := True;
                Break;
              End;
          If Not Found Then NoteStale('A saved build input no longer matches.');
        End;
      If Identity <> FBuildIdentity Then NoteStale('The work target changed.');
      If Not Assigned(SourceEditorManagerIntf) Then NoteStale('The source editor is unavailable.');
      If Not Stale Then
        Begin
          If AssistantTarget.Modified Then NoteStale('The project or package was modified.');
          If AssistantTarget.ConfigurationStamp <> FBuildMode Then NoteStale('The build configuration changed.');
          For I := 0 To SourceEditorManagerIntf.SourceEditorCount - 1 Do
            Begin
              Editor := SourceEditorManagerIntf.SourceEditors[I];
              If Assigned(Editor) And EditorAffectsBuild(Editor) And (Editor.Modified Or Editor.ModifiedDesign) Then
                NoteStale('An editor that affects the build has unsaved changes.');
            End;
          For I := 0 To High(FBuildInputs) Do
            Begin
              Editor := SourceEditorManagerIntf.SourceEditorIntfWithFilename(FBuildInputs[I].Path);
              If Assigned(Editor) And (Editor.SourceText <> FBuildInputs[I].Text) Then
                NoteStale('Editor text differs from the saved build input.');
            End;
        End;
      { A previously complete scan becoming incomplete cannot retain validity. }
      Root := TJSONObject(GetJSON(FDependencyEvidence));
      Dependency := TJSONObject(GetJSON(Evidence));
      Try
        If Not Root.Get('sourceClosureComplete', False) Then
          Begin
            Dependency.Booleans['sourceClosureComplete'] := False;
            Dependency.Add('initialScanIncomplete', True);
            Evidence := Dependency.AsJSON;
          End
        Else If Not Dependency.Get('sourceClosureComplete', False) Then
          NoteStale('Source coverage is no longer complete.');
      Finally
        Root.Free;
        Dependency.Free;
      End;
    End;
  Root := TJSONObject(GetJSON(AssistantBuildStatusJSON(Value, Stale, StaleReason, Detail)));
  Try
    Dependency := TJSONObject(GetJSON(Evidence));
    Root.Add('dependencies', Dependency);
    I := Root.IndexOfName('dependencyCount');
    If I >= 0 Then Root.Delete(I);
    Root.Add('dependencyCount', Dependency.Get('addedInputs', 0));
    ResultText := Root.AsJSON;
  Finally
    Root.Free;
  End;
  Result := True;
End;

Function TAssistantIDEWorkspace.Identity: String;
Begin
  Result := AssistantTarget.Identity;
End;

Function TAssistantIDEWorkspace.ReadBuffer(Const Path: String;
    Out CanonicalPath, Text, ErrorText: String): Boolean;
Var
  Editor: TSourceEditorInterface;
Begin
  Result := False;
  Text := '';
  CanonicalPath := '';
  ErrorText := '';
  If Not ResolveProjectPath(Path, CanonicalPath, ErrorText) Then Exit;
  If Not Assigned(SourceEditorManagerIntf) Then
    Begin
      ErrorText := 'Source editor manager is unavailable.';
      Exit;
    End;
  Editor := SourceEditorManagerIntf.SourceEditorIntfWithFilename(CanonicalPath);
  If Not Assigned(Editor) Then
    Begin
      Result := ReadDiskText(CanonicalPath, Text, ErrorText);
      Exit;
    End;
  Text := Editor.SourceText;
  Result := True;
End;

{ Every edit reaches the disk before the tool replies, so the agent never leaves unsaved work behind. }
Function TAssistantIDEWorkspace.ReplaceBuffer(Const Path, ExpectedText, NewText: String;
    Out ErrorText: String): Boolean;
Var
  Editor: TSourceEditorInterface;
  EditAt: TPoint;
  DiskText: String;
Begin
  Result := False;
  ErrorText := '';
  If Not AssistantTarget.AllowsWrite(Path) Then
    Begin
      ErrorText := 'Path is outside the selected target write scope.';
      Exit;
    End;
  If Not Assigned(SourceEditorManagerIntf) Then
    Begin
      ErrorText := 'Source editor manager is unavailable.';
      Exit;
    End;
  Editor := SourceEditorManagerIntf.SourceEditorIntfWithFilename(Path);
  If Assigned(Editor) Then
    Begin
      If Not ApplyAssistantEditorText(Editor, ExpectedText, NewText, EditAt, ErrorText) Then Exit;
      If ExpectedText <> NewText Then RevealAssistantEdit(Editor, EditAt);
      Result := SaveEditor(Editor, ErrorText);
      Exit;
    End;
  If IDEOwnedFile(Path) Then
    Begin
      ErrorText := 'The IDE owns project, session and package files; change them through Lazarus.';
      Exit;
    End;
  If Not ReadDiskText(Path, DiskText, ErrorText) Then Exit;
  If DiskText <> ExpectedText Then
    Begin
      ErrorText := 'File changed on disk after it was read; read it again before editing.';
      Exit;
    End;
  If ExpectedText = NewText Then Exit(True);
  Result := WriteDiskText(Path, NewText, ErrorText);
End;

{ Edits are already saved. An open editor that the user changed since is saved only at the exact text read. }
Function TAssistantIDEWorkspace.SaveBuffer(Const Path, ExpectedText: String;
    Out ErrorText: String): Boolean;
Var
  Editor: TSourceEditorInterface;
  DiskText: String;
Begin
  Result := False;
  If Not AssistantTarget.AllowsWrite(Path) Then
    Begin
      ErrorText := 'Path is outside the selected target write scope.';
      Exit;
    End;
  ErrorText := '';
  If Not Assigned(LazarusIDE) Or Not Assigned(SourceEditorManagerIntf) Then
    Begin
      ErrorText := 'Lazarus editor is unavailable.';
      Exit;
    End;
  Editor := SourceEditorManagerIntf.SourceEditorIntfWithFilename(Path);
  If Not Assigned(Editor) Then
    Begin
      Result := ReadDiskText(Path, DiskText, ErrorText) And (DiskText = ExpectedText);
      If Not Result And (ErrorText = '') Then ErrorText := 'File changed on disk before save; read it again.';
      Exit;
    End;
  If Editor.ReadOnly Or (Editor.SourceText <> ExpectedText) Then
    Begin
      ErrorText := 'Buffer changed, closed, or became read-only before save.';
      Exit;
    End;
  { The IDE skips writing an editor that is not modified. }
  Result := SaveEditor(Editor, ErrorText);
End;

Function TAssistantIDEWorkspace.Describe: String;
Begin
  Result := BuildIDEContextBlockLight;
End;
End.
