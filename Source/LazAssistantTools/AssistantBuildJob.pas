Unit AssistantBuildJob;

{ Asynchronous saved-input build pilot. A detached worker owns the process;
  an interface snapshot keeps its state alive without IDE callbacks or joins.
  Diagnostics describe observed inputs, not proof of an immutable full build. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils;

Type
  TBuildInput = Record
    Path, Text: String;
  End;
  TBuildInputs = Array Of TBuildInput;
  TBuildJobSnapshot = Record
    Done, Cancelled, InputsUnchanged, OutputTruncated, ProcessStarted: Boolean;
    ExitCode: Integer;
    OutputText, ErrorText, Manifest, JobId, Command, Kind, ParentJobId, ExecutableFingerprint, ReportFormat, ReportJSON,
    PackageResults: String;
    MinimumTests: Integer;
  End;
  IAssistantBuildJob = Interface
    ['{60D8C4B7-37B3-4B1C-89A5-F62B824BF6C8}']
    Procedure Cancel;
    Function Snapshot: TBuildJobSnapshot;
  End;

Function ReadBuildInput(Const Path: String; Out Text, ErrorText: String): Boolean;
Function BuildInputsMatch(Const Inputs: TBuildInputs; Out ErrorText: String): Boolean;
Function AddBuildInput(Var Inputs: TBuildInputs; Const Path: String; Out ErrorText: String): Boolean;
Function AssistantBuildStatusJSON(Const Value: TBuildJobSnapshot; Stale: Boolean; Const StaleReason: String = '';
  Const Detail: String = ''): String;
Function ExecutableFingerprint(Const Path: String; Out Fingerprint, ErrorText: String): Boolean;
Function StartAssistantTest(Const Executable, Directory, BuildId: String; Arguments: TStrings;
    Const Inputs: TBuildInputs; TimeoutMs: Cardinal; Const ExpectedFingerprint: String = ''; Const ReportFormat: String = 'exit-code'; MinimumTests: Integer = 1): IAssistantBuildJob;
Function StartAssistantBuild(Const Executable, ProjectFile, BuildMode: String;
    Const Inputs: TBuildInputs; TimeoutMs: Cardinal = 600000; Const IDEProfile: String = ''; Const WidgetSet: String = ''): IAssistantBuildJob;
/// One program for run_command, in its own session, with no observed inputs. Its Kind is command. Raises on an
/// empty or NUL-containing argument.
Function StartAssistantCommand(Const Executable, Directory: String; Arguments: TStrings; TimeoutMs: Cardinal): IAssistantBuildJob;
/// A command job's status: outcome (running, exited, failed or cancelled), exit code, the command, any error, and
/// the last 48000 characters of its combined output.
Function AssistantCommandStatusJSON(Const Value: TBuildJobSnapshot): String;
{ Packages under Folder, using the same collection as run_compile. PackagePath, when set, must be one of those
  packages. A folder with no package is an error, not a missing-file error. }
Function ResolveFolderPackages(Const Folder, PackagePath: String; Packages: TStrings; Out ErrorText: String): Boolean;
Function StartAssistantFolderBuild(Const Executable, Folder: String; Packages: TStrings; Const Inputs: TBuildInputs;
  TimeoutMs: Cardinal = 600000; Const IDEProfile: String = ''; Const WidgetSet: String = ''): IAssistantBuildJob;
/// True for a file the compiler or lazbuild reads: Pascal sources and includes, form and resource files, and package
/// and project files. Notes, plans, logs and anything under .assistant or .git are not, so an open tab of one never
/// holds a build back.
Function IsCompilerInputFile(Const Path: String): Boolean;

Implementation

Uses
  Process, Pipes, sha1, AssistantProtocol, AssistantBuildDiagnostics, AssistantTestReport, fpjson, jsonparser,
  ProcessSession, LazFileUtils, SafeFileAccess, AssistantProjectPaths;

Function FinishPackageResults(Const Results: String; Const Value: TBuildJobSnapshot): String; Forward;

Type
  TBuildState = Class(TInterfacedObject, IAssistantBuildJob)
  Public
    Lock: TRTLCriticalSection;
    Cancelled: LongInt;
    Value: TBuildJobSnapshot;
    Constructor Create;
    Destructor Destroy; Override;
    Procedure Cancel;
    Function Snapshot: TBuildJobSnapshot;
  End;
  TBuildWorker = Class(TThread)
  Private
    FState: TBuildState;
    FKeepAlive: IAssistantBuildJob;
    FExecutable, FDirectory: String;
    FArguments: TStringList;
    FInputs: TBuildInputs;
    FTimeout: Cardinal;
    FInitial: TBuildJobSnapshot;
    Function InputsMatch: Boolean;
  Public
    Destructor Destroy; Override;
  Protected
    Procedure Execute; Override;
  End;

Destructor TBuildWorker.Destroy;
Begin
  FArguments.Free;
  Inherited Destroy;
End;

Function ExecutableFingerprint(Const Path: String; Out Fingerprint, ErrorText: String): Boolean;
Begin
  Result := False;
  Fingerprint := '';
  ErrorText := '';
  Try
    { FileIsExecutable is the LCL check. On Unix it is access(X_OK) on a regular file. }
    If (Not IsRegularFile(Path, 67108864)) Or (Not FileIsExecutable(Path)) Then
      Begin
        ErrorText := 'Test runner must be an executable regular file of at most 64 MiB.';
        Exit;
      End;
    Fingerprint := SHA1Print(SHA1File(Path));
    Result := True;
  Except On E: Exception Do ErrorText := 'Cannot fingerprint test executable: ' + E.Message;
  End;
End;

Constructor TBuildState.Create;
Begin
  Inherited Create;
  InitCriticalSection(Lock);
  Value.ExitCode := -1;
End;

Destructor TBuildState.Destroy;
Begin
  DoneCriticalSection(Lock);
  Inherited Destroy;
End;

Procedure TBuildState.Cancel;
Begin
  InterlockedExchange(Cancelled, 1);
End;

Function TBuildState.Snapshot: TBuildJobSnapshot;
Begin
  EnterCriticalSection(Lock);
  Try
    Result := Value;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;
Function IsCompilerInputFile(Const Path: String): Boolean;
Const
  Extensions: Array[0..15] Of String = ('.pas', '.pp', '.p', '.lpr', '.dpr', '.inc', '.lfm', '.dfm', '.lrs', '.lrj',
    '.lpk', '.lpi', '.res', '.rc', '.lpg', '.xfm');
Var
  Normal, Extension: String;
  I: Integer;
Begin
  Result := False;
  Normal := '/' + LowerCase(StringReplace(Path, '\', '/', [rfReplaceAll]));
  If (Pos('/.assistant/', Normal) > 0) Or (Pos('/.git/', Normal) > 0) Then
    Exit;
  Extension := LowerCase(ExtractFileExt(Path));
  For I := Low(Extensions) To High(Extensions) Do
    If Extension = Extensions[I] Then
      Exit(True);
End;

Function ReadBuildInput(Const Path: String; Out Text, ErrorText: String): Boolean;
Var
  Stream: TFileStream;
Begin
  Result := False;
  Text := '';
  ErrorText := '';
  Try
    If Not IsRegularFile(Path, -1) Then
      Begin
        ErrorText := 'Build input is missing or not a regular file: ' + Path;
        Exit;
      End;
    Stream := TFileStream.Create(Path, fmOpenRead Or fmShareDenyNone);
    Try
      If Stream.Size > 1048576 Then
        Begin
          ErrorText := 'Build input exceeds 1 MiB: ' + Path;
          Exit;
        End;
      SetLength(Text, Stream.Size);
      If Text <> '' Then Stream.ReadBuffer(Text[1], Length(Text));
    Finally
      Stream.Free;
    End;
    Result := True;
  Except On E: Exception Do ErrorText := 'Cannot read build input ' + Path + ': ' + E.Message;
  End;
End;

Function BuildInputsMatch(Const Inputs: TBuildInputs; Out ErrorText: String): Boolean;
Var
  I: Integer;
  Text: String;
Begin
  Result := False;
  ErrorText := '';
  For I := 0 To High(Inputs) Do
    Begin
      If Not ReadBuildInput(Inputs[I].Path, Text, ErrorText) Then Exit;
      If Text <> Inputs[I].Text Then
        Begin
          ErrorText := 'Observed build input changed: ' + Inputs[I].Path;
          Exit;
        End;
    End;
  Result := True;
End;

Function AddBuildInput(Var Inputs: TBuildInputs; Const Path: String; Out ErrorText: String): Boolean;
Var
  I, Bytes, N: Integer;
  Canonical, Text: String;
Begin
  Result := False;
  ErrorText := '';
  Canonical := ExpandFileName(Path);
  Bytes := 0;
  For I := 0 To High(Inputs) Do
    Begin
      If Inputs[I].Path = Canonical Then Exit(True);
      Inc(Bytes, Length(Inputs[I].Text));
    End;
  If Length(Inputs) >= 512 Then
    Begin
      ErrorText := 'Build snapshot exceeds 512 files.';
      Exit;
    End;
  If Not ReadBuildInput(Canonical, Text, ErrorText) Then Exit;
  If Bytes + Length(Text) > 33554432 Then
    Begin
      ErrorText := 'Build snapshot exceeds 32 MiB.';
      Exit;
    End;
  N := Length(Inputs);
  SetLength(Inputs, N + 1);
  Inputs[N].Path := Canonical;
  Inputs[N].Text := Text;
  Result := True;
End;

Function AssistantBuildStatusJSON(Const Value: TBuildJobSnapshot; Stale: Boolean; Const StaleReason: String;
  Const Detail: String): String;
Var
  Root: TJSONObject;
  Diagnostics, Manifest, SummaryItems: TJSONArray;
  Data: TJSONData;
  Entry: TJSONObject;
  Truncated, ManifestTruncated: Boolean;
  Outcome, Excerpt, Severity, Reason: String;
  I, OtherCount: Integer;
  IncludeManifest: Boolean;
Begin
  Root := TJSONObject.Create;
  Try
    Root.Add('job_id', Value.JobId);
    Root.Add('done', Value.Done);
    Root.Add('exitCode', Value.ExitCode);
    Root.Add('cancelled', Value.Cancelled);
    Root.Add('stale', Stale);
    Reason := StaleReason;
    If Stale And (Reason = '') Then Reason := 'The build evidence is stale.';
    Root.Add('staleReason', Reason);
    Root.Add('verified', False);
    Root.Add('testsRun', (Value.Kind = 'test') And Value.ProcessStarted);
    Root.Add('kind', Value.Kind);
    Root.Add('build_job_id', Value.ParentJobId);
    Root.Add('executableFingerprint', Value.ExecutableFingerprint);
    If Not Value.Done Then Outcome := 'running'
    Else If Value.Cancelled Then Outcome := 'cancelled'
    Else If Stale Then Outcome := 'stale'
    Else If Value.ErrorText <> '' Then Outcome := 'failed'
    Else If Value.Kind = 'test' Then
      Begin
        If Value.ExitCode = 0 Then Outcome := 'test_command_passed'
        Else Outcome := 'test_command_failed';
      End
        Else If Value.ExitCode <> 0 Then Outcome := 'compile_failed'
        Else Outcome := 'compile_passed';
    If Value.ReportJSON <> '' Then
      Begin
        Data := GetJSON(Value.ReportJSON);
        If (Outcome = 'test_command_passed') And Not Data.FindPath('passed').AsBoolean Then Outcome := 'test_report_failed';
        Root.Add('testReport', Data);
      End;
    Root.Add('outcome', Outcome);
    If Value.Kind = 'test' Then
      Root.Add('validationScope', 'Configured process and observed saved inputs/executable. Check testReport when XML reporting is configured; test relevance and compiler/runtime environment are not verified.')
    Else Root.Add('validationScope', 'Observed saved input manifest; check dependencies for CodeTools source coverage. Compiler/linker environment is not frozen. Compilation is not test validation.');
    IncludeManifest := SameText(Detail, 'manifest');
    ManifestTruncated := False;
    I := 0;
    If Value.Manifest <> '' Then
      Begin
        Data := GetJSON(Value.Manifest);
        Try
          I := Data.Count;
          If IncludeManifest Then
            Begin
              Manifest := TJSONArray.Create;
              Root.Add('manifest', Manifest);
              For OtherCount := 0 To Data.Count - 1 Do Manifest.Add(Data.Items[OtherCount].Clone);
            End;
        Finally
          Data.Free;
        End;
      End;
    Root.Add('manifestCount', I);
    Root.Add('manifestTruncated', ManifestTruncated);
    Root.Add('dependencyCount', 0);
    If (Value.Command <> '') And (Length(Value.Command) <= 65536) Then Root.Add('command', GetJSON(Value.Command));
    Root.Add('commandTruncated', Length(Value.Command) > 65536);
    Diagnostics := ParseBuildDiagnostics(Value.OutputText, Value.JobId, Truncated);
    If Value.PackageResults <> '' Then
      Begin
        Data := GetJSON(Value.PackageResults);
        Try
          For I := 0 To Data.Count - 1 Do
            Diagnostics.Insert(I, Data.Items[I].Clone);
        Finally
          Data.Free;
        End;
      End;
    SummaryItems := TJSONArray.Create;
    OtherCount := 0;
    For I := 0 To Diagnostics.Count - 1 Do
      Begin
        If Not (Diagnostics.Items[I] Is TJSONObject) Then Continue;
        Entry := TJSONObject(Diagnostics.Items[I]);
        Severity := LowerCase(Entry.Get('severity', ''));
        If (Severity = '') Or (Severity = 'error') Or (Severity = 'fatal') Or (OtherCount < 20) Then
          Begin
            If (Severity <> '') And (Severity <> 'error') And (Severity <> 'fatal') Then Inc(OtherCount);
            SummaryItems.Add(Entry.Clone);
          End
        Else
          Truncated := True;
      End;
    Diagnostics.Free;
    Root.Add('items', SummaryItems);
    Root.Add('diagnosticsTruncated', Truncated);
    Root.Add('outputTruncated', Value.OutputTruncated);
    Excerpt := Value.OutputText;
    If Length(Excerpt) > 400 Then
      Begin
        Excerpt := Copy(Excerpt, Length(Excerpt) - 399, 400);
        While (Excerpt <> '') And ((Byte(Excerpt[1]) And $C0) = $80) Do Delete(Excerpt, 1, 1);
      End;
    Root.Add('logExcerptTruncated', Length(Value.OutputText) > 48000);
    Root.Add('diagnostics', Excerpt);
    Root.Add('error', Value.ErrorText);
    Result := Root.AsJSON;
  Finally
    Root.Free;
  End;
End;

Function TBuildWorker.InputsMatch: Boolean;
Var
  Note, Fingerprint: String;
Begin
  Result := (InterlockedCompareExchange(FState.Cancelled, 0, 0) = 0) And BuildInputsMatch(FInputs, Note);
  If Result And (FInitial.Kind = 'test') Then
    Result := ExecutableFingerprint(FExecutable, Fingerprint, Note) And (Fingerprint = FInitial.ExecutableFingerprint);
End;

Procedure TBuildWorker.Execute;
Var
  P: TProcess;
  Value: TBuildJobSnapshot;
  Deadline, LastPublish: QWord;
  I, N, Budget: Integer;
  Buf: Array[0..8191] Of Char;
  Part, StartError: String;
  Procedure Publish;
  Begin
    EnterCriticalSection(FState.Lock);
    Try
      FState.Value := Value;
    Finally
      LeaveCriticalSection(FState.Lock);
    End;
    LastPublish := GetTickCount64;
  End;
  Procedure Drain(Pipe: TInputPipeStream);
  Begin
    Budget := 65536;
    While (Pipe.NumBytesAvailable > 0) And (Budget > 0) Do
      Begin
        N := Pipe.NumBytesAvailable;
        If N > SizeOf(Buf) Then N := SizeOf(Buf);
        N := Pipe.Read(Buf, N);
        If N <= 0 Then Break;
        Dec(Budget, N);
        If Length(Value.OutputText) + N > 1048576 Then Value.OutputTruncated := True;
        If Length(Value.OutputText) < 1048576 Then
          Begin
            SetString(Part, PChar(@Buf[0]), N);
            Value.OutputText := Value.OutputText + Copy(Part, 1, 1048576 - Length(Value.OutputText));
          End;
      End;
  End;
Begin
  P := Nil;
  Value := FInitial;
  LastPublish := 0;
  Try
    Try
      { Windows runs it too: TerminateSession ends the whole tree there, and arguments are quoted for its runtime. }
      {$IF NOT DEFINED(LINUX) AND NOT DEFINED(WINDOWS)}
      Raise Exception.Create('Asynchronous build pilot currently supports Linux and Windows only.');
      {$ENDIF}
      Value.Manifest := '[';
      For I := 0 To High(FInputs) Do
        Begin
          If I > 0 Then Value.Manifest := Value.Manifest + ',';
          Value.Manifest := Value.Manifest + '{"path":"' + JsonEscapeText(FInputs[I].Path) +
            '","sha1":"' + SHA1Print(SHA1String(FInputs[I].Text)) + '"}';
        End;
      Value.Manifest := Value.Manifest + ']';
      Publish;
      If Not InputsMatch Then Raise Exception.Create('Build inputs changed or are not saved; build not started.');
      P := TProcess.Create(Nil);
      P.Executable := FExecutable;
      P.CurrentDirectory := FDirectory;
      P.Options := [poUsePipes, poStderrToOutPut];
      {$IFDEF WINDOWS}
      { No console window for each compile or command. }
      P.Options := P.Options + [poNoConsole];
      {$ENDIF}
      { A quote or trailing backslash in an argument must reach the program unchanged on Windows. }
      If Not AssignProcessArguments(P, FArguments, StartError) Then
        Raise Exception.Create(StartError);
      If Not StartInOwnSession(P) Then
        Raise Exception.Create('Unable to start the build in its own session.');
      PreferBackgroundPriority(P);
      { The 1 KB default stalls a chatty compiler until the next poll. }
      P.PipeBufferSize := 1048576;
      P.Execute;
      Value.ProcessStarted := True;
      Publish;
      Deadline := GetTickCount64 + FTimeout;
      Repeat
        Drain(P.Output);
        If GetTickCount64 - LastPublish >= 100 Then Publish;
        Value.Cancelled := (InterlockedCompareExchange(FState.Cancelled, 0, 0) <> 0) Or ProcessStopRequested;
        If Value.Cancelled Then Break;
        If Value.OutputTruncated Then
          Begin
            Value.ErrorText := 'Process output exceeded 1 MiB and was stopped.';
            Break;
          End;
        If GetTickCount64 >= Deadline Then
          Begin
            If Value.Kind = 'command' Then
              Value.ErrorText := 'The command timed out.'
            Else
              Value.ErrorText := 'Build/test command timed out.';
            Break;
          End;
        If Not P.Running And (P.Output.NumBytesAvailable = 0) Then Break;
        Sleep(5);
      Until False;
      If Not P.Running Then Value.ExitCode := P.ExitCode;
      Value.InputsUnchanged := InputsMatch;
      If Not Value.InputsUnchanged And (Value.ErrorText = '') And Not Value.Cancelled Then
        Value.ErrorText := 'Observed inputs or test executable changed during execution; results are stale.';
    Except
      On E: Exception Do Value.ErrorText := E.Message;
    End;
  Finally
    If Assigned(P) Then
      Begin
        { Kill the owned group even if the compiler parent has already exited. }
        TerminateSession(P);
        P.Free;
      End;
    Value.Cancelled := InterlockedCompareExchange(FState.Cancelled, 0, 0) <> 0;
    If (Value.Kind = 'test') And (Value.ReportFormat = 'fpcunit-xml') Then
      Value.ReportJSON := ParseFPCUnitReport(Value.OutputText, Value.OutputTruncated, Value.MinimumTests);
    If Value.PackageResults <> '' Then
      Value.PackageResults := FinishPackageResults(Value.PackageResults, Value);
    Value.Done := True;
    EnterCriticalSection(FState.Lock);
    Try
      FState.Value := Value;
    Finally
      LeaveCriticalSection(FState.Lock);
    End;
    FKeepAlive := Nil;
  End;
End;

Function FinishPackageResults(Const Results: String; Const Value: TBuildJobSnapshot): String;
Var
  Data: TJSONData;
  I: Integer;
  Outcome: String;
Begin
  Result := Results;
  If Value.Cancelled Then
    Outcome := 'cancelled'
  Else If (Value.ExitCode = 0) And (Value.ErrorText = '') Then
    Outcome := 'compile_passed'
  Else
    Outcome := 'compile_failed';
  Data := GetJSON(Results);
  Try
    For I := 0 To Data.Count - 1 Do
      TJSONObject(Data.Items[I]).Add('outcome', Outcome);
    Result := Data.AsJSON;
  Finally
    Data.Free;
  End;
End;

Function PackageListJSON(Packages: TStrings): String;
Var
  List: TJSONArray;
  Item: TJSONObject;
  I: Integer;
Begin
  List := TJSONArray.Create;
  Try
    For I := 0 To Packages.Count - 1 Do
      Begin
        Item := TJSONObject.Create;
        Item.Add('kind', 'package');
        Item.Add('path', Packages[I]);
        List.Add(Item);
      End;
    Result := List.AsJSON;
  Finally
    List.Free;
  End;
End;

Function PathIsInsideFolder(Const Folder, Candidate: String): Boolean;
Var
  Root, Full: String;
Begin
  Root := IncludeTrailingPathDelimiter(ExpandFileName(Folder));
  Full := ExpandFileName(Candidate);
  Result := (Full <> '') And (CompareFilenames(Copy(Full, 1, Length(Root)), Root) = 0) And
    (CompareFilenames(ExcludeTrailingPathDelimiter(Full), ExcludeTrailingPathDelimiter(Root)) <> 0);
End;

Function ResolveFolderPackages(Const Folder, PackagePath: String; Packages: TStrings; Out ErrorText: String): Boolean;
Var
  All: TStringList;
  I: Integer;
  Root, Requested: String;
Begin
  Result := False;
  ErrorText := '';
  Packages.Clear;
  Root := ExcludeTrailingPathDelimiter(ExpandFileName(Trim(Folder)));
  If (Root = '') Or Not DirectoryExistsUTF8(Root) Then
    Begin
      ErrorText := 'Folder target was not found: ' + Folder;
      Exit;
    End;
  All := TStringList.Create;
  Try
    CollectFolderCompileFiles(Root, All);
    For I := All.Count - 1 DownTo 0 Do
      If CompareText(ExtractFileExt(All[I]), '.lpk') <> 0 Then
        All.Delete(I);
    If All.Count = 0 Then
      Begin
        ErrorText := 'No Lazarus package (.lpk) found under the target folder.';
        Exit;
      End;
    If Trim(PackagePath) = '' Then
      Begin
        Packages.AddStrings(All);
        Exit(True);
      End;
    If FilenameIsAbsolute(PackagePath) Then
      Requested := ExpandFileName(PackagePath)
    Else
      Requested := ExpandFileName(IncludeTrailingPathDelimiter(Root) + PackagePath);
    If CompareText(ExtractFileExt(Requested), '.lpk') <> 0 Then
      Begin
        ErrorText := 'package must be a Lazarus package (.lpk) inside the target folder.';
        Exit;
      End;
    If Not PathIsInsideFolder(Root, Requested) Then
      Begin
        ErrorText := 'package is outside the target folder: ' + PackagePath;
        Exit;
      End;
    For I := 0 To All.Count - 1 Do
      If CompareFilenames(All[I], Requested) = 0 Then
        Begin
          Packages.Add(All[I]);
          Exit(True);
        End;
    ErrorText := 'package is not a package of this folder target: ' + PackagePath;
  Finally
    All.Free;
  End;
End;

Function StartCommand(Const Executable, Directory, Kind, ParentJobId, ExpectedFingerprint, ReportFormat: String; MinimumTests: Integer; Arguments: TStrings;
    Const Inputs: TBuildInputs; TimeoutMs: Cardinal; PackagePaths: TStrings = Nil): IAssistantBuildJob;
Var
  State: TBuildState;
  Worker: TBuildWorker;
  Id: TGuid;
  Command: TJSONObject;
  Args: TJSONArray;
  I: Integer;
  Note: String;
Begin
  For I := 0 To Arguments.Count - 1 Do
    If (Arguments[I] = '') Or (Pos(#0, Arguments[I]) > 0) Then
      Raise Exception.Create('Empty or NUL-containing process arguments are unsupported.');
    If CreateGUID(Id) <> 0 Then Raise Exception.Create('Cannot create job identity.');
  State := TBuildState.Create;
  Result := State;
  State.Value.JobId := GUIDToString(Id);
  State.Value.ReportFormat := ReportFormat;
  State.Value.MinimumTests := MinimumTests;
  State.Value.Kind := Kind;
  State.Value.ParentJobId := ParentJobId;
  If (Kind = 'test') And Not ExecutableFingerprint(Executable, State.Value.ExecutableFingerprint, Note) Then
    Raise Exception.Create(Note);
  If (ExpectedFingerprint <> '') And (State.Value.ExecutableFingerprint <> ExpectedFingerprint) Then
    Raise Exception.Create('Test executable changed after approval.');
  Command := TJSONObject.Create;
  Try
    Command.Add('executable', Executable);
    Command.Add('workingDirectory', Directory);
    Args := TJSONArray.Create;
    For I := 0 To Arguments.Count - 1 Do Args.Add(Arguments[I]);
    Command.Add('arguments', Args);
    State.Value.Command := Command.AsJSON;
  Finally
    Command.Free;
  End;
  Worker := TBuildWorker.Create(True);
  Worker.FreeOnTerminate := True;
  Worker.FState := State;
  Worker.FKeepAlive := Result;
  Worker.FExecutable := Executable;
  Worker.FDirectory := Directory;
  Worker.FArguments := TStringList.Create;
  Worker.FArguments.Assign(Arguments);
  Worker.FInputs := Copy(Inputs);
  Worker.FTimeout := TimeoutMs;
  If Assigned(PackagePaths) And (PackagePaths.Count > 0) Then
    State.Value.PackageResults := PackageListJSON(PackagePaths);
  Worker.FInitial := State.Value;
  Worker.Start;
End;

Function StartAssistantTest(Const Executable, Directory, BuildId: String; Arguments: TStrings;
    Const Inputs: TBuildInputs; TimeoutMs: Cardinal; Const ExpectedFingerprint, ReportFormat: String; MinimumTests: Integer): IAssistantBuildJob;
Begin
  Result := StartCommand(Executable, Directory, 'test', BuildId, ExpectedFingerprint, ReportFormat, MinimumTests, Arguments, Inputs, TimeoutMs);
End;

Function StartAssistantCommand(Const Executable, Directory: String; Arguments: TStrings; TimeoutMs: Cardinal): IAssistantBuildJob;
Var
  NoInputs: TBuildInputs;
Begin
  NoInputs := Nil;
  Result := StartCommand(Executable, Directory, 'command', '', '', 'exit-code', 0, Arguments, NoInputs, TimeoutMs);
End;

Function AssistantCommandStatusJSON(Const Value: TBuildJobSnapshot): String;
Const
  MaxOutputChars = 48000;
Var
  Root: TJSONObject;
  Outcome, Output: String;
  Truncated: Boolean;
Begin
  If Not Value.Done Then
    Outcome := 'running'
  Else If Value.Cancelled Then
    Outcome := 'cancelled'
  Else If Value.ErrorText <> '' Then
    Outcome := 'failed'
  Else
    Outcome := 'exited';
  Output := Value.OutputText;
  Truncated := Value.OutputTruncated;
  If Length(Output) > MaxOutputChars Then
    Begin
      { The end of the output carries the result and the errors, so keep that and cut at a character boundary. }
      Output := Copy(Output, Length(Output) - MaxOutputChars + 1, MaxOutputChars);
      While (Output <> '') And ((Byte(Output[1]) And $C0) = $80) Do
        Delete(Output, 1, 1);
      Truncated := True;
    End;
  Root := TJSONObject.Create;
  Try
    Root.Add('job_id', Value.JobId);
    Root.Add('done', Value.Done);
    Root.Add('outcome', Outcome);
    Root.Add('exit_code', Value.ExitCode);
    If (Value.Command <> '') And (Length(Value.Command) <= 65536) Then
      Root.Add('command', GetJSON(Value.Command));
    Root.Add('error', Value.ErrorText);
    Root.Add('output_truncated', Truncated);
    Root.Add('output', Output);
    Result := Root.AsJSON;
  Finally
    Root.Free;
  End;
End;

Function StartAssistantBuild(Const Executable, ProjectFile, BuildMode: String;
    Const Inputs: TBuildInputs; TimeoutMs: Cardinal; Const IDEProfile, WidgetSet: String): IAssistantBuildJob;
Var
  Arguments: TStringList;
Begin
  Arguments := TStringList.Create;
  Try
    If IDEProfile <> '' Then Arguments.Add('--pcp=' + IDEProfile);
    If WidgetSet <> '' Then Arguments.Add('--widgetset=' + WidgetSet);
    If BuildMode <> '' Then Arguments.Add('--build-mode=' + BuildMode);
    Arguments.Add(ProjectFile);
    Result := StartCommand(Executable, ExtractFilePath(ProjectFile), 'build', '', '', 'exit-code', 1, Arguments, Inputs, TimeoutMs);
  Finally
    Arguments.Free;
  End;
End;

Function StartAssistantFolderBuild(Const Executable, Folder: String; Packages: TStrings; Const Inputs: TBuildInputs;
  TimeoutMs: Cardinal; Const IDEProfile: String; Const WidgetSet: String): IAssistantBuildJob;
Var
  Arguments: TStringList;
  I: Integer;
Begin
  If Not Assigned(Packages) Or (Packages.Count = 0) Then
    Raise Exception.Create('No Lazarus package (.lpk) found under the target folder.');
  Arguments := TStringList.Create;
  Try
    If IDEProfile <> '' Then Arguments.Add('--pcp=' + IDEProfile);
    If WidgetSet <> '' Then Arguments.Add('--widgetset=' + WidgetSet);
    For I := 0 To Packages.Count - 1 Do
      Arguments.Add(Packages[I]);
    Result := StartCommand(Executable, ExcludeTrailingPathDelimiter(ExpandFileName(Folder)), 'build', '', '', 'exit-code', 1,
      Arguments, Inputs, TimeoutMs, Packages);
  Finally
    Arguments.Free;
  End;
End;
End.
