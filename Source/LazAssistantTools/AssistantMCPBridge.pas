Unit AssistantMCPBridge;

{ Runs MCP tool calls from the listener's threads on the IDE thread through the tool broker (c) 2026 Michell Computing.

  The broker refuses any thread but the one that made it, and its adapter touches IDE buffers. Execute is the
  listener's executor: it queues the call to the main thread with TThread.Queue and waits for the answer. Cancel,
  for Stop or the end of the run, releases every waiting call with an error at once, without waiting for the IDE
  thread; a queued call it released is then skipped when it comes up, so it never reaches the broker.

  The broker's write scope is the turn's TAssistantWriteScope. A mode maps onto that in AssistantWriteScopeForMode. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, AssistantToolBroker, AssistantConversation, AssistantMCPProtocol, AssistantTurnContracts;

Const
  MCPRunCancelledText = 'The Claude run was stopped before this tool ran.';

Type
  TMCPBrokerBridge = Class
  Private
    FBroker: TAssistantToolBroker;
    Channel: IAssistantTurnTools;
    OfferedTools: String;
    Dispatched: Boolean;
    FRunId: String;
    Lock: TRTLCriticalSection;
    Pending: TList;
    Cancelled: Boolean;
    Function GetPendingCount: Integer;
    { Queues one broker call to the IDE thread and waits for it, or for Cancel. Not on the IDE thread. }
    Function QueueCall(Const ExpectedRun, Tool, Arguments, CallId: String; Out ResultText, ErrorText: String;
      Out Images: TMCPToolImages): Boolean;
    { run_command over MCP: starts the job on the IDE thread, then waits here, off the IDE thread, polling
      command_status until the program ends, so the call returns its output as Grok's run_command does. }
    Function RunCommandToEnd(Const ExpectedRun, Arguments, CallId: String; Out ResultText, ErrorText: String): Boolean;
  Public
    { The broker is borrowed and must outlive the bridge. Create, BeginRun, Cancel and ToolsJSON run on the IDE thread. }
    Constructor Create(ToolBroker: TAssistantToolBroker);
    /// One immutable run and catalogue for a coordinator-owned listener.
    Constructor CreateForTurn(Const Id, Catalogue: String; Const Gateway: IAssistantTurnTools);
    Destructor Destroy; Override;
    Property ToolRequested: Boolean Read Dispatched;
    /// Starts a broker run with this write scope, cancelling any run still open.
    Function BeginRun(Scope: TAssistantWriteScope): String; Overload;
    /// Same run, with the turn's mode so Plan and Document are not collapsed.
    Function BeginRun(Scope: TAssistantWriteScope; Mode: TAssistantMode): String; Overload;
    /// Ends the run: every waiting call returns MCPRunCancelledText and later calls are refused until BeginRun.
    Procedure Cancel;
    /// The broker's catalogue for this run's scope, to hand to TMCPListener.
    Function ToolsJSON: String;
    /// A TMCPToolExecutor. Safe from any thread; blocks until the IDE thread has run the call or the run is cancelled.
    Function Execute(Const Tool, Arguments, CallId: String; Out ResultText, ErrorText: String;
      Out Images: TMCPToolImages): Boolean;
    Property Broker: TAssistantToolBroker Read FBroker;
    Property RunId: String Read FRunId;
    /// Calls waiting for the IDE thread.
    Property PendingCount: Integer Read GetPendingCount;
  End;

/// What an approval names for a broker write: the path, the changed line range and the start of the new lines,
/// short enough for the confirmation's 240 characters. Without a path, the start of NewText (git arguments).
Function MCPApprovalSummary(Const Path, OldText, NewText: String): String;
/// Ask-mode gate for one broker tool. The summary is MCPApprovalSummary, and ToolId is the MCP request id.
Function ApproveBrokerToolCall(Const Tool, ToolId, Path, OldText, NewText: String; Out ErrorText: String): Boolean;

Implementation

Uses
  fpjson, jsonparser, AssistantTools;

Type
  { One queued call, shared by the waiting listener thread and the queued Run. The last Release frees it. }
  TMCPPendingCall = Class
  Private
    CallLock: TRTLCriticalSection;
    References: Integer;
    Abandoned: Boolean;
    Done: Boolean;
  Public
    Broker: TAssistantToolBroker;
    Channel: IAssistantTurnTools;
    RunId, Tool, Arguments, CallId: String;
    Succeeded: Boolean;
    ResultText, ErrorText: String;
    Images: TMCPToolImages;
    Finished: PRTLEvent;
    Constructor Create(CallBroker: TAssistantToolBroker; Const CallRunId, CallTool, CallArguments, CallCallId: String);
    Destructor Destroy; Override;
    Procedure Release;
    { False when the call had already run, so its result stands. }
    Function Abandon: Boolean;
    Function HasRun: Boolean;
    Procedure Run;
  End;

Function MCPApprovalSummary(Const Path, OldText, NewText: String): String;
Const
  SnippetChars = 100;
Var
  OldLines, NewLines: TStringList;
  First, OldLast, NewLast, I: Integer;
  Change, Snippet: String;
Begin
  If Path = '' Then
    Begin
      Result := Copy(NewText, 1, 240);
      Exit;
    End;
  OldLines := TStringList.Create;
  NewLines := TStringList.Create;
  Try
    OldLines.Text := OldText;
    NewLines.Text := NewText;
    First := 0;
    While (First < OldLines.Count) And (First < NewLines.Count) And (OldLines[First] = NewLines[First]) Do
      Inc(First);
    OldLast := OldLines.Count - 1;
    NewLast := NewLines.Count - 1;
    While (OldLast >= First) And (NewLast >= First) And (OldLines[OldLast] = NewLines[NewLast]) Do
      Begin
        Dec(OldLast);
        Dec(NewLast);
      End;
    If OldText = NewText Then
      Change := 'no change'
    Else If OldText = '' Then
      Change := 'new text, ' + IntToStr(NewLines.Count) + ' lines'
    Else If OldLast < First Then
      Change := IntToStr(NewLast - First + 1) + ' lines inserted after line ' + IntToStr(First) + ' of ' +
        IntToStr(OldLines.Count)
    Else
      Change := 'lines ' + IntToStr(First + 1) + '-' + IntToStr(OldLast + 1) + ' of ' + IntToStr(OldLines.Count) +
        ' replaced by ' + IntToStr(NewLast - First + 1);
    Snippet := '';
    For I := First To NewLast Do
      Begin
        If Snippet <> '' Then
          Snippet := Snippet + ' / ';
        Snippet := Snippet + Trim(NewLines[I]);
        If Length(Snippet) >= SnippetChars Then
          Break;
      End;
    If Length(Snippet) > SnippetChars Then
      Snippet := Copy(Snippet, 1, SnippetChars) + '…';
    Result := '{"path":"' + StringToJSONString(Path) + '","change":"' + Change + '"';
    If Snippet <> '' Then
      Result := Result + ',"new":"' + StringToJSONString(Snippet) + '"';
    Result := Result + '}';
  Finally
    NewLines.Free;
    OldLines.Free;
  End;
End;

Function ApproveBrokerToolCall(Const Tool, ToolId, Path, OldText, NewText: String; Out ErrorText: String): Boolean;
Begin
  Result := ApproveToolIfNeeded(Tool, ToolId, MCPApprovalSummary(Path, OldText, NewText), ErrorText);
End;

{ TMCPPendingCall }

Constructor TMCPPendingCall.Create(CallBroker: TAssistantToolBroker; Const CallRunId, CallTool, CallArguments,
  CallCallId: String);
Begin
  Inherited Create;
  InitCriticalSection(CallLock);
  { The waiter and the queued Run. }
  References := 2;
  Abandoned := False;
  Done := False;
  Broker := CallBroker;
  RunId := CallRunId;
  Tool := CallTool;
  Arguments := CallArguments;
  CallId := CallCallId;
  Succeeded := False;
  ResultText := '';
  ErrorText := '';
  Finished := RTLEventCreate;
End;

Destructor TMCPPendingCall.Destroy;
Begin
  RTLEventDestroy(Finished);
  DoneCriticalSection(CallLock);
  Inherited Destroy;
End;

Procedure TMCPPendingCall.Release;
Var
  Last: Boolean;
Begin
  EnterCriticalSection(CallLock);
  Try
    Dec(References);
    Last := References <= 0;
  Finally
    LeaveCriticalSection(CallLock);
  End;
  If Last Then
    Free;
End;

Function TMCPPendingCall.Abandon: Boolean;
Begin
  EnterCriticalSection(CallLock);
  Try
    Result := Not Done;
    If Result Then
      Abandoned := True;
  Finally
    LeaveCriticalSection(CallLock);
  End;
  RTLEventSetEvent(Finished);
End;

Function TMCPPendingCall.HasRun: Boolean;
Begin
  EnterCriticalSection(CallLock);
  Try
    Result := Done;
  Finally
    LeaveCriticalSection(CallLock);
  End;
End;

{ On the IDE thread. A call abandoned while it waited in the queue is skipped: the bridge and the broker may be gone. }
Procedure TMCPPendingCall.Run;
Var
  Skip: Boolean;
  CallSucceeded: Boolean;
  CallResult, CallError: String;
  CallImages: TMCPToolImages;
  Media: TTurnMedia;
  Index: Integer;
Begin
  Try
    EnterCriticalSection(CallLock);
    Try
      Skip := Abandoned;
    Finally
      LeaveCriticalSection(CallLock);
    End;
    If Skip Then
      Exit;
    CallResult := '';
    CallError := '';
    CallImages := Nil;
    Try
      If Assigned(Channel) Then
        Begin
          CallSucceeded := ExecuteTurnTool(Channel, RunId, CallId, Tool, Arguments, CallResult, Media);
          SetLength(CallImages, Length(Media.Images));
          For Index := 0 To High(Media.Images) Do
            Begin
              CallImages[Index].Data := Media.Images[Index].Data;
              CallImages[Index].MimeType := Media.Images[Index].MimeType;
            End;
          If Not CallSucceeded Then CallError := CallResult;
        End
      Else
        CallSucceeded := Broker.ExecuteCall(RunId, CallId, Tool, Arguments, CallResult, CallError, CallImages);
    Except
      On E: Exception Do
        Begin
          CallSucceeded := False;
          CallError := 'The tool raised ' + E.ClassName + ': ' + E.Message;
          CallImages := Nil;
        End;
    End;
    EnterCriticalSection(CallLock);
    Try
      { An approval dialog can let Cancel in while the broker runs; the waiter has then gone with the cancel error. }
      If Not Abandoned Then
        Begin
          Succeeded := CallSucceeded;
          ResultText := CallResult;
          ErrorText := CallError;
          Images := CallImages;
          Done := True;
        End;
    Finally
      LeaveCriticalSection(CallLock);
    End;
    RTLEventSetEvent(Finished);
  Finally
    Release;
  End;
End;

{ TMCPBrokerBridge }

Constructor TMCPBrokerBridge.Create(ToolBroker: TAssistantToolBroker);
Begin
  Inherited Create;
  InitCriticalSection(Lock);
  Pending := TList.Create;
  FBroker := ToolBroker;
  FRunId := '';
  Cancelled := True;
End;

Constructor TMCPBrokerBridge.CreateForTurn(Const Id, Catalogue: String; Const Gateway: IAssistantTurnTools);
Begin
  Create(Nil);
  If (Id = '') Or Not Assigned(Gateway) Then Raise EAssistantTurnUnavailable.Create('Missing Claude run or gateway.');
  FRunId := Id;
  OfferedTools := Catalogue;
  Channel := Gateway;
  Cancelled := False;
End;

Destructor TMCPBrokerBridge.Destroy;
Begin
  Cancel;
  FreeAndNil(Pending);
  DoneCriticalSection(Lock);
  Inherited Destroy;
End;

Function TMCPBrokerBridge.GetPendingCount: Integer;
Begin
  EnterCriticalSection(Lock);
  Try
    Result := Pending.Count;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Function TMCPBrokerBridge.BeginRun(Scope: TAssistantWriteScope): String;
Var
  NewRunId: String;
Begin
  If Not Assigned(FBroker) Then Raise EAssistantTurnUnavailable.Create('A Claude turn gateway cannot be rebound.');
  Cancel;
  { One-argument broker start. Markdown becomes Plan; a live turn passes ActiveMode instead. }
  NewRunId := FBroker.BeginRun(Scope);
  EnterCriticalSection(Lock);
  Try
    FRunId := NewRunId;
    Dispatched := False;
    Cancelled := False;
  Finally
    LeaveCriticalSection(Lock);
  End;
  Result := NewRunId;
End;

Function TMCPBrokerBridge.BeginRun(Scope: TAssistantWriteScope; Mode: TAssistantMode): String;
Var
  NewRunId: String;
Begin
  If Not Assigned(FBroker) Then Raise EAssistantTurnUnavailable.Create('A Claude turn gateway cannot be rebound.');
  Cancel;
  NewRunId := FBroker.BeginRun(Scope, Mode);
  EnterCriticalSection(Lock);
  Try
    FRunId := NewRunId;
    Dispatched := False;
    Cancelled := False;
  Finally
    LeaveCriticalSection(Lock);
  End;
  Result := NewRunId;
End;

Procedure TMCPBrokerBridge.Cancel;
Var
  I: Integer;
  EndedRun: String;
Begin
  EnterCriticalSection(Lock);
  Try
    Cancelled := True;
    EndedRun := FRunId;
    { Each waiter takes its own call out of the list once it wakes. }
    For I := 0 To Pending.Count - 1 Do
      TMCPPendingCall(Pending[I]).Abandon;
  Finally
    LeaveCriticalSection(Lock);
  End;
  { Leave the broker alone if something else has started a newer run on it. }
  If Assigned(FBroker) And (EndedRun <> '') And (FBroker.RunId = EndedRun) Then
    FBroker.Cancel;
End;

Function TMCPBrokerBridge.ToolsJSON: String;
Begin
  If Assigned(Channel) Then Result := OfferedTools Else Result := FBroker.ToolsJson;
End;

Function TMCPBrokerBridge.Execute(Const Tool, Arguments, CallId: String; Out ResultText, ErrorText: String;
  Out Images: TMCPToolImages): Boolean;
Var
  CallRunId: String;
Begin
  Result := False;
  ResultText := '';
  ErrorText := '';
  Images := Nil;
  EnterCriticalSection(Lock);
  Try
    CallRunId := FRunId;
    If Cancelled Then CallRunId := '' Else Dispatched := True;
  Finally
    LeaveCriticalSection(Lock);
  End;
  If CallRunId = '' Then
    ErrorText := MCPRunCancelledText
  Else If Assigned(Channel) And (GetCurrentThreadId = MainThreadID) Then
    Begin
      Result := Channel.Execute(CallRunId, CallId, Tool, Arguments, ResultText);
      If Not Result Then ErrorText := ResultText;
    End
  Else If GetCurrentThreadId = MainThreadID Then
    Result := FBroker.ExecuteCall(CallRunId, CallId, Tool, Arguments, ResultText, ErrorText, Images)
  Else If Tool = 'run_command' Then
    Result := RunCommandToEnd(CallRunId, Arguments, CallId, ResultText, ErrorText)
  Else
    Result := QueueCall(CallRunId, Tool, Arguments, CallId, ResultText, ErrorText, Images);
End;

Function TMCPBrokerBridge.RunCommandToEnd(Const ExpectedRun, Arguments, CallId: String; Out ResultText, ErrorText: String): Boolean;
Const
  PollMs = 250;
Var
  Started, Status, JobId, StatusArguments: String;
  Images: TMCPToolImages;
  Data: TJSONData;
  Done: Boolean;
Begin
  Result := QueueCall(ExpectedRun, 'run_command', Arguments, CallId, Started, ErrorText, Images);
  ResultText := Started;
  If Not Result Then
    Exit;
  JobId := '';
  Try
    Data := GetJSON(Started);
    Try
      If Data Is TJSONObject Then
        JobId := TJSONObject(Data).Get('job_id', '');
    Finally
      Data.Free;
    End;
  Except
    JobId := '';
  End;
  { A reply without a job is returned as it came. }
  If JobId = '' Then
    Exit;
  StatusArguments := '{"job_id":"' + StringToJSONString(JobId) + '"}';
  Repeat
    Sleep(PollMs);
    { Cancel ends the run: this call then fails with MCPRunCancelledText, and the broker has stopped the program. }
    If Not QueueCall(ExpectedRun, 'command_status', StatusArguments, NewMonitorConversationId, Status, ErrorText, Images) Then
      Begin
        ResultText := '';
        Result := False;
        Exit;
      End;
    Done := True;
    Try
      Data := GetJSON(Status);
      Try
        Done := (Not (Data Is TJSONObject)) Or TJSONObject(Data).Get('done', False);
      Finally
        Data.Free;
      End;
    Except
      Done := True;
    End;
  Until Done;
  ResultText := Status;
  Result := True;
End;

Function TMCPBrokerBridge.QueueCall(Const ExpectedRun, Tool, Arguments, CallId: String; Out ResultText, ErrorText: String;
  Out Images: TMCPToolImages): Boolean;
Var
  Call: TMCPPendingCall;
Begin
  Result := False;
  ResultText := '';
  ErrorText := '';
  Images := Nil;
  EnterCriticalSection(Lock);
  Try
    If Cancelled Or (ExpectedRun <> FRunId) Then
      Begin
        ErrorText := MCPRunCancelledText;
        Exit;
      End;
    Call := TMCPPendingCall.Create(FBroker, FRunId, Tool, Arguments, CallId);
    Call.Channel := Channel;
    Pending.Add(Call);
    { Queued under the lock, so Cancel either sees this call in the list or ran before it was made. }
    TThread.Queue(Nil, @Call.Run);
  Finally
    LeaveCriticalSection(Lock);
  End;
  RTLEventWaitFor(Call.Finished);
  EnterCriticalSection(Lock);
  Try
    Pending.Remove(Call);
  Finally
    LeaveCriticalSection(Lock);
  End;
  If Call.HasRun Then
    Begin
      Result := Call.Succeeded;
      ResultText := Call.ResultText;
      ErrorText := Call.ErrorText;
      Images := Call.Images;
    End
  Else
    ErrorText := MCPRunCancelledText;
  Call.Release;
End;

End.
