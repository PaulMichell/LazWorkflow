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
  AssistantSessionObserve;

Var
  FailCount: Integer;

Type
  TFakeHost = Class(TMonitorCommandHost)
    Sends, Stops, PlanCalls, PlanRuns: Integer;
    StoredId, StoredTurn: String;
    Unsaved: Boolean;
    Function KnownTurn(Const CommandId: String; Out TurnId: String): Boolean; Override;
    Function Send(Const Text: String; SaveFirst: Boolean; Const CommandId: String): TMonitorHostAnswer; Override;
    Function Stop: TMonitorHostAnswer; Override;
    Function RunPlan(SaveFirst: Boolean): TMonitorHostAnswer; Override;
  End;

  TSendThread = Class(TThread)
    Status: Integer;
    RequestBody, Answer: String;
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
      ServeMonitorCommand(RequestBody, Status, Answer);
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

Procedure TestOldGeneration;
Var
  Host: TFakeHost;
  Worker: TStopThread;
Begin
  Host := TFakeHost.Create;
  SetMonitorCommandHost(Host);
  ResetMonitorCommands;
  Worker := TStopThread.Create(True);
  Worker.FreeOnTerminate := False;
  Worker.Start;
  Sleep(800);
  AdvanceMonitorCommandGeneration;
  CheckSynchronize(50);
  Worker.WaitFor;
  Check('old listener generation does not run', Host.Stops = 0);
  Worker.Free;
  Host.Free;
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
  TestOldGeneration;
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
