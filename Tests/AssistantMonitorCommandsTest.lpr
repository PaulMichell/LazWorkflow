Program AssistantMonitorCommandsTest;

{ Command acceptance: one send per id, a fast stop, and the protocol errors.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, fpjson, jsonparser, AssistantMonitorCommands, AssistantMonitorPulse, AssistantMonitorSnapshot,
  AssistantSessionObserve, AssistantMonitorServer, WorkflowSettings;

Var
  FailCount: Integer;

Type
  TFakeHost = Class(TMonitorCommandHost)
    Sends, Stops, PlanCalls, PlanRuns: Integer;
    StoredId, StoredTurn: String;
    Unsaved, ThrowOnSend, RetireOnSend: Boolean;
    Function KnownTurn(Const CommandId: String; Out TurnId: String): Boolean; Override;
    Function Send(Const Text: String; SaveFirst: Boolean; Const CommandId: String): TMonitorHostAnswer; Override;
    Function Stop: TMonitorHostAnswer; Override;
    Function RunPlan(SaveFirst: Boolean): TMonitorHostAnswer; Override;
  End;

  TSendThread = Class(TThread)
    Status: Integer;
    RequestBody, Answer: String;
    ListenerGeneration: QWord;
    Procedure Execute; Override;
  End;

  TStopThread = Class(TThread)
    Elapsed: QWord;
    Status, RepeatStatus: Integer;
    RepeatAnswer: String;
    Procedure Execute; Override;
  End;

Procedure Check(Const Title: String; Condition: Boolean);
Begin
  If Condition Then
    WriteLn('ok   ', Title)
  Else
    Begin
      WriteLn('FAIL ', Title);
      Inc(FailCount);
    End;
End;

Function TFakeHost.KnownTurn(Const CommandId: String; Out TurnId: String): Boolean;
Begin
  TurnId := StoredTurn;
  Result := (StoredId <> '') And (CommandId = StoredId);
End;

Function TFakeHost.Send(Const Text: String; SaveFirst: Boolean; Const CommandId: String): TMonitorHostAnswer;
Begin
  If Unsaved And (Not SaveFirst) Then
    Begin
      Result.Ok := False;
      Result.Reason := 'unsaved_edits';
      Result.Message := 'The desktop has unsaved edits.';
      Result.TurnId := '';
      Exit;
    End;
  Inc(Sends);
  If ThrowOnSend Then
    Raise Exception.Create('Test handler failed.');
  If RetireOnSend Then
    AdvanceMonitorCommandGeneration;
  Result.Ok := True;
  Result.Reason := '';
  Result.Message := '';
  Result.TurnId := 'turn-1';
End;

Function TFakeHost.Stop: TMonitorHostAnswer;
Begin
  Inc(Stops);
  Result.Ok := True;
  Result.Reason := '';
  Result.Message := '';
  Result.TurnId := '';
End;

Function TFakeHost.RunPlan(SaveFirst: Boolean): TMonitorHostAnswer;
Begin
  Inc(PlanCalls);
  Result := Default(TMonitorHostAnswer);
  If Unsaved And (Not SaveFirst) Then
    Begin
      Result.Reason := 'unsaved_edits';
      Exit;
    End;
  Inc(PlanRuns);
  Result.Ok := True;
End;

Procedure TSendThread.Execute;
Begin
  If RequestBody <> '' Then
    Begin
      ServeMonitorCommand(RequestBody, Status, Answer, ListenerGeneration);
      Exit;
    End;
  ServeMonitorCommand('{"id":"cmd-send","type":"send","args":{"text":"hello","save_first":false}}', Status, Answer);
  ServeMonitorCommand('{"id":"cmd-send","type":"send","args":{"text":"hello","save_first":false}}', Status, Answer);
End;

Procedure TStopThread.Execute;
Var
  Started: QWord;
  Answer: String;
Begin
  Sleep(200);
  Started := GetTickCount64;
  ServeMonitorCommand('{"id":"cmd-stop","type":"stop","args":{}}', Status, Answer);
  Elapsed := GetTickCount64 - Started;
  ServeMonitorCommand('{"id":"cmd-stop","type":"stop","args":{}}', RepeatStatus, RepeatAnswer);
End;

Function StopPending(Const Body: String): Boolean;
Var
  Data: TJSONData;
  Status: TJSONData;
Begin
  Result := False;
  Data := GetJSON(Body);
  Try
    If Data Is TJSONObject Then
      Begin
        Status := TJSONObject(Data).Find('status');
        If Status Is TJSONObject Then
          Result := TJSONObject(Status).Get('stop_pending', False);
      End;
  Finally
    Data.Free;
  End;
End;

Procedure PumpUntil(Thread: TThread);
Var
  Start: QWord;
Begin
  Start := GetTickCount64;
  While (Not Thread.Finished) And (GetTickCount64 - Start < 8000) Do
    CheckSynchronize(20);
  Thread.WaitFor;
End;

Procedure TestOneSend;
Var
  Host: TFakeHost;
  Worker: TSendThread;
Begin
  Host := TFakeHost.Create;
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  Worker := TSendThread.Create(True);
  Worker.FreeOnTerminate := False;
  Worker.Start;
  PumpUntil(Worker);
  Check('send twice starts one turn', Host.Sends = 1);
  Worker.Free;
  Host.Free;
End;

Procedure TestRestart;
Var
  Host: TFakeHost;
  Status: Integer;
  Answer: String;
Begin
  Host := TFakeHost.Create;
  Host.StoredId := 'cmd-send';
  Host.StoredTurn := 'turn-stored';
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  ServeMonitorCommand('{"id":"cmd-send","type":"send","args":{"text":"again"}}', Status, Answer);
  Check('stored id starts no turn', (Host.Sends = 0) And (Status = 200) And (Pos('turn-stored', Answer) > 0));
  Host.Free;
End;

Procedure TestStop;
Var
  Host: TFakeHost;
  Worker: TStopThread;
  Status: Integer;
  Body: String;
Begin
  Host := TFakeHost.Create;
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  SetMonitorPulseEpoch('epoch-a');
  Worker := TStopThread.Create(True);
  Worker.FreeOnTerminate := False;
  Worker.Start;
  Sleep(3000);
  Worker.WaitFor;
  Check('stop answers within 50 ms', (Worker.Status = 200) And (Worker.Elapsed <= 50));
  Check('duplicate pending stop returns accepted', (Worker.RepeatStatus = 200) And (Pos('"accepted"', Worker.RepeatAnswer) > 0));
  ServeMonitorPulse('cmd', 'epoch-a', 0, 150, Status, Body);
  Check('pulse shows stop pending', StopPending(Body));
  CheckSynchronize(50);
  SetMonitorPulseEpoch('epoch-b');
  ServeMonitorPulse('cmd', 'epoch-a', 0, 150, Status, Body);
  Check('stop pending clears when the queued call runs', Not StopPending(Body));
  ServeMonitorCommand('{"id":"cmd-stop","type":"stop","args":{}}', Status, Body);
  Check('duplicate completed stop returns done', (Status = 200) And (Pos('"done"', Body) > 0) And (Host.Stops = 1));
  Worker.Free;
  Host.Free;
End;

Procedure TestUnsavedAndUnknown;
Var
  Host: TFakeHost;
  Worker: TSendThread;
  Status: Integer;
  Answer: String;
Begin
  Host := TFakeHost.Create;
  Host.Unsaved := True;
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  Worker := TSendThread.Create(True);
  Worker.FreeOnTerminate := False;
  Worker.Start;
  PumpUntil(Worker);
  Check('unsaved edits is 409', (Worker.Status = 409) And (Pos('unsaved_edits', Worker.Answer) > 0));
  Worker.Free;
  ServeMonitorCommand('{"id":"cmd-x","type":"set_model","args":{}}', Status, Answer);
  Check('unknown type is 400 protocol', (Status = 400) And (Pos('protocol', Answer) > 0));
  Host.Free;
End;

Procedure TestSameIdRetriesAfterUnsaved;
Var
  Host: TFakeHost;
  Worker: TSendThread;
Begin
  Host := TFakeHost.Create;
  Host.Unsaved := True;
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  Worker := TSendThread.Create(True);
  Worker.FreeOnTerminate := False;
  Worker.Start;
  PumpUntil(Worker);
  Check('unsaved does not start a turn', (Host.Sends = 0) And (Worker.Status = 409));
  Worker.Free;
  Worker := TSendThread.Create(True);
  Worker.FreeOnTerminate := False;
  Worker.RequestBody := '{"id":"cmd-send","type":"send","args":{"text":"hello","save_first":true}}';
  Worker.Start;
  PumpUntil(Worker);
  Check('same id retries after unsaved', Host.Sends = 1);
  Check('retried id is done', (Worker.Status = 200) And (Pos('turn-1', Worker.Answer) > 0));
  Worker.Free;
  Host.Free;
End;

Procedure TestRunPlanReceipts;
Const
  RequestPlan = '{"id":"cmd-plan","type":"run_plan","args":{"save_first":false}}';
  ConfirmPlan = '{"id":"cmd-plan","type":"run_plan","args":{"save_first":true}}';
Var
  Host: TFakeHost;
  Status: Integer;
  Answer, Receipt: String;
Begin
  SetMonitorCommandHost(Nil);
  ResetMonitorCommands;
  ServeMonitorCommand(RequestPlan, Status, Answer);
  Check('missing host returns 503', (Status = 503) And (Pos('no_session', Answer) > 0));
  ServeMonitorCommand(RequestPlan, Status, Answer);
  Check('missing host does not reserve the id', Status = 503);

  Host := TFakeHost.Create;
  Try
    Host.Unsaved := True;
    SetMonitorCommandHost(Host);
    ServeMonitorCommand(RequestPlan, Status, Receipt);
    Check('same id reaches the available host', (Status = 409) And (Pos('unsaved_edits', Receipt) > 0));
    ServeMonitorCommand(RequestPlan, Status, Answer);
    Check('unconfirmed repeat replays the refusal', (Status = 409) And (Answer = Receipt) And
      (Host.PlanCalls = 1) And (Host.PlanRuns = 0));
    ServeMonitorCommand(ConfirmPlan, Status, Receipt);
    Check('save confirmation runs the plan once', (Status = 200) And (Pos('"done"', Receipt) > 0) And (Host.PlanRuns = 1));
    ServeMonitorCommand(ConfirmPlan, Status, Answer);
    Check('repeated confirmation replays the completed reply', (Status = 200) And (Answer = Receipt) And
      (Host.PlanCalls = 2) And (Host.PlanRuns = 1));
  Finally
    SetMonitorCommandHost(Nil);
    Host.Free;
  End;
End;

Procedure TestApprovalReceipts;
Const
  AllowTool = '{"id":"cmd-allow","type":"approval","args":{"tool_id":"tool-1","decision":"allow"}}';
  DenyTool = '{"id":"cmd-deny","type":"approval","args":{"tool_id":"tool-1","decision":"deny"}}';
  LateDeny = '{"id":"cmd-late","type":"approval","args":{"tool_id":"tool-2","decision":"deny"}}';
Var
  Event: PRTLEvent;
  Notice: TAssistantApprovalNotice;
  Status: Integer;
  Answer, Receipt: String;
Begin
  SetMonitorCommandHost(Nil);
  ResetMonitorCommands;
  Event := RTLEventCreate;
  Try
    ArmAssistantApprovalWait(Event);
    Notice := Default(TAssistantApprovalNotice);
    Notice.Active := True;
    Notice.DecisionsAccepted := True;
    Notice.ToolId := 'tool-1';
    PublishAssistantApproval(Notice);
    ServeMonitorCommand(AllowTool, Status, Receipt);
    Check('approval completes synchronously without a form host', (Status = 200) And (Pos('"done"', Receipt) > 0) And
      (ReadAssistantApprovalDecision = aadAllow));
    ServeMonitorCommand(DenyTool, Status, Answer);
    Check('a second decision for the same wait is refused', (Status = 409) And (ReadAssistantApprovalDecision = aadAllow));

    ClearAssistantApproval('tool-1', 'allowed');
    ArmAssistantApprovalWait(Event);
    Notice.ToolId := 'tool-2';
    PublishAssistantApproval(Notice);
    ServeMonitorCommand(AllowTool, Status, Answer);
    Check('retry after a lost reply replays done without deciding the next wait', (Status = 200) And (Answer = Receipt) And
      (ReadAssistantApprovalDecision = aadNone));

    DisarmAssistantApprovalWait(Event);
    ServeMonitorCommand(LateDeny, Status, Answer);
    Check('an ended desktop wait refuses a late decision', (Status = 409) And (ReadAssistantApprovalDecision = aadNone));
  Finally
    ClearAssistantApproval(Notice.ToolId, 'test_finished');
    DisarmAssistantApprovalWait(Event);
    RTLEventDestroy(Event);
  End;
End;

Procedure TestRegisteredTurn;
Var
  Host: TFakeHost;
  Status: Integer;
  Answer: String;
Begin
  Host := TFakeHost.Create;
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  RegisterMonitorCommandTurn('cmd-known', 'turn-known');
  ServeMonitorCommand('{"id":"cmd-known","type":"send","args":{"text":"again"}}', Status, Answer);
  Check('registered id starts no turn', (Host.Sends = 0) And (Status = 200) And (Pos('turn-known', Answer) > 0));
  Host.Free;
End;

Procedure TestCommandsDuringModal;
Var
  Host: TFakeHost;
  Prompt: TSendThread;
  Stop: TStopThread;
Begin
  Host := TFakeHost.Create;
  Prompt := TSendThread.Create(True);
  Stop := TStopThread.Create(True);
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  Try
    Prompt.RequestBody := '{"id":"modal-send","type":"send","args":{"text":"hello"}}';
    BeginAssistantModal;
    BeginAssistantModal;
    Try
      Prompt.Start;
      Stop.Start;
      PumpUntil(Stop);
      Check('Stop returns accepted during a modal', (Stop.Status = 200) And (Stop.Elapsed <= 50) And MonitorCommandStopPending);
      Check('modal keeps the prompt and Stop parked', (Not Prompt.Finished) And (Host.Sends = 0) And (Host.Stops = 0));
      EndAssistantModal;
      CheckSynchronize(50);
      Check('closing a nested modal leaves jobs parked', (Host.Sends = 0) And (Host.Stops = 0));
    Finally
      While AssistantModalDepth > 0 Do
        EndAssistantModal;
    End;
    PumpUntil(Prompt);
    CheckSynchronize(50);
    Check('modal exit completes the prompt', (Prompt.Status = 200) And (Pos('turn-1', Prompt.Answer) > 0) And (Host.Sends = 1));
    Check('modal exit runs Stop once and clears its indicator', (Host.Stops = 1) And (Not MonitorCommandStopPending));
  Finally
    SetMonitorCommandHost(Nil);
    ResetMonitorCommands;
    Stop.Free;
    Prompt.Free;
    Host.Free;
  End;
End;

Procedure TestThrowingHandler;
Const
  NextPrompt = '{"id":"after-error","type":"send","args":{"text":"next"}}';
Var
  Host: TFakeHost;
  Worker: TSendThread;
  Status: Integer;
  Answer: String;
Begin
  Host := TFakeHost.Create;
  Worker := TSendThread.Create(True);
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  Try
    Host.ThrowOnSend := True;
    Worker.Start;
    PumpUntil(Worker);
    Check('a throwing handler records and replays a failure', (Worker.Status = 500) And (Pos('Test handler failed.', Worker.Answer) > 0) And
      (Host.Sends = 1));
    Host.ThrowOnSend := False;
    ServeMonitorCommand(NextPrompt, Status, Answer);
    Check('the next job succeeds after an exception', (Status = 200) And (Pos('turn-1', Answer) > 0) And (Host.Sends = 2));
  Finally
    SetMonitorCommandHost(Nil);
    ResetMonitorCommands;
    Worker.Free;
    Host.Free;
  End;
End;

Procedure TestRetirementDuringHandler;
Const
  Prompt = '{"id":"running-retired","type":"send","args":{"text":"hello"}}';
Var
  Host: TFakeHost;
  Worker: TSendThread;
  Status: Integer;
  Answer: String;
Begin
  Host := TFakeHost.Create;
  Worker := TSendThread.Create(True);
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  Try
    Host.RetireOnSend := True;
    Worker.RequestBody := Prompt;
    Worker.ListenerGeneration := MonitorCommandGeneration;
    Worker.Start;
    PumpUntil(Worker);
    Check('a running job reports retirement instead of its late success', (Worker.Status = 503) And
      (Pos('no_session', Worker.Answer) > 0) And (Host.Sends = 1));
    Host.RetireOnSend := False;
    ServeMonitorCommand(Prompt, Status, Answer, MonitorCommandGeneration);
    Check('the late completion does not enter the replacement receipt table', (Status = 200) And
      (Pos('turn-1', Answer) > 0) And (Host.Sends = 2));
  Finally
    SetMonitorCommandHost(Nil);
    ResetMonitorCommands;
    Worker.Free;
    Host.Free;
  End;
End;

Procedure TestOldGeneration;
Const
  Prompt = '{"id":"restart-send","type":"send","args":{"text":"hello"}}';
  ListenerPort = 56131;
Var
  Host, Replacement: TFakeHost;
  Worker: TSendThread;
  OldGeneration, Start: QWord;
  Status: Integer;
  Answer, ListenError: String;
  UseHttps, Listening: Boolean;
Begin
  UseHttps := ParamStr(1) = '--https';
  Host := TFakeHost.Create;
  Replacement := TFakeHost.Create;
  Worker := Nil;
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  Try
    If UseHttps Then
      Begin
        SetWorkflowSettingsDirectory(ExtractFilePath(ParamStr(0)));
        Listening := StartMonitorHttps('127.0.0.1', ListenerPort, ListenError);
        Check('HTTPS listener starts: ' + ListenError, Listening);
        If Not Listening Then
          Exit;
      End;
    OldGeneration := MonitorCommandGeneration;
    Worker := TSendThread.Create(True);
    Worker.ListenerGeneration := OldGeneration;
    Worker.RequestBody := Prompt;
    BeginAssistantModal;
    Try
      Worker.Start;
      Sleep(100);
      Check('old prompt is waiting at shutdown', Not Worker.Finished);
      Start := GetTickCount64;
      If UseHttps Then
        StopMonitorHttps
      Else
        AdvanceMonitorCommandGeneration;
      While (Not Worker.Finished) And (GetTickCount64 - Start < 1000) Do
        Sleep(1);
      Check('retirement wakes the HTTP waiter without pumping the IDE', Worker.Finished);
      Worker.WaitFor;
      Check('retired waiter sees the session ended', (Worker.Status = 503) And (Pos('no_session', Worker.Answer) > 0));
      SetMonitorCommandHost(Replacement);
      If UseHttps Then
        Begin
          Listening := StartMonitorHttps('127.0.0.1', ListenerPort, ListenError);
          Check('HTTPS listener restarts on the same port: ' + ListenError, Listening);
          If Not Listening Then
            Exit;
        End;
      ServeMonitorCommand(Prompt, Status, Answer, OldGeneration);
      Check('an old listener cannot admit a late request after restart', (Status = 503) And (Pos('no_session', Answer) > 0));
    Finally
      EndAssistantModal;
    End;
    CheckSynchronize(50);
    Check('retired jobs never execute in the replacement session', (Host.Sends = 0) And (Replacement.Sends = 0));
    ServeMonitorCommand(Prompt, Status, Answer, MonitorCommandGeneration);
    Check('the replacement accepts fresh work', (Status = 200) And (Pos('turn-1', Answer) > 0) And (Replacement.Sends = 1));
  Finally
    If UseHttps Then
      Begin
        StopMonitorHttps;
        SetWorkflowSettingsDirectory('');
      End;
    SetMonitorCommandHost(Nil);
    ResetMonitorCommands;
    Worker.Free;
    Replacement.Free;
    Host.Free;
  End;
End;

Type
  TPlanHost = Class(TMonitorCommandHost)
    Order: String;
    Sends: Integer;
    Function KnownTurn(Const CommandId: String; Out TurnId: String): Boolean; Override;
    Function SetMode(Const ModeText: String): TMonitorHostAnswer; Override;
    Function Send(Const Text: String; SaveFirst: Boolean; Const CommandId: String): TMonitorHostAnswer; Override;
  End;

Function TPlanHost.KnownTurn(Const CommandId: String; Out TurnId: String): Boolean;
Begin
  TurnId := '';
  Result := False;
End;

Function TPlanHost.SetMode(Const ModeText: String): TMonitorHostAnswer;
Begin
  Order := Order + 'mode:' + ModeText + ';';
  Result.Ok := True;
  Result.Reason := '';
  Result.Message := '';
  Result.TurnId := '';
End;

Function TPlanHost.Send(Const Text: String; SaveFirst: Boolean; Const CommandId: String): TMonitorHostAnswer;
Begin
  Inc(Sends);
  Order := Order + 'send:' + Text + ';';
  Result.Ok := True;
  Result.Reason := '';
  Result.Message := '';
  Result.TurnId := 'turn-plan';
End;

Procedure TestPlanPromptDoesNotPaintThePlan;
Var
  Host: TPlanHost;
  Status: Integer;
  Answer: String;
  Before: Int64;
Begin
  Host := TPlanHost.Create;
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  Before := MonitorSnapshotRev;
  ServeMonitorCommand('{"id":"cmd-plan-mode","type":"set_mode","args":{"mode":"plan"}}', Status, Answer);
  ServeMonitorCommand('{"id":"cmd-plan-send","type":"send","args":{"text":"Rewrite the next item","save_first":false}}', Status, Answer);
  Check('plan mode is applied before the prompt', Host.Order = 'mode:plan;send:Rewrite the next item;');
  Check('the send starts one turn', (Host.Sends = 1) And (Status = 200));
  ServeMonitorCommand('{"id":"cmd-plan-send","type":"send","args":{"text":"Rewrite the next item","save_first":false}}', Status, Answer);
  Check('a dropped send retries without a second turn', (Host.Sends = 1) And (Pos('turn-plan', Answer) > 0));
  Check('the command reply does not change the plan display', MonitorSnapshotRev = Before);
  Host.Free;
End;

Procedure TestAndroidPromptFixture;
Var
  Host: TPlanHost;
  Fixture: TStringList;
  Expected, Answer: String;
  Index, Status: Integer;
Begin
  Expected := 'prefix'#9#10#13'"\ '#$C3#$A9#$E6#$BC#$A2#$F0#$9F#$92#$A1' ';
  For Index := 0 To 31 Do
    Expected := Expected + Chr(Index);
  Expected := Expected + ' suffix';
  Host := TPlanHost.Create;
  Fixture := TStringList.Create;
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  Try
    Fixture.LoadFromFile('Tests/Fixtures/Monitor/v4/request-send-controls.json');
    ServeMonitorCommand(Fixture.Text, Status, Answer);
    Check('Android prompt reaches the Pascal host byte for byte', (Status = 200) And (Host.Sends = 1) And
      (Host.Order = 'send:' + Expected + ';'));
  Finally
    SetMonitorCommandHost(Nil);
    ResetMonitorCommands;
    Fixture.Free;
    Host.Free;
  End;
End;

Begin
  FailCount := 0;
  TestOneSend;
  TestRestart;
  TestStop;
  TestUnsavedAndUnknown;
  TestSameIdRetriesAfterUnsaved;
  TestRunPlanReceipts;
  TestApprovalReceipts;
  TestRegisteredTurn;
  TestPlanPromptDoesNotPaintThePlan;
  TestCommandsDuringModal;
  TestThrowingHandler;
  TestRetirementDuringHandler;
  TestOldGeneration;
  TestAndroidPromptFixture;
  ResetMonitorCommands;
  SetMonitorCommandHost(Nil);
  If FailCount = 0 Then
    WriteLn('AssistantMonitorCommandsTest passed')
  Else
    Begin
      WriteLn(FailCount, ' check(s) failed');
      Halt(1);
    End;
End.
