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
Procedure RegisterMonitorCommandTurn(Const CommandId, TurnId: String);
Function LookupMonitorCommandTurn(Const CommandId: String; Out TurnId: String): Boolean;
Procedure AddMonitorCommandCapabilities(List: TStrings);
Function ServeMonitorCommand(Const RequestBody: String; Out Status: Integer; Out Answer: String): Boolean;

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
    Procedure Execute;
    Procedure Release;
  End;

Var
  CommandLock: TRTLCriticalSection;
  CommandHost: TMonitorCommandHost;
  CommandStopPending: Boolean;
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
Begin
  SetMonitorCommandStopPending(False);
  EnterCriticalSection(CommandLock);
  Try
    Inc(CommandGeneration);
    CommandTableNext := 0;
    For Index := 0 To MonitorCommandTableLimit - 1 Do
      CommandTable[Index] := Default(TCommandRecord);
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

Function LookupMonitorCommandTurn(Const CommandId: String; Out TurnId: String): Boolean;
Var
  Index: Integer;
  Answer: String;
  Data: TJSONData;
Begin
  TurnId := '';
  EnterCriticalSection(CommandLock);
  Try
    Index := FindReceipt(CommandId);
    If (Index < 0) Or (CommandTable[Index].State <> csCompleted) Or (CommandTable[Index].Status <> 200) Then
      Exit(False);
    Answer := CommandTable[Index].Answer;
  Finally
    LeaveCriticalSection(CommandLock);
  End;
  Data := Nil;
  Try
    Data := GetJSON(Answer);
    If Data Is TJSONObject Then
      TurnId := TJSONObject(Data).Get('turn_id', '');
  Except
    TurnId := '';
  End;
  Data.Free;
  Result := TurnId <> '';
End;

Procedure SetMonitorCommandStopPending(Value: Boolean);
Var
  Changed: Boolean;
Begin
  Changed := CommandStopPending <> Value;
  CommandStopPending := Value;
  If Changed Then
    WakeMonitorPulse;
End;

Function MonitorCommandStopPending: Boolean;
Begin
  Result := CommandStopPending;
End;

Procedure TCommandJob.Release;
Begin
  If InterlockedDecrement(Refs) = 0 Then
    Free;
End;

Procedure TCommandJob.Execute;
Var
  Host: TMonitorCommandHost;
  HostAnswer: TMonitorHostAnswer;
  ReplyStatus: Integer;
  ReplyAnswer: String;
  Retry: TCommandRetry;
  Current: Boolean;
Begin
  EnterCriticalSection(CommandLock);
  Try
    Current := CommandGeneration = Generation;
    Host := CommandHost;
  Finally
    LeaveCriticalSection(CommandLock);
  End;
  If Current And (AssistantModalDepth > 0) Then
    Begin
      TThread.ForceQueue(Nil, @Execute);
      Exit;
    End;
  Retry := crNone;
  Try
    If Not Current Or (Not Assigned(Host)) Then
      Begin
        ReplyStatus := 503;
        ReplyAnswer := ErrorJson('no_session', 'The assistant window is closed.');
        Retry := crReady;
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
  End;
  If Current And ((Kind = 'stop') Or (Kind = 'stop_plan')) Then
    SetMonitorCommandStopPending(False);
  EnterCriticalSection(CommandLock);
  Try
    Status := ReplyStatus;
    Answer := ReplyAnswer;
    If CommandGeneration = Generation Then
      StoreAnswer(ReceiptIndex, Status, Answer, Retry);
    If Assigned(Event) Then
      RTLEventSetEvent(Event);
  Finally
    LeaveCriticalSection(CommandLock);
  End;
  Release;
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
Var
  Notice: TAssistantApprovalNotice;
Begin
  Notice := CurrentAssistantApproval;
  Result := Notice.Active And (ToolId <> '') And SameText(ToolId, Notice.ToolId);
  If Not Result Then
    Exit;
  If ReadAssistantApprovalDecision <> aadNone Then
    Exit;
  If Allow Then
    StoreAssistantApprovalDecision(aadAllow)
  Else
    StoreAssistantApprovalDecision(aadDeny);
  SignalAssistantApprovalWait;
End;

Function ServeMonitorCommand(Const RequestBody: String; Out Status: Integer; Out Answer: String): Boolean;
Var
  Data: TJSONData;
  Root, Args: TJSONObject;
  Kind, CommandId, TurnId, Decision: String;
  Job, QueuedJob: TCommandJob;
  Wake: PRTLEvent;
  Index: Integer;
  Priority, SaveFirst: Boolean;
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
        If UsesStoreIdentity(Kind) And Assigned(CommandHost) And CommandHost.KnownTurn(CommandId, TurnId) Then
          Begin
            Status := 200;
            Answer := DoneJson('done', TurnId);
            Exit;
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
      Finally
        LeaveCriticalSection(CommandLock);
      End;

      If (Kind = 'stop') Or (Kind = 'stop_plan') Then
        SetMonitorCommandStopPending(True);
      QueuedJob := Job;
      Job := Nil;
      TThread.Queue(Nil, @QueuedJob.Execute);
      Status := 200;
      Answer := DoneJson('accepted', '');
      If Priority Then
        Exit;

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

Finalization
  DoneCriticalSection(CommandLock);

End.
