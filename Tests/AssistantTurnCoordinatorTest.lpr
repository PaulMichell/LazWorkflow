Program AssistantTurnCoordinatorTest;

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, AssistantConversation, AssistantEvents, AssistantImages, AssistantCapabilities,
  AssistantTurnContracts, AssistantTurnCoordinator, AssistantTrace, AssistantPlanRun, AssistantTurnFinish,
  AssistantService, AssistantProtocol;

Type
  TGateway = Class(TInterfacedObject, IAssistantRunGateway)
  Public
    Revoked, Approvals, Calls, Terminals, Updates: Integer;
    Procedure Revoke(Const RunId: String);
    Procedure CancelApprovals(Const RunId: String);
    Function Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
    Procedure Observe(Const Update: TAssistantTurnUpdate);
    Function ContinueOnce(Truncated, ToolRoundCap, HadToolRound: Boolean; Const AssistantText: String): Boolean;
  End;

  TFake = Class(TAssistantTurnBackend)
  Public
    Procedure Start(Const Request: TAssistantTurnRequest); Override;
    Procedure DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin); Override;
    Procedure Cancel(Const RunId: String); Override;
  End;

  TCompletion = Class(TThread)
  Protected
    Procedure Execute; Override;
  End;

Var
  Sink: IAssistantTurnEvents;
  Access: IAssistantTurnTools;
  Starts, Cancels: Integer;
  Captured, Input: TAssistantTurnInput;
  Options: TAssistantTurnOptions;
  Coordinator: TAssistantTurnCoordinator;
  History: TAssistantConversationStore;
  Gateway: TGateway;

Procedure Check(Value: Boolean; Const Description: String);
Begin
  If Not Value Then Raise Exception.Create('FAIL ' + Description);
  WriteLn('ok   ', Description);
End;

Procedure TGateway.Revoke(Const RunId: String);
Begin
  Inc(Revoked);
End;

Procedure TGateway.CancelApprovals(Const RunId: String);
Begin
  Inc(Approvals);
End;

Function TGateway.Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
Begin
  Inc(Calls);
  Output := 'ok';
  Result := True;
End;

Procedure TGateway.Observe(Const Update: TAssistantTurnUpdate);
Begin
  If GetCurrentThreadID <> MainThreadID Then Raise Exception.Create('worker notification');
  Inc(Updates);
  If Update.Snapshot.Done Then
    Begin
      If Update.StorageError <> '' Then Raise Exception.Create(Update.StorageError);
      Inc(Terminals);
    End;
End;

Procedure TFake.Start(Const Request: TAssistantTurnRequest);
Begin
  Inc(Starts);
  Captured := Request.Snapshot;
  Sink := Events;
  Access := Tools;
  If Captured.RunId = 'failure' Then Raise Exception.Create('launch refused');
End;

Function TGateway.ContinueOnce(Truncated, ToolRoundCap, HadToolRound: Boolean; Const AssistantText: String): Boolean;
Begin
  Result := Truncated;
End;

Procedure TFake.DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin);
Begin
  Check((Origin = poManual) And (MessageText = Input.DisplayText), 'identical text can be a manual steer');
End;

Procedure TFake.Cancel(Const RunId: String);
Begin
  Inc(Cancels);
  Events.Finish(RunId, Default(TAssistantTurnSnapshot));
End;

Procedure Deliver(Const Destination: IAssistantTurnEvents; Const Id: String);
Var
  Event: TAssistantEvent;
  Final: TAssistantTurnSnapshot;
Begin
  Event := Default(TAssistantEvent);
  Event.Kind := aekContentDelta;
  Event.Text := 'answer';
  Destination.Publish(Id, Event);
  Final := Default(TAssistantTurnSnapshot);
  Final.Usage.HasTotal := True;
  Final.Usage.TotalTokens := 17;
  Final.Attribution.ReportedModel := 'served-version';
  Destination.Finish(Id, Final);
  Destination.Finish(Id, Final);
End;

Procedure TCompletion.Execute;
Begin
  Deliver(Sink, Captured.RunId);
End;

Procedure BeginRun(Const Id: String);
Begin
  Input.RunId := Id;
  Check(Coordinator.Start(Input, Options), 'accepted ' + Id);
End;

Procedure Drop(Safe: Boolean);
Var
  Final: TAssistantTurnSnapshot;
Begin
  Final := Default(TAssistantTurnSnapshot);
  Final.Usage.HasTotal := True;
  Final.Usage.TotalTokens := 11;
  Final.ReplaySafe := Safe;
  Final.Fault := afkTurnFailed;
  Final.ErrorText := 'connection reset';
  Sink.Finish(Captured.RunId, Final);
  CheckSynchronize;
