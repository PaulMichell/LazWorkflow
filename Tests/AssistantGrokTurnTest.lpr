Program AssistantGrokTurnTest;

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, StrUtils, AssistantActor, AssistantCapabilities, AssistantConversation, AssistantEvents,
  AssistantGrokTurn, AssistantHttps, AssistantService, AssistantTurnContracts, AssistantTurnCoordinator, AssistantWorkTarget;

Type
  TFixtureActor = Class(TAssistantActor)
  Protected
    Function PostRound(Const Url, RequestJson, Headers: String; Control: THttpsStreamControl; Out Code: Integer;
      Out ErrorText: String): Boolean; Override;
    Function WaitForReconnect: Boolean; Override;
  End;

  TFixtureService = Class(TAssistantService)
  Protected
    Function AcquireStreamToken(Out AccessToken: String): Boolean; Override;
    Function CreateStreamWorker(Const AccessToken, ToolsJson, EventsFile: String; OnToken: TAssistantStreamEvent): TThread; Override;
  End;

  TFixtureBackend = Class(TGrokTurnBackend)
  Protected
    Function CreateService: TAssistantService; Override;
  End;

  TGateway = Class(TInterfacedObject, IAssistantRunGateway)
    Calls, Terminals, Revocations: Integer;
    Partial, LocalDone: Boolean;
    Procedure Token(Const Content, Thinking: String; Done: Boolean; Const ErrorText: String);
    Procedure Revoke(Const RunId: String);
    Procedure CancelApprovals(Const RunId: String);
    Function Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
    Procedure Observe(Const Update: TAssistantTurnUpdate);
  End;

Var
  Requests: Array[1..14] Of String;
  RoundCount, Waits, Workers: Integer;
  LocalTools: Array[8..9] Of Boolean;
  Coordinator: TAssistantTurnCoordinator;
  Gateway: TGateway;
  History: TAssistantConversationStore;
  Input: TAssistantTurnInput;
  Options: TAssistantTurnOptions;

Procedure Check(Condition: Boolean; Const Description: String);
Begin
  If Not Condition Then Raise Exception.Create(Description);
  WriteLn('ok   ', Description);
End;

Function TFixtureBackend.CreateService: TAssistantService;
Begin
  Result := TFixtureService.Create;
End;

Function TFixtureService.AcquireStreamToken(Out AccessToken: String): Boolean;
Begin
  AccessToken := 'fixture';
  Result := True;
End;

Function TFixtureService.CreateStreamWorker(Const AccessToken, ToolsJson, EventsFile: String; OnToken: TAssistantStreamEvent): TThread;
Begin
  Inc(Workers);
  If RoundCount In [7, 8] Then LocalTools[RoundCount + 1] := ToolsJson <> '';
  Result := TFixtureActor.Create(Self, 'https://fixture.invalid', AccessToken, Model, '', ToolsJson, '', OnToken);
End;

Function TFixtureActor.WaitForReconnect: Boolean;
Begin
  Inc(Waits);
  Result := Not Terminated;
End;

Function TFixtureActor.PostRound(Const Url, RequestJson, Headers: String; Control: THttpsStreamControl; Out Code: Integer;
  Out ErrorText: String): Boolean;
Var
  Deadline: QWord;
