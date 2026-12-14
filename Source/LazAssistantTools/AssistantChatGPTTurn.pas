Unit AssistantChatGPTTurn;

{ ChatGPT session ownership and main-thread turn delivery (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$MODESWITCH ADVANCEDRECORDS}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  AssistantCodexRun, AssistantTurnContracts, AssistantConversation, AssistantImages, AssistantEvents;

/// The IDE supplies the trusted connection and target independently of model input.
Procedure ConfigureChatGPT(Const Binding: TCodexThreadBinding; Host: TObject = Nil);
/// Only the window that supplied the current binding may clear it.
Procedure ReleaseChatGPTConnection(Host: TObject);
Procedure ReleaseChatGPTWorker(Var Worker: TAssistantCodexRun);
Function ContinueChatGPT(Worker: TAssistantCodexRun; Const Binding: TCodexThreadBinding; Const Prompt, Wire, LogFile, RunId: String;
  Origin: TAssistantPromptOrigin): Boolean;
Function StartChatGPT(Const Binding: TCodexThreadBinding; Const Prompt, Wire, LogFile, RunId: String;
  Const Channel: IAssistantTurnTools = Nil; Const Budget: IAssistantRetryBudget = Nil;
  Origin: TAssistantPromptOrigin = poManual): TAssistantCodexRun;

Implementation

Uses
  SysUtils, ExtCtrls, AssistantChatGPTBackend, AssistantCodexClient, AssistantWorkerReaper, AssistantRecap,
  AssistantCapabilities, AssistantToolWire, AssistantToolSpecs;

Type
  TChatGPTTurn = Class(TAssistantTurnBackend)
  Private
    Worker: TAssistantCodexRun;
    PollTimer: TTimer;
    ActiveId: String;
    ContentLength, ThoughtLength: Integer;
    Procedure Launch(Const Request: TAssistantTurnRequest; ContinueThread: Boolean);
    Procedure DoPoll(Sender: TObject);
  Protected
    Procedure DoResume(Const Request: TAssistantTurnRequest); Override;
    Procedure DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin); Override;
  Public
    Destructor Destroy; Override;
    Procedure Start(Const Request: TAssistantTurnRequest); Override;
    Procedure Cancel(Const RunId: String); Override;
  End;

Var
  Connection: TCodexThreadBinding;
  ConnectionHost: TObject;
  { The coordinator creates a new adapter for each attempt. Only an idle worker
    crosses that boundary. No event sink or tool channel follows it. }
  Parked: TAssistantCodexRun;

Procedure ReleaseChatGPTWorker(Var Worker: TAssistantCodexRun);
Begin
  If Not Assigned(Worker) Then Exit;
  Worker.Cancel;
  ReapAssistantWorker(Worker);
  Worker := Nil;
End;

Procedure ConfigureChatGPT(Const Binding: TCodexThreadBinding; Host: TObject);
Begin
  If Assigned(Parked) And Not Parked.IdentityMatches(Binding) Then ReleaseChatGPTWorker(Parked);
  Connection := Binding;
  ConnectionHost := Host;
End;

Procedure ReleaseChatGPTConnection(Host: TObject);
Begin
  If ConnectionHost = Host Then ConfigureChatGPT(EmptyCodexThreadBinding);
End;

Function ContinueChatGPT(Worker: TAssistantCodexRun; Const Binding: TCodexThreadBinding; Const Prompt, Wire, LogFile, RunId: String;
  Origin: TAssistantPromptOrigin): Boolean;
Begin
  Result := Assigned(Worker) And Worker.CanContinue(Binding) And Worker.BeginNextTurn(Prompt, Wire, LogFile, RunId, Origin);
End;

Function StartChatGPT(Const Binding: TCodexThreadBinding; Const Prompt, Wire, LogFile, RunId: String;
  Const Channel: IAssistantTurnTools; Const Budget: IAssistantRetryBudget; Origin: TAssistantPromptOrigin): TAssistantCodexRun;