End;

Procedure CheckMixedHistory(Const PlanText: String);
Var
  Trace: TAssistantTrace;
  Service: TAssistantService;
  Reopened: TAssistantConversationStore;
  Items: TSamplerInputItemArray;
  StartIndex, Index: Integer;
  Turn: TConversationTurn;
  ImageRefs: TAssistantImageRefArray;

  Function ExpectedHeading(TurnIndex: Integer): String;
  Begin
    If TurnIndex In [2, 4] Then Result := 'Assistant' Else Result := 'User';
  End;

  Procedure Send(Const RunId, Body, Heading: String; Origin: TAssistantPromptOrigin; Const Images: TAssistantImageRefArray);
  Var
    Event: TAssistantEvent;
    Final: TAssistantTurnSnapshot;
    Snapshot: TAssistantTurnSnapshot;
  Begin
    Input.DisplayText := Body;
    Input.ModelInput := AssistantImageModelText(Body, Length(Images));
    Input.Attachments := Images;
    Input.PromptOrigin := Origin;
    Input.EventsFile := CreateAssistantEventsFilePath(History.ProjectRoot);
    BeginRun(RunId);
    Check((Captured.ModelInput = Input.ModelInput) And (Captured.PromptOrigin = Origin) And
      (Length(Captured.Attachments) = Length(Images)), RunId + ' dispatch');
    Service.AddUserMessage(Captured.ModelInput, Captured.Attachments, Captured.PromptOrigin);
    Event := Default(TAssistantEvent);
    Event.Kind := aekContentDelta;
    Event.Text := 'partial';
    Sink.Publish(RunId, Event);
    CheckSynchronize;
    Snapshot := Coordinator.LastUpdate.Snapshot;
    Trace.Clear;
    Trace.SetTurnIdentity(Snapshot.Attribution, Snapshot.PromptOrigins);
    If Length(Images) > 0 Then Trace.SetUserImages([Images[0].Id], [Images[0].Name]) Else Trace.EnsureUser(Body);
    Trace.EnsureAnswer.Body := Snapshot.Content;
    Check((Trace[0].Title = Heading) And (Trace[0].Kind = tbkUser) And (Trace[1].Body = 'partial') And
      (Trace[1].Title = Input.Attribution.ConnectionName), RunId + ' streamed titles');
    Final := Default(TAssistantTurnSnapshot);
    Final.Attribution.ReportedModel := Input.Model + '-served';
    Sink.Finish(RunId, Final);
    CheckSynchronize;
    Check(History.GetTurn(History.TurnCount - 1, Turn), RunId + ' saved');
    Trace.RestoreTurn(Turn, History.ProjectRoot);
    Check((Trace[0].Title = Heading) And (Trace[Trace.Count - 1].Title = Input.Attribution.ConnectionName) And
      (Trace.JoinedAnswers = 'partial'), RunId + ' completed titles');
    Service.AddMessage(amrAssistant, 'partial');
  End;

