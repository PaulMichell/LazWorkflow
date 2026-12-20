Unit AssistantEvents;

{ Typed turn events, JSONL log, and mid-turn steer buffer (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, SyncObjs, fpjson, AssistantProtocol;

Type
  { Local prompt metadata. It never changes the provider's user role. }
  TAssistantPromptOrigin = (poManual, poHarness);
  TAssistantPromptOrigins = Array Of TAssistantPromptOrigin;

  TAssistantAttribution = Record
    ConnectionId, ConnectionName, RequestedModel, ReportedModel: String;
  End;

  TAssistantEventKind = (
    aekTurnStarted,
    aekPhaseChanged,
    aekThoughtDelta,
    aekContentDelta,
    aekLoopStarted,
    aekToolStarted,
    aekToolCompleted,
    aekSteerQueued,
    aekInterjected,
    aekSubagentStarted,
    aekSubagentProgress,
    aekSubagentCompleted,
    aekTurnEnded,
    aekError,
    aekRecovery, aekRequestUsage, aekRequestBytes, aekAttribution
  );

  TAssistantPhase = (apWaiting, apThinking, apStreaming, apTools);

  TAssistantEvent = Record
    Attribution: TAssistantAttribution;
    PromptOrigins: TAssistantPromptOrigins;
    PromptOrigin: TAssistantPromptOrigin;
    Kind: TAssistantEventKind;
    Phase: TAssistantPhase;
    Text: String;
    ToolName: String;
    ToolId: String;
    Ok: Boolean;
    DurationMs: Integer;
    LoopIndex: Integer;
    { Image refs for a tool result's following user message. JSON array, never pixel bytes. }
    AttachmentsJson: String;
  End;

  TAssistantEventArray = Array Of TAssistantEvent;

  { Counts the turn published. ContextWindow is the model window when the runtime sent one. }
  TAssistantTurnUsage = Record
    InputTokens, OutputTokens, CachedInputTokens, ReasoningTokens, ContextTokens, ContextWindow: Int64;
    TotalTokens, UncachedInputTokens: Int64;
    HasInput, HasOutput, HasTotal, HasUncached: Boolean;
    HasCached, HasReasoning, Reported, Partial: Boolean;
    Requests: Integer;
    RateLimitJson: String;
  End;

  { One shape for every backend. Tool steps are events, not a second array. }
  { What kind of failure ended a turn, set by the backend so recovery does not read it from the wording.
    afkStartFailed: the program never started, or refused before it did; the same command fails the same way, so it
    is never retried. afkNone also means a backend that does not report a kind; recovery then reads the text. }
  TAssistantFaultKind = (afkNone, afkStartFailed, afkCancelled, afkTurnFailed);

  TAssistantTurnSnapshot = Record
    Attribution: TAssistantAttribution;
    PromptOrigins: TAssistantPromptOrigins;
    Content, Thinking, Phase, ErrorText: String;
    Fault: TAssistantFaultKind;
    SessionMissing: Boolean;
    Usage: TAssistantTurnUsage;
    Done: Boolean;
    { False once any tool has been requested. Recovery must not replay the turn. }
    ReplaySafe: Boolean;
    ToolCount: Integer;
    MessagesJson: String;
    Truncated, ToolRoundCap: Boolean;
    EventsFile: String;
  End;

  { Appends the events JSONL and keeps the lines the poll has not applied yet. }
  TAssistantEventLog = Class
  Private
    FLock: TRTLCriticalSection;
    FFileName: String;
    FPending: TAssistantEventArray;
    FToolRan: Boolean;
    FCount: Integer;
  Public
    Constructor Create(Const FileName: String);
    Destructor Destroy; Override;
    Procedure Append(Const Event: TAssistantEvent);
    { Drops pending lines and the tool-ran flag. The next turn writes a new file. }
    Procedure BeginTurn(Const FileName: String);
    Function TakePending: TAssistantEventArray;
    Function ToolRan: Boolean;
    Property FileName: String Read FFileName;
    Property Count: Integer Read FCount;
  End;

  TAssistantTraceNotify = Procedure(Const Event: TAssistantEvent) Of Object;

  { Thread-safe queue of steering notes. Drain at actor safe gaps.
    AttachmentsJson is a ref array, never pixel bytes. Image-only notes are pending. }
  TAssistantSteerBuffer = Class
  Private
    FLock: TRTLCriticalSection;
    FItems: TStringList;
    FAttachments: TStringList;
    Origins: TAssistantPromptOrigins;
  Public
    Constructor Create;
    Destructor Destroy; Override;
    Procedure Enqueue(Const Text: String); Overload;
    Procedure Enqueue(Const Text, AttachmentsJson: String; Origin: TAssistantPromptOrigin = poManual); Overload;
    Function HasPending: Boolean;
    { Concatenate and clear in arrival order. Empty string if none. }
    Function DrainConcat: String;
    { Text notes in order, plus one JSON array of every attachment ref. Clears the queue. }
    Function Drain(Out Text, AttachmentsJson: String): Boolean; Overload;
    Function Drain(Out Text, AttachmentsJson: String; Out PromptOrigins: TAssistantPromptOrigins): Boolean; Overload;
  End;

Function RecordedReplyName(Const Identity: TAssistantAttribution): String;
/// Keeps a known connection or model when a later snapshot omits it. A non-empty incoming field still wins.
Function MergeAttribution(Const Kept, Incoming: TAssistantAttribution): TAssistantAttribution;
Function PromptOriginName(Origin: TAssistantPromptOrigin): String;
Function ReadPromptOrigin(Const Value: String): TAssistantPromptOrigin;
Function OpeningPromptOrigin(Const Origins: TAssistantPromptOrigins): TAssistantPromptOrigin;
Function PromptOriginsJson(Const Origins: TAssistantPromptOrigins): TJSONArray;
Function ReadPromptOrigins(Obj: TJSONObject): TAssistantPromptOrigins;
Function AttributionFields(Const Identity: TAssistantAttribution; Const Origins: TAssistantPromptOrigins): String;
Procedure ReadAttribution(Obj: TJSONObject; Out Identity: TAssistantAttribution; Out Origins: TAssistantPromptOrigins);
Function AssistantEventKindName(Kind: TAssistantEventKind): String;
Function AssistantPhaseName(Phase: TAssistantPhase): String;

Const
  { Status-bar progress words. The ellipsis is U+2026, matching Thinking… already in the UI. }
  AssistantPhaseWaiting = 'Waiting…';
  AssistantPhaseThinking = 'Thinking…';
  AssistantPhaseStreaming = 'Streaming…';
  AssistantPhaseRunning = 'Running…';
  AssistantPhaseSteering = 'Steering…';
  AssistantPhaseConnecting = 'Connecting…';
  { Idle slot. No ellipsis and no clock. }
  AssistantStatusReady = 'Ready';
  AssistantStatusOffline = 'Offline';

{ True for live status strings the actor puts on the stream callback (not terminal errors). }
Function IsAssistantProgressStatus(Const Text: String): Boolean;
{ One of the six progress words. Anything else, including a recovery sentence, paints as Waiting…. }
Function AssistantProgressPhase(Const Phase: String): String;
{ False when Sentence must not change the progress word. Phase is one of the six words when True. }
Function AssistantRecoveryStatusPhase(Const Sentence: String; Out Phase: String): Boolean;
Function FormatSteerEnvelope(Const UserText: String): String;
Function AssistantEventToJson(Const Event: TAssistantEvent): String;
Function AppendAssistantEventLine(Const FileName, JsonLine: String): Boolean;
Function AppendAssistantEvent(Const FileName: String; Const Event: TAssistantEvent): Boolean;
Function ParseOpenAiToolCallsJson(Const Json: String; Out Calls: TSamplerToolCallArray): Boolean;
Function CompletionsToolsToResponsesTools(Const ToolsJson: String): String;
Function AssistantEventKindFromName(Const Name: String): TAssistantEventKind;
Function AssistantPhaseFromName(Const Name: String): TAssistantPhase;
Function ParseAssistantEventJson(Const Json: String; Out Event: TAssistantEvent): Boolean;
Function LoadAssistantEventsFile(Const FileName: String; Out Events: TAssistantEventArray): Boolean;
Function CreateAssistantEventsFilePath(Const ProjectRoot: String): String;
Function AssistantEventsRelativePath(Const AbsFile, ProjectRoot: String): String;
Function AssistantEventsAbsolutePath(Const RelOrAbs, ProjectRoot: String): String;
Procedure AccumulateAssistantRequestUsage(Var Totals: TAssistantTurnUsage; Const Sample: TAssistantTurnUsage);
Function EmptyAssistantTurnSnapshot: TAssistantTurnSnapshot;
{ A finish after cancel or after the turn was released must not publish another row. }
Function AssistantFinishIsLate(Sending: Boolean): Boolean;
{ One clamp from a snapshot into the usage log. False when the runtime reported nothing. }
Function AssistantUsageFromSnapshot(Const Usage: TAssistantTurnUsage; Out InputTokens, OutputTokens,
  ReasoningTokens: Integer; Out HasReasoning: Boolean): Boolean;
{ Tool completion for an id must not precede that id's start. }
Function AssistantEventOrderPreserved(Const Events: TAssistantEventArray): Boolean;
Function MakeAssistantEvent(Kind: TAssistantEventKind; Phase: TAssistantPhase; Const Text, ToolName, ToolId: String;
  Ok: Boolean = True; DurationMs: Integer = 0; Const AttachmentsJson: String = ''): TAssistantEvent;

Implementation

Uses
  jsonparser, AssistantRecovery, AssistantToolWire;

Constructor TAssistantEventLog.Create(Const FileName: String);
Begin
  Inherited Create;
  InitCriticalSection(FLock);
  FFileName := FileName;
  FToolRan := False;
  FCount := 0;
End;

Destructor TAssistantEventLog.Destroy;
Begin
  DoneCriticalSection(FLock);
  Inherited Destroy;
End;

Procedure TAssistantEventLog.BeginTurn(Const FileName: String);
Begin
  EnterCriticalSection(FLock);
  Try
    FFileName := FileName;
    SetLength(FPending, 0);
    FToolRan := False;
    FCount := 0;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Procedure TAssistantEventLog.Append(Const Event: TAssistantEvent);
Var
  N: Integer;
Begin
  EnterCriticalSection(FLock);
  Try
    If Event.Kind In [aekToolStarted, aekSubagentStarted] Then
      FToolRan := True;
    N := Length(FPending);
    SetLength(FPending, N + 1);
    FPending[N] := Event;
    Inc(FCount);
    If FFileName <> '' Then
      AppendAssistantEvent(FFileName, Event);
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantEventLog.TakePending: TAssistantEventArray;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := Copy(FPending, 0, Length(FPending));
    SetLength(FPending, 0);
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantEventLog.ToolRan: Boolean;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FToolRan;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Procedure AccumulateAssistantRequestUsage(Var Totals: TAssistantTurnUsage; Const Sample: TAssistantTurnUsage);
Var
  FirstRequest: Boolean;

  Procedure AddCounter(Value: Int64; Present: Boolean; Var Sum: Int64; Var Complete: Boolean);
  Begin
    If Present Then Inc(Sum, Value);
    Complete := (FirstRequest Or Complete) And Present;
  End;

Begin
  FirstRequest := Totals.Requests = 0;
  Inc(Totals.Requests);
  Totals.Reported := Totals.Reported Or Sample.Reported;
  Totals.Partial := Totals.Partial Or Not (Sample.HasInput And Sample.HasOutput);
  AddCounter(Sample.InputTokens, Sample.HasInput, Totals.InputTokens, Totals.HasInput);
  AddCounter(Sample.OutputTokens, Sample.HasOutput, Totals.OutputTokens, Totals.HasOutput);
  AddCounter(Sample.CachedInputTokens, Sample.HasCached, Totals.CachedInputTokens, Totals.HasCached);
  AddCounter(Sample.ReasoningTokens, Sample.HasReasoning, Totals.ReasoningTokens, Totals.HasReasoning);
  AddCounter(Sample.TotalTokens, Sample.HasTotal, Totals.TotalTokens, Totals.HasTotal);
  AddCounter(Sample.UncachedInputTokens, Sample.HasUncached, Totals.UncachedInputTokens, Totals.HasUncached);
End;

Function EmptyAssistantTurnSnapshot: TAssistantTurnSnapshot;
Begin
  Result := Default(TAssistantTurnSnapshot);
  Result.ReplaySafe := True;
  Result.Phase := AssistantPhaseWaiting;
End;

Function AssistantFinishIsLate(Sending: Boolean): Boolean;
Begin
  Result := Not Sending;
End;

Function AssistantUsageFromSnapshot(Const Usage: TAssistantTurnUsage; Out InputTokens, OutputTokens,
  ReasoningTokens: Integer; Out HasReasoning: Boolean): Boolean;
Begin
  HasReasoning := Usage.HasReasoning;
  ReasoningTokens := 0;
  If (Usage.ReasoningTokens > 0) And (Usage.ReasoningTokens <= High(Integer)) Then
    ReasoningTokens := Usage.ReasoningTokens;
  InputTokens := High(Integer);
  If (Usage.InputTokens >= 0) And (Usage.InputTokens <= High(Integer)) Then
    InputTokens := Usage.InputTokens;
  OutputTokens := High(Integer);
  If (Usage.OutputTokens >= 0) And (Usage.OutputTokens <= High(Integer)) Then
    OutputTokens := Usage.OutputTokens;
  Result := Usage.Reported Or Usage.HasInput Or Usage.HasOutput;
End;

Function AssistantEventOrderPreserved(Const Events: TAssistantEventArray): Boolean;
Var
  I, J: Integer;
  Seen: Boolean;
Begin
  Result := True;
  For I := 0 To High(Events) Do
    If (Events[I].Kind = aekToolCompleted) And (Events[I].ToolId <> '') Then
      Begin
        Seen := False;
        For J := 0 To I - 1 Do
          If (Events[J].Kind = aekToolStarted) And (Events[J].ToolId = Events[I].ToolId) Then
            Seen := True;
        If Not Seen Then
          Exit(False);
      End;
End;

Function MakeAssistantEvent(Kind: TAssistantEventKind; Phase: TAssistantPhase; Const Text, ToolName, ToolId: String;
  Ok: Boolean; DurationMs: Integer; Const AttachmentsJson: String): TAssistantEvent;
Begin
  Result := Default(TAssistantEvent);
  Result.Kind := Kind;
  Result.Phase := Phase;
  Result.Text := Text;
  Result.ToolName := ToolName;
  Result.ToolId := ToolId;
  Result.Ok := Ok;
  Result.DurationMs := DurationMs;
  Result.AttachmentsJson := AttachmentsJson;
End;

Function RecordedReplyName(Const Identity: TAssistantAttribution): String;
Begin
  Result := Trim(Identity.ConnectionName);
  If Result = '' Then Result := Trim(Identity.ReportedModel);
  If Result = '' Then
    Begin
      Result := Trim(Identity.RequestedModel);
      { Older turns stored the provider and model together without a connection name. }
      If Pos('ChatGPT / ', Result) = 1 Then Result := 'ChatGPT'
      Else If Pos('Claude / ', Result) = 1 Then Result := 'Claude';
    End;
  If Result = '' Then Result := 'Unknown model';
End;

Function MergeAttribution(Const Kept, Incoming: TAssistantAttribution): TAssistantAttribution;
Begin
  Result := Kept;
  If Trim(Incoming.ConnectionId) <> '' Then Result.ConnectionId := Incoming.ConnectionId;
  If Trim(Incoming.ConnectionName) <> '' Then Result.ConnectionName := Incoming.ConnectionName;
  If Trim(Incoming.RequestedModel) <> '' Then Result.RequestedModel := Incoming.RequestedModel;
  If Trim(Incoming.ReportedModel) <> '' Then Result.ReportedModel := Incoming.ReportedModel;
End;

Function PromptOriginName(Origin: TAssistantPromptOrigin): String;
Begin
  If Origin = poHarness Then Result := 'harness' Else Result := 'manual';
End;

Function ReadPromptOrigin(Const Value: String): TAssistantPromptOrigin;
Begin
  If Value = 'harness' Then Result := poHarness Else Result := poManual;
End;

Function OpeningPromptOrigin(Const Origins: TAssistantPromptOrigins): TAssistantPromptOrigin;
Begin
  If Length(Origins) = 0 Then Result := poManual Else Result := Origins[0];
End;

Function PromptOriginsJson(Const Origins: TAssistantPromptOrigins): TJSONArray;
Var
  Origin: TAssistantPromptOrigin;
Begin
  Result := TJSONArray.Create;
  For Origin In Origins Do Result.Add(PromptOriginName(Origin));
End;

Function AttributionFields(Const Identity: TAssistantAttribution; Const Origins: TAssistantPromptOrigins): String;
Var
  Items: TJSONArray;
Begin
  Result := '';
  If Identity.ConnectionId <> '' Then Result += ',"connection_id":"' + JsonEscapeText(Identity.ConnectionId) + '"';
  If Identity.ConnectionName <> '' Then Result += ',"connection_name":"' + JsonEscapeText(Identity.ConnectionName) + '"';
  If Identity.RequestedModel <> '' Then Result += ',"requested_model":"' + JsonEscapeText(Identity.RequestedModel) + '"';
  If Identity.ReportedModel <> '' Then Result += ',"reported_model":"' + JsonEscapeText(Identity.ReportedModel) + '"';
  If Length(Origins) = 0 Then Exit;
  Items := PromptOriginsJson(Origins);
  Try
    Result += ',"prompt_origins":' + Items.AsJSON;
  Finally
    Items.Free;
  End;
End;

Procedure ReadAttribution(Obj: TJSONObject; Out Identity: TAssistantAttribution; Out Origins: TAssistantPromptOrigins);
Begin
  Identity.ConnectionId := Obj.Get('connection_id', '');
  Identity.ConnectionName := Obj.Get('connection_name', '');
  Identity.RequestedModel := Obj.Get('requested_model', '');
  Identity.ReportedModel := Obj.Get('reported_model', '');
  Origins := ReadPromptOrigins(Obj);
End;

Function ReadPromptOrigins(Obj: TJSONObject): TAssistantPromptOrigins;
Var
  Items: TJSONData;
  Index: Integer;
Begin
  Result := Nil;
  Items := Obj.Find('prompt_origins');
  If Not (Items Is TJSONArray) Then Exit;
  SetLength(Result, Items.Count);
  For Index := 0 To Items.Count - 1 Do
    If Items.Items[Index] Is TJSONString Then Result[Index] := ReadPromptOrigin(Items.Items[Index].AsString);
End;

Function AssistantEventKindName(Kind: TAssistantEventKind): String;
Begin
  Case Kind Of
    aekTurnStarted: Result := 'turn_started';
    aekPhaseChanged: Result := 'phase_changed';
    aekThoughtDelta: Result := 'thought_delta';
    aekContentDelta: Result := 'content_delta';
    aekLoopStarted: Result := 'loop_started';
    aekToolStarted: Result := 'tool_started';
    aekToolCompleted: Result := 'tool_completed';
    aekSteerQueued: Result := 'steer_queued';
    aekInterjected: Result := 'interjected';
    aekSubagentStarted: Result := 'subagent_started';
    aekSubagentProgress: Result := 'subagent_progress';
    aekSubagentCompleted: Result := 'subagent_completed';
    aekTurnEnded: Result := 'turn_ended';
    aekError: Result := 'error';
    aekRecovery: Result := 'recovery';
    aekRequestUsage: Result := 'request_usage';
    aekRequestBytes: Result := 'request_bytes';
    aekAttribution: Result := 'attribution';
  End;
End;

Function AssistantPhaseName(Phase: TAssistantPhase): String;
Begin
  Case Phase Of
    apThinking: Result := 'thinking';
    apStreaming: Result := 'streaming';
    apWaiting: Result := 'waiting';
    apTools: Result := 'tools';
  End;
End;

Function IsAssistantProgressStatus(Const Text: String): Boolean;
Var
  S: String;
Begin
  S := Trim(Text);
  Result :=
    (S = AssistantPhaseWaiting) Or
    (S = AssistantPhaseThinking) Or
    (S = AssistantPhaseStreaming) Or
    (S = AssistantPhaseRunning) Or
    (S = AssistantPhaseSteering) Or
    (S = AssistantPhaseConnecting) Or
    { Earlier builds published longer phrases. A late snapshot must not become an error. }
    (S = 'Waiting for first token…') Or
    (S = 'Waiting') Or
    (S = 'Waiting for model…') Or
    (S = 'Running tools…') Or
    (S = 'Steer queued…') Or
    (S = 'Steering at next tool gap…') Or
    (S = 'Steering at next model gap…') Or
    (S = 'Re-establishing Connection') Or
    IsAssistantRecoveryProgress(S);
End;

Function AssistantProgressPhase(Const Phase: String): String;
Begin
  If (Phase = AssistantPhaseWaiting) Or (Phase = AssistantPhaseThinking) Or (Phase = AssistantPhaseStreaming) Or
    (Phase = AssistantPhaseRunning) Or (Phase = AssistantPhaseSteering) Or (Phase = AssistantPhaseConnecting) Then
    Result := Phase
  Else
    Result := AssistantPhaseWaiting;
End;

Function AssistantRecoveryStatusPhase(Const Sentence: String; Out Phase: String): Boolean;
Begin
  Phase := '';
  Result := False;
  If Sentence = '' Then
    Exit;
  { Plan-run sentences stay notes. They must not replace the progress word. }
  If (Pos('The plan stopped with items still open.', Sentence) = 1) Or
    (Pos('The plan still has open items.', Sentence) > 0) Or
    ((Pos('Context usage ', Sentence) = 1) And (Pos('Starting a new chat', Sentence) > 0)) Then
    Exit;
  If (Pos(AssistantRecoveryIgnorePaint, Sentence) > 0) Or (Pos(AssistantRecoveryIgnoreCallback, Sentence) > 0) Then
    Exit;
  If Pos(AssistantRecoveryResumeCall, Sentence) > 0 Then
    Begin
      Phase := AssistantPhaseWaiting;
      Exit(True);
    End;
  If Pos(AssistantRecoveryRetryHttp, Sentence) > 0 Then
    Begin
      Phase := AssistantPhaseConnecting;
      Exit(True);
    End;
  If Pos(AssistantRecoveryRetryTool, Sentence) > 0 Then
    Begin
      Phase := AssistantPhaseRunning;
      Exit(True);
    End;
  If Pos(AssistantRecoveryHandBackTool, Sentence) > 0 Then
    Begin
      Phase := AssistantPhaseWaiting;
      Exit(True);
    End;
  If (Pos(AssistantRecoveryWaitCredits, Sentence) > 0) Or (Pos(AssistantRecoveryWaitRateLimit, Sentence) > 0) Then
    Begin
      Phase := AssistantPhaseWaiting;
      Exit(True);
    End;
  If Pos(AssistantRecoveryWaitReconnect, Sentence) > 0 Then
    Begin
      Phase := AssistantPhaseConnecting;
      Exit(True);
    End;
End;

Function FormatSteerEnvelope(Const UserText: String): String;
Begin
  Result :=
    'The user sent a message while you were working:' + LineEnding +
    '<user_query>' + LineEnding +
    Trim(UserText) + LineEnding +
    '</user_query>' + LineEnding +
    'Incorporate this into the current task. Finish unfinished work unless the user clearly cancelled or replaced it.';
End;

Function AssistantEventToJson(Const Event: TAssistantEvent): String;
Begin
  Result := '{"type":"' + AssistantEventKindName(Event.Kind) + '"' +
    ',"phase":"' + AssistantPhaseName(Event.Phase) + '"' +
    ',"loop":' + IntToStr(Event.LoopIndex) +
    ',"ok":' + LowerCase(BoolToStr(Event.Ok, True)) +
    ',"duration_ms":' + IntToStr(Event.DurationMs);
  Result += AttributionFields(Event.Attribution, Event.PromptOrigins);
  If (Event.Kind In [aekTurnStarted, aekSteerQueued, aekInterjected]) Or (Event.PromptOrigin = poHarness) Then
    Result += ',"prompt_origin":"' + PromptOriginName(Event.PromptOrigin) + '"';
  If Event.ToolName <> '' Then
    Result := Result + ',"tool":"' + JsonEscapeText(Event.ToolName) + '"';
  If Event.ToolId <> '' Then
    Result := Result + ',"tool_id":"' + JsonEscapeText(Event.ToolId) + '"';
  If Event.Text <> '' Then
    Result := Result + ',"text":"' + JsonEscapeText(Event.Text) + '"';
  If Trim(Event.AttachmentsJson) <> '' Then
    Result := Result + ',"attachments":' + Event.AttachmentsJson;
  Result := Result + '}';
End;

Function AppendAssistantEventLine(Const FileName, JsonLine: String): Boolean;
Var
  Stream: TFileStream;
  Line: RawByteString;
  Mode: Word;
Begin
  Result := False;
  If Trim(FileName) = '' Then
    Exit;
  Try
    ForceDirectories(ExtractFilePath(FileName));
    If FileExists(FileName) Then
      Mode := fmOpenReadWrite Or fmShareDenyNone
    Else
      Mode := fmCreate;
    Stream := TFileStream.Create(FileName, Mode);
    Try
      Stream.Seek(0, soEnd);
      Line := JsonLine + #10;
      If Length(Line) > 0 Then
        Stream.WriteBuffer(Line[1], Length(Line));
      Result := True;
    Finally
      Stream.Free;
    End;
  Except
    Result := False;
  End;
End;

Function AppendAssistantEvent(Const FileName: String; Const Event: TAssistantEvent): Boolean;
Begin
  Result := AppendAssistantEventLine(FileName, AssistantEventToJson(Event));
End;

Function CombineAttachmentJson(Parts: TStrings): String;
Var
  OutArr: TJSONArray;
  Data, Item: TJSONData;
  I, J: Integer;
Begin
  Result := '';
  If Not Assigned(Parts) Then Exit;
  OutArr := TJSONArray.Create;
  Try
    For I := 0 To Parts.Count - 1 Do
      Begin
        If Trim(Parts[I]) = '' Then Continue;
        Data := Nil;
        Try
          Data := GetJSON(Parts[I]);
        Except
          Data := Nil;
        End;
        If Not Assigned(Data) Then Continue;
        Try
          If Data Is TJSONArray Then
            For J := 0 To TJSONArray(Data).Count - 1 Do
              Begin
                Item := Nil;
                Try
                  Item := GetJSON(TJSONArray(Data).Items[J].AsJSON);
                Except
                  Item := Nil;
                End;
                If Assigned(Item) Then OutArr.Add(Item);
              End;
        Finally
          Data.Free;
        End;
      End;
    If OutArr.Count > 0 Then Result := OutArr.AsJSON;
  Finally
    OutArr.Free;
  End;
End;

Constructor TAssistantSteerBuffer.Create;
Begin
  Inherited Create;
  InitCriticalSection(FLock);
  FItems := TStringList.Create;
  FAttachments := TStringList.Create;
End;

Destructor TAssistantSteerBuffer.Destroy;
Begin
  FreeAndNil(FAttachments);
  FreeAndNil(FItems);
  DoneCriticalSection(FLock);
  Inherited Destroy;
End;

Procedure TAssistantSteerBuffer.Enqueue(Const Text: String);
Begin
  Enqueue(Text, '');
End;

Procedure TAssistantSteerBuffer.Enqueue(Const Text, AttachmentsJson: String; Origin: TAssistantPromptOrigin);
Var
  Body, RefsJson: String;
Begin
  Body := Trim(Text);
  RefsJson := Trim(AttachmentsJson);
  If (Body = '') And (RefsJson = '') Then Exit;
  EnterCriticalSection(FLock);
  Try
    SetLength(Origins, FItems.Count + 1);
    Origins[FItems.Count] := Origin;
    FItems.Add(Body);
    FAttachments.Add(RefsJson);
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantSteerBuffer.HasPending: Boolean;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FItems.Count > 0;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAssistantSteerBuffer.Drain(Out Text, AttachmentsJson: String): Boolean;
Var
  PromptOrigins: TAssistantPromptOrigins;
Begin
  Result := Drain(Text, AttachmentsJson, PromptOrigins);
End;

Function TAssistantSteerBuffer.Drain(Out Text, AttachmentsJson: String; Out PromptOrigins: TAssistantPromptOrigins): Boolean;
Var
  I: Integer;
  Texts, Parts: TStringList;
Begin
  Text := '';
  AttachmentsJson := '';
  Texts := TStringList.Create;
  Parts := TStringList.Create;
  Try
    EnterCriticalSection(FLock);
    Try
      Result := FItems.Count > 0;
      If Not Result Then Exit;
      PromptOrigins := Origins;
      Origins := Nil;
      Texts.Assign(FItems);
      Parts.Assign(FAttachments);
      FItems.Clear;
      FAttachments.Clear;
    Finally
      LeaveCriticalSection(FLock);
    End;
    For I := 0 To Texts.Count - 1 Do
      Begin
        If Trim(Texts[I]) = '' Then Continue;
        If Text <> '' Then Text := Text + LineEnding + LineEnding;
        Text := Text + Texts[I];
      End;
    AttachmentsJson := CombineAttachmentJson(Parts);
  Finally
    Texts.Free;
    Parts.Free;
  End;
End;

Function TAssistantSteerBuffer.DrainConcat: String;
Var
  Ignored: String;
Begin
  If Not Drain(Result, Ignored) Then Result := '';
End;

Function ParseOpenAiToolCallsJson(Const Json: String; Out Calls: TSamplerToolCallArray): Boolean;
Var
  Data: TJSONData;
  Arr: TJSONArray;
  Item, Func: TJSONObject;
  I: Integer;
Begin
  Result := False;
  Calls := Nil;
  If Trim(Json) = '' Then
    Exit;
  Data := Nil;
  Try
    Try
      Data := GetJSON(Json);
      If Not (Data Is TJSONArray) Then
        Exit;
      Arr := TJSONArray(Data);
      SetLength(Calls, Arr.Count);
      For I := 0 To Arr.Count - 1 Do
        Begin
          Calls[I].Id := '';
          Calls[I].Name := '';
          Calls[I].Arguments := '';
          If Not (Arr.Items[I] Is TJSONObject) Then
            Continue;
          Item := TJSONObject(Arr.Items[I]);
          Calls[I].Id := Item.Get('id', '');
          Func := Item.FindPath('function') As TJSONObject;
          If Assigned(Func) Then
            Begin
              Calls[I].Name := Func.Get('name', '');
              Calls[I].Arguments := Func.Get('arguments', '');
            End
          Else
            Begin
              Calls[I].Name := Item.Get('name', '');
              Calls[I].Arguments := Item.Get('arguments', '');
            End;
        End;
      Result := Length(Calls) > 0;
    Except
      SetLength(Calls, 0);
      Result := False;
    End;
  Finally
    Data.Free;
  End;
End;

Function AssistantEventKindFromName(Const Name: String): TAssistantEventKind;
Var
  N: String;
Begin
  N := LowerCase(Trim(Name));
  If N = 'turn_started' Then
    Result := aekTurnStarted
  Else If N = 'phase_changed' Then
    Result := aekPhaseChanged
  Else If N = 'thought_delta' Then
    Result := aekThoughtDelta
  Else If N = 'content_delta' Then
    Result := aekContentDelta
  Else If N = 'loop_started' Then
    Result := aekLoopStarted
  Else If N = 'tool_started' Then
    Result := aekToolStarted
  Else If N = 'tool_completed' Then
    Result := aekToolCompleted
  Else If N = 'steer_queued' Then
    Result := aekSteerQueued
  Else If N = 'interjected' Then
    Result := aekInterjected
  Else If N = 'subagent_started' Then
    Result := aekSubagentStarted
  Else If N = 'subagent_progress' Then
    Result := aekSubagentProgress
  Else If N = 'subagent_completed' Then
    Result := aekSubagentCompleted
  Else If N = 'turn_ended' Then
    Result := aekTurnEnded
  Else If N = 'request_usage' Then
    Result := aekRequestUsage
  Else If N = 'attribution' Then
    Result := aekAttribution
  Else If N = 'request_bytes' Then
    Result := aekRequestBytes
  Else If N = 'recovery' Then
    Result := aekRecovery
  Else
    Result := aekError;
End;

Function AssistantPhaseFromName(Const Name: String): TAssistantPhase;
Var
  N: String;
Begin
  N := LowerCase(Trim(Name));
  If N = 'thinking' Then
    Result := apThinking
  Else If N = 'streaming' Then
    Result := apStreaming
  Else If N = 'tools' Then
    Result := apTools
  Else
    Result := apWaiting;
End;

Function ParseAssistantEventJson(Const Json: String; Out Event: TAssistantEvent): Boolean;
Var
  Data: TJSONData;
  Obj: TJSONObject;
Begin
  Result := False;
  Event := Default(TAssistantEvent);
  Event.Ok := True;
  If Trim(Json) = '' Then
    Exit;
  Data := Nil;
  Try
    Try
      Data := GetJSON(Json);
      If Not (Data Is TJSONObject) Then
        Exit;
      Obj := TJSONObject(Data);
      Event.Kind := AssistantEventKindFromName(Obj.Get('type', ''));
      ReadAttribution(Obj, Event.Attribution, Event.PromptOrigins);
      Event.PromptOrigin := ReadPromptOrigin(Obj.Get('prompt_origin', ''));
      Event.Phase := AssistantPhaseFromName(Obj.Get('phase', ''));
      Event.LoopIndex := Obj.Get('loop', 0);
      Event.Ok := Obj.Get('ok', True);
      Event.DurationMs := Obj.Get('duration_ms', 0);
      Event.ToolName := Obj.Get('tool', '');
      Event.ToolId := Obj.Get('tool_id', '');
      Event.Text := Obj.Get('text', '');
      If Assigned(Obj.Find('attachments')) Then
        Event.AttachmentsJson := Obj.Find('attachments').AsJSON;
      Result := Obj.Get('type', '') <> '';
    Except
      Result := False;
    End;
  Finally
    Data.Free;
  End;
End;

Function LoadAssistantEventsFile(Const FileName: String; Out Events: TAssistantEventArray): Boolean;
Var
  SL: TStringList;
  I, N: Integer;
  Event: TAssistantEvent;
Begin
  Result := False;
  Events := Nil;
  If (Trim(FileName) = '') Or (Not FileExists(FileName)) Then
    Exit;
  SL := TStringList.Create;
  Try
    Try
      SL.LoadFromFile(FileName);
    Except
      Exit;
    End;
    N := 0;
    SetLength(Events, SL.Count);
    For I := 0 To SL.Count - 1 Do
      Begin
        If N >= 8000 Then
          Break;
        If Not ParseAssistantEventJson(SL[I], Event) Then
          Continue;
        Events[N] := Event;
        Inc(N);
      End;
    SetLength(Events, N);
    Result := N > 0;
  Finally
    SL.Free;
  End;
End;

Function CreateAssistantEventsFilePath(Const ProjectRoot: String): String;
Begin
  Result := '';
  If Trim(ProjectRoot) = '' Then
    Exit;
  Result := IncludeTrailingPathDelimiter(ProjectRoot) + '.assistant' + PathDelim + 'events' + PathDelim +
    FormatDateTime('yyyymmdd"T"hhnnsszzz', Now) + '.jsonl';
End;

Function AssistantEventsRelativePath(Const AbsFile, ProjectRoot: String): String;
Var
  Root: String;
Begin
  Result := Trim(AbsFile);
  Root := IncludeTrailingPathDelimiter(Trim(ProjectRoot));
  If (Length(Root) <= 1) Or (Result = '') Then
    Exit;
  If CompareText(Copy(Result, 1, Length(Root)), Root) = 0 Then
    Result := Copy(Result, Length(Root) + 1, MaxInt);
  Result := StringReplace(Result, '\', '/', [rfReplaceAll]);
End;

Function AssistantEventsAbsolutePath(Const RelOrAbs, ProjectRoot: String): String;
Var
  Rel: String;
Begin
  Rel := Trim(RelOrAbs);
  Result := Rel;
  If Rel = '' Then
    Exit;
  If (Length(Rel) >= 2) And (Rel[2] = ':') Then
    Exit;
  If (Length(Rel) > 0) And ((Rel[1] = '/') Or (Rel[1] = '\')) Then
    Exit;
  If Trim(ProjectRoot) = '' Then
    Exit;
  Result := IncludeTrailingPathDelimiter(ProjectRoot) + StringReplace(Rel, '/', PathDelim, [rfReplaceAll]);
End;

Function CompletionsToolsToResponsesTools(Const ToolsJson: String): String;
Begin
  Result := OpenAIToolsToResponses(ToolsJson);
End;

End.
