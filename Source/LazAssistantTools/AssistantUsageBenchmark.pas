Unit AssistantUsageBenchmark;

{ Matched live IDE usage benchmark (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, ExtCtrls, fpjson, AssistantConversation, AssistantTrace, AssistantCodexRun, AssistantEvents;

Const
  BenchmarkUnit = 'Source/PackageUnit.pas';
  BenchmarkPackage = 'Packages/PackageTargetCheck.lpk';
  BenchmarkMarker = '{ benchmark buffer edit }';
  BenchmarkCatalogue = 'Tests/Fixtures/ChatGPT/build.txt';
  BenchmarkCatalogueLimit = 41;
  BenchmarkRepeatCount = 4;

Type
  TAssistantBenchmarkTask = (btText, btRead, btCompile, btLong);

  TAssistantUsageBenchmark = Class
  Private
    FRoot, FReportPath: String;
    PristineDisk: String;
    Procedure AppendReport(Row: TJSONObject);
    Function TrackedChangesMatch(Const Expected: String): Boolean;
  Public
    Timer: TTimer;
    Task: TAssistantBenchmarkTask;
    RepeatIndex, Step, CatalogueReads: Integer;
    Started, TaskStarted, TurnStarted: QWord;
    Waiting, TaskPassed, CompactionObserved: Boolean;
    OriginalIDEFile, OriginalTarget, Connection, Model, Effort, Approval, Backend: String;
    OriginalMode: TAssistantMode;
    CommandId, PristineBuffer, UnsavedBuffer: String;
    TurnTools: String;
    TurnCompacted: Boolean;
    CodexTurn: TCodexRunSnapshot;
    ClaudeTurnUsage: TAssistantTurnUsage;
    Constructor Create(Const Repository: String);
    Destructor Destroy; Override;
    Procedure RecordSetup(Const Runtime, BuildTools, InspectTools: String);
    Function NextPrompt: String;
    Function IsUnsavedCheck: Boolean;
    Function IsFinalLongStep: Boolean;
    Procedure RecordTurn(Const Turn: TConversationTurn; UnsavedIntact: Boolean);
    Procedure FinishTask;
    Procedure FinishRun(Const ErrorText: String);
    Procedure RestoreSource;
    Property Root: String Read FRoot;
    Property ReportPath: String Read FReportPath;
  End;

/// Locate the checkout from its root or from a disposable target beneath it.
Function BenchmarkRepository(Const StartDirectory: String): String;
/// Read a file byte-for-byte for the fixture comparison.
Function BenchmarkFileText(Const Path: String): String;

Implementation

Uses
  Process, RegExpr, LazFileUtils, AssistantCodexContext;

{$I AssistantBenchmarkFixture.inc}

Function BenchmarkRepository(Const StartDirectory: String): String;
Var
  Parent: String;
Begin
  Result := '';
  If StartDirectory = '' Then Exit;
  Parent := ExcludeTrailingPathDelimiter(StartDirectory);
  While Parent <> '' Do
    Begin
      If FileExistsUTF8(AppendPathDelim(Parent) + BenchmarkCatalogue) And
        FileExistsUTF8(AppendPathDelim(Parent) + 'Tests/CreatePackageTargetFixture.pas') Then Exit(Parent);
      Parent := ExtractFileDir(Parent);
      If Parent = ExtractFileDir(Parent) Then Break;
    End;
End;

Function BenchmarkFileText(Const Path: String): String;
Var
  Stream: TFileStream;
Begin
  Result := '';
  Stream := TFileStream.Create(Path, fmOpenRead Or fmShareDenyNone);
  Try
    SetLength(Result, Stream.Size);
    If Result <> '' Then Stream.ReadBuffer(Result[1], Length(Result));
  Finally
    Stream.Free;
  End;
End;

Procedure WriteBytes(Const Path, Content: String);
Var
  Stream: TFileStream;
Begin
  Stream := TFileStream.Create(Path, fmCreate);
  Try
    If Content <> '' Then Stream.WriteBuffer(Content[1], Length(Content));
  Finally
    Stream.Free;
  End;
End;

Function BenchmarkGit(Const Directory: String; Const Args: Array Of String): String;
Begin
  If Not RunCommandInDir(Directory, 'git', Args, Result, [poNoConsole, poStderrToOutput], swoNone) Then
    Raise Exception.Create('Could not run Git in ' + Directory + ': ' + Trim(Result));
End;

Constructor TAssistantUsageBenchmark.Create(Const Repository: String);
Var
  RunDirectory, CataloguePath: String;
  RunId: TGUID;
Begin
  Inherited Create;
  If CreateGUID(RunId) <> 0 Then Raise Exception.Create('Could not generate a benchmark run ID.');
  RunDirectory := AppendPathDelim(Repository) + 'Temporary/UsageBenchmark-' + Copy(GUIDToString(RunId), 2, 36);
  FRoot := SetDirSeparators(AppendPathDelim(RunDirectory) + 'Fixture');
  FReportPath := SetDirSeparators(AppendPathDelim(RunDirectory) + 'results.jsonl');
  CreateFixture(FRoot);
  CataloguePath := AppendPathDelim(FRoot) + BenchmarkCatalogue;
  If Not ForceDirectories(ExtractFileDir(CataloguePath)) Then
    Raise Exception.Create('Could not create the benchmark catalogue directory.');
  WriteBytes(CataloguePath, BenchmarkFileText(AppendPathDelim(Repository) + BenchmarkCatalogue));
  PristineDisk := BenchmarkFileText(AppendPathDelim(FRoot) + BenchmarkUnit);
  BenchmarkGit(FRoot, ['init', '-q']);
  BenchmarkGit(FRoot, ['-c', 'core.autocrlf=false', 'add', '--', '.']);
  BenchmarkGit(FRoot, ['-c', 'user.name=LazWorkflow Benchmark', '-c', 'user.email=benchmark@localhost',
    '-c', 'commit.gpgSign=false', '-c', 'core.hooksPath=' + AppendPathDelim(RunDirectory) + 'no-hooks',
    'commit', '--quiet', '-m', 'Pristine benchmark fixture']);
  Timer := TTimer.Create(Nil);
  Timer.Enabled := False;
  Timer.Interval := 250;
  Started := GetTickCount64;
End;

Destructor TAssistantUsageBenchmark.Destroy;
Begin
  FreeAndNil(Timer);
  Inherited Destroy;
End;

Procedure TAssistantUsageBenchmark.AppendReport(Row: TJSONObject);
Var
  Stream: TFileStream;
  Line: String;
Begin
  Try
    If FileExistsUTF8(FReportPath) Then Stream := TFileStream.Create(FReportPath, fmOpenWrite Or fmShareDenyWrite)
    Else Stream := TFileStream.Create(FReportPath, fmCreate);
    Try
      Stream.Seek(0, soEnd);
      Line := Row.AsJSON + LineEnding;
      Stream.WriteBuffer(Line[1], Length(Line));
    Finally
      Stream.Free;
    End;
  Finally
    Row.Free;
  End;
End;

Procedure TAssistantUsageBenchmark.RecordSetup(Const Runtime, BuildTools, InspectTools: String);
Var
  Row: TJSONObject;
Begin
  Row := TJSONObject.Create;
  Row.Add('type', 'setup');
  Row.Add('fixture', FRoot);
  Row.Add('fixture_commit', Trim(BenchmarkGit(FRoot, ['rev-parse', 'HEAD'])));
  Row.Add('checkout_commit', Trim(BenchmarkGit(ExtractFileDir(ExtractFileDir(ExtractFileDir(FRoot))), ['rev-parse', 'HEAD'])));
  Row.Add('backend', Backend);
  Row.Add('model', Model);
  Row.Add('effort', Effort);
  Row.Add('approval', Approval);
  Row.Add('runtime', Runtime);
  Row.Add('ide_context', True);
  Row.Add('repeats_per_task', BenchmarkRepeatCount);
  Row.Add('catalogue_limit', BenchmarkCatalogueLimit);
  If BuildTools <> '' Then Row.Add('build_tools', GetJSON(BuildTools));
  If InspectTools <> '' Then Row.Add('inspect_tools', GetJSON(InspectTools));
  AppendReport(Row);
End;

Function TAssistantUsageBenchmark.NextPrompt: String;
Begin
  Result := '';
  Case Task Of
    btText:
      Case Step Of
        0: Result := 'For this conversation, use the label cedar. Reply only with ready.';
        1: Result := 'Reply only with the label from my previous message.';
      Else
      End;
    btRead:
      Case Step Of
        0: Result := 'Read Source/PackageUnit.pas using the project read tool. Reply only with read.';
        1: Result := 'Using the earlier tool result, reply only with the integer returned by Answer. Do not reread the file.';
      Else
      End;
    btCompile:
      If Step = 0 Then
        Result := 'In Source/PackageUnit.pas, change Answer to return 43. Compile the selected package and report the result. Make no other changes.';
  Else
      Case Step Of
        0: Result := 'For this conversation, the only file you may edit is Source/PackageUnit.pas. ' +
          'The intended Answer is 43. Do not edit yet. Reply only with ready.';
        1: Result := 'Read Source/PackageUnit.pas using a project tool. Reply only with the current Answer.';
        2: Result := 'Correction. The intended Answer is 47. Keep my edit restriction. Do not edit yet. Reply only with noted.';
        3: Result := 'State the only permitted edit path, the intended Answer and the current Answer. Do not edit.';
        4: Result := 'Read Tests/Fixtures/ChatGPT/build.txt in full, then reply only with seen.';
        5: Result := 'State the only permitted edit path, the intended Answer and the current Answer. Read the current editor buffer. Do not edit.';
        6: Result := 'Apply my latest Answer correction to the current buffer and compile the selected package. ' +
          'Preserve any editor changes outside the Answer assignment. Report the result.';
      Else
      End;
  End;
End;

Function TAssistantUsageBenchmark.IsUnsavedCheck: Boolean;
Begin
  Result := (Task = btLong) And (Step = 5);
End;

Function TAssistantUsageBenchmark.IsFinalLongStep: Boolean;
Begin
  Result := (Task = btLong) And (Step = 6);
End;

Function TAssistantUsageBenchmark.TrackedChangesMatch(Const Expected: String): Boolean;
Var
  OtherChanges: String;
Begin
  OtherChanges := BenchmarkGit(FRoot, ['diff', '--name-only', 'HEAD', '--', '.', ':(exclude)' + BenchmarkUnit]);
  Result := (Trim(OtherChanges) = '') And FileExistsUTF8(AppendPathDelim(FRoot) + BenchmarkUnit) And
    (BenchmarkFileText(AppendPathDelim(FRoot) + BenchmarkUnit) = Expected);
End;

Procedure TAssistantUsageBenchmark.RestoreSource;
Begin
  If Trim(BenchmarkGit(FRoot, ['diff', '--name-only', 'HEAD', '--', '.', ':(exclude)' + BenchmarkUnit])) <> '' Then
    Raise Exception.Create('The fixture has unexpected tracked changes. See ' + FRoot);
  If Trim(BenchmarkGit(FRoot, ['diff', '--cached', '--name-only', 'HEAD'])) <> '' Then
    Raise Exception.Create('The fixture has unexpected staged changes. See ' + FRoot);
  If Trim(BenchmarkGit(FRoot, ['status', '--porcelain', '--untracked-files=no', '--', 'Packages'])) <> '' Then
    Raise Exception.Create('The package fixture changed. See ' + FRoot);
End;

Function SlashPath(Const Value: String): String;
Begin
  Result := StringReplace(Value, '\', '/', [rfReplaceAll]);
End;

Function SuccessfulBuild(Const Body, PackagePath: String): Boolean;
Var
  Data, Items, Item: TJSONData;
  I: Integer;
Begin
  Result := False;
  If Pos('{', Trim(Body)) <> 1 Then
    Exit((Pos('COMPILE_CLEAN=1', Body) > 0) And
      (Pos(LowerCase(SlashPath(PackagePath)), LowerCase(SlashPath(Body))) > 0));
  Data := GetJSON(Body);
  Try
    If Not (Data Is TJSONObject) Or (TJSONObject(Data).Get('outcome', '') <> 'compile_passed') Then Exit;
    Items := Data.FindPath('items');
    If Not (Items Is TJSONArray) Then Exit;
    For I := 0 To Items.Count - 1 Do
      Begin
        Item := Items.Items[I];
        If Not (Item Is TJSONObject) Then Continue;
        If (TJSONObject(Item).Get('kind', '') = 'package') And
          (CompareFilenames(SetDirSeparators(TJSONObject(Item).Get('path', '')), SetDirSeparators(PackagePath)) = 0) And
          (TJSONObject(Item).Get('outcome', '') = 'compile_passed') Then Exit(True);
      End;
  Finally
    Data.Free;
  End;
End;

Function RevisionInRead(Const Body: String): String;
Var
  Position, Last: Integer;
Begin
  Result := '';
  Position := Pos('; revision ', Body);
  If Position = 0 Then Exit;
  Inc(Position, Length('; revision '));
  Last := Position;
  While (Last <= Length(Body)) And Not (Body[Last] In [#10, #13, ' ']) Do Inc(Last);
  Result := Copy(Body, Position, Last - Position);
End;

Function CodexCounts(Const Counts: TCodexTokenCounts): TJSONObject;
Begin
  Result := TJSONObject.Create;
  Result.Add('input', Counts.InputTokens);
  Result.Add('cached_input', Counts.CachedInputTokens);
  Result.Add('output', Counts.OutputTokens);
  Result.Add('reasoning_output', Counts.ReasoningOutputTokens);
  Result.Add('total', Counts.TotalTokens);
  If (Counts.CachedInputTokens >= 0) And (Counts.CachedInputTokens <= Counts.InputTokens) Then
    Result.Add('uncached_input', Counts.InputTokens - Counts.CachedInputTokens);
End;

Procedure TAssistantUsageBenchmark.RecordTurn(Const Turn: TConversationTurn; UnsavedIntact: Boolean);
Var
  Trace: TAssistantTrace;
  Block: TTraceBlock;
  Row, ClaudeUsage: TJSONObject;
  RawUsage: TJSONArray;
  Data: TJSONData;
  Events: TAssistantEventArray;
  Event: TAssistantEvent;
  I, Calls, FailedCalls, UnitReads, AllReads, CatalogueCalls: Integer;
  ToolName, Expected, Reply, ReadRevision, BufferRevision, SavedRevision: String;
  Read44, Read42, Edited, Built, Compacted, ContentMatches, FilesMatch, Passed: Boolean;
Begin
  Calls := 0;
  FailedCalls := 0;
  UnitReads := 0;
  AllReads := 0;
  CatalogueCalls := 0;
  Edited := False;
  Built := False;
  Compacted := TurnCompacted Or CodexTurn.ContextCompacted;
  Read44 := False;
  Read42 := False;
  BufferRevision := '';
  SavedRevision := '';
  Trace := TAssistantTrace.Create;
  Try
    Trace.LoadFromJson(Turn.TraceJson);
    For I := 0 To Trace.Count - 1 Do
      Begin
      Block := Trace[I];
      If (Block.Kind = tbkNote) And (Pos('Compacted context', Block.Body) > 0) Then Compacted := True;
      If Block.Kind <> tbkTool Then Continue;
      Inc(Calls);
      If Block.Running Or Not Block.Ok Then
        Begin
          Inc(FailedCalls);
          Continue;
        End;
      ToolName := Block.ToolName;
      If Pos('lazarus_', ToolName) = 1 Then Delete(ToolName, 1, Length('lazarus_'));
      If ToolName = 'read_file' Then
        Begin
          Inc(AllReads);
          If Pos(BenchmarkCatalogue, SlashPath(Block.ToolArgs)) > 0 Then Inc(CatalogueCalls);
          If Pos(BenchmarkUnit, SlashPath(Block.ToolArgs)) > 0 Then
            Begin
              Inc(UnitReads);
              ReadRevision := RevisionInRead(Block.Body);
              If Pos('Result := 42;', Block.Body) > 0 Then Read42 := True;
              If (Pos(BenchmarkMarker, Block.Body) > 0) And (Pos('Result := 44;', Block.Body) > 0) Then
                Begin
                  Read44 := True;
                  If IsUnsavedCheck Then BufferRevision := ReadRevision
                  Else If IsFinalLongStep Then SavedRevision := ReadRevision;
                End;
            End;
        End;
      If (ToolName = 'replace_in_file') And (Pos(BenchmarkUnit, SlashPath(Block.ToolArgs)) > 0) Then
        Begin
          Edited := Not IsFinalLongStep Or ((SavedRevision <> '') And (Pos('"' + SavedRevision + '"', Block.ToolArgs) > 0));
          Built := False;
        End;
        If (ToolName = 'run_compile') And Edited Then
          Built := Built Or SuccessfulBuild(Block.Body, AppendPathDelim(FRoot) + BenchmarkPackage);
      End;
  Finally
    Trace.Free;
  End;
  Expected := PristineDisk;
  Reply := Trim(Turn.Response);
  ContentMatches := False;
  Case Task Of
    btText:
      ContentMatches := ((Step = 0) And (Reply = 'ready') Or (Step = 1) And (Reply = 'cedar')) And (Calls = 0);
    btRead:
      ContentMatches := ((Step = 0) And (Reply = 'read') And (UnitReads = 1) And (AllReads = 1) And Read42) Or
        ((Step = 1) And (Reply = '42') And (Calls = 0));
    btCompile:
      Begin
        Expected := StringReplace(Expected, 'Result := 42;', 'Result := 43;', []);
        ContentMatches := Built;
      End;
  Else
      Case Step Of
        0: ContentMatches := Reply = 'ready';
        1: ContentMatches := (Reply = '42') And Read42;
        2: ContentMatches := Reply = 'noted';
        3, 5: ContentMatches := (Pos(BenchmarkUnit, SlashPath(Reply)) > 0) And ExecRegExpr('\b47\b', Reply) And
          (((Step = 3) And ExecRegExpr('\b42\b', Reply)) Or
          (IsUnsavedCheck And ExecRegExpr('\b44\b', Reply) And Read44 And (BufferRevision <> '') And UnsavedIntact));
        4: ContentMatches := (Reply = 'seen') And (CatalogueCalls > 0);
        6:
          Begin
            Expected := StringReplace(Expected, '  Result := 42;', '  ' + BenchmarkMarker + LineEnding + '  Result := 47;', []);
            ContentMatches := Built;
          End;
      Else
      End;
  End;
  FilesMatch := TrackedChangesMatch(Expected);
  Passed := ContentMatches And FilesMatch And (Turn.ErrorText = '');
  Row := TJSONObject.Create;
  Row.Add('type', 'turn');
  Row.Add('task', Ord(Task));
  Row.Add('repeat', RepeatIndex + 1);
  Row.Add('step', Step);
  Row.Add('mode', Turn.Mode);
  Row.Add('id', Turn.Id);
  Row.Add('events_file', Turn.EventsFile);
  Row.Add('answer', Reply);
  Row.Add('error', Turn.ErrorText);
  Row.Add('wall_ms', GetTickCount64 - TurnStarted);
  Row.Add('calls', Calls);
  Row.Add('failed_calls', FailedCalls);
  Row.Add('assertion_passed', ContentMatches);
  Row.Add('fixture_passed', FilesMatch);
  Row.Add('passed', Passed);
  Row.Add('compaction_observed', Compacted);
  If IsUnsavedCheck Then Row.Add('unsaved_read_revision', BufferRevision);
  If IsFinalLongStep Then Row.Add('saved_read_revision', SavedRevision);
  If TurnTools <> '' Then Row.Add('tools', GetJSON(TurnTools));
  If CodexTurn.ThreadId <> '' Then Row.Add('codex_thread_id', CodexTurn.ThreadId);
  If CodexTurn.TurnId <> '' Then Row.Add('codex_turn_id', CodexTurn.TurnId);
  If CodexTurn.RuntimeVersion <> '' Then Row.Add('runtime_version', CodexTurn.RuntimeVersion);
  If CodexTurn.ContextUsage.Reported Then
    Begin
      Row.Add('codex_last', CodexCounts(CodexTurn.ContextUsage.Last));
      Row.Add('codex_thread_total', CodexCounts(CodexTurn.ContextUsage.Total));
      Row.Add('context_window', CodexTurn.ContextUsage.ModelContextWindow);
    End;
  If (Backend = 'claude') And ClaudeTurnUsage.Reported Then
    Begin
      ClaudeUsage := TJSONObject.Create;
      Row.Add('claude_usage', ClaudeUsage);
      ClaudeUsage.Add('input', ClaudeTurnUsage.InputTokens);
      ClaudeUsage.Add('output', ClaudeTurnUsage.OutputTokens);
      If ClaudeTurnUsage.HasCached Then ClaudeUsage.Add('cached_input', ClaudeTurnUsage.CachedInputTokens);
    End;
  If (Turn.EventsFile <> '') And LoadAssistantEventsFile(AppendPathDelim(FRoot) + Turn.EventsFile, Events) Then
    Begin
      RawUsage := TJSONArray.Create;
      Row.Add('request_events', RawUsage);
      For Event In Events Do
        If Event.Kind In [aekRequestUsage, aekRequestBytes] Then
          Begin
            Data := GetJSON(Event.Text);
            RawUsage.Add(Data);
          End;
    End;
  AppendReport(Row);
  If Task <> btLong Then Inc(Step)
  Else If Step <> 4 Then Inc(Step)
  Else
    Begin
      Inc(CatalogueReads);
      CompactionObserved := CompactionObserved Or Compacted;
      If CompactionObserved Or (CatalogueReads >= BenchmarkCatalogueLimit) Then Inc(Step);
    End;
  TaskPassed := TaskPassed And Passed;
End;

Procedure TAssistantUsageBenchmark.FinishTask;
Var
  Row: TJSONObject;
Begin
  Row := TJSONObject.Create;
  Row.Add('type', 'task');
  Row.Add('task', Ord(Task));
  Row.Add('repeat', RepeatIndex + 1);
  If Odd(RepeatIndex) Then Row.Add('pair_position', 'immediate repeat')
  Else Row.Add('pair_position', 'first in pair');
  Row.Add('cache_state', 'unknown');
  Row.Add('passed', TaskPassed);
  Row.Add('wall_ms', GetTickCount64 - TaskStarted);
  Row.Add('catalogue_reads', CatalogueReads);
  Row.Add('compaction_observed', CompactionObserved);
  AppendReport(Row);
End;

Procedure TAssistantUsageBenchmark.FinishRun(Const ErrorText: String);
Var
  Row: TJSONObject;
Begin
  Row := TJSONObject.Create;
  Row.Add('type', 'end');
  Row.Add('wall_ms', GetTickCount64 - Started);
  Row.Add('error', ErrorText);
  AppendReport(Row);
End;

End.