Begin
  Trace := TAssistantTrace.Create;
  Try
    Service := TAssistantService.Create;
    Try
      StartIndex := History.TurnCount;
      Input.IsolatedSession := True;
      Input.Attribution.ConnectionId := 'desk';
      Input.Attribution.ConnectionName := 'Desk';
      Input.Model := 'alpha';
      Send('typed', 'Review this', 'User', poManual, Nil);
      SetLength(ImageRefs, 1);
      ImageRefs[0].Id := 'shot';
      ImageRefs[0].Name := 'shot.png';
      ImageRefs[0].Mime := 'image/png';
      Send('image', '', 'User', poManual, ImageRefs);
      Input.Attribution.ConnectionId := 'review';
      Input.Attribution.ConnectionName := 'Review';
      Input.Model := 'beta';
      Send('plan', PlanText, 'Assistant', poHarness, Nil);
      Send('copy', PlanText, 'User', poManual, Nil);
      Send('continue', AssistantContinuationInstruction, 'Assistant', poHarness, Nil);
      Items := Service.ExportSamplerItems;
      Index := Length(Items) - 10;
      Check((Index >= 0) And (Items[Index].Content = 'Review this') And
        (Items[Index + 2].Content = AssistantImageLookText) And (Length(Items[Index + 2].ImageRefs) = 1) And
        (Items[Index + 2].ImageRefs[0].Id = 'shot') And (Items[Index + 4].Content = PlanText) And
        (Items[Index + 6].Content = PlanText) And (Items[Index + 8].Content = AssistantContinuationInstruction), 'outgoing prompt content');
      While Index < Length(Items) Do
        Begin
          Check((Items[Index].Role = 'user') And (Items[Index + 1].Role = 'assistant') And
            (Items[Index + 1].Content = 'partial'), 'outgoing roles and reply content');
          Inc(Index, 2);
        End;
      Input.Attribution.ConnectionName := 'Revised';
      Input.Model := 'gamma';
      Reopened := TAssistantConversationStore.Create;
      Try
        Reopened.SetProjectRoot(History.ProjectRoot);
        Reopened.Load;
        For Index := 0 To 4 Do
          Begin
            Check(Reopened.GetTurn(StartIndex + Index, Turn), 'reopened turn');
            Check(Trace.ReplayFromEventsFile(AssistantEventsAbsolutePath(Turn.EventsFile, History.ProjectRoot),
              Turn.Prompt, Turn.Thinking, Turn.Response) And (Trace[Trace.Count - 1].Title = Turn.Attribution.ConnectionName), 'event log reply');
            Trace.RestoreTurn(Turn, History.ProjectRoot);
            Check((Trace[0].Kind = tbkUser) And (Trace[0].Title = ExpectedHeading(Index)), 'replayed prompt origin');
            If Index < 2 Then
              Check((Trace[Trace.Count - 1].Title = 'Desk') And (Turn.Attribution.RequestedModel = 'alpha') And
                (Turn.Attribution.ReportedModel = 'alpha-served'), 'original desk identity')
            Else
              Check((Trace[Trace.Count - 1].Title = 'Review') And (Turn.Attribution.RequestedModel = 'beta') And
                (Turn.Attribution.ReportedModel = 'beta-served'), 'pre-rename identity');
            Turn.TraceJson := '';
            Turn.EventsFile := '';
            Trace.RestoreTurn(Turn, History.ProjectRoot);
            Check((Trace[Trace.Count - 1].Title = Turn.Attribution.ConnectionName) And
              (Trace[0].Kind = tbkUser) And (Trace[0].Title = ExpectedHeading(Index)), 'text restoration');
          End;
      Finally
        Reopened.Free;
      End;
      History.Load;
      Send('renamed', 'Again', 'User', poManual, Nil);
      Check((Turn.Attribution.ConnectionId = 'review') And (Turn.Attribution.RequestedModel = 'gamma') And
        (Turn.Attribution.ReportedModel = 'gamma-served'), 'renamed connection uses new model');
    Finally
      Service.Free;
    End;
  Finally
    Trace.Free;
  End;
End;

Procedure Exercise;
Var
  Old: IAssistantTurnEvents;
  Worker: TCompletion;
  Before, Count, Index: Integer;
  Turn: TConversationTurn;
  Output, Prompt: String;
  Final: TAssistantTurnSnapshot;
  Origins: TAssistantPromptOrigins;
  Recorded: TAssistantEventArray;
  Reopened: TAssistantConversationStore;