Begin
  Result := TAssistantCodexRun.Create(Binding.Runtime, Binding.WorkingDirectory, Binding.Model, Prompt, Binding.ToolsJson,
    RunId, 600000, Binding.Profile, Binding.Effort, Binding.Instructions, Binding.Mode, Binding.ProjectRoot, Wire, LogFile, Origin);
  Try
    Result.BindForReuse(Binding);
    Result.SetTurnChannels(Channel, Budget);
    Result.Start;
  Except
    Result.Cancel;
    Result.Free;
    Raise;
  End;
End;

Destructor TChatGPTTurn.Destroy;
Begin
  FreeAndNil(PollTimer);
  ReleaseChatGPTWorker(Worker);
  Inherited Destroy;
End;

Procedure TChatGPTTurn.Launch(Const Request: TAssistantTurnRequest; ContinueThread: Boolean);
Var
  Value: TAssistantTurnInput;
  Binding: TCodexThreadBinding;
  Wire, InputJSON, Failure: String;
  Index: Integer;
Begin
  If Assigned(Worker) Then Raise EAssistantTurnUnavailable.Create('ChatGPT is busy.');
  Value := Request.Snapshot;
  Binding := Connection;
  If Binding.Runtime = '' Then Raise EAssistantTurnUnavailable.Create('ChatGPT runtime is missing.');
  If Binding.Model <> Value.Model Then Raise EAssistantTurnUnavailable.Create('ChatGPT model does not match the active connection.');
  If Binding.TargetIdentity <> Value.Target Then Raise EAssistantTurnUnavailable.Create('ChatGPT target does not match the active connection.');
  If Value.RunId = '' Then Raise EAssistantTurnUnavailable.Create('ChatGPT run identifier is missing.');
  If Value.ConversationId = '' Then Raise EAssistantTurnUnavailable.Create('ChatGPT conversation identifier is missing.');
  Binding.ConversationId := Value.ConversationId;
  If Value.Effort <> '' Then Binding.Effort := Value.Effort;
  Binding.Mode := Value.Mode;
  Binding.WriteScope := AssistantWriteScopeForMode(Value.Mode);
  Binding.Instructions := Value.Instructions;
  Binding.ToolsJson := '[';
  For Index := 0 To High(Value.Tools) Do
    Begin
      If Index > 0 Then Binding.ToolsJson += ',';
      Binding.ToolsJson += RenderAssistantTool(Value.Tools[Index], twkOpenAI, False, EmptyToolRenderNotes);
    End;
  Binding.ToolsJson += ']';
  If Value.PreferResume Then
    Begin
      ContinueThread := Assigned(Parked) And Parked.CanContinue(Binding);
      If Not ContinueThread And (Value.FreshInput <> '') Then
        Begin
          Value.ModelInput := Value.FreshInput;
          Value.Attachments := Value.FreshAttachments;
        End;
    End;
  Wire := AssistantImageRefsToJson(Value.Attachments);
  If Not CodexUserInputJson(Binding.ProjectRoot, Value.ModelInput, Wire, InputJSON, Failure) Then
    Raise EAssistantTurnUnavailable.Create(Failure);
  If Not Assigned(PollTimer) Then
    Begin
      PollTimer := TTimer.Create(Nil);
      PollTimer.Enabled := False;
      PollTimer.Interval := 20;
      PollTimer.OnTimer := @DoPoll;
    End;
  If ContinueThread Then
    Begin
      If Not Assigned(Parked) Or Not Parked.CanContinue(Binding) Then
        Raise EAssistantTurnUnavailable.Create('No compatible ChatGPT thread.');
      Parked.SetTurnChannels(Tools, Value.RetryBudget);
      If Not ContinueChatGPT(Parked, Binding, Value.ModelInput, Wire, Value.EventsFile, Value.RunId, Value.PromptOrigin) Then
        Begin
          ReleaseChatGPTWorker(Parked);
          Raise EAssistantTurnUnavailable.Create('ChatGPT thread closed.');
        End;
      Worker := Parked;
      Parked := Nil;
    End
  Else
    Begin
      ReleaseChatGPTWorker(Parked);
      Worker := StartChatGPT(Binding, Value.ModelInput, Wire, Value.EventsFile, Value.RunId, Tools, Value.RetryBudget, Value.PromptOrigin);
    End;
  ContentLength := 0;
  ThoughtLength := 0;
  ActiveId := Value.RunId;
  PollTimer.Enabled := True;
