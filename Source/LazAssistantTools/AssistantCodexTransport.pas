Unit AssistantCodexTransport;

{ Single-owner, nonblocking JSONL process transport. Use from a worker, never
  the IDE thread. Cancel is the only method callable from another thread.
  Codex's app-server and a long-lived Claude Code process both use it. ProgramName goes into every error text, and
  the default keeps Codex's texts, which recovery matches, unchanged.
  Linux and macOS share the Unix pipe loop. Windows writes through one overlapped
  named pipe so Poll does not block, and the child still has a blocking stdin.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, Process, ProcessSession;

Const
  CodexMaxFrameBytes = 1048576;
  { The child's output pipe. Large enough that it writes ahead while the owner sleeps between polls. }
  TransportPipeBufferBytes = 1048576;
  CodexMaxQueueBytes = 4194304;
  CodexMaxQueueFrames = 256;

Type
  TAssistantCodexTransport = Class
  Private
    FProcess: TProcess;
    FIncoming, FOutgoing: TStringList;
    FBuffer, FError, FStderrTail: String;
    { Bytes of FBuffer in use. FBuffer grows by doubling, so a long line is not copied again for every read. }
    FBufferUsed: Integer;
    FReadBytes, FWriteBytes, FWriteOffset: Integer;
    FCancel: LongInt;
    FCancelReason: String;
    FWriteStarted: QWord;
    FWriteTimeout: Cardinal;
    FOwner: TThreadID;
    FExitCode: Integer;
    FWriteSlot: TPipeWriteSlot;
    FName: String;
    FMaxFrameBytes, FMaxQueueBytes, FIncomingAllowance: Integer;
    {$IFDEF WINDOWS}
    FInputHandle: THandle;
    {$ENDIF}
    Procedure CheckOwner;
    Function InputHandle: THandle;
    Procedure Fail(Const Reason: String);
    Procedure AcceptBytes(Const Bytes: String);
    Procedure Drain;
    Procedure Flush;
  Public
    Constructor Create(WriteTimeoutMs: Cardinal = 10000; Const ProgramName: String = 'Codex';
      MaxFrameBytes: Integer = CodexMaxFrameBytes; MaxQueueBytes: Integer = CodexMaxQueueBytes);
    Destructor Destroy; Override;
    Function Start(Const Executable, WorkingDirectory: String; Args: TStrings;
      Environment: TStrings = Nil): Boolean;
    Function Queue(Const JsonLine: String): Boolean;
    Procedure Poll;
    Function TakeFrame(Out Frame: String): Boolean;
    { Reason is used when this owner calls Cancel. An empty reason stays the user-cancel text. }
    Procedure Cancel(Const Reason: String = '');
    Procedure Stop;
    Function Running: Boolean;
    { Extra space for one encoded image in a response and its receive queue. }
    Property IncomingAllowance: Integer Read FIncomingAllowance Write FIncomingAllowance;
    Property LastError: String Read FError;
    Property ExitCode: Integer Read FExitCode;
    { The last 4 KB of standard error, for classification. Never shown as it is. }
    Property StderrTail: String Read FStderrTail;
  End;

Implementation

Uses
  AssistantCodexDiagnostics;

Constructor TAssistantCodexTransport.Create(WriteTimeoutMs: Cardinal; Const ProgramName: String;
  MaxFrameBytes, MaxQueueBytes: Integer);
Begin
  Inherited Create;
  FName := ProgramName;
  FMaxFrameBytes := MaxFrameBytes;
  FMaxQueueBytes := MaxQueueBytes;
  FOwner := GetCurrentThreadID;
  FIncoming := TStringList.Create;
  FOutgoing := TStringList.Create;
  FWriteTimeout := WriteTimeoutMs;
  FExitCode := -1;
End;

Destructor TAssistantCodexTransport.Destroy;
Begin
  Stop;
  FIncoming.Free;
  FOutgoing.Free;
  Inherited Destroy;
End;

Procedure TAssistantCodexTransport.CheckOwner;
Begin
  If GetCurrentThreadID <> FOwner Then
    Raise Exception.Create(FName + ' transport must be used by its owning worker.');
End;

Function TAssistantCodexTransport.InputHandle: THandle;
Begin
  Result := 0;
  {$IFDEF WINDOWS}
  Result := FInputHandle;
  {$ELSE}
  If Assigned(FProcess) And Assigned(FProcess.Input) Then Result := FProcess.Input.Handle;
  {$ENDIF}
End;

Function TAssistantCodexTransport.Start(Const Executable, WorkingDirectory: String;
    Args: TStrings; Environment: TStrings): Boolean;
Var
  StartFailure, ArgumentError: String;
  { Startup diagnostics. Stage contains only fixed labels. }
  Stage: String;
{$IFDEF WINDOWS}
  ReadHandle: THandle;
  PipeError: String;
{$ENDIF}
Begin
  CheckOwner;
  Stop;
  FError := '';
  FStderrTail := '';
  FExitCode := -1;
  InterlockedExchange(FCancel, 0);
  StartFailure := 'Unable to start the ' + FName + ' runtime or configure its pipes.';
  FIncoming.Clear;
  FOutgoing.Clear;
  FBuffer := '';
  FBufferUsed := 0;
  FReadBytes := 0;
  FWriteBytes := 0;
  FWriteOffset := 1;
  Result := False;
  {$IFDEF WINDOWS}
  ReadHandle := 0;
  {$ENDIF}
  Try
    Stage := 'process configuration';
    FProcess := TProcess.Create(Nil);
    FProcess.Executable := Executable;
    FProcess.CurrentDirectory := WorkingDirectory;
    { Quoted by the C runtime rules on Windows: TProcess's own quoting splits an argument that holds a quote. }
    Stage := 'argument preparation';
    If Not AssignProcessArguments(FProcess, Args, ArgumentError) Then
      Raise Exception.Create(ArgumentError);
    If Assigned(Environment) Then FProcess.Environment.Assign(Environment);
    {$IFDEF WINDOWS}
    FProcess.Options := [poUsePipes, poNoConsole];
    {$ELSE}
    FProcess.Options := [poUsePipes];
    {$ENDIF}
    Stage := 'session setup';
    If Not StartInOwnSession(FProcess) Then
      Raise Exception.Create(StartFailure);
    {$IFDEF WINDOWS}
    { After Options and StartInOwnSession: both reset every descriptor to a pipe. }
    Stage := 'input pipe setup';
    If Not CreateChildInputPipe(FInputHandle, ReadHandle, FMaxFrameBytes + 16, PipeError) Then
      Raise Exception.Create(StartFailure);
    Stage := 'write event creation';
    PreparePipeWrite(FWriteSlot);
    If FWriteSlot.Event = 0 Then
      RaiseLastOSError;
    Stage := 'pipe descriptor setup';
    FProcess.InputDescriptor.IOType := iotHandle;
    FProcess.InputDescriptor.CustomHandle := ReadHandle;
    FProcess.InputDescriptor.CustomHandleIsInheritable := True;
    ReadHandle := 0;
    {$ENDIF}
    PreferBackgroundPriority(FProcess);
    { TProcess's default is 1 KB. With it the child stalls after each kilobyte until the next poll, which on Windows
      can be 15 ms away, so a large line arrived at about 100 KB/s. }
    FProcess.PipeBufferSize := TransportPipeBufferBytes;
    Stage := 'process launch';
    FProcess.Execute;
    {$IFNDEF WINDOWS}
    Stage := 'nonblocking pipe setup';
    If Not SetPipeNonBlocking(FProcess.Input.Handle) Then
      Raise Exception.Create('Nonblocking pipe setup failed');
    { Darwin marks the write end so a dead child returns EPIPE. Linux has no such flag; the write masks SIGPIPE. }
    SetPipeNoSignal(FProcess.Input.Handle);
    {$ENDIF}
    Result := True;
  Except
    { Never expose environment or process output in errors. }
    On E: Exception Do
      Begin
        {$IFDEF WINDOWS}
        ClosePipeHandle(ReadHandle);
        {$ENDIF}
        { Begin startup diagnostics. Never copy exception messages or process data. }
        StartFailure := StartFailure + ' Failed at ' + Stage + ' (' + E.ClassName + ').';
        If E Is EOSError Then
          StartFailure := StartFailure + ' OS error ' + IntToStr(EOSError(E).ErrorCode) + '.';
        If ArgumentError <> '' Then
          StartFailure := StartFailure + ' ' + ArgumentError;
        {$IFDEF WINDOWS}
        If PipeError <> '' Then
          StartFailure := StartFailure + ' ' + PipeError;
        {$ENDIF}
        { End startup diagnostics. }
        Fail(StartFailure);
      End;
  End;
End;

Procedure TAssistantCodexTransport.Stop;
Begin
  CheckOwner;
  {$IFDEF WINDOWS}
  ReleasePipeWrite(FInputHandle, FWriteSlot);
  ClosePipeHandle(FInputHandle);
  {$ENDIF}
  If Assigned(FProcess) Then
    Begin
      TerminateSession(FProcess);
      If Not FProcess.Running Then FExitCode := FProcess.ExitCode;
      FreeAndNil(FProcess);
    End;
  FOutgoing.Clear;
  FWriteBytes := 0;
  FWriteOffset := 1;
End;

Procedure TAssistantCodexTransport.Fail(Const Reason: String);
Begin
  FError := Reason;
  Stop;
End;

Procedure TAssistantCodexTransport.Cancel(Const Reason: String);
Begin
  { The owner thread sets the reason before the flag. Poll reads both. }
  If Reason <> '' Then FCancelReason := Reason;
  InterlockedExchange(FCancel, 1);
End;

Function TAssistantCodexTransport.Running: Boolean;
Begin
  CheckOwner;
  Result := Assigned(FProcess) And FProcess.Running;
End;

Function TAssistantCodexTransport.Queue(Const JsonLine: String): Boolean;
Begin
  CheckOwner;
  Result := False;
  If FError <> '' Then Exit;
  If Not Running Then
    Begin
      If Assigned(FProcess) Then Fail(FName + ' runtime exited. Exit status ' + IntToStr(FProcess.ExitCode) + '.');
      Exit;
    End;
  If (Length(JsonLine) > FMaxFrameBytes) Or (Pos(#10, JsonLine) > 0) Or
    (Pos(#13, JsonLine) > 0) Or (JsonLine = '') Then
      Begin
        Fail('Invalid or oversized outgoing ' + FName + ' frame.');
        Exit;
      End;
  If (FOutgoing.Count >= CodexMaxQueueFrames) Or
    (Length(JsonLine) + 1 > FMaxQueueBytes - FWriteBytes) Then
      Begin
        Fail(FName + ' outgoing queue limit exceeded.');
        Exit;
      End;
  If FOutgoing.Count = 0 Then FWriteStarted := 0;
  FOutgoing.Add(JsonLine + #10);
  Inc(FWriteBytes, Length(JsonLine) + 1);
  Result := True;
End;

{ Splits at each line feed and appends whole runs into a buffer that grows by doubling. A picture can make one line
  megabytes long; growing the string for each read copied it again every time. }
Procedure TAssistantCodexTransport.AcceptBytes(Const Bytes: String);
Var
  RunStart, RunEnd, Count, Capacity: Integer;
  Frame: String;
Begin
  RunStart := 1;
  While RunStart <= Length(Bytes) Do
    Begin
      RunEnd := RunStart;
      While (RunEnd <= Length(Bytes)) And (Bytes[RunEnd] <> #10) Do
        Inc(RunEnd);
      Count := RunEnd - RunStart;
      If FBufferUsed + Count > FMaxFrameBytes + FIncomingAllowance Then
        Begin
          Fail('Oversized incoming ' + FName + ' frame.');
          Exit;
        End;
      If Count > 0 Then
        Begin
          If FBufferUsed + Count > Length(FBuffer) Then
            Begin
              Capacity := Length(FBuffer) * 2;
              If Capacity < FBufferUsed + Count Then
                Capacity := FBufferUsed + Count;
              If Capacity < 4096 Then
                Capacity := 4096;
              SetLength(FBuffer, Capacity);
            End;
          Move(Bytes[RunStart], FBuffer[FBufferUsed + 1], Count);
          Inc(FBufferUsed, Count);
        End;
      If RunEnd > Length(Bytes) Then
        Exit;
      { A line feed ends the frame. }
      If (FBufferUsed > 0) And (FBuffer[FBufferUsed] = #13) Then
        Dec(FBufferUsed);
      If FBufferUsed > 0 Then
        Begin
          If (FIncoming.Count >= CodexMaxQueueFrames) Or
            (FBufferUsed > FMaxQueueBytes + FIncomingAllowance - FReadBytes) Then
              Begin
                Fail(FName + ' incoming queue limit exceeded.');
                Exit;
              End;
          Frame := Copy(FBuffer, 1, FBufferUsed);
          FIncoming.Add(Frame);
          Inc(FReadBytes, FBufferUsed);
        End;
      FBufferUsed := 0;
      { A large line's buffer is not kept for the small lines after it. }
      If Length(FBuffer) > 1048576 Then
        FBuffer := '';
      RunStart := RunEnd + 1;
    End;
End;

Procedure TAssistantCodexTransport.Drain;
Var
  Buf: Array[0..8191] Of Char;
  N, Budget: Integer;
  Bytes: String;
Begin
  Budget := 65536;
  While Assigned(FProcess) And (FProcess.Output.NumBytesAvailable > 0) And (Budget > 0) Do
    Begin
      N := FProcess.Output.NumBytesAvailable;
      If N > SizeOf(Buf) Then N := SizeOf(Buf);
      N := FProcess.Output.Read(Buf, N);
      If N <= 0 Then Break;
      SetString(Bytes, PChar(@Buf[0]), N);
      AcceptBytes(Bytes);
      Dec(Budget, N);
    End;
  { Keep a bounded private tail for classification only. Never publish raw stderr. }
  Budget := 65536;
  While Assigned(FProcess) And (FProcess.Stderr.NumBytesAvailable > 0) And (Budget > 0) Do
    Begin
      N := FProcess.Stderr.NumBytesAvailable;
      If N > SizeOf(Buf) Then N := SizeOf(Buf);
      N := FProcess.Stderr.Read(Buf, N);
      If N <= 0 Then Break;
      SetString(Bytes, PChar(@Buf[0]), N);
      FStderrTail := FStderrTail + Bytes;
      If Length(FStderrTail) > 4096 Then Delete(FStderrTail, 1, Length(FStderrTail) - 4096);
      Dec(Budget, N);
    End;
End;

Procedure TAssistantCodexTransport.Flush;
Var
  N: Integer;
  Frame, PipeError: String;
  Closed, Again: Boolean;
Begin
  If (FOutgoing.Count = 0) Or Not Assigned(FProcess) Then Exit;
  Frame := FOutgoing[0];
  { Unix: a dead child must not raise SIGPIPE. Windows: one overlapped write, so this poll does not wait. }
  If Not WritePipeNoBlock(InputHandle, Frame[FWriteOffset], Length(Frame) - FWriteOffset + 1, FWriteSlot, N, Closed,
    Again, PipeError) Then
    Begin
      If (PipeError = '') Or (PipeError = 'Unable to protect the pipe write.') Then
        Fail('Unable to protect ' + FName + ' pipe write.')
      Else
        Fail(PipeError);
      Exit;
    End;
  If Again Then
    Begin
      If FWriteStarted = 0 Then FWriteStarted := GetTickCount64
      Else If GetTickCount64 - FWriteStarted >= FWriteTimeout Then
        Fail(FName + ' stdin write timed out. Elapsed ' + UIntToStr(GetTickCount64 - FWriteStarted) +
          ' ms, limit ' + IntToStr(FWriteTimeout) + ' ms.');
      Exit;
    End;
  If N > 0 Then
    Begin
      FWriteStarted := 0;
      Inc(FWriteOffset, N);
      If FWriteOffset > Length(Frame) Then
        Begin
          Dec(FWriteBytes, Length(Frame));
          FOutgoing.Delete(0);
          FWriteOffset := 1;
        End;
    End
  Else If Closed Then
    Fail(Trim(FName + ' stdin closed unexpectedly. ' + PipeError));
End;

Procedure TAssistantCodexTransport.Poll;
Var
  Detail: String;
Begin
  CheckOwner;
  If InterlockedCompareExchange(FCancel, 0, 0) <> 0 Then
    Begin
      If FCancelReason <> '' Then Fail(FCancelReason)
      Else Fail(FName + ' connection cancelled.');
      Exit;
    End;
  If Not Assigned(FProcess) Then Exit;
  Drain;
  If Not Assigned(FProcess) Then Exit;
  If Not FProcess.Running Then
    Begin
      { Drain remaining bytes over bounded polls before reporting EOF. }
      If FProcess.Output.NumBytesAvailable > 0 Then Exit;
      Detail := ' Exit status ' + IntToStr(FProcess.ExitCode) + '.';
      { Codex's categories describe Codex's own stderr. Another program keeps its tail for the caller. }
      If (FStderrTail <> '') And (FName = 'Codex') Then
        Begin
          Detail := Detail + ' Diagnostic: ' + CodexDiagnosticCategory(FStderrTail) + '.';
          FStderrTail := '';
        End;
      If FBufferUsed > 0 Then Fail(FName + ' exited with a truncated protocol frame.' + Detail)
      Else Fail(FName + ' runtime exited.' + Detail);
      Exit;
    End;
  Flush;
End;

Function TAssistantCodexTransport.TakeFrame(Out Frame: String): Boolean;
Begin
  CheckOwner;
  Frame := '';
  Result := FIncoming.Count > 0;
  If Not Result Then Exit;
  Frame := FIncoming[0];
  Dec(FReadBytes, Length(Frame));
  FIncoming.Delete(0);
End;
End.
