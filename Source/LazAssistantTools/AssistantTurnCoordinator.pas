Unit AssistantTurnCoordinator;

{ Main-thread ownership of interactive turns (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, AssistantConversation, AssistantEvents, AssistantImages, AssistantToolSpecs, AssistantTurnContracts, AssistantTurnFinish;

Type
  { Revoke must also reject calls already handed off but waiting for approval. }
  IAssistantRunGateway = Interface(IAssistantTurnTools)
    Procedure Revoke(Const RunId: String);
    Procedure CancelApprovals(Const RunId: String);
  End;

  TContinuationQuery = Function(Truncated, ToolRoundCap, HadToolRound: Boolean; Const AssistantText: String): Boolean Of Object;

  TAssistantTurnOptions = Record
    ContinueTurn: TContinuationQuery;
    BackendId, PlanFile, Catalogue: String;
    HostRecordsTurn: Boolean;
    Skills: TStrings;
    Offer: TAssistantBrokerOffer;
    Resume: Boolean;
    RetryLimit: Integer;
  End;

  TAssistantTurnUpdate = Record
    RunId: String;
    Snapshot: TAssistantTurnSnapshot;
    Event: TAssistantEvent;
    Classification: TAssistantTurnFinish;
    StorageError: String;
  End;
  TAssistantTurnNotify = Procedure(Const Update: TAssistantTurnUpdate) Of Object;

  { Control methods and destruction belong to the main thread. The conversation
    store must remain alive until Close. Only the attempt sink crosses threads. }
  TAssistantTurnCoordinator = Class
  Private
    Store: TAssistantConversationStore;
    Gateway: IAssistantRunGateway;
    Backend: IAssistantTurnBackend;
    Sink: IAssistantTurnEvents;
    Attempt: TObject;
    Input: TAssistantTurnInput;
    BackendId, PlanFile, StartedAt: String;
    StartedTick: QWord;
    Active, Closed, Settling, UsedTool, Steered, HostRecordsTurn: Boolean;
    AttemptPromptIndex: Integer;
    Current: TAssistantTurnUpdate;
    { Identity captured at Start. A credit wait, retry, or continuation must not drop it. }
    TurnAttribution: TAssistantAttribution;
    Notify: TAssistantTurnNotify;
    ContinueTurn: TContinuationQuery;
    Procedure StampTurnAttribution;
    Procedure Launch(Resume: Boolean);
    Procedure ReleaseAttempt(Cancel: Boolean);
    Procedure Receive(Const Event: TAssistantEvent; Const Final: TAssistantTurnSnapshot);
    Procedure Complete(Cancel: Boolean);
    Procedure RecordAttribution;
    Procedure SaveTurn;
    Procedure Changed;
  Public
    Constructor Create(History: TAssistantConversationStore; RunGateway: IAssistantRunGateway; OnUpdate: TAssistantTurnNotify);
    Destructor Destroy; Override;
    /// False means rejected before acceptance. Start failures settle accepted runs.
    Function Start(Const Value: TAssistantTurnInput; Const Options: TAssistantTurnOptions): Boolean;
    Procedure Steer(Const MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin);
    Procedure Stop;
    /// Invoke before rebinding the conversation or tool target.
    Procedure TargetChanged;
    /// Detach the UI before cancellation. The final outcome remains in LastUpdate.
    Procedure Close;
    Property Running: Boolean Read Active;
    Property LastUpdate: TAssistantTurnUpdate Read Current;
  End;

Implementation

Uses
  SysUtils, Math, AssistantCapabilities, AssistantHarness, AssistantRecovery, AssistantRecap, AssistantToolWire, AssistantConnections;

Type
  TRetryBudget = Class(TInterfacedObject, IAssistantRetryBudget)
  Public
    Remaining: LongInt;
    Function TryRetry(ReplaySafe: Boolean): Boolean;
  End;

  TDelivery = Record
    Event: TAssistantEvent;
    Final: TAssistantTurnSnapshot;
  End;

  TAttemptSink = Class(TInterfacedObject, IAssistantTurnEvents, IAssistantTurnTools, IAssistantMediaTools)
  Private
    Lock: TRTLCriticalSection;
    Owner: TAssistantTurnCoordinator;
    RunId: String;
    Gateway: IAssistantRunGateway;
    Allowed: TAssistantTurnTools;
    Pending: Array Of TDelivery;
    Finished, ToolCalled, Draining: Boolean;
    Procedure Enqueue(Const Id: String; Const Delivery: TDelivery);
    Procedure Drain;
  Public
    Constructor Create(Coordinator: TAssistantTurnCoordinator);
    Destructor Destroy; Override;
    Procedure Detach;
    Procedure Publish(Const Id: String; Const Event: TAssistantEvent);
    Procedure Finish(Const Id: String; Const Snapshot: TAssistantTurnSnapshot);
    Function Execute(Const Id, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
    Function ExecuteMedia(Const Id, CallId, ToolName, ArgumentsJSON: String; Out Output: String; Out Media: TTurnMedia): Boolean;
  End;

Function TRetryBudget.TryRetry(ReplaySafe: Boolean): Boolean;
Var
  Count: LongInt;
Begin
  Result := False;
  If Not AssistantMayReplayTurn(ReplaySafe) Then Exit;
  Repeat
    Count := InterlockedCompareExchange(Remaining, 0, 0);
    If Count <= 0 Then Exit;
  Until InterlockedCompareExchange(Remaining, Count - 1, Count) = Count;
  Result := True;
End;

Constructor TAttemptSink.Create(Coordinator: TAssistantTurnCoordinator);
Begin
  Inherited Create;
  InitCriticalSection(Lock);
  Owner := Coordinator;
  RunId := Owner.Input.RunId;
  Gateway := Owner.Gateway;
  Allowed := Owner.Input.Tools;
End;

Destructor TAttemptSink.Destroy;
Begin
  DoneCriticalSection(Lock);
  Inherited Destroy;
End;

Procedure TAttemptSink.Detach;
Begin
  EnterCriticalSection(Lock);
  Try
    Owner := Nil;
    Gateway := Nil;
    Pending := Nil;
  Finally
    LeaveCriticalSection(Lock);
  End;
  TThread.RemoveQueuedEvents(Nil, @Drain);
End;

Procedure TAttemptSink.Enqueue(Const Id: String; Const Delivery: TDelivery);
Var
  Index: Integer;
Begin
  EnterCriticalSection(Lock);
  Try
    If Finished Or (Owner = Nil) Or (Id <> RunId) Then Exit;
    Finished := Delivery.Final.Done;
    Index := Length(Pending);
    SetLength(Pending, Index + 1);
    Pending[Index] := Delivery;
    If (Index = 0) And Not Draining Then
      TThread.ForceQueue(Nil, @Drain);
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Procedure TAttemptSink.Drain;
Var
  KeepAlive: IAssistantTurnEvents;
  Batch: Array Of TDelivery;
  Item: TDelivery;
Begin
  { The terminal callback may release the coordinator's last sink reference. }
  KeepAlive := Self;
  EnterCriticalSection(Lock);
  Try
    Draining := True;
    Batch := Pending;
    Pending := Nil;
  Finally
    LeaveCriticalSection(Lock);
  End;
  { A modal observer can pump the main queue. Finish this batch first. }
  Try
    For Item In Batch Do
      Begin
        If Owner = Nil Then Break;
        Owner.Receive(Item.Event, Item.Final);
      End;
  Finally
    EnterCriticalSection(Lock);
    Try
      Draining := False;
      If Length(Pending) > 0 Then TThread.ForceQueue(Nil, @Drain);
    Finally
      LeaveCriticalSection(Lock);
    End;
    KeepAlive := Nil;
  End;
End;

Procedure TAttemptSink.Publish(Const Id: String; Const Event: TAssistantEvent);
Var
  Delivery: TDelivery;
Begin
  If Event.Kind = aekTurnEnded Then Exit;
  Delivery := Default(TDelivery);
  Delivery.Event := Event;
  Enqueue(Id, Delivery);
End;

Procedure TAttemptSink.Finish(Const Id: String; Const Snapshot: TAssistantTurnSnapshot);
Var
  Delivery: TDelivery;
Begin
  Delivery := Default(TDelivery);
  Delivery.Final := Snapshot;
  Delivery.Final.Done := True;
  Enqueue(Id, Delivery);
End;

Function TAttemptSink.Execute(Const Id, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
Var
  Media: TTurnMedia;
Begin
  Result := ExecuteMedia(Id, CallId, ToolName, ArgumentsJSON, Output, Media);
End;

Function TAttemptSink.ExecuteMedia(Const Id, CallId, ToolName, ArgumentsJSON: String; Out Output: String; Out Media: TTurnMedia): Boolean;
Var
  Target: IAssistantRunGateway;
  Spec: TAssistantToolSpec;
Begin
  Media := Default(TTurnMedia);
  Output := 'Inactive turn or unavailable tool.';
  Result := False;
  EnterCriticalSection(Lock);
  Try
    If Finished Or (Owner = Nil) Or (Id <> RunId) Then Exit;
    For Spec In Allowed Do
      If Spec.Name = ToolName Then
        Begin
          ToolCalled := True;
          Target := Gateway;
          Break;
        End;
  Finally
    LeaveCriticalSection(Lock);
  End;
  If Assigned(Target) Then
    Result := ExecuteTurnTool(Target, Id, CallId, ToolName, ArgumentsJSON, Output, Media);
End;

Constructor TAssistantTurnCoordinator.Create(History: TAssistantConversationStore; RunGateway: IAssistantRunGateway; OnUpdate: TAssistantTurnNotify);
Begin
  Inherited Create;
  Store := History;
  Gateway := RunGateway;
  Notify := OnUpdate;
End;

Destructor TAssistantTurnCoordinator.Destroy;
Begin
  Close;
  Inherited Destroy;
End;

Procedure TAssistantTurnCoordinator.StampTurnAttribution;
Begin
  Current.Snapshot.Attribution := MergeAttribution(TurnAttribution, Current.Snapshot.Attribution);
  TurnAttribution := Current.Snapshot.Attribution;
End;

Procedure TAssistantTurnCoordinator.Changed;
Var
  Update: TAssistantTurnUpdate;
Begin
  StampTurnAttribution;
  Update := Current;
  If Assigned(Notify) Then Notify(Update);
End;

Function TAssistantTurnCoordinator.Start(Const Value: TAssistantTurnInput; Const Options: TAssistantTurnOptions): Boolean;
Var
  Budget: TRetryBudget;
  Offer: TAssistantBrokerOffer;
  Names: TStringList;
  Spec: TAssistantToolSpec;
  Name: String;
  Count: Integer;
Begin
  Result := False;
  If Closed Or Active Or Settling Or (Store = Nil) Or Not Assigned(Gateway) Or
    (Trim(Value.Target) = '') Or (Trim(Value.RunId) = '') Or (Value.ConversationId = '') Or
    (Value.ConversationId <> Store.OpenConversationId) Then Exit;
  Input := TAssistantTurnRequest.Create(Value).Snapshot;
  Input.Attribution.RequestedModel := Input.Model;
  Input.Attribution.ReportedModel := '';
  BackendId := Options.BackendId;
  HostRecordsTurn := Options.HostRecordsTurn;
  ContinueTurn := Options.ContinueTurn;
  PlanFile := Options.PlanFile;
  StartedAt := IsoNowUtc;
  StartedTick := GetTickCount64;
  Current := Default(TAssistantTurnUpdate);
  Current.RunId := Input.RunId;
  AttemptPromptIndex := 0;
  Current.Snapshot.PromptOrigins := [Input.PromptOrigin];
  Current.Snapshot.Attribution := Input.Attribution;
  TurnAttribution := Input.Attribution;
  Current.Snapshot.EventsFile := Input.EventsFile;
  UsedTool := False;
  Steered := False;
  Active := True;
  Result := True;
  Try
    Input.History := Nil;
    If AssistantTurnContinuity(BackendId).ExportHistory Then
      Begin
        SetLength(Input.History, Store.TurnCount);
        For Count := 0 To High(Input.History) Do
          If Not Store.GetTurn(Count, Input.History[Count]) Then
            Raise EAssistantTurnUnavailable.Create('Cannot restore conversation history.');
      End;
    Budget := TRetryBudget.Create;
    Input.RetryBudget := Budget;
    Budget.Remaining := AssistantFaultRetryCap(Options.RetryLimit);
    Offer := Options.Offer;
    Offer.Mode := Input.Mode;
    Offer.Scope := AssistantWriteScopeForMode(Input.Mode);
    Offer.ImageOutput := Offer.ImageOutput And AssistantTurnOffersImageOutput(Input.Mode, BackendId, Input.Model);
    Offer.Subagents := Offer.Subagents And AssistantCapabilityDelivered(BackendId, acSubagents);
    Names := TStringList.Create;
    Try
      If Options.Catalogue <> '' Then
        ReadAssistantToolNames(Options.Catalogue, Names)
      Else
        CollectBrokerToolNames(Offer, Names);
      Offer.ImageOutput := Offer.ImageOutput And (Names.IndexOf('write_image') >= 0);
      SetLength(Input.Tools, Names.Count);
      Count := 0;
      For Name In Names Do
        If FindAssistantToolSpec(Name, Spec) And ((Spec.Modes = []) Or AssistantToolInMode(Name, Input.Mode)) And
          CapabilityOffered(Spec, Offer) Then
          Begin
            Input.Tools[Count] := Spec;
            Inc(Count);
          End;
      SetLength(Input.Tools, Count);
    Finally
      Names.Free;
    End;
    WorkflowAssistantHarness.ClearTurnTodos;
    Input.Instructions := WorkflowAssistantHarness.BuildSystemPrompt(Input.Mode, Options.Skills, Store.ProjectRoot,
      PlanFile, Offer.ImageOutput, Offer.Subagents, AssistantSkillBodyBudget(BackendId), BackendId);
    RecordAttribution;
    Launch(Options.Resume);
  Except
    On E: Exception Do
      Begin
        Current.Snapshot.Fault := afkStartFailed;
        Current.Snapshot.ErrorText := E.Message;
        Complete(True);
      End;
  End;
End;

Procedure TAssistantTurnCoordinator.Launch(Resume: Boolean);
Var
  Channel: TAttemptSink;
  Value: TAssistantTurnInput;
  Request: TAssistantTurnRequest;
  Client: IAssistantTurnBackend;
  Recap: String;
Begin
  Value := Input;
  If Not Resume And Not Value.IsolatedSession And AssistantTurnContinuity(BackendId).RecoverWithRecap Then
    Begin
      AssistantBuildRecap(Store, Store.ProjectRoot, Value.Model, Value.Attachments, AssistantTurnContinuity(BackendId).ReattachImages,
        AssistantImageMaxAttachments, Recap, Value.FreshAttachments);
      Value.FreshInput := AssistantRecapPrompt(Recap, Value.ModelInput);
      If Not Value.PreferResume Then
        Begin
          Value.ModelInput := Value.FreshInput;
          Value.Attachments := Value.FreshAttachments;
        End;
    End;
  Request := TAssistantTurnRequest.Create(Value);
  Channel := TAttemptSink.Create(Self);
  Sink := Channel;
  Attempt := Channel;
  Client := CreateAssistantTurnBackend(BackendId, Sink, Channel);
  Backend := Client;
  If Resume Then Client.Resume(Request) Else Client.Start(Request);
End;

Procedure TAssistantTurnCoordinator.Receive(Const Event: TAssistantEvent; Const Final: TAssistantTurnSnapshot);
Var
  Retry, ContinueRequested: Boolean;
  Previous: TAssistantTurnSnapshot;
Begin
  If Not Active Or Settling Then Exit;
  If Not Final.Done Then
    Begin
      Current.Event := Event;
      Case Event.Kind Of
        aekLoopStarted: Current.Snapshot.Content := '';
        aekContentDelta: Current.Snapshot.Content += Event.Text;
        aekThoughtDelta: Current.Snapshot.Thinking += Event.Text;
        aekPhaseChanged: Current.Snapshot.Phase := Event.Text;
        aekToolStarted, aekToolCompleted: UsedTool := True;
      Else
      End;
      Changed;
      Exit;
    End;
  Previous := Current.Snapshot;
  Current.Snapshot := Final;
  { The worker snapshot names only the served model. Keep the connection that started this turn. }
  Current.Snapshot.Attribution := MergeAttribution(TurnAttribution, Final.Attribution);
  If Current.Snapshot.EventsFile = '' Then Current.Snapshot.EventsFile := Previous.EventsFile;
  { A worker can issue its own continuation. Replace only this attempt's entries. }
  If Length(Final.PromptOrigins) > 0 Then
    Current.Snapshot.PromptOrigins := Concat(Copy(Previous.PromptOrigins, 0, AttemptPromptIndex), Final.PromptOrigins)
  Else
    Current.Snapshot.PromptOrigins := Previous.PromptOrigins;
  If Previous.Usage.Requests > 0 Then
    Begin
      AccumulateAssistantRequestUsage(Previous.Usage, Final.Usage);
      If Final.Usage.Requests > 1 Then Inc(Previous.Usage.Requests, Final.Usage.Requests - 1);
      Previous.Usage.ContextTokens := Final.Usage.ContextTokens;
      Previous.Usage.ContextWindow := Final.Usage.ContextWindow;
      Previous.Usage.RateLimitJSON := Final.Usage.RateLimitJSON;
      Current.Snapshot.Usage := Previous.Usage;
    End;
  Current.Snapshot.Done := False;
  If Final.Content = '' Then Current.Snapshot.Content := Previous.Content;
  If Final.Thinking = '' Then Current.Snapshot.Thinking := Previous.Thinking;
  UsedTool := UsedTool Or TAttemptSink(Attempt).ToolCalled Or (Final.ToolCount > 0);
  Retry := (Final.Fault <> afkCancelled) And (Final.Fault <> afkStartFailed) And
    (Current.Snapshot.Content = '') And Not UsedTool And Not Steered And
    (IsTransientNetworkError(Final.ErrorText) Or AssistantRecoverLostRuntime(BackendId, Final.ReplaySafe, Final.SessionMissing, False)) And
    Input.RetryBudget.TryRetry(Final.ReplaySafe);
  ContinueRequested := (Final.ErrorText = '') And (Final.Fault = afkNone) And Assigned(ContinueTurn) And
    ContinueTurn(Final.Truncated, Final.ToolRoundCap, UsedTool, Current.Snapshot.Content);
  If Not Active Then Exit;
  If Retry Or ContinueRequested Then
    Begin
      ReleaseAttempt(False);
      Previous := Current.Snapshot;
      Current.Snapshot := Default(TAssistantTurnSnapshot);
      Current.Snapshot.PromptOrigins := Previous.PromptOrigins;
      Current.Snapshot.Attribution := MergeAttribution(TurnAttribution, Previous.Attribution);
      Current.Snapshot.EventsFile := Previous.EventsFile;
      Current.Snapshot.Usage := Previous.Usage;
      If Current.Snapshot.Usage.Requests = 0 Then Current.Snapshot.Usage.Requests := 1;
      Current.Event := Default(TAssistantEvent);
      Current.Event.Kind := aekRecovery;
      Current.Event.Text := Final.ErrorText;
      Try
        Input.PreferResume := ContinueRequested;
        If ContinueRequested Then
          Begin
            Input.ModelInput := AssistantContinuationInstruction;
            AttemptPromptIndex := Length(Current.Snapshot.PromptOrigins);
            Input.PromptOrigin := poHarness;
            Current.Event.PromptOrigin := poHarness;
            Current.Snapshot.PromptOrigins := Concat(Current.Snapshot.PromptOrigins, [poHarness]);
            Input.Attachments := Nil;
            Current.Event.Kind := aekLoopStarted;
            Current.Event.Text := 'continuation';
          End;
        Launch(False);
      Except
        On E: Exception Do
          Begin
            Current.Snapshot.Fault := afkStartFailed;
            Current.Snapshot.ErrorText := E.Message;
            Complete(True);
            Exit;
          End;
      End;
      Changed;
      Exit;
    End;
  Complete(False);
End;

Procedure TAssistantTurnCoordinator.ReleaseAttempt(Cancel: Boolean);
Begin
  If Assigned(Attempt) Then TAttemptSink(Attempt).Detach;
  Attempt := Nil;
  Sink := Nil;
  Try
    If Cancel And Assigned(Backend) Then Backend.Cancel(Input.RunId);
  Finally
    Backend := Nil;
  End;
End;

Procedure TAssistantTurnCoordinator.RecordAttribution;
Var
  Metadata: TAssistantEvent;
Begin
  If Current.Snapshot.EventsFile = '' Then Exit;
  StampTurnAttribution;
  Metadata := Default(TAssistantEvent);
  Metadata.Kind := aekAttribution;
  Metadata.Ok := True;
  Metadata.Attribution := Current.Snapshot.Attribution;
  Metadata.PromptOrigins := Current.Snapshot.PromptOrigins;
  AppendAssistantEvent(Current.Snapshot.EventsFile, Metadata);
End;

Procedure TAssistantTurnCoordinator.SaveTurn;
Var
  Turn: TConversationTurn;
  Entry: TConversationIndexEntry;
Begin
  If Store.OpenConversationId <> Input.ConversationId Then
    Begin
      Current.StorageError := 'Conversation changed before settlement.';
      Exit;
    End;
  Turn := Default(TConversationTurn);
  Turn.Id := Input.RunId;
  Turn.Mode := AssistantModeToStr(Input.Mode);
  Turn.Prompt := Input.DisplayText;
  Turn.Response := Current.Snapshot.Content;
  Turn.MessagesJson := Current.Snapshot.MessagesJson;
  Turn.Thinking := Current.Snapshot.Thinking;
  Turn.Model := Input.Model;
  Turn.Attribution := Current.Snapshot.Attribution;
  Turn.PromptOrigins := Current.Snapshot.PromptOrigins;
  Turn.PlanFile := PlanFile;
  Turn.CreatedAt := StartedAt;
  Turn.StartedAt := StartedAt;
  Turn.FinishedAt := IsoNowUtc;
  Turn.DurationMs := Integer(EnsureRange(Int64(GetTickCount64 - StartedTick), 0, High(Integer)));
  Turn.ErrorText := Current.Snapshot.ErrorText;
  Turn.EventsFile := AssistantEventsRelativePath(Current.Snapshot.EventsFile, Store.ProjectRoot);
  Turn.AttachmentsJson := AssistantImageRefsToJson(Input.Attachments);
  If Current.Snapshot.Usage.HasTotal Then
    Turn.TokenEstimate := EnsureRange(Current.Snapshot.Usage.TotalTokens, 0, High(Integer));
  If Not Store.AppendTurn(Turn, Entry) Then Current.StorageError := Store.LastError;
End;

Procedure TAssistantTurnCoordinator.Complete(Cancel: Boolean);
Var
  Facts: TAssistantTurnFinishFacts;
Begin
  If Not Active Or Settling Then Exit;
  Settling := True;
  Active := False;
  If Assigned(Attempt) Then
    Begin
      TAttemptSink(Attempt).Detach;
      Attempt := Nil;
    End;
  Try
    Try
      Gateway.Revoke(Input.RunId);
    Finally
      Try
        Gateway.CancelApprovals(Input.RunId);
      Finally
        ReleaseAttempt(Cancel);
      End;
    End;
  Except
    On E: Exception Do Current.Snapshot.ErrorText := Trim(Current.Snapshot.ErrorText + ' ' + E.Message);
  End;
  Facts := DefaultAssistantTurnFinishFacts;
  Facts.AssistantText := Current.Snapshot.Content;
  Facts.HadToolRound := UsedTool;
  Facts.Truncated := Current.Snapshot.Truncated;
  Facts.ToolRoundCap := Current.Snapshot.ToolRoundCap;
  Current.Classification := ClassifyAssistantTurnFinish(Facts);
  Current.Snapshot.Done := True;
  Current.Event := Default(TAssistantEvent);
  Current.Event.Kind := aekTurnEnded;
  Current.Event.Ok := (Current.Snapshot.Fault = afkNone) And (Current.Snapshot.ErrorText = '');
  Try
    RecordAttribution;
    If Not HostRecordsTurn Then SaveTurn;
  Except
    On E: Exception Do Current.StorageError := E.Message;
  End;
  Settling := False;
  Changed;
End;

Procedure TAssistantTurnCoordinator.Steer(Const MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin);
Begin
  If Not Active Or Not Assigned(Backend) Then Raise EAssistantTurnUnavailable.Create('No active turn.');
  Backend.Steer(Input.RunId, MessageText, Attachments, Origin);
  Current.Snapshot.PromptOrigins := Concat(Current.Snapshot.PromptOrigins, [Origin]);
  Steered := True;
End;

Procedure TAssistantTurnCoordinator.Stop;
Begin
  If Not Active Then Exit;
  Current.Snapshot.Fault := afkCancelled;
  Current.Snapshot.ErrorText := 'cancelled';
  Complete(True);
End;

Procedure TAssistantTurnCoordinator.TargetChanged;
Begin
  Stop;
End;

Procedure TAssistantTurnCoordinator.Close;
Begin
  Closed := True;
  Notify := Nil;
  Stop;
End;

End.
