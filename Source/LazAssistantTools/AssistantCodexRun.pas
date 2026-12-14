Unit AssistantCodexRun;

{ Thread boundary for a managed Codex run. The conversation keeps one worker and
  its client across compatible turns. The IDE timer calls ServiceTool on the main
  thread. No Synchronize, IDE pointers, or main-thread waits occur inside Execute.
  Reviewed 2026-12. The worker exceeds 1000 lines to keep synchronized tool, image and session handoffs together.
  Destroy only after Done. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, AssistantCodexClient, AssistantConversation, AssistantCodexContext, AssistantEvents, AssistantGeneratedImage,
  AssistantToolGateway, AssistantTurnContracts;

Type
  TCodexImageReservation = Record
    RequestId, ThreadId, TurnId, TargetIdentity, Destination, ErrorText: String;
    Image: TAssistantGeneratedImage;
    Overwrite, Finished: Boolean;
  End;
  { Values captured at thread/start. A later turn may continue only when all of them still match. }
  TCodexThreadBinding = Record
    ConversationId, ConnectionId, Runtime, Model, Effort, Profile, WorkingDirectory, ProjectRoot: String;
    Instructions, ToolsJson, Approval, TargetIdentity: String;
    Mode: TAssistantMode;
    WriteScope: TAssistantWriteScope;
  End;
  TCodexRunSnapshot = Record
    ReportedModel: String;
    State: TCodexRunState;
    Content, Thinking, ErrorText: String;
    Images: Array Of TCodexImageReservation;
    ContextUsage: TCodexContextUsage;
    ThreadId, TurnId, RuntimeVersion: String;
    ContextCompacted, Done: Boolean;
  End;
  TAssistantCodexRun = Class(TThread)
  Private
    FLock: TRTLCriticalSection;
    FExecutable, FCwd, FModel, FPrompt, FToolsJson, FRunId, FProfile, FEffort, FDeveloperInstructions: String;
    FProjectRoot, FAttachments, FSteerInput, FToolAttachments, FLastSteerError: String;
    Gateway: IAssistantToolGateway;
    TurnTools: IAssistantTurnTools;
    RetryBudget: IAssistantRetryBudget;
    Reconnected: Boolean;
    FMode: TAssistantMode;
    FSnapshot: TCodexRunSnapshot;
    FEvents: TAssistantEventLog;
    FTool: TCodexToolRequest;
    FToolPending, FToolServicing, FToolReady, FToolSuccess: Boolean;
    FToolResult, FSteer: String;
    PromptOrigins: TAssistantPromptOrigins;
    ReplayUnsafe, ImageReady: Boolean;
    ImageFailure: String;
    FTimeout, ReconnectDelayMs: Cardinal;
    FCancelled: LongInt;
    FBinding: TCodexThreadBinding;
    FQueuedPrompt, FQueuedAttachments, FQueuedEvents: String;
    FKeepSession, FParked, FTurnSettled, FTurnNoted, FNextTurnReady, FContinuationRejected: Boolean;
    Procedure ServiceImage;
    Function Cancelled: Boolean;
    Procedure Publish(Client: TAssistantCodexClient);
    Function WaitForNextTurn(Client: TAssistantCodexClient): Boolean;
    Procedure NoteEvent(Kind: TAssistantEventKind; Const Text: String = ''; Const ToolName: String = '';
      Const ToolId: String = ''; Ok: Boolean = True; Const AttachmentsJson: String = '');
  Protected
    Procedure Execute; Override;
  Public
    Constructor Create(Const Executable, Cwd, Model, Prompt, ToolsJson, RunId: String;
      TimeoutMs: Cardinal = 600000; Const ProfileDir: String = ''; Const Effort: String = '';
      Const DeveloperInstructions: String = ''; Mode: TAssistantMode = amInspect;
      Const ProjectRoot: String = ''; Const AttachmentsJson: String = ''; Const EventsFile: String = '';
      Origin: TAssistantPromptOrigin = poManual);
    Destructor Destroy; Override;
    Procedure Cancel;
    { The conversation may keep this client after a healthy turn. Call before Start. }
    Procedure SetTurnChannels(Const Channel: IAssistantTurnTools; Const Budget: IAssistantRetryBudget);
    Procedure BindForReuse(Const Binding: TCodexThreadBinding);
    Function KeepsSession: Boolean;
    { Full match, including thread-bound instructions, tools and working directory. }
    Function CanContinue(Const Binding: TCodexThreadBinding): Boolean;
    { Cheap fields only. Instructions and tool JSON are checked at the next send. }
    Function IdentityMatches(Const Binding: TCodexThreadBinding): Boolean;
    { One-shot. True when this turn's output is final and the client is still parked. }
    Function TakeSettledTurn: Boolean;
    Function BeginNextTurn(Const Prompt, AttachmentsJson, EventsFile: String; Const NextRunId: String = '';
      Origin: TAssistantPromptOrigin = poManual): Boolean;
    { The runtime refused turn/start before a turn id existed and this turn ran no tool. }
    Function ContinuationRejectedBeforeStart: Boolean;
    Function Steer(Const Text: String): Boolean; Overload;
    { Same stored refs as a Grok steer. Unresolved pictures are not queued and are not described in text. }
    Function Steer(Const Text, AttachmentsJson: String; Origin: TAssistantPromptOrigin = poManual): Boolean; Overload;
    Property LastSteerError: String Read FLastSteerError;
    Function Snapshot: TCodexRunSnapshot;
    Function TurnSnapshot: TAssistantTurnSnapshot;
    Function ContextUsage: TCodexContextUsage;
    Function TakeEvents: TAssistantEventArray;
    Function HasPendingTool: Boolean;
    { Caller must run on the IDE thread. Returns after at most one tool.
      It never waits for process or network output. }
    Procedure ServiceTool;
    Function ServiceOneTool(Out Tool: TCodexToolRequest; Out Text: String; Out OK: Boolean): Boolean;
    { Queues one tool for ServiceOneTool without a Codex process. Tests only. }
    Procedure QueueToolForTest(Const ToolName, ArgumentsJson: String);
  End;

/// Ask summary for one Codex tool call. content is the new text when new_text and text are empty.
Function EmptyCodexThreadBinding: TCodexThreadBinding;
Function SameCodexThreadBinding(Const Left, Right: TCodexThreadBinding): Boolean;
Function CodexThreadIdentityMatches(Const Left, Right: TCodexThreadBinding): Boolean;
Function CodexReplaceRejectedContinuation(RejectedBeforeStart, ReplaySafe, UserCancelled: Boolean): Boolean;
Const
  CodexContinuationReplaced = 'The runtime rejected that continuation before the turn started. A new thread will carry the conversation recap.';
Function CodexToolApprovalSummary(Const ArgumentsJson: String): String;

Implementation

Uses
  fpjson, jsonparser, AssistantCodexHandshake, AssistantCodexProfile, AssistantTools, AssistantImages, AssistantRecovery,
  AssistantToolBroker, AssistantConfig, AssistantMCPBridge, AssistantWorkTarget;

Constructor TAssistantCodexRun.Create(Const Executable, Cwd, Model, Prompt,
    ToolsJson, RunId: String; TimeoutMs: Cardinal; Const ProfileDir: String; Const Effort: String;
    Const DeveloperInstructions: String; Mode: TAssistantMode; Const ProjectRoot: String;
    Const AttachmentsJson: String; Const EventsFile: String; Origin: TAssistantPromptOrigin);
Begin
  Inherited Create(True);
  FreeOnTerminate := False;
  InitCriticalSection(FLock);
  FEvents := TAssistantEventLog.Create(EventsFile);
  FExecutable := Executable;
  FCwd := Cwd;
  FModel := Model;
  FPrompt := Prompt;
  PromptOrigins := [Origin];
  FToolsJson := ToolsJson;
  FRunId := RunId;
  FTimeout := TimeoutMs;
  ReconnectDelayMs := DefaultReconnectIntervalSeconds * 1000;
  If Assigned(AssistantChatConfig) And (AssistantChatConfig.ReconnectIntervalSeconds > 0) Then
    ReconnectDelayMs := Cardinal(AssistantChatConfig.ReconnectIntervalSeconds) * 1000;
  FProfile := ProfileDir;
  FEffort := Effort;
  FDeveloperInstructions := DeveloperInstructions;
  FMode := Mode;
  Gateway := NewToolGateway(RunId, AssistantTarget.Identity, ToolsJson, Mode, AssistantWriteScopeForMode(Mode));
  FProjectRoot := ProjectRoot;
  FAttachments := AttachmentsJson;
  FSnapshot.State := crsConnecting;
  FSnapshot.ContextUsage := EmptyCodexContextUsage;
End;

Destructor TAssistantCodexRun.Destroy;
Var
  Servicing: Boolean;
Begin
  { The detached reaper may outlive a cancelled runtime while an IDE tool is
    still returning from a callback. Keep its handoff state alive until then. }
  Repeat
    EnterCriticalSection(FLock);
    Try
      Servicing := FToolServicing;
    Finally
      LeaveCriticalSection(FLock);
    End;
    If Servicing Then Sleep(1);
  Until Not Servicing;
  { TThread.Destroy joins. Owner must poll Snapshot.Done before destruction
    to keep Lazarus responsive, including after cancelling during shutdown. }
  Inherited Destroy;
  FreeAndNil(FEvents);
  DoneCriticalSection(FLock);
End;

Procedure TAssistantCodexRun.Cancel;
Begin
  InterlockedExchange(FCancelled, 1);
  If Assigned(Gateway) Then Gateway.Revoke;
End;

Function TAssistantCodexRun.Cancelled: Boolean;
Begin
  Result := InterlockedCompareExchange(FCancelled, 0, 0) <> 0;
End;

Procedure TAssistantCodexRun.SetTurnChannels(Const Channel: IAssistantTurnTools; Const Budget: IAssistantRetryBudget);
Begin
  { The caller owns a suspended or parked worker. }
  TurnTools := Channel;
  RetryBudget := Budget;
End;

Procedure TAssistantCodexRun.BindForReuse(Const Binding: TCodexThreadBinding);
Begin
  EnterCriticalSection(FLock);
  Try
    FBinding := Binding;
    FKeepSession := True;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantCodexRun.KeepsSession: Boolean;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FKeepSession And Not FSnapshot.Done;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantCodexRun.CanContinue(Const Binding: TCodexThreadBinding): Boolean;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FKeepSession And FParked And (Not Cancelled) And (Not FSnapshot.Done) And (Not FNextTurnReady) And
      SameCodexThreadBinding(FBinding, Binding);
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantCodexRun.IdentityMatches(Const Binding: TCodexThreadBinding): Boolean;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FKeepSession And (Not FSnapshot.Done) And CodexThreadIdentityMatches(FBinding, Binding);
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantCodexRun.TakeSettledTurn: Boolean;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FTurnSettled And FParked And Not FSnapshot.Done;
    If Result Then
      FTurnSettled := False;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantCodexRun.BeginNextTurn(Const Prompt, AttachmentsJson, EventsFile: String; Const NextRunId: String;
  Origin: TAssistantPromptOrigin): Boolean;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FKeepSession And FParked And (Not Cancelled) And (Not FSnapshot.Done) And (Not FNextTurnReady);
    If Result Then
      Begin
        Gateway.Revoke;
        FRunId := NextRunId;
        If FRunId = '' Then FRunId := NewMonitorConversationId;
        Gateway := NewToolGateway(FRunId, AssistantTarget.Identity, FToolsJson, FMode, AssistantWriteScopeForMode(FMode));
        FQueuedPrompt := Prompt;
        PromptOrigins := [Origin];
        FQueuedAttachments := AttachmentsJson;
        FQueuedEvents := EventsFile;
        FNextTurnReady := True;
      End;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantCodexRun.ContinuationRejectedBeforeStart: Boolean;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FContinuationRejected And Not ReplayUnsafe And
      (Not Assigned(FEvents) Or Not FEvents.ToolRan);
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantCodexRun.WaitForNextTurn(Client: TAssistantCodexClient): Boolean;
Var
  Prompt, Attachments, EventsFile, Ended: String;
  Ready: Boolean;
Begin
  Result := False;
  If Not Assigned(Client) Then
    Exit;
  Publish(Client);
  EnterCriticalSection(FLock);
  Try
    If ImageFailure <> '' Then
      FSnapshot.ErrorText := Trim(FSnapshot.ErrorText + LineEnding + ImageFailure);
    Ended := FSnapshot.Content;
    FParked := True;
    FTurnSettled := True;
    FTurnNoted := False;
  Finally
    LeaveCriticalSection(FLock);
  End;
  NoteEvent(aekTurnEnded, Ended);
  Repeat
    If Cancelled Then
      Exit;
    Prompt := '';
    Attachments := '';
    EventsFile := '';
    Ready := False;
    EnterCriticalSection(FLock);
    Try
      If FNextTurnReady Then
        Begin
          Ready := True;
          Prompt := FQueuedPrompt;
          Attachments := FQueuedAttachments;
          EventsFile := FQueuedEvents;
          FQueuedPrompt := '';
          FQueuedAttachments := '';
          FQueuedEvents := '';
          FNextTurnReady := False;
          FParked := False;
          FTurnSettled := False;
          FToolPending := False;
          FToolReady := False;
          FToolResult := '';
          FToolAttachments := '';
          FSteer := '';
          FSteerInput := '';
          ReplayUnsafe := False;
          Reconnected := False;
          ImageFailure := '';
          ImageReady := False;
          FSnapshot.Content := '';
          FSnapshot.Thinking := '';
          FSnapshot.ErrorText := '';
          FSnapshot.Images := Nil;
          FSnapshot.ContextUsage := EmptyCodexContextUsage;
          FSnapshot.State := crsStartingTurn;
        End;
    Finally
      LeaveCriticalSection(FLock);
    End;
    If Ready Then
      Begin
        If Assigned(FEvents) Then
          FEvents.BeginTurn(EventsFile);
        Client.ClearReportedUsage;
        If Not Client.StartTurn(Prompt, FEffort, FProjectRoot, Attachments) Then
          Begin
            { A local failure already has an error. A client that never sent the request can be replaced. }
            If Client.State <> crsFailed Then
              Begin
                EnterCriticalSection(FLock);
                Try
                  FContinuationRejected := True;
                  If FSnapshot.ErrorText = '' Then
                    FSnapshot.ErrorText := 'Codex could not start the continuation.';
                Finally
                  LeaveCriticalSection(FLock);
                End;
              End;
            Exit;
          End;
        FTurnNoted := True;
        NoteEvent(aekTurnStarted, FModel);
        Result := True;
        Exit;
      End;
    Client.Pump;
    If Client.State = crsFailed Then
      Begin
        Publish(Client);
        Exit;
      End;
    Sleep(5);
  Until False;
End;

Function TAssistantCodexRun.Steer(Const Text: String): Boolean;
Begin
  Result := Steer(Text, '');
End;

Function TAssistantCodexRun.Steer(Const Text, AttachmentsJson: String; Origin: TAssistantPromptOrigin): Boolean;
Var
  InputJson, ErrorText: String;
  HasPictures: Boolean;
Begin
  Result := False;
  FLastSteerError := '';
  HasPictures := (Trim(AttachmentsJson) <> '') And (Trim(AttachmentsJson) <> '[]');
  If (Trim(Text) = '') And (Not HasPictures) Then Exit;
  If Not CodexUserInputJson(FProjectRoot, Text, AttachmentsJson, InputJson, ErrorText) Then
    Begin
      FLastSteerError := ErrorText;
      Exit;
    End;
  EnterCriticalSection(FLock);
  Try
    Result := Not Cancelled And Not FSnapshot.Done And Not FParked And Not FTurnSettled And (FSteerInput = '') And
      (Length(Text) <= 65536) And (Length(InputJson) <= 65536);
    If Result Then
      Begin
        ReplayUnsafe := True;
        FSteer := Text;
        FSteerInput := InputJson;
        PromptOrigins := Concat(PromptOrigins, [Origin]);
      End
    Else If FSteerInput <> '' Then
      FLastSteerError := 'A steer is already queued.'
    Else
      FLastSteerError := 'The steer could not be queued.';
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantCodexRun.Snapshot: TCodexRunSnapshot;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FSnapshot;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Procedure TAssistantCodexRun.NoteEvent(Kind: TAssistantEventKind; Const Text: String; Const ToolName: String;
  Const ToolId: String; Ok: Boolean; Const AttachmentsJson: String);
Var
  Event: TAssistantEvent;
Begin
  If Not Assigned(FEvents) Then
    Exit;
  Event := MakeAssistantEvent(Kind, apWaiting, Text, ToolName, ToolId, Ok, 0, AttachmentsJson);
  If Kind In [aekToolStarted, aekToolCompleted] Then
    Event.Phase := apTools;
  If Kind = aekTurnStarted Then
    Begin
      EnterCriticalSection(FLock);
      Try
        Event.PromptOrigin := PromptOrigins[0];
      Finally
        LeaveCriticalSection(FLock);
      End;
    End;
  FEvents.Append(Event);
End;

Function TAssistantCodexRun.ContextUsage: TCodexContextUsage;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FSnapshot.ContextUsage;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantCodexRun.TakeEvents: TAssistantEventArray;
Begin
  If Assigned(FEvents) Then
    Result := FEvents.TakePending
  Else
    Result := Nil;
End;

Function TAssistantCodexRun.TurnSnapshot: TAssistantTurnSnapshot;
Var
  Pending: Boolean;
Begin
  Result := EmptyAssistantTurnSnapshot;
  EnterCriticalSection(FLock);
  Try
    { A queued continuation still has the preceding snapshot until the worker takes it. }
    If FNextTurnReady And Not FSnapshot.Done Then Exit;
    Result.PromptOrigins := Copy(PromptOrigins);
    Result.Attribution.ReportedModel := FSnapshot.ReportedModel;
    Result.Content := FSnapshot.Content;
    Result.Thinking := FSnapshot.Thinking;
    Result.ErrorText := FSnapshot.ErrorText;
    Result.Done := FSnapshot.Done;
    Result.ReplaySafe := Not ReplayUnsafe;
    Pending := FToolPending And Not FToolReady;
    Result.Usage.Reported := FSnapshot.ContextUsage.Reported;
    Result.Usage.ContextWindow := FSnapshot.ContextUsage.ModelContextWindow;
    Result.Usage.ContextTokens := FSnapshot.ContextUsage.Last.TotalTokens;
    Result.Usage.InputTokens := FSnapshot.ContextUsage.Last.InputTokens;
    Result.Usage.OutputTokens := FSnapshot.ContextUsage.Last.OutputTokens;
    Result.Usage.CachedInputTokens := FSnapshot.ContextUsage.Last.CachedInputTokens;
    Result.Usage.ReasoningTokens := FSnapshot.ContextUsage.Last.ReasoningOutputTokens;
    Result.Usage.HasCached := Result.Usage.CachedInputTokens >= 0;
    Result.Usage.HasReasoning := Result.Usage.ReasoningTokens >= 0;
    Result.Usage.HasInput := Result.Usage.InputTokens >= 0;
    Result.Usage.HasOutput := Result.Usage.OutputTokens >= 0;
    Result.Usage.HasUncached := Result.Usage.HasInput And Result.Usage.HasCached And
      (Result.Usage.CachedInputTokens <= Result.Usage.InputTokens);
    If Result.Usage.HasUncached Then
      Result.Usage.UncachedInputTokens := Result.Usage.InputTokens - Result.Usage.CachedInputTokens;
  Finally
    LeaveCriticalSection(FLock);
  End;
  If Pending Then
    Result.Phase := AssistantPhaseRunning
  Else If Result.Content <> '' Then
    Result.Phase := AssistantPhaseStreaming
  Else If Result.Thinking <> '' Then
    Result.Phase := AssistantPhaseThinking
  Else
    Result.Phase := AssistantPhaseWaiting;
  If Assigned(FEvents) Then
    Begin
      Result.EventsFile := FEvents.FileName;
      Result.ReplaySafe := Result.ReplaySafe And Not FEvents.ToolRan;
      If FEvents.ToolRan Then
        Result.ToolCount := 1;
    End;
End;

Function TAssistantCodexRun.HasPendingTool: Boolean;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FToolPending And Not FToolReady And Not FSnapshot.Done;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Procedure TAssistantCodexRun.Publish(Client: TAssistantCodexClient);
Var
  Index: Integer;
Begin
  EnterCriticalSection(FLock);
  Try
    Index := High(FSnapshot.Images);
    If (Index >= 0) And Not FSnapshot.Images[Index].Finished And Not Cancelled And
      (FSnapshot.Images[Index].RequestId = Client.CompletedImageCall) And
      (FSnapshot.Images[Index].ThreadId = Client.ThreadId) And (FSnapshot.Images[Index].TurnId = Client.TurnId) And
      Not (Client.State In [crsFailed, crsWaitingReconnect]) Then
      Begin
        FSnapshot.Images := Copy(FSnapshot.Images);
        FSnapshot.Images[Index].ErrorText := Client.GeneratedImageError;
        If Client.GeneratedImageError = '' Then
          If SameText(ExtractFileExt(FSnapshot.Images[Index].Destination), '.png') And (Client.GeneratedImage.Mime = 'image/png') Then
            FSnapshot.Images[Index].Image := Client.GeneratedImage
          Else
            FSnapshot.Images[Index].ErrorText := 'Generated image format differs from the approved destination extension.';
        FSnapshot.Images[Index].Finished := True;
        ImageReady := True;
      End;
    If (Index >= 0) And Not FSnapshot.Images[Index].Finished And (Client.State In [crsCompleted, crsFailed, crsWaitingReconnect]) Then
      Begin
        FSnapshot.Images := Copy(FSnapshot.Images);
        FSnapshot.Images[Index].Finished := True;
        ImageFailure := 'Image generation failed before a completed image was received.';
        NoteEvent(aekToolCompleted, ImageFailure, 'write_image', FSnapshot.Images[Index].RequestId, False);
      End;
    FSnapshot.State := Client.State;
    FSnapshot.Content := Client.Content;
    FSnapshot.Thinking := Client.Thinking;
    FSnapshot.ErrorText := Client.LastError;
    FSnapshot.ContextUsage := Client.ContextUsage;
    FSnapshot.ThreadId := Client.ThreadId;
    FSnapshot.ReportedModel := Client.ReportedModel;
    FSnapshot.TurnId := Client.TurnId;
    FSnapshot.RuntimeVersion := Client.Compatibility.Version;
    FSnapshot.ContextCompacted := Client.ContextCompacted;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function EmptyCodexThreadBinding: TCodexThreadBinding;
Begin
  Result := Default(TCodexThreadBinding);
  Result.Mode := amChat;
  Result.WriteScope := awsNone;
End;

Function CodexThreadIdentityMatches(Const Left, Right: TCodexThreadBinding): Boolean;
Begin
  Result := (Left.ConversationId = Right.ConversationId) And (Left.ConnectionId = Right.ConnectionId) And
    (Left.Runtime = Right.Runtime) And (Left.Model = Right.Model) And (Left.Effort = Right.Effort) And
    (Left.Profile = Right.Profile) And (Left.WorkingDirectory = Right.WorkingDirectory) And
    (Left.ProjectRoot = Right.ProjectRoot) And (Left.Approval = Right.Approval) And
    (Left.TargetIdentity = Right.TargetIdentity) And (Left.Mode = Right.Mode) And (Left.WriteScope = Right.WriteScope);
End;

Function SameCodexThreadBinding(Const Left, Right: TCodexThreadBinding): Boolean;
Begin
  Result := CodexThreadIdentityMatches(Left, Right) And (Left.Instructions = Right.Instructions) And
    (Left.ToolsJson = Right.ToolsJson);
End;

Function CodexReplaceRejectedContinuation(RejectedBeforeStart, ReplaySafe, UserCancelled: Boolean): Boolean;
Begin
  Result := RejectedBeforeStart And ReplaySafe And Not UserCancelled;
End;

Function CodexToolApprovalSummary(Const ArgumentsJson: String): String;
Var
  Data: TJSONData;
  Obj: TJSONObject;
  Path, OldText, NewText: String;
Begin
  Path := '';
  OldText := '';
  NewText := '';
  Data := Nil;
  Try
    Data := GetJSON(ArgumentsJson);
  Except
    Data := Nil;
  End;
  If Data Is TJSONObject Then
    Begin
      Obj := TJSONObject(Data);
      Path := Obj.Get('path', '');
      OldText := Obj.Get('old_text', '');
      NewText := Obj.Get('new_text', '');
      If NewText = '' Then
        NewText := Obj.Get('text', '');
      { write_file and write_markdown send the body in content, not new_text or text. }
      If NewText = '' Then
        NewText := Obj.Get('content', '');
    End;
  Data.Free;
  If (Path = '') And (OldText = '') And (NewText = '') Then
    NewText := ArgumentsJson;
  Result := MCPApprovalSummary(Path, OldText, NewText);
End;

Procedure TAssistantCodexRun.QueueToolForTest(Const ToolName, ArgumentsJson: String);
Begin
  EnterCriticalSection(FLock);
  Try
    FTool := Default(TCodexToolRequest);
    FTool.Tool := ToolName;
    FTool.Arguments := ArgumentsJson;
    FTool.CallId := 'test-call';
    FToolPending := True;
    FToolReady := False;
    FToolServicing := False;
    FSnapshot.Done := False;
    ReplayUnsafe := True;
  Finally
    LeaveCriticalSection(FLock);
  End;
  NoteEvent(aekToolStarted, ArgumentsJson, ToolName, 'test-call');
End;

Procedure TAssistantCodexRun.ServiceImage;
Var
  Reservation: TCodexImageReservation;
  SavedText, Failure: String;
  Refs: TAssistantImageRefArray;
  OK: Boolean;
Begin
  EnterCriticalSection(FLock);
  Try
    If Not ImageReady Or Cancelled Then Exit;
    Reservation := FSnapshot.Images[High(FSnapshot.Images)];
    OK := False;
    Try
      If Reservation.ErrorText <> '' Then
        Begin
          If Reservation.ErrorText = 'Codex image generation did not complete.' Then
            Failure := 'Image generation failed.'
          Else
            Failure := 'Image retrieval failed. ' + Reservation.ErrorText;
        End
      Else If Reservation.TargetIdentity <> AssistantTarget.Identity Then
        Failure := 'Image saving failed. The approved target changed.'
      Else If SaveGeneratedImage(Reservation.Destination, Reservation.Overwrite, Reservation.Image, SavedText, Failure, Refs) Then
        OK := True
      Else
        Failure := 'Image saving failed. ' + Failure;
    Except
      On E: Exception Do Failure := 'Image saving failed. ' + E.Message;
    End;
    If Not OK Then
      Begin
        ImageFailure := Failure;
        SavedText := Failure;
      End;
    NoteEvent(aekToolCompleted, SavedText, 'write_image', Reservation.RequestId, OK, AssistantImageRefsToJson(Refs));
    ImageReady := False;
    FSnapshot.Images := Copy(FSnapshot.Images);
    ClearGeneratedImage(FSnapshot.Images[High(FSnapshot.Images)].Image);
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Procedure TAssistantCodexRun.ServiceTool;
Var
  Tool: TCodexToolRequest;
  Text: String;
  OK: Boolean;
Begin
  ServiceOneTool(Tool, Text, OK);
End;

Function TAssistantCodexRun.ServiceOneTool(Out Tool: TCodexToolRequest; Out Text: String; Out OK: Boolean): Boolean;
Var
  ErrorText, Attachments, TargetIdentity, Destination, ApprovalSummary: String;
  Overwrite, PendingImage: Boolean;
  Media: TTurnMedia;
  Index: Integer;
  ImageRefs: TAssistantImageRefArray;
Begin
  Result := False;
  ServiceImage;
  Tool := Default(TCodexToolRequest);
  Text := '';
  OK := False;
  SetLength(ImageRefs, 0);
  EnterCriticalSection(FLock);
  Try
    If Cancelled Or FSnapshot.Done Or Not FToolPending Or FToolReady Or FToolServicing Then Exit;
    Tool := FTool;
    Index := High(FSnapshot.Images);
    PendingImage := (Index >= 0) And Not FSnapshot.Images[Index].Finished;
    ReplayUnsafe := True;
    FToolServicing := True;
  Finally
    LeaveCriticalSection(FLock);
  End;
  Try
    { One executor. Preflight is the Grok gate before Ask. After Ask succeeds, that gate runs
      with approval skipped so the dialog is not shown twice. }
    TargetIdentity := AssistantTarget.Identity;
    ApprovalSummary := CodexToolApprovalSummary(Tool.Arguments);
    If Not Gateway.Submit(FRunId, Tool.CallId, Tool.Tool, Tool.Arguments, TargetIdentity, ErrorText) Or
      Not AssistantToolPreflight(Tool.Tool, Tool.Arguments, Gateway.Mode, ErrorText) Then
      Begin
        OK := False;
        Text := ErrorText;
      End
    Else If Assigned(TurnTools) And (Tool.Tool <> 'write_image') Then
      Begin
        OK := ExecuteTurnTool(TurnTools, FRunId, Tool.CallId, Tool.Tool, Tool.Arguments, Text, Media);
        ImageRefs := Media.Refs;
      End
    Else If (Tool.Tool = 'write_image') And PendingImage Then
      Text := 'The previous image request is still pending.'
    Else If (Tool.Tool = 'write_image') And Not CodexImageDestination(Tool.Arguments, Destination, ApprovalSummary, ErrorText, Overwrite) Then
      Text := ErrorText
    Else If Not ApproveToolIfNeeded(Tool.Tool, Tool.CallId, ApprovalSummary, ErrorText) Then
      Begin
        OK := False;
        Text := ErrorText;
      End
    Else If Cancelled Or Not Gateway.Check(FRunId, AssistantTarget.Identity, ErrorText) Then
      Begin
        OK := False;
        ErrorText := 'Assistant target changed during approval.';
        Text := ErrorText;
      End
    Else If Tool.Tool = 'write_image' Then
      Begin
        EnterCriticalSection(FLock);
        Try
          If Not Cancelled Then
            Begin
              Index := Length(FSnapshot.Images);
              SetLength(FSnapshot.Images, Index + 1);
              FSnapshot.Images[Index].RequestId := Tool.CallId;
              FSnapshot.Images[Index].ThreadId := Tool.ThreadId;
              FSnapshot.Images[Index].TurnId := Tool.TurnId;
              FSnapshot.Images[Index].TargetIdentity := TargetIdentity;
              FSnapshot.Images[Index].Destination := Destination;
              FSnapshot.Images[Index].Overwrite := Overwrite;
              OK := True;
              Text := 'Destination reserved. Invoke native image generation exactly once with the requested prompt.';
            End;
        Finally
          LeaveCriticalSection(FLock);
        End;
      End
    Else
      Begin
        OK := ExecuteAssistantToolForMode(Tool.Tool, Tool.Arguments, Tool.CallId, Gateway.Mode, Text, ErrorText, ImageRefs, True, Gateway);
        If Not OK Then Text := ErrorText;
      End;
    Attachments := '';
    If OK Then Attachments := AssistantImageRefsToJson(ImageRefs);
    Result := True;
    EnterCriticalSection(FLock);
    Try
      If Not Cancelled And Not FSnapshot.Done And FToolPending And (FTool.CallId = Tool.CallId) Then
        Begin
          FToolResult := Text;
          FToolAttachments := Attachments;
          FToolSuccess := OK;
          FToolReady := True;
        End;
    Finally
      LeaveCriticalSection(FLock);
    End;
  Finally
    EnterCriticalSection(FLock);
    Try
      FToolServicing := False;
    Finally
      LeaveCriticalSection(FLock);
    End;
  End;
  If Result And Not (OK And (Tool.Tool = 'write_image')) Then
    NoteEvent(aekToolCompleted, Text, Tool.Tool, Tool.CallId, OK, Attachments);
End;

Procedure TAssistantCodexRun.Execute;
Var
  Client: TAssistantCodexClient;
  Deadline, Now, PausedAt, RetryAt: QWord;
  Tool: TCodexToolRequest;
  SteerInput, ToolResult, ToolAttachments, ToolCallId, ProfileError: String;
  Stage: Integer;
  HaveResult, ToolSuccess, IdeWaiting, DeadlinePaused: Boolean;
  Env: TStringList;
  RunDirectory: String;
Begin
  Client := Nil;
  Env := Nil;
  FTurnNoted := True;
  NoteEvent(aekTurnStarted, FModel);
  Try
    Try
      If Cancelled Then
        Begin
          EnterCriticalSection(FLock);
          Try
            FSnapshot.State := crsFailed;
            FSnapshot.ErrorText := 'Codex run cancelled.';
          Finally
            LeaveCriticalSection(FLock);
          End;
          Exit;
        End;
      Client := TAssistantCodexClient.Create(5000);
      RunDirectory := FCwd;
      If FProfile <> '' Then
        Begin
          If Not PrepareCodexProfile(FProfile, ProfileError) Then
            Begin
              EnterCriticalSection(FLock);
              Try
                FSnapshot.State := crsFailed;
                FSnapshot.ErrorText := ProfileError;
              Finally
                LeaveCriticalSection(FLock);
              End;
              Exit;
            End;
          RunDirectory := FProfile;
          Env := TStringList.Create;
          CodexProfileEnvironment(FProfile, Env);
        End;
      If Not Client.Connect(FExecutable, RunDirectory, Env, False, @Cancelled) Then
        Begin
          Publish(Client);
          Exit;
        End;
      Deadline := GetTickCount64 + FTimeout;
      DeadlinePaused := False;
      PausedAt := 0;
      RetryAt := 0;
      Stage := 0;
      Repeat
        Now := GetTickCount64;
        IdeWaiting := False;
        EnterCriticalSection(FLock);
        Try
          { Time spent in an IDE dynamic tool does not consume the turn limit. }
          IdeWaiting := FToolPending And Not FToolReady;
        Finally
          LeaveCriticalSection(FLock);
        End;
        If Cancelled Then
          Client.CancelConnection
        Else If Client.State = crsWaitingReconnect Then
          Begin
            If ReplayUnsafe Then
              Client.CancelConnection('Codex disconnected after a tool or steer. Review the result before continuing. ' +
                Client.Interruption)
            Else If RetryAt = 0 Then
              Begin
                If Reconnected Then
                  Client.CancelConnection('Codex reconnect limit reached. Already retried this turn. ' + Client.Interruption)
                Else If Assigned(RetryBudget) And Not RetryBudget.TryRetry(True) Then
                  Client.CancelConnection('Codex reconnect limit reached. Retry budget exhausted. ' + Client.Interruption)
                Else
                  RetryAt := Now + ReconnectDelayMs;
              End;
            If (RetryAt <> 0) And (Now >= RetryAt) And (Client.State = crsWaitingReconnect) Then
              Begin
                NoteEvent(aekPhaseChanged, 'Codex attempting reconnect after ' + IntToStr(ReconnectDelayMs) + ' ms. ' + Client.Interruption);
                Reconnected := True;
                If Client.StartTurn('Continue the interrupted task from the work already recorded in this thread.', FEffort) Then
                  Begin
                    EnterCriticalSection(FLock);
                    Try
                      PromptOrigins := Concat(PromptOrigins, [poHarness]);
                    Finally
                      LeaveCriticalSection(FLock);
                    End;
                  End;
                RetryAt := 0;
                Deadline := Now + FTimeout;
              End;
          End
        Else If IdeWaiting Then
          Begin
            If Not DeadlinePaused Then
              Begin
                PausedAt := Now;
                DeadlinePaused := True;
              End;
          End
        Else
          Begin
            If DeadlinePaused Then
              Begin
                Deadline := Deadline + (Now - PausedAt);
                DeadlinePaused := False;
              End;
            If Now >= Deadline Then
              Client.CancelConnection(Format(
                'Codex turn timed out after %d s while waiting for the model or an approval result. Elapsed %d ms.',
                [FTimeout Div 1000, Now - Deadline + FTimeout]));
          End;
        Client.Pump;
        If (Client.State = crsConnecting) And (Client.Authentication.State = ccsNeedsSignIn) Then
          Begin
            EnterCriticalSection(FLock);
            Try
              FSnapshot.State := crsFailed;
              FSnapshot.ErrorText := 'Sign in to the qualified Codex runtime with ChatGPT before starting a run.';
            Finally
              LeaveCriticalSection(FLock);
            End;
            Exit;
          End;
        If (Stage = 0) And (Client.State = crsReady) Then
          Begin
            If Client.ListModels Then Stage := 4;
          End
            Else If (Stage = 4) And (Client.ModelsJson <> '') Then
              Begin
                If Not CodexModelSelectionValid(Client.ModelsJson, FModel, FEffort) Then
                  Client.CancelConnection('Codex selected model or reasoning effort is no longer available. Check this connection and select an available model and effort.')
                Else If Client.CheckToolIsolation Then Stage := 3;
              End
            Else If (Stage = 3) And Client.ToolIsolationChecked Then
              Begin
                If Client.StartThread(RunDirectory, FModel, FToolsJson, FDeveloperInstructions) Then Stage := 1;
              End
                Else If (Stage = 1) And (Client.State = crsReady) Then
                  Begin
                    If Client.StartTurn(FPrompt, FEffort, FProjectRoot, FAttachments) Then Stage := 2;
                  End;
        EnterCriticalSection(FLock);
        Try
          HaveResult := FToolPending And FToolReady;
          If HaveResult Then
            Begin
              ToolCallId := FTool.CallId;
              ToolResult := FToolResult;
              ToolAttachments := FToolAttachments;
              ToolSuccess := FToolSuccess;
              FToolPending := False;
              FToolReady := False;
              FToolResult := '';
              FToolAttachments := '';
            End;
          SteerInput := FSteerInput;
        Finally
          LeaveCriticalSection(FLock);
        End;
        { A failed send can stop the process. Never hold the UI snapshot lock
          across client operations, process cleanup or any other wait. }
        If HaveResult And Not Client.CompleteTool(ToolCallId, ToolResult, FProjectRoot, ToolAttachments, ToolSuccess) And
          (Client.State = crsRunning) Then
          Client.CancelConnection('Codex could not match the reply to the pending tool call.');
        If Not FToolPending And Client.TakeTool(Tool) Then
          Begin
            EnterCriticalSection(FLock);
            Try
              FTool := Tool;
              FToolPending := True;
              ReplayUnsafe := True;
            Finally
              LeaveCriticalSection(FLock);
            End;
            NoteEvent(aekToolStarted, Tool.Arguments, Tool.Tool, Tool.CallId);
          End;
        If (SteerInput <> '') And Client.SteerInput(SteerInput) Then
          Begin
            EnterCriticalSection(FLock);
            Try
              FSteer := '';
              FSteerInput := '';
            Finally
              LeaveCriticalSection(FLock);
            End;
          End;
        Publish(Client);
        Repeat
          EnterCriticalSection(FLock);
          Try
            IdeWaiting := ImageReady And Not Cancelled;
          Finally
            LeaveCriticalSection(FLock);
          End;
          If IdeWaiting Then Sleep(5);
        Until Not IdeWaiting;
        If Client.State = crsCompleted Then
          Begin
            If FKeepSession And (Not Cancelled) And (Not FToolPending) And (Client.ThreadId <> '') And
              (Client.LastError = '') And WaitForNextTurn(Client) Then
              Begin
                Deadline := GetTickCount64 + FTimeout;
                DeadlinePaused := False;
                PausedAt := 0;
                RetryAt := 0;
                Continue;
              End;
            Break;
          End
        Else If Client.State = crsFailed Then
          Break;
        Sleep(5);
      Until False;
    Except
      On E: Exception Do
        Begin
          EnterCriticalSection(FLock);
          Try
            FSnapshot.State := crsFailed;
            FSnapshot.ErrorText := 'Codex worker failed; no metered fallback was attempted.';
            If E.Message <> '' Then
              FSnapshot.ErrorText := FSnapshot.ErrorText + ' ' + E.Message;
          Finally
            LeaveCriticalSection(FLock);
          End;
        End;
    End;
  Finally
    If Assigned(Client) And Client.TurnStartRejected And Not ReplayUnsafe And
      (Not Assigned(FEvents) Or Not FEvents.ToolRan) Then
      FContinuationRejected := True;
    Client.Free;
    Env.Free;
    EnterCriticalSection(FLock);
    Try
      If Not ReplayUnsafe And Not Cancelled And (FSnapshot.ErrorText <> '') And
        (ClassifyDroppedTransport(CodexRetryPrefix + FSnapshot.ErrorText, '', False).Action = araRetryLastAction) Then
        FSnapshot.ErrorText := CodexRetryPrefix + FSnapshot.ErrorText;
      If ImageFailure <> '' Then FSnapshot.ErrorText := Trim(FSnapshot.ErrorText + LineEnding + ImageFailure);
      FSnapshot.Images := Nil;
      ImageReady := False;
      FSnapshot.Done := True;
      FToolPending := False;
    Finally
      LeaveCriticalSection(FLock);
    End;
    If FTurnNoted Then
      If FSnapshot.ErrorText <> '' Then
        NoteEvent(aekError, FSnapshot.ErrorText, '', '', False)
      Else
        NoteEvent(aekTurnEnded, FSnapshot.Content);
  End;
End;
End.