End;

Procedure TChatGPTTurn.Start(Const Request: TAssistantTurnRequest);
Begin
  Launch(Request, False);
End;

Procedure TChatGPTTurn.DoResume(Const Request: TAssistantTurnRequest);
Begin
  Launch(Request, True);
End;

Procedure TChatGPTTurn.DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin);
Begin
  If (RunId <> ActiveId) Or Not Assigned(Worker) Then Raise EAssistantTurnUnavailable.Create('Inactive ChatGPT turn.');
  If Not Worker.Steer(AssistantImageModelText(MessageText, Length(Attachments)), AssistantImageRefsToJson(Attachments),
    Origin) Then Raise EAssistantTurnUnavailable.Create(Worker.LastSteerError);
End;

Procedure TChatGPTTurn.Cancel(Const RunId: String);
Begin
  If Assigned(Worker) And (RunId = ActiveId) Then Worker.Cancel;
End;

Procedure TChatGPTTurn.DoPoll(Sender: TObject);
Var
  Hold: IAssistantTurnBackend;
  State: TAssistantTurnSnapshot;
  Event: TAssistantEvent;
  Settled: Boolean;
Begin
  { Approval may pump messages and close the owner. }
  If (Sender <> PollTimer) Or Not Assigned(Worker) Then Exit;
  Hold := Self;
  PollTimer.Enabled := False;
  Try
    Try
      Worker.ServiceTool;
      Settled := Worker.TakeSettledTurn;
      State := Worker.TurnSnapshot;
      For Event In Worker.TakeEvents Do
        If Not (Event.Kind In [aekTurnEnded, aekError]) Then Events.Publish(ActiveId, Event);
      If Length(State.Thinking) > ThoughtLength Then
        Events.Publish(ActiveId, MakeAssistantEvent(aekThoughtDelta, apThinking, Copy(State.Thinking, ThoughtLength + 1), '', ''));
      If Length(State.Content) > ContentLength Then
        Events.Publish(ActiveId, MakeAssistantEvent(aekContentDelta, apStreaming, Copy(State.Content, ContentLength + 1), '', ''));
      ContentLength := Length(State.Content);
      ThoughtLength := Length(State.Thinking);
      If Not Settled And Not State.Done Then Exit;
      State.SessionMissing := Worker.ContinuationRejectedBeforeStart;
      If Settled And Not State.Done And (State.ErrorText = '') Then
        Begin
          ReleaseChatGPTWorker(Parked);
          Worker.SetTurnChannels(Nil, Nil);
          Parked := Worker;
          Worker := Nil;
        End;
    Except
      On Error: Exception Do
        Begin
          State := EmptyAssistantTurnSnapshot;
          State.ErrorText := Error.Message;
          State.ReplaySafe := False;
        End;
    End;
    ReleaseChatGPTWorker(Worker);
    State.Done := True;
    Events.Finish(ActiveId, State);
  Finally
    PollTimer.Enabled := Assigned(Worker);
    If Assigned(Hold) Then Hold := Nil;
  End;
End;

Initialization

RegisterAssistantTurnFactory('codex', TChatGPTTurn);

Finalization

If Assigned(Parked) Then
  Begin
    Parked.Cancel;
    FreeAndNil(Parked);
  End;

End.