Begin
  BeginRun('failure');
  Check((Coordinator.LastUpdate.Snapshot.Fault = afkStartFailed) And (Gateway.Terminals = 1), 'start failure settles once');
  Old := Sink;
  Input.Attribution.ConnectionId := 'first-id';
  Input.Attribution.ConnectionName := 'Original "Desk"';
  BeginRun('normal');
  Input.Attribution.ConnectionId := 'next-id';
  Input.Attribution.ConnectionName := 'Renamed';
  Check((Captured.Attribution.ConnectionId = 'first-id') And (Captured.Attribution.RequestedModel = 'fake'), 'dispatch identity');
  Check((Captured.Instructions <> '') And (Length(Captured.Tools) > 0), 'harness and catalogue');
  Check(Not Access.Execute('normal', '1', 'write_file', '{}', Output), 'inspect excludes write');
  Deliver(Old, 'normal');
  Deliver(Sink, 'wrong');
  Worker := TCompletion.Create(True);
  Try
    Worker.Start;
    Worker.WaitFor;
    CheckSynchronize;
  Finally
    Worker.Free;
  End;
  Coordinator.Stop;
  Check((Gateway.Terminals = 2) And History.GetTurn(1, Turn) And (Turn.Response = 'answer') And
    (Turn.Prompt = 'visible') And (Turn.TokenEstimate = 17), 'main thread completion and one transcript row');
  Check((Turn.Attribution.ConnectionName = 'Original "Desk"') And (Turn.Attribution.ConnectionId = 'first-id') And
    (Turn.Attribution.RequestedModel = 'fake') And (Turn.Attribution.ReportedModel = 'served-version'), 'saved dispatch survives rename');
  For Index := 1 To 12 Do
    Begin
      BeginRun('race' + IntToStr(Index));
      Worker := TCompletion.Create(True);
      Try
        Worker.Start;
        Coordinator.Stop;
        Worker.WaitFor;
        CheckSynchronize;
      Finally
        Worker.Free;
      End;
      Check((Gateway.Terminals = Index + 2) And (History.TurnCount = Gateway.Terminals), 'stop versus completion');
    End;
  BeginRun('retry');
  Before := Starts;
  Old := Sink;
  Prompt := Captured.Instructions;
  Drop(True);
  Check((Starts = Before + 1) And (Captured.Instructions = Prompt) And Not Coordinator.LastUpdate.Snapshot.Done, 'one safe retry');
  Deliver(Old, 'retry');
  Drop(True);
  Check((Starts = Before + 1) And Coordinator.LastUpdate.Snapshot.Done, 'retry cap and stale attempt');
  Check(Coordinator.LastUpdate.Snapshot.Usage.TotalTokens = 22, 'usage spans retries');
  BeginRun('unsafe');
  Before := Starts;
  Drop(False);
  Check((Starts = Before) And Coordinator.LastUpdate.Snapshot.Done, 'uncertain transport never replayed');
  BeginRun('tool');
  Before := Starts;
  Check(Access.Execute('tool', '2', 'read_file', '{}', Output), 'allowed tool dispatched');
  Drop(True);
  Check((Starts = Before) And Coordinator.LastUpdate.Snapshot.Done, 'tool dispatch vetoes replay');
  BeginRun('shared');
  Before := Starts;
  Check(Captured.RetryBudget.TryRetry(True), 'adapter consumes allowance');
  Drop(True);
  Check((Starts = Before) And Coordinator.LastUpdate.Snapshot.Done, 'shared cap');
  Old := Sink;
  Before := History.TurnCount;
  Count := Gateway.Terminals;
  Options.BackendId := 'alternate-test';
  Input.DisplayText := 'alternate prompt';
  Input.Mode := amChat;
  BeginRun('switch');
  Check((Length(Captured.Tools) = 0) And Not Access.Execute('switch', '4', 'read_file', '{}', Output), 'chat has no IDE access');
  Deliver(Old, 'switch');
  Deliver(Sink, 'switch');
  CheckSynchronize;
  Check((Gateway.Terminals = Count + 1) And History.GetTurn(Before, Turn) And (Turn.Prompt = 'alternate prompt') And
    (Turn.Response = 'answer'), 'switch isolates late output and appends one turn');
  Options.BackendId := 'coordinator-test';
  Input.DisplayText := 'return prompt';
  Input.Mode := amBuild;
  BeginRun('return');
  Deliver(Sink, 'return');
  CheckSynchronize;
  Check((Gateway.Terminals = Count + 2) And (History.TurnCount = Before + 2) And History.GetTurn(Before + 1, Turn) And
    (Turn.Prompt = 'return prompt'), 'switch back preserves transcript order');
  BeginRun('target');
  Coordinator.TargetChanged;
  Check((Gateway.Revoked = Gateway.Terminals) And (Gateway.Approvals = Gateway.Terminals) And
    Not Access.Execute('target', '3', 'read_file', '{}', Output), 'target change revokes and cancels approvals');
  Input.DisplayText := PlanWorkPrompt('Documents/Test.md', '4.2 Verify', 'in progress', 'Check titles.', 'Verification', False, False, '[]');
  Input.ModelInput := Input.DisplayText;
  Input.PromptOrigin := poHarness;
  Options.ContinueTurn := @Gateway.ContinueOnce;
  Input.EventsFile := CreateAssistantEventsFilePath(History.ProjectRoot);
  BeginRun('mixed');
  Check(Captured.Attribution.ConnectionId = 'next-id', 'new dispatch snapshots the next connection');
  Check(Captured.PromptOrigin = poHarness, 'generated opening prompt');
  Coordinator.Steer(Input.DisplayText, Nil, poManual);
  Final := Default(TAssistantTurnSnapshot);
  Final.Truncated := True;
  Sink.Finish('mixed', Final);
  CheckSynchronize;
  Check((Captured.PromptOrigin = poHarness) And (Captured.ModelInput = AssistantContinuationInstruction), 'generated continuation');
  Check((Coordinator.LastUpdate.Snapshot.Attribution.ConnectionId = 'next-id') And
    (Coordinator.LastUpdate.Snapshot.Attribution.ConnectionName = 'Renamed') And
    (Coordinator.LastUpdate.Snapshot.Attribution.RequestedModel = Input.Model),
    'suspended continuation keeps the running identity');
  Deliver(Sink, 'mixed');
  CheckSynchronize;
  Origins := Coordinator.LastUpdate.Snapshot.PromptOrigins;
  Check((Length(Origins) = 3) And (Origins[0] = poHarness) And (Origins[1] = poManual) And (Origins[2] = poHarness), 'mixed prompt order');
  Check(History.GetTurn(History.TurnCount - 1, Turn) And (Length(Turn.PromptOrigins) = 3) And
    (Turn.PromptOrigins[0] = poHarness) And (Turn.PromptOrigins[1] = poManual) And (Turn.PromptOrigins[2] = poHarness), 'stored mixed origins');
  Check(LoadAssistantEventsFile(Input.EventsFile, Recorded) And (Length(Recorded) >= 2) And
    (Recorded[0].Attribution.ConnectionName = 'Renamed') And (Recorded[High(Recorded)].Attribution.ReportedModel = 'served-version') And
    (Length(Recorded[High(Recorded)].PromptOrigins) = 3), 'event log preserves the request and final attribution');
  Reopened := TAssistantConversationStore.Create;
  Try
    Reopened.SetProjectRoot(History.ProjectRoot);
    Reopened.Load;
    Check(Reopened.GetTurn(1, Turn) And (Turn.Attribution.ConnectionId = 'first-id') And
      (Turn.Attribution.ConnectionName = 'Original "Desk"') And (Turn.Attribution.RequestedModel = 'fake') And
      (Turn.Attribution.ReportedModel = 'served-version'), 'reload keeps the first identity');
    Check(Reopened.GetTurn(Reopened.TurnCount - 1, Turn) And (Turn.Attribution.ConnectionId = 'next-id') And
      (Length(Turn.PromptOrigins) = 3) And (Turn.PromptOrigins[1] = poManual), 'reload keeps the next identity and mixed prompts');
  Finally
    Reopened.Free;
  End;
  Input.EventsFile := '';
  Options.ContinueTurn := Nil;
  Input.PromptOrigin := poManual;
  CheckMixedHistory(Input.DisplayText);
  BeginRun('close');
  Count := Gateway.Updates;
  Before := History.TurnCount;
  Deliver(Sink, 'close');
  FreeAndNil(Coordinator);
  Deliver(Sink, 'close');
  CheckSynchronize;
  Check((Count = Gateway.Updates) And (History.TurnCount = Before + 1) And History.GetTurn(Before, Turn) And
    (Turn.ErrorText = 'cancelled') And (Cancels >= 2), 'close detaches observer and settles once');
