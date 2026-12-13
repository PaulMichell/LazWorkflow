Unit AssistantChatGPTTurn;

{ ChatGPT session ownership and main-thread turn delivery (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$MODESWITCH ADVANCEDRECORDS}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  AssistantCodexRun, AssistantTurnContracts, AssistantConversation, AssistantImages;

Type
  TChatGPTLaunch = Record
    Prompt, Wire, ThreadPrompt, Instructions, ToolsJSON: String;
    Function Prepare(Var Worker: TAssistantCodexRun; Const Binding: TCodexThreadBinding; Store: TAssistantConversationStore;
      Const ModelName, SubmitText: String; Const Refs: TAssistantImageRefArray; Const LogFile, RunId: String; Out Failure: String): Boolean;
    Function Restart(Var Worker: TAssistantCodexRun; Binding: TCodexThreadBinding; Const LogFile, RunId: String): Boolean;
  End;

/// The IDE supplies the trusted connection and target independently of model input.
Procedure ConfigureChatGPT(Const Binding: TCodexThreadBinding);
Procedure ReleaseChatGPTWorker(Var Worker: TAssistantCodexRun);
Function ContinueChatGPT(Worker: TAssistantCodexRun; Const Binding: TCodexThreadBinding; Const Prompt, Wire, LogFile, RunId: String): Boolean;
Function StartChatGPT(Const Binding: TCodexThreadBinding; Const Prompt, Wire, LogFile, RunId: String;
  Const Channel: IAssistantTurnTools = Nil; Const Budget: IAssistantRetryBudget = Nil): TAssistantCodexRun;

Implementation

Uses
  SysUtils, ExtCtrls, AssistantChatGPTBackend, AssistantCodexClient, AssistantWorkerReaper, AssistantRecap,
  AssistantCapabilities, AssistantToolWire, AssistantToolSpecs, AssistantEvents;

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
    Procedure DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray); Override;
  Public
    Destructor Destroy; Override;
    Procedure Start(Const Request: TAssistantTurnRequest); Override;
    Procedure Cancel(Const RunId: String); Override;
  End;

Var
  Connection: TCodexThreadBinding;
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

Procedure ConfigureChatGPT(Const Binding: TCodexThreadBinding);
Begin
  If Assigned(Parked) And Not Parked.IdentityMatches(Binding) Then ReleaseChatGPTWorker(Parked);
  Connection := Binding;
End;

Function ContinueChatGPT(Worker: TAssistantCodexRun; Const Binding: TCodexThreadBinding; Const Prompt, Wire, LogFile, RunId: String): Boolean;
Begin
  Result := Assigned(Worker) And Worker.CanContinue(Binding) And Worker.BeginNextTurn(Prompt, Wire, LogFile, RunId);
End;

Function StartChatGPT(Const Binding: TCodexThreadBinding; Const Prompt, Wire, LogFile, RunId: String;
  Const Channel: IAssistantTurnTools; Const Budget: IAssistantRetryBudget): TAssistantCodexRun;
Begin
  Result := TAssistantCodexRun.Create(Binding.Runtime, Binding.WorkingDirectory, Binding.Model, Prompt, Binding.ToolsJson,
    RunId, 600000, Binding.Profile, Binding.Effort, Binding.Instructions, Binding.Mode, Binding.ProjectRoot, Wire, LogFile);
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

Function TChatGPTLaunch.Prepare(Var Worker: TAssistantCodexRun; Const Binding: TCodexThreadBinding; Store: TAssistantConversationStore;
  Const ModelName, SubmitText: String; Const Refs: TAssistantImageRefArray; Const LogFile, RunId: String; Out Failure: String): Boolean;
Var
  Recap, CurrentWire, InputJSON: String;
  WireRefs: TAssistantImageRefArray;
Begin
  { Keep the full recovery input even when only the current message goes on the wire. }
  AssistantBuildRecap(Store, Binding.ProjectRoot, ModelName, Refs, AssistantTurnContinuity('codex').ReattachImages,
    AssistantImageMaxAttachments, Recap, WireRefs);
  Prompt := AssistantRecapPrompt(Recap, SubmitText);
  Wire := AssistantImageRefsToJson(WireRefs);
  Instructions := Binding.Instructions;
  ToolsJSON := Binding.ToolsJson;
  ThreadPrompt := '';
  If AssistantContinuityReusesRuntime('codex', Assigned(Worker) And Worker.CanContinue(Binding)) Then
    Begin
      CurrentWire := AssistantImageRefsToJson(Refs);
      If Not CodexUserInputJson(Binding.ProjectRoot, SubmitText, CurrentWire, InputJSON, Failure) Then Exit(False);
      If ContinueChatGPT(Worker, Binding, SubmitText, CurrentWire, LogFile, RunId) Then
        Begin
          ThreadPrompt := SubmitText;
          Exit(True);
        End;
    End;
  ReleaseChatGPTWorker(Worker);
  Result := CodexUserInputJson(Binding.ProjectRoot, Prompt, Wire, InputJSON, Failure);
End;

Function TChatGPTLaunch.Restart(Var Worker: TAssistantCodexRun; Binding: TCodexThreadBinding; Const LogFile, RunId: String): Boolean;
Begin
  If ThreadPrompt <> '' Then
    Result := ContinueChatGPT(Worker, Binding, ThreadPrompt, '', LogFile, RunId)
  Else
    Result := ContinueChatGPT(Worker, Binding, Prompt, Wire, LogFile, RunId);
  If Result Then Exit;
  ReleaseChatGPTWorker(Worker);
  ThreadPrompt := '';
  Binding.Instructions := Instructions;
  Binding.ToolsJson := ToolsJSON;
  Worker := StartChatGPT(Binding, Prompt, Wire, LogFile, RunId);
  Result := True;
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
  If (Binding.Runtime = '') Or (Binding.Model <> Value.Model) Or (Binding.TargetIdentity <> Value.Target) Or
    (Value.RunId = '') Or (Value.ConversationId = '') Then
    Raise EAssistantTurnUnavailable.Create('ChatGPT connection or target unavailable.');
  Binding.ConversationId := Value.ConversationId;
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
      If Not ContinueChatGPT(Parked, Binding, Value.ModelInput, Wire, '', Value.RunId) Then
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
      Worker := StartChatGPT(Binding, Value.ModelInput, Wire, '', Value.RunId, Tools, Value.RetryBudget);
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

Procedure TChatGPTTurn.DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray);
Begin
  If (RunId <> ActiveId) Or Not Assigned(Worker) Then Raise EAssistantTurnUnavailable.Create('Inactive ChatGPT turn.');
  If Not Worker.Steer(MessageText, AssistantImageRefsToJson(Attachments)) Then Raise EAssistantTurnUnavailable.Create(Worker.LastSteerError);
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
