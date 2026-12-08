Unit AssistantMonitorCommands;

{ POST /v4/commands. Ordinary commands wait on the IDE thread. Stop, steer,
  stop_plan and approval are decided at once. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils, Classes;

Const
  MonitorCommandWaitMs = 5000;
  MonitorCommandTableLimit = 256;

Type
  TMonitorHostAnswer = Record
    Ok: Boolean;
    Reason: String;
    Message: String;
    TurnId: String;
  End;

  TMonitorCommandHost = Class
  Public
    Function KnownTurn(Const CommandId: String; Out TurnId: String): Boolean; Virtual;
    Function Send(Const Text: String; SaveFirst: Boolean; Const CommandId: String): TMonitorHostAnswer; Virtual;
    Function Steer(Const Text: String): TMonitorHostAnswer; Virtual;
    Function Stop: TMonitorHostAnswer; Virtual;
    Function StopPlan: TMonitorHostAnswer; Virtual;
    Function SetMode(Const ModeText: String): TMonitorHostAnswer; Virtual;
    Function NewConversation: TMonitorHostAnswer; Virtual;
    Function SelectConversation(Const ConversationId: String): TMonitorHostAnswer; Virtual;
    Function SelectPlan(Const Path: String): TMonitorHostAnswer; Virtual;
    Function NewPlan(Const Title: String): TMonitorHostAnswer; Virtual;
    Function ClosePlan: TMonitorHostAnswer; Virtual;
    Function RunPlan(SaveFirst: Boolean): TMonitorHostAnswer; Virtual;
    Function WorkOnPlan(SectionIndex: Integer): TMonitorHostAnswer; Virtual;
    Function RunTask(Const TaskId, Note: String; SaveFirst: Boolean; Const CommandId: String): TMonitorHostAnswer; Virtual;
    Function InsertTask(Const TaskId, Note: String): TMonitorHostAnswer; Virtual;
  End;

Procedure SetMonitorCommandHost(Host: TMonitorCommandHost);
Procedure SetMonitorCommandStopPending(Value: Boolean);
Function MonitorCommandStopPending: Boolean;
Procedure ResetMonitorCommands;
/// Drops accepted jobs from the previous listener. A queued job from that generation does not run.
Procedure AdvanceMonitorCommandGeneration;
Function MonitorCommandGeneration: QWord;
Procedure RegisterMonitorCommandTurn(Const CommandId, TurnId: String);
Procedure AddMonitorCommandCapabilities(List: TStrings);
Function ServeMonitorCommand(Const RequestBody: String; Out Status: Integer; Out Answer: String; ListenerGeneration: QWord = 0): Boolean;

Implementation

Uses
  SyncObjs, fpjson, jsonparser, AssistantSessionObserve, AssistantMonitorPulse, AssistantMonitorCodec;

Type
  TCommandState = (csUnused, csPending, csCompleted);
  TCommandRetry = (crNone, crReady, crSave);

  TCommandRecord = Record
    Id, Kind, Answer: String;
    Status: Integer;
    State: TCommandState;
    Retry: TCommandRetry;
  End;

  TCommandJob = Class
    Kind, CommandId, Text, ConversationId, PlanPath, Title, TaskId, Note, ModeText: String;
    SaveFirst: Boolean;
    SectionIndex: Integer;
    Status: Integer;
    Answer: String;
    ReceiptIndex: Integer;
    Generation: QWord;
    Event: PRTLEvent;
    Refs: Integer;
    Next: TCommandJob;
    Function IsStop: Boolean;
    Procedure Execute(Host: TMonitorCommandHost);
    { Called with CommandLock held. Returns whether a pulse wake is needed. }
    Function Complete(ReplyStatus: Integer; Const ReplyAnswer: String; Retry: TCommandRetry): Boolean;
    Procedure Release;
  End;

  TCommandDispatcher = Class
    Procedure Schedule;
    Procedure DispatchQueued;
    Procedure ModalExited;
    Procedure Drain;
  End;

Var
  CommandLock: TRTLCriticalSection;
  CommandHost: TMonitorCommandHost;
  CommandStopPending: LongInt;
  StopJobs: Integer;
  PendingHead, PendingTail, RunningJob: TCommandJob;
  Dispatcher: TCommandDispatcher;
  DrainScheduled, Draining: Boolean;
  CommandTable: Array[0..MonitorCommandTableLimit - 1] Of TCommandRecord;
  CommandTableNext: Integer;
  CommandGeneration: QWord;

Function BusyAnswer(Const MessageText: String): TMonitorHostAnswer;
Begin
  Result.Ok := False;
  Result.Reason := 'busy';
  Result.Message := MessageText;
  Result.TurnId := '';
End;

Function TMonitorCommandHost.KnownTurn(Const CommandId: String; Out TurnId: String): Boolean;
Begin
  TurnId := '';
  Result := False;
End;

Function TMonitorCommandHost.Send(Const Text: String; SaveFirst: Boolean; Const CommandId: String): TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.Steer(Const Text: String): TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.Stop: TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.StopPlan: TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.SetMode(Const ModeText: String): TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.NewConversation: TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.SelectConversation(Const ConversationId: String): TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.SelectPlan(Const Path: String): TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.NewPlan(Const Title: String): TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.ClosePlan: TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.RunPlan(SaveFirst: Boolean): TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.WorkOnPlan(SectionIndex: Integer): TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.RunTask(Const TaskId, Note: String; SaveFirst: Boolean; Const CommandId: String): TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function TMonitorCommandHost.InsertTask(Const TaskId, Note: String): TMonitorHostAnswer;
Begin
  Result := BusyAnswer('That command is not available.');
End;

Function ErrorJson(Const Reason, MessageText: String): String;
Begin
  Result := MonitorErrorJson(Reason, MessageText);
End;

Function DoneJson(Const State, TurnId: String): String;
Begin
  Result := MonitorDoneJson(State, TurnId);
End;

Function AnswerFromHost(Const HostAnswer: TMonitorHostAnswer; Out Status: Integer): String;
Begin
  If HostAnswer.Ok Then
    Begin
      Status := 200;
      Result := DoneJson('done', HostAnswer.TurnId);
    End
  Else If HostAnswer.Reason = 'unsaved_edits' Then
    Begin
      Status := 409;
      Result := ErrorJson('unsaved_edits', HostAnswer.Message);
    End
  Else
    Begin
      Status := 409;
      If HostAnswer.Reason = '' Then
        Result := ErrorJson('busy', HostAnswer.Message)
      Else
        Result := ErrorJson(HostAnswer.Reason, HostAnswer.Message);
    End;
End;

Function IsPriority(Const Kind: String): Boolean;
Begin
  Result := (Kind = 'stop') Or (Kind = 'steer') Or (Kind = 'stop_plan') Or (Kind = 'approval');
End;

Function UsesStoreIdentity(Const Kind: String): Boolean;
Begin
  Result := (Kind = 'send') Or (Kind = 'run_task');
End;

Function FindReceipt(Const CommandId: String): Integer;
Var
  Index: Integer;
Begin
  For Index := 0 To High(CommandTable) Do
    If (CommandTable[Index].State <> csUnused) And (CommandTable[Index].Id = CommandId) Then
      Exit(Index);
  Result := -1;
End;

Function FindReceiptSlot: Integer;
Var
  Offset, Index: Integer;
Begin
  For Offset := 0 To High(CommandTable) Do
    Begin
      Index := (CommandTableNext + Offset) Mod MonitorCommandTableLimit;
      If CommandTable[Index].State <> csPending Then
        Begin
          CommandTableNext := (Index + 1) Mod MonitorCommandTableLimit;
          Exit(Index);
        End;
    End;
  Result := -1;
End;

Procedure StoreAnswer(Index, Status: Integer; Const Answer: String; Retry: TCommandRetry);
Begin
  CommandTable[Index].Status := Status;
  CommandTable[Index].Answer := Answer;
  CommandTable[Index].Retry := Retry;
  CommandTable[Index].State := csCompleted;
End;

Function CommandRetry(Const Kind: String; SaveFirst: Boolean; Const HostAnswer: TMonitorHostAnswer): TCommandRetry;
Begin
  Result := crNone;
  If HostAnswer.Ok Then
    Exit;
  If (HostAnswer.Reason = 'unsaved_edits') And (Not SaveFirst) And (UsesStoreIdentity(Kind) Or (Kind = 'run_plan')) Then
    Exit(crSave);
  If UsesStoreIdentity(Kind) And ((HostAnswer.Reason = '') Or (HostAnswer.Reason = 'busy')) Then
    Result := crReady;
End;

Procedure AdvanceMonitorCommandGeneration;
Var
  Index: Integer;
  Job: TCommandJob;
  Answer: String;
  Wake: Boolean;
Begin
  Answer := ErrorJson('no_session', 'The listener session ended before the command completed.');
  EnterCriticalSection(CommandLock);
  Try
    Inc(CommandGeneration);
    CommandTableNext := 0;
    For Index := 0 To High(CommandTable) Do
      CommandTable[Index] := Default(TCommandRecord);
    While Assigned(PendingHead) Do
      Begin
        Job := PendingHead;
        PendingHead := Job.Next;
        Job.Complete(503, Answer, crReady);
        Job.Release;
      End;
    PendingTail := Nil;
    If Assigned(RunningJob) Then
      RunningJob.Complete(503, Answer, crReady);
    StopJobs := 0;
    Wake := InterlockedExchange(CommandStopPending, 0) <> 0;
  Finally
    LeaveCriticalSection(CommandLock);
  End;
  If Wake Then
    WakeMonitorPulse;
End;

Function MonitorCommandGeneration: QWord;
Begin
  EnterCriticalSection(CommandLock);
  Try
    Result := CommandGeneration;
  Finally
    LeaveCriticalSection(CommandLock);
  End;
End;

Procedure RegisterMonitorCommandTurn(Const CommandId, TurnId: String);
Var
  Index: Integer;
Begin
  If (Trim(CommandId) = '') Or (Trim(TurnId) = '') Then
    Exit;
  EnterCriticalSection(CommandLock);
  Try
    If Assigned(RunningJob) And (RunningJob.Generation <> CommandGeneration) Then
      Exit;
    Index := FindReceipt(CommandId);
    If Index < 0 Then
      Begin
        Index := FindReceiptSlot;
        If Index < 0 Then
          Exit;
        CommandTable[Index] := Default(TCommandRecord);
        CommandTable[Index].Id := CommandId;
      End;
    { The running job publishes its reply, including the turn ID, when it finishes. }
    If CommandTable[Index].State <> csPending Then
      StoreAnswer(Index, 200, DoneJson('done', TurnId), crNone);
  Finally
    LeaveCriticalSection(CommandLock);
  End;
End;

Procedure SetMonitorCommandStopPending(Value: Boolean);
Begin
  If InterlockedExchange(CommandStopPending, Ord(Value)) <> Ord(Value) Then
    WakeMonitorPulse;
End;

Function MonitorCommandStopPending: Boolean;
Begin
  Result := InterlockedCompareExchange(CommandStopPending, 0, 0) <> 0;
End;

Function TCommandJob.IsStop: Boolean;
Begin
  Result := (Kind = 'stop') Or (Kind = 'stop_plan');
End;

Function TCommandJob.Complete(ReplyStatus: Integer; Const ReplyAnswer: String; Retry: TCommandRetry): Boolean;
Begin
  Result := False;
  If Status <> 0 Then
    Exit;
  Status := ReplyStatus;
  Answer := ReplyAnswer;
  If CommandGeneration = Generation Then
    Begin
      StoreAnswer(ReceiptIndex, Status, Answer, Retry);
      If IsStop Then
        Begin
          Dec(StopJobs);
          Result := InterlockedExchange(CommandStopPending, Ord(StopJobs > 0)) <> Ord(StopJobs > 0);
        End;
    End;
  If Assigned(Event) Then
    RTLEventSetEvent(Event);
End;

Procedure TCommandJob.Release;
Begin
  If InterlockedDecrement(Refs) = 0 Then
    Free;
End;

Procedure TCommandJob.Execute(Host: TMonitorCommandHost);
Var
  HostAnswer: TMonitorHostAnswer;
  ReplyStatus: Integer;
  ReplyAnswer, TurnId: String;
  Retry: TCommandRetry;
  Wake: Boolean;
Begin
  HostAnswer := Default(TMonitorHostAnswer);
  Retry := crNone;
  ReplyStatus := 500;
  ReplyAnswer := ErrorJson('failed', 'The IDE command failed.');
  Try
    Try
      If Not Assigned(Host) Then
        Begin
          ReplyStatus := 503;
          ReplyAnswer := ErrorJson('no_session', 'The assistant window is closed.');
          Retry := crReady;
        End
      Else If UsesStoreIdentity(Kind) And Host.KnownTurn(CommandId, TurnId) Then
        Begin
          ReplyStatus := 200;
          ReplyAnswer := DoneJson('done', TurnId);
        End
      Else
        Begin
          Case Kind Of
            'send': HostAnswer := Host.Send(Text, SaveFirst, CommandId);
            'steer': HostAnswer := Host.Steer(Text);
            'stop': HostAnswer := Host.Stop;
            'stop_plan': HostAnswer := Host.StopPlan;
            'set_mode': HostAnswer := Host.SetMode(ModeText);
            'new_conversation': HostAnswer := Host.NewConversation;
            'select_conversation': HostAnswer := Host.SelectConversation(ConversationId);
            'select_plan': HostAnswer := Host.SelectPlan(PlanPath);
            'new_plan': HostAnswer := Host.NewPlan(Title);
            'close_plan': HostAnswer := Host.ClosePlan;
            'run_plan': HostAnswer := Host.RunPlan(SaveFirst);
            'work_on_plan': HostAnswer := Host.WorkOnPlan(SectionIndex);
            'run_task': HostAnswer := Host.RunTask(TaskId, Note, SaveFirst, CommandId);
            'insert_task': HostAnswer := Host.InsertTask(TaskId, Note);
          Else
            HostAnswer := BusyAnswer('That command is not available.');
          End;
          ReplyAnswer := AnswerFromHost(HostAnswer, ReplyStatus);
          Retry := CommandRetry(Kind, SaveFirst, HostAnswer);
        End;
    Except
      On Error: Exception Do
        Begin
          ReplyStatus := 500;
          ReplyAnswer := ErrorJson('failed', Error.Message);
        End;
    Else
      { A non-Exception raise uses the default failure reply. }
    End;
  Finally
    EnterCriticalSection(CommandLock);
    Try
      Wake := Complete(ReplyStatus, ReplyAnswer, Retry);
    Finally
      LeaveCriticalSection(CommandLock);
    End;
    If Wake Then
      WakeMonitorPulse;
  End;
End;

{ Schedule is called with CommandLock held. Work stays parked during a modal
  until the outermost exit, even if the dialog pumps synchronization events. }
Procedure TCommandDispatcher.Schedule;
Begin
  If Assigned(PendingHead) And (Not DrainScheduled) And (Not Draining) And (AssistantModalDepth = 0) Then
    Begin
      DrainScheduled := True;
      TThread.ForceQueue(Nil, @DispatchQueued);
    End;
End;

Procedure TCommandDispatcher.DispatchQueued;
Begin
  EnterCriticalSection(CommandLock);
  Try
    DrainScheduled := False;
  Finally
    LeaveCriticalSection(CommandLock);
  End;
  Drain;
End;

Procedure TCommandDispatcher.ModalExited;
Begin
  EnterCriticalSection(CommandLock);
  Try
    Schedule;
  Finally
    LeaveCriticalSection(CommandLock);
  End;
End;

Procedure TCommandDispatcher.Drain;
Var
  Job: TCommandJob;
  Host: TMonitorCommandHost;
Begin
  EnterCriticalSection(CommandLock);
  Try
    If Draining Then
      Exit;
    Draining := True;
  Finally
    LeaveCriticalSection(CommandLock);
  End;
  Try
    While AssistantModalDepth = 0 Do
      Begin
        EnterCriticalSection(CommandLock);
        Try
          Job := PendingHead;
          If Not Assigned(Job) Then
            Exit;
          PendingHead := Job.Next;
          If Not Assigned(PendingHead) Then
            PendingTail := Nil;
          RunningJob := Job;
          Host := CommandHost;
        Finally
          LeaveCriticalSection(CommandLock);
        End;
        Try
          Job.Execute(Host);
        Finally
          EnterCriticalSection(CommandLock);
          Try
            RunningJob := Nil;
          Finally
            LeaveCriticalSection(CommandLock);
          End;
          Job.Release;
        End;
      End;
  Finally
    EnterCriticalSection(CommandLock);
    Try
      Draining := False;
      Schedule;
    Finally
      LeaveCriticalSection(CommandLock);
    End;
  End;
End;

Function JsonText(Obj: TJSONObject; Const Name: String): String;
Begin
  If Assigned(Obj) And Assigned(Obj.Find(Name)) Then
    Result := Obj.Get(Name, '')
  Else
    Result := '';
End;

Function JsonBool(Obj: TJSONObject; Const Name: String): Boolean;
Begin
  Result := Assigned(Obj) And Assigned(Obj.Find(Name)) And Obj.Get(Name, False);
End;

Function KnownCapability(Const Kind: String): Boolean;
Const
  Names: Array[0..14] Of String = (
    'send', 'steer', 'stop', 'approval', 'set_mode', 'new_conversation', 'select_conversation', 'select_plan',
    'new_plan', 'close_plan', 'run_plan', 'stop_plan', 'work_on_plan', 'run_task', 'insert_task');
Var
  Index: Integer;
Begin
  Result := False;
  For Index := 0 To High(Names) Do
    If Names[Index] = Kind Then
      Exit(True);
End;

Procedure AddMonitorCommandCapabilities(List: TStrings);
Const
  Names: Array[0..14] Of String = (
    'send', 'steer', 'stop', 'approval', 'set_mode', 'new_conversation', 'select_conversation', 'select_plan',
    'new_plan', 'close_plan', 'run_plan', 'stop_plan', 'work_on_plan', 'run_task', 'insert_task');
Var
  Index: Integer;
Begin
  If Not Assigned(List) Then
    Exit;
  For Index := 0 To High(Names) Do
    List.Add(Names[Index]);
End;

Function ApplyApprovalAnswer(Const ToolId: String; Allow: Boolean): Boolean;
Begin
  If Allow Then
    Result := TryDecideAssistantApproval(ToolId, aadAllow)
  Else
    Result := TryDecideAssistantApproval(ToolId, aadDeny);
End;

Function ServeMonitorCommand(Const RequestBody: String; Out Status: Integer; Out Answer: String; ListenerGeneration: QWord): Boolean;
Var
  Data: TJSONData;
  Root, Args: TJSONObject;
  Kind, CommandId, Decision: String;
  Job, QueuedJob: TCommandJob;
  Wake: PRTLEvent;
  Index: Integer;
  Priority, SaveFirst, WakePulse: Boolean;
Begin
  Result := True;
  Status := 400;
  Answer := ErrorJson('protocol', 'The command was not understood.');
  Data := Nil;
  Try
    Data := GetJSON(RequestBody);
  Except
    Data := Nil;
  End;
  If Not (Data Is TJSONObject) Then
    Begin
      Data.Free;
      Exit;
    End;
  Root := TJSONObject(Data);
  Try
    CommandId := Trim(JsonText(Root, 'id'));
    Kind := LowerCase(Trim(JsonText(Root, 'type')));
    If Root.Find('args') Is TJSONObject Then
      Args := TJSONObject(Root.Find('args'))
    Else
      Args := Nil;
    If (CommandId = '') Or (Kind = '') Or (Not KnownCapability(Kind)) Then
      Begin
        Answer := ErrorJson('protocol', 'That command type is not available.');
        Exit;
      End;
    Decision := LowerCase(Trim(JsonText(Args, 'decision')));
    If (Kind = 'approval') And (Decision <> 'allow') And (Decision <> 'deny') Then
      Begin
        Answer := ErrorJson('protocol', 'The approval decision was not understood.');
        Exit;
      End;
    SaveFirst := JsonBool(Args, 'save_first');
    Priority := IsPriority(Kind);
    Job := Nil;
    Try
      If Kind <> 'approval' Then
        Begin
          Job := TCommandJob.Create;
          Job.Kind := Kind;
          Job.CommandId := CommandId;
          Job.Text := JsonText(Args, 'text');
          Job.SaveFirst := SaveFirst;
          Job.ConversationId := JsonText(Args, 'id');
          Job.PlanPath := JsonText(Args, 'path');
          Job.Title := JsonText(Args, 'title');
          Job.TaskId := JsonText(Args, 'task_id');
          Job.Note := JsonText(Args, 'note');
          Job.ModeText := JsonText(Args, 'mode');
          If Assigned(Args) And Assigned(Args.Find('section')) Then
            Job.SectionIndex := Args.Get('section', 0);
        End;

      EnterCriticalSection(CommandLock);
      Try
        If (ListenerGeneration <> 0) And (ListenerGeneration <> CommandGeneration) Then
          Begin
            Status := 503;
            Answer := ErrorJson('no_session', 'The listener session has ended.');
            Exit;
          End;
        Index := FindReceipt(CommandId);
        If Index >= 0 Then
          Begin
            If CommandTable[Index].State = csPending Then
              Begin
                Status := 200;
                Answer := DoneJson('accepted', '');
                Exit;
              End;
            If (CommandTable[Index].Retry = crNone) Or
              ((CommandTable[Index].Kind <> '') And (CommandTable[Index].Kind <> Kind)) Or
              ((CommandTable[Index].Retry = crSave) And (Not SaveFirst)) Then
              Begin
                Status := CommandTable[Index].Status;
                Answer := CommandTable[Index].Answer;
                Exit;
              End;
          End;
        If (Kind <> 'approval') And (Not Assigned(CommandHost)) Then
          Begin
            Status := 503;
            Answer := ErrorJson('no_session', 'The assistant window is closed.');
            Exit;
          End;
        If Index < 0 Then
          Index := FindReceiptSlot;
        If Index < 0 Then
          Begin
            Status := 503;
            Answer := ErrorJson('busy', 'The command queue is full.');
            Exit;
          End;
        CommandTable[Index] := Default(TCommandRecord);
        CommandTable[Index].Id := CommandId;
        CommandTable[Index].Kind := Kind;
        If Kind = 'approval' Then
          Begin
            If ApplyApprovalAnswer(Trim(JsonText(Args, 'tool_id')), Decision = 'allow') Then
              Begin
                Status := 200;
                Answer := DoneJson('done', '');
              End
            Else
              Begin
                Status := 409;
                Answer := ErrorJson('protocol', 'That approval is no longer waiting.');
              End;
            StoreAnswer(Index, Status, Answer, crNone);
            Exit;
          End;
        Job.ReceiptIndex := Index;
        Job.Generation := CommandGeneration;
        Job.Refs := 1;
        If Not Priority Then
          Begin
            Job.Event := RTLEventCreate;
            Inc(Job.Refs);
          End;
        CommandTable[Index].State := csPending;
        WakePulse := False;
        If Job.IsStop Then
          Begin
            Inc(StopJobs);
            WakePulse := InterlockedExchange(CommandStopPending, 1) = 0;
          End;
        If Assigned(PendingTail) Then
          PendingTail.Next := Job
        Else
          PendingHead := Job;
        PendingTail := Job;
        QueuedJob := Job;
        Job := Nil;
        Dispatcher.Schedule;
      Finally
        LeaveCriticalSection(CommandLock);
      End;

      If WakePulse Then
        WakeMonitorPulse;
      Status := 200;
      Answer := DoneJson('accepted', '');
      If Priority Then
        Exit;

      { The direct entry point is also used on the IDE thread. It cannot wait
        for itself while a modal or a running handler owns the dispatcher. }
      If GetCurrentThreadID = MainThreadID Then
        Dispatcher.Drain
      Else
        RTLEventWaitFor(QueuedJob.Event, MonitorCommandWaitMs);
      EnterCriticalSection(CommandLock);
      Try
        If QueuedJob.Status <> 0 Then
          Begin
            Status := QueuedJob.Status;
            Answer := QueuedJob.Answer;
          End;
        Wake := QueuedJob.Event;
        QueuedJob.Event := Nil;
      Finally
        LeaveCriticalSection(CommandLock);
      End;
      RTLEventDestroy(Wake);
      QueuedJob.Release;
    Finally
      Job.Free;
    End;
  Finally
    Root.Free;
  End;
End;

Procedure SetMonitorCommandHost(Host: TMonitorCommandHost);
Begin
  EnterCriticalSection(CommandLock);
  Try
    CommandHost := Host;
  Finally
    LeaveCriticalSection(CommandLock);
  End;
End;

Procedure ResetMonitorCommands;
Begin
  AdvanceMonitorCommandGeneration;
End;

Initialization
  InitCriticalSection(CommandLock);
  CommandGeneration := 1;
  Dispatcher := TCommandDispatcher.Create;
  SetAssistantModalExit(@Dispatcher.ModalExited);

Finalization
  SetAssistantModalExit(Nil);
  InterlockedExchange(CommandStopPending, 0);
  AdvanceMonitorCommandGeneration;
  TThread.RemoveQueuedEvents(Nil, @Dispatcher.DispatchQueued);
  FreeAndNil(Dispatcher);
  DoneCriticalSection(CommandLock);

End.