End;

Var
  Info: TAssistantBackendInfo;
  Owner: IAssistantRunGateway;
  Root: String;
Begin
  Info := Default(TAssistantBackendInfo);
  Info.Id := 'coordinator-test';
  Info.DisplayName := 'Fake';
  Info.ReadyKind := erSignedIn;
  Info.Support := AbsentCapabilitySet;
  Info.Support[acSteer] := asNative;
  RegisterAssistantBackend(Info);
  RegisterAssistantTurnFactory(Info.Id, TFake);
  Info.Id := 'alternate-test';
  RegisterAssistantBackend(Info);
  RegisterAssistantTurnFactory(Info.Id, TFake);
  Info.Id := 'coordinator-test';
  Root := ExpandFileName('Temporary/Coordinator-' + NewMonitorConversationId);
  ForceDirectories(Root);
  History := TAssistantConversationStore.Create;
  Try
    History.SetProjectRoot(Root);
    History.Load;
    Gateway := TGateway.Create;
    Owner := Gateway;
    Coordinator := TAssistantTurnCoordinator.Create(History, Owner, @Gateway.Observe);
    Input.Target := Root;
    Input.Mode := amInspect;
    Input.Model := 'fake';
    Input.DisplayText := 'visible';
    Input.ModelInput := 'model';
    Input.ConversationId := History.OpenConversationId;
    Options.BackendId := Info.Id;
    Options.Offer.InspectFiles := True;
    Options.RetryLimit := 1;
    Exercise;
  Finally
    Coordinator.Free;
    History.Free;
  End;
End.