Begin
  Result := True;
  Code := 200;
  ErrorText := '';
  Inc(RoundCount);
  If RoundCount <= High(Requests) Then Requests[RoundCount] := RequestJson;
  Case RoundCount Of
    1:
      HttpsChunk('data: {"type":"response.completed","response":{"output":[' +
        '{"type":"function_call","id":"fc_a","call_id":"first","name":"get_project_info","arguments":"{}"},' +
        '{"type":"function_call","id":"fc_b","call_id":"second","name":"list_directory","arguments":"{}"}]}}'#10#10);
    2, 6, 7: Code := 503;
    3, 4, 8..14:
      Begin
        HttpsChunk('data: {"type":"response.output_text.delta","delta":"Finished."}'#10#10);
        HttpsChunk('data: {"type":"response.completed","response":{"model":"grok-served","output":[]}}'#10#10);
      End;
    5:
      Begin
        HttpsChunk('data: {"type":"response.output_text.delta","delta":"Partial"}'#10#10);
        Deadline := GetTickCount64 + 5000;
        While Not Terminated And (GetTickCount64 < Deadline) Do Sleep(5);
      End;
  Else
    Code := 400;
  End;
End;

Procedure TGateway.Token(Const Content, Thinking: String; Done: Boolean; Const ErrorText: String);
Begin
  If Done Then LocalDone := (ErrorText = '') And (Content = 'Finished.');
End;

Procedure TGateway.Revoke(Const RunId: String);
Begin
  Inc(Revocations);
End;

Procedure TGateway.CancelApprovals(Const RunId: String);
Begin
End;

Function TGateway.Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
Begin
  Inc(Calls);
  Result := ((GetCurrentThreadID = MainThreadID) = (ToolName = 'get_project_info')) And
    (RunId = 'multi') And (ArgumentsJSON = '{}') And
    (((Calls = 1) And (CallId = 'first') And (ToolName = 'get_project_info')) Or
    ((Calls = 2) And (CallId = 'second') And (ToolName = 'list_directory')));
  If Result Then Output := 'fixture-' + CallId Else Output := 'unexpected call';
End;

Procedure TGateway.Observe(Const Update: TAssistantTurnUpdate);
Begin
  If Update.Snapshot.Done Then Inc(Terminals);
  If Update.Snapshot.Content = 'Partial' Then Partial := True;
End;

Procedure Run(Const Id, Prompt: String; Cancel: Boolean);
Var
  Deadline: QWord;
  Before: Integer;
Begin
  Input.RunId := Id;
  Input.ModelInput := Prompt;
  Input.DisplayText := Prompt;
  Before := Gateway.Terminals;
  Check(Coordinator.Start(Input, Options), 'accepted ' + Id);
  Deadline := GetTickCount64 + 10000;
  While (Gateway.Terminals = Before) And (GetTickCount64 < Deadline) Do
    Begin
      CheckSynchronize(10);
      If Cancel And Gateway.Partial Then Coordinator.Stop;
    End;
  CheckSynchronize;
  If Coordinator.LastUpdate.Snapshot.ErrorText <> '' Then WriteLn(Coordinator.LastUpdate.Snapshot.ErrorText);
  Check((Gateway.Terminals = Before + 1) And (Gateway.Revocations = Before + 1) And (History.TurnCount = Before + 1), 'one outcome ' + Id);
End;

Procedure CheckLocal;
Var
  Client: TFixtureService;
  Deadline: QWord;
  Index: Integer;
Begin
  Client := TFixtureService.Create;
  Try
    Client.SetActiveMode(amInspect);
    Client.MaxPromptTokens := 50000;
    For Index := 1 To 10 Do
      Client.AddMessage(amrUser, 'prior-' + IntToStr(Index) + StringOfChar('x', 30000));
    Client.NoteMessagesStored;
    For Index := 8 To 9 Do
      Begin
        Client.AddUserMessage('local-' + IntToStr(Index), Nil);
        Gateway.LocalDone := False;
        Check(TGrokTurnBackend.StartLocal(Client, 'run-' + IntToStr(Index), Index = 8, @Gateway.Token), 'start local stream');
        Deadline := GetTickCount64 + 5000;
        While Not Gateway.LocalDone And (GetTickCount64 < Deadline) Do CheckSynchronize(10);
        Check(Gateway.LocalDone, 'deliver local completion');
        Client.MarkStreamComplete;
      End;
    Check((Client.LastTrimNotice <> '') And (Pos('prior-', Client.ExportUnstoredMessagesJson) = 0) And
      (Pos('local-8', Client.ExportUnstoredMessagesJson) > 0) And (Pos('local-9', Client.ExportUnstoredMessagesJson) > 0),
      'compaction keeps stored history outside the new exchange');
    Check(LocalTools[8] And Not LocalTools[9] And
      (Pos('local-8', Requests[9]) > 0), 'local review keeps history and disables tools');
  Finally
    Client.Free;
  End;
End;

Var
  Root, Problem, Marker: String;
  TestMode: TAssistantMode;
  Info: TAssistantBackendInfo;
  Turn: TConversationTurn;
  Owner: IAssistantRunGateway;
Begin
  Check(HasAssistantTurnFactory('grok') And FindAssistantBackend('grok', Info), 'production factory');
  Info.Id := 'fixture-grok';
  RegisterAssistantBackend(Info);
  RegisterAssistantTurnFactory(Info.Id, TFixtureBackend);
  Root := ExpandFileName('Temporary/Grok-' + NewMonitorConversationId);
  ForceDirectories(Root);
  Check(AssistantTarget.SelectFolder(Root, Problem), 'select fixture folder');
  History := TAssistantConversationStore.Create;
  Try
    History.SetProjectRoot(Root);
    History.Load;
    Gateway := TGateway.Create;
    Owner := Gateway;
    Coordinator := TAssistantTurnCoordinator.Create(History, Owner, @Gateway.Observe);
    Input.ConversationId := History.OpenConversationId;
    Input.Target := AssistantTarget.Identity;
    Input.Model := 'grok-fixture';
    Input.Mode := amInspect;
    Options.BackendId := Info.Id;
    Options.Offer.InspectFiles := True;
    Options.RetryLimit := 1;
    Input.PromptOrigin := poHarness;
    Run('multi', 'unique-opening', False);
    Check((Length(Coordinator.LastUpdate.Snapshot.PromptOrigins) = 1) And
      (Coordinator.LastUpdate.Snapshot.PromptOrigins[0] = poHarness), 'actor retry keeps one generated prompt');
    Input.PromptOrigin := poManual;
    Check((RoundCount = 3) And (Waits = 1) And (Workers = 1) And (Gateway.Calls = 2), 'retry only the interrupted round');
    Check((Requests[2] = Requests[3]) And (Pos('fixture-first', Requests[3]) > 0) And (Pos('fixture-second', Requests[3]) > 0),
      'both tool results survive retry');
    Check(History.GetTurn(0, Turn) And (Turn.Response = 'Finished.') And (Turn.MessagesJson <> '') And
      (Coordinator.LastUpdate.Snapshot.ToolCount = 2), 'store completed tool exchange');
    Check((Turn.Attribution.RequestedModel = 'grok-fixture') And (Turn.Attribution.ReportedModel = 'grok-served'),
      'Grok records the reported model separately');
    Run('follow', 'unique-followup', False);
    Check((Length(Coordinator.LastUpdate.Snapshot.PromptOrigins) = 1) And
      (Coordinator.LastUpdate.Snapshot.PromptOrigins[0] = poManual), 'next message starts with manual origin');
    Check((Pos('unique-opening', Requests[4]) > 0) And (PosEx('unique-opening', Requests[4], Pos('unique-opening', Requests[4]) + 1) = 0) And
      (Pos('fixture-first', Requests[4]) > 0) And (Pos('unique-followup', Requests[4]) > 0), 'restore local history once');
    Check(History.GetTurn(1, Turn) And (Pos('unique-opening', Turn.MessagesJson) = 0), 'save only new messages');
    Check((Pos('prompt_origins', Requests[4]) = 0) And (Pos('connection_name', Requests[4]) = 0), 'attribution stays off the wire');
    Run('cancel', 'stream until cancelled', True);
    Check(Gateway.Partial And (Coordinator.LastUpdate.Snapshot.Fault = afkCancelled) And (RoundCount = 5) And
      (Gateway.Calls = 2), 'cancel during streaming without replay');
    Run('exhaust', 'bounded retry', False);
    Check((RoundCount = 7) And (Waits = 2) And (Workers = 4) And (Coordinator.LastUpdate.Snapshot.Fault = afkTurnFailed),
      'one shared retry allowance across actor and coordinator');
    CheckLocal;
    For TestMode := Low(TAssistantMode) To High(TAssistantMode) Do
      Begin
        Input.Mode := TestMode;
        Marker := 'grok-matrix-' + AssistantModeToStr(TestMode);
        Run(Marker, Marker, False);
        Check((Pos(Marker, Requests[RoundCount]) > 0) And (PosEx(Marker, Requests[RoundCount], Pos(Marker, Requests[RoundCount]) + 1) = 0)
          And History.GetTurn(History.TurnCount - 1, Turn) And (Turn.Prompt = Marker) And (Turn.Response = 'Finished.'), Marker);
      End;
  Finally
    Coordinator.Free;
    History.Free;
    AssistantTarget.SelectProject;
  End;
End.
