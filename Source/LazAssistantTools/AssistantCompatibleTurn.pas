Unit AssistantCompatibleTurn;

{ Generic Endpoint interactive turn (c) 2026 Michell Computing.

  Streams chat completions, then runs the IDE tools the coordinator already offered.
  The key is read when the turn starts and is not written to the event log.
  OpenRouter is a child of this turn and uses the same stream. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  AssistantTurnContracts;

Type
  TCompatibleTurnBackend = Class(TAssistantTurnBackend)
  Private
    Run: IInterface;
  Protected
    Function ExpectedBackend: String; Virtual;
    Function ConnectorLabel: String; Virtual;
  Public
    Procedure Start(Const Request: TAssistantTurnRequest); Override;
    Procedure Cancel(Const RunId: String); Override;
  End;

  { Same chat-completions stream. The connection id is openrouter. }
  TOpenRouterTurnBackend = Class(TCompatibleTurnBackend)
  Protected
    Function ExpectedBackend: String; Override;
    Function ConnectorLabel: String; Override;
  End;

Implementation

Uses
  Classes, SysUtils, SyncObjs, AssistantCompatibleBackend, AssistantCompatibleClient, AssistantConnections,
  AssistantConversation, AssistantEvents, AssistantHttps, AssistantImages, AssistantProtocol, AssistantSampler,
  AssistantToolSpecs, AssistantToolWire, AssistantTools, WorkflowLog, WorkflowSettings;

Const
  MaxInspectRounds = 12;
  MaxPlanRounds = 40;
  MaxBuildRounds = 80;
  MaxToolEventChars = 4000;

Type
  ICompatibleRun = Interface
    ['{C4A1B7E2-6D44-4B1A-9E5F-2A8D0C71E4B6}']
    Procedure RequestCancel;
    Procedure BindControl(Control: THttpsStreamControl);
    Procedure UnbindControl;
    Function CancelRequested: Boolean;
  End;

  TCompatibleCall = Record
    Backend, ApiBase, Model, Preset, KeySource, KeyEnv, KeyValue, WireApi, InsecureHttpAcceptedFor: String;
    MaxOutputTokens: Integer;
  End;

  TCompatibleRun = Class(TInterfacedObject, ICompatibleRun)
  Private
    Lock: TRTLCriticalSection;
    Flag: Boolean;
    Stream: THttpsStreamControl;
  Public
    { Read by the IDE-thread wait so Stop does not sit until the compile timeout. }
    StopFlag: LongInt;
    Constructor Create;
    Destructor Destroy; Override;
    Procedure RequestCancel;
    Procedure BindControl(Control: THttpsStreamControl);
    Procedure UnbindControl;
    Function CancelRequested: Boolean;
  End;

  TCompatibleTurnThread = Class(TThread)
  Private
    Gate: ICompatibleRun;
    CancelRun: TCompatibleRun;
    Sink: IAssistantTurnEvents;
    Gateway: IAssistantTurnTools;
    Input: TAssistantTurnInput;
    Call: TCompatibleCall;
    Parser: TAssistantSseParser;
    Control: THttpsStreamControl;
    Body: String;
    PublishedEvents: Integer;
    Procedure AcceptChunk(Const Chunk: String);
    Function StopRequested: Boolean;
    Procedure Publish(Kind: TAssistantEventKind; Const Phase, Text, ToolName, ToolId: String; Ok: Boolean;
      DurationMs: Integer);
    Procedure PublishNewDeltas;
    Function StreamRound(Const RequestJson: String; Out ErrorText: String): Boolean;
    Procedure ExecuteTools(Const Tools: TSamplerToolCallArray; Const RoundText: String; Var Items: TSamplerInputItemArray;
      Var ToolCount: Integer);
    Procedure FinishTurn(Const Content, Thinking, ErrorText, ReportedModel: String; Fault: TAssistantFaultKind;
      ReplaySafe, Truncated, ToolRoundCap: Boolean; ToolCount, Requests: Integer; Const Usage: TAssistantTurnUsage);
  Protected
    Procedure Execute; Override;
  Public
    Constructor Create;
  End;

Function RoundLimit(Mode: TAssistantMode): Integer;
Begin
  Case Mode Of
    amChat: Result := 1;
    amDocument, amPlan: Result := MaxPlanRounds;
    amBuild: Result := MaxBuildRounds;
  Else
    Result := MaxInspectRounds;
  End;
End;

Function CopyCompatibleCall(Const ConnectionId, ExpectedBackend, ConnectorLabel: String; Out Call: TCompatibleCall;
  Out ErrorText: String): Boolean;
Var
  Store: TAssistantConnections;
  Item: TAssistantConnection;
  Index: Integer;
Begin
  Result := False;
  Call := Default(TCompatibleCall);
  ErrorText := '';
  If Trim(ConnectionId) = '' Then
    Begin
      ErrorText := 'No ' + ConnectorLabel + ' connection is selected.';
      Exit;
    End;
  If WorkflowSettingsDirectory = '' Then
    Begin
      ErrorText := 'Assistant settings are not available.';
      Exit;
    End;
  Store := TAssistantConnections.Create(WorkflowSettingsDirectory);
  Try
    Try
      Store.Load;
    Except
      On E: Exception Do
        Begin
          ErrorText := 'The ' + ConnectorLabel + ' connection could not be read.';
          Exit;
        End;
    End;
    Item := Nil;
    For Index := 0 To Store.Count - 1 Do
      If Store[Index].Id = ConnectionId Then
        Begin
          Item := Store[Index];
          Break;
        End;
    If Not Assigned(Item) Or (Item.Backend <> ExpectedBackend) Then
      Begin
        ErrorText := 'The ' + ConnectorLabel + ' connection is no longer saved.';
        Exit;
      End;
    Call.Backend := Item.Backend;
    Call.ApiBase := Item.ApiBase;
    Call.Model := Item.Model;
    Call.Preset := Item.Preset;
    Call.KeySource := Item.KeySource;
    Call.KeyEnv := Item.KeyEnv;
    Call.KeyValue := Item.KeyValue;
    Call.WireApi := Item.WireApi;
    Call.InsecureHttpAcceptedFor := Item.InsecureHttpAcceptedFor;
    Call.MaxOutputTokens := Item.MaxOutputTokens;
    Result := True;
  Finally
    Store.Free;
  End;
End;

Function HeadersFor(Const Call: TCompatibleCall; Out Headers, ErrorText: String): Boolean;
Var
  Item: TAssistantConnection;
Begin
  Item := TAssistantConnection.Create;
  Try
    Item.Backend := Call.Backend;
    Item.ApiBase := Call.ApiBase;
    Item.Preset := Call.Preset;
    Item.KeySource := Call.KeySource;
    Item.KeyEnv := Call.KeyEnv;
    Item.KeyValue := Call.KeyValue;
    Item.WireApi := Call.WireApi;
    Result := CompatibleRequestHeaders(Item, Headers, ErrorText);
  Finally
    Item.Free;
  End;
End;

Procedure AppendItem(Var Items: TSamplerInputItemArray; Const Item: TSamplerInputItem);
Begin
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := Item;
End;

Function EventText(Const Text: String): String;
Begin
  If Length(Text) <= MaxToolEventChars Then
    Result := Text
  Else
    Result := Copy(Text, 1, MaxToolEventChars);
End;

Constructor TCompatibleRun.Create;
Begin
  Inherited Create;
  InitCriticalSection(Lock);
End;

Destructor TCompatibleRun.Destroy;
Begin
  DoneCriticalSection(Lock);
  Inherited Destroy;
End;

Procedure TCompatibleRun.RequestCancel;
Var
  Current: THttpsStreamControl;
Begin
  EnterCriticalSection(Lock);
  Try
    Flag := True;
    InterlockedExchange(StopFlag, 1);
    Current := Stream;
  Finally
    LeaveCriticalSection(Lock);
  End;
  If Assigned(Current) Then
    Current.Abort;
End;

Procedure TCompatibleRun.BindControl(Control: THttpsStreamControl);
Begin
  EnterCriticalSection(Lock);
  Try
    Stream := Control;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Procedure TCompatibleRun.UnbindControl;
Begin
  EnterCriticalSection(Lock);
  Try
    Stream := Nil;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Function TCompatibleRun.CancelRequested: Boolean;
Begin
  EnterCriticalSection(Lock);
  Try
    Result := Flag;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Constructor TCompatibleTurnThread.Create;
Begin
  Inherited Create(True);
  FreeOnTerminate := True;
End;

Procedure TCompatibleTurnThread.Publish(Kind: TAssistantEventKind; Const Phase, Text, ToolName, ToolId: String; Ok: Boolean;
  DurationMs: Integer);
Var
  Event: TAssistantEvent;
Begin
  Event := MakeAssistantEvent(Kind, apWaiting, Text, ToolName, ToolId, Ok, DurationMs, '');
  If Phase = AssistantPhaseThinking Then
    Event.Phase := apThinking
  Else If Phase = AssistantPhaseStreaming Then
    Event.Phase := apStreaming
  Else If Phase = AssistantPhaseRunning Then
    Event.Phase := apTools;
  If (Input.EventsFile <> '') And (Kind In [aekPhaseChanged, aekToolStarted, aekToolCompleted, aekLoopStarted]) Then
    AppendAssistantEvent(Input.EventsFile, Event);
  If Assigned(Sink) Then
    Sink.Publish(Input.RunId, Event);
End;

Procedure TCompatibleTurnThread.PublishNewDeltas;
Var
  Index: Integer;
  Event: TSamplerEvent;
Begin
  If Not Assigned(Parser) Then
    Exit;
  While PublishedEvents < Parser.EventCount Do
    Begin
      Index := PublishedEvents;
      Inc(PublishedEvents);
      Event := Parser.GetEvent(Index);
      If Event.Kind = sekContentDelta Then
        Publish(aekContentDelta, AssistantPhaseStreaming, Event.Text, '', '', True, 0)
      Else If Event.Kind = sekThoughtDelta Then
        Publish(aekThoughtDelta, AssistantPhaseThinking, Event.Text, '', '', True, 0);
    End;
End;

Procedure TCompatibleTurnThread.AcceptChunk(Const Chunk: String);
Begin
  Body := Body + Chunk;
  If Assigned(Parser) Then
    Begin
      Parser.Feed(Chunk);
      PublishNewDeltas;
    End;
End;

Function TCompatibleTurnThread.StopRequested: Boolean;
Begin
  Result := Terminated Or (Assigned(Gate) And Gate.CancelRequested);
End;

Function TCompatibleTurnThread.StreamRound(Const RequestJson: String; Out ErrorText: String): Boolean;
Var
  Headers, Url, Detail: String;
  StatusCode: Integer;
  AllowHttp: Boolean;
Begin
  Result := False;
  ErrorText := '';
  Body := '';
  Parser.Reset;
  PublishedEvents := 0;
  If Not HeadersFor(Call, Headers, ErrorText) Then
    Exit;
  Url := Trim(Call.ApiBase);
  While (Url <> '') And (Url[Length(Url)] = '/') Do
    Delete(Url, Length(Url), 1);
  Url := Url + '/chat/completions';
  Control := THttpsStreamControl.Create;
  Try
    Gate.BindControl(Control);
    Try
      If StopRequested Then
        Begin
          ErrorText := 'Cancelled.';
          Exit;
        End;
      AllowHttp := GenericEndpointHttpAllowed(Call.Backend, Call.ApiBase, Call.InsecureHttpAcceptedFor);
      Result := HttpsPostJsonStream(Url, RequestJson, Headers, @AcceptChunk, @StopRequested, Control, StatusCode,
        ErrorText, AllowHttp);
    Finally
      Gate.UnbindControl;
    End;
  Finally
    FreeAndNil(Control);
  End;
  If StopRequested Then
    Begin
      Result := False;
      ErrorText := 'Cancelled.';
      Exit;
    End;
  If Not Result Then
    Begin
      If ErrorText = '' Then
        ErrorText := 'The request failed.';
      Exit;
    End;
  If StatusCode <> 200 Then
    Begin
      Result := False;
      Detail := HttpsResponseErrorMessage(Body);
      If Detail = '' Then
        Detail := Trim(ErrorText);
      If Detail = '' Then
        ErrorText := 'The endpoint returned HTTP ' + IntToStr(StatusCode) + '.'
      Else
        ErrorText := Detail;
      Exit;
    End;
  Parser.Feed(#10);
  PublishNewDeltas;
  If (Not Parser.Completed) And (Not Parser.Failed) And (Pos('data:', LowerCase(Body)) < 1) And (Copy(Trim(Body), 1, 1) = '{') Then
    Begin
      Parser.Feed('data: ' + Trim(Body) + #10'data: [DONE]'#10);
      PublishNewDeltas;
    End;
  If Parser.Failed Then
    Begin
      Result := False;
      ErrorText := Parser.ErrorText;
      If ErrorText = '' Then
        ErrorText := 'The endpoint stream failed.';
      Exit;
    End;
  If Not Parser.Completed Then
    Begin
      Result := False;
      ErrorText := 'The endpoint stream ended before a reply.';
      Exit;
    End;
  Result := True;
End;

Procedure TCompatibleTurnThread.ExecuteTools(Const Tools: TSamplerToolCallArray; Const RoundText: String;
  Var Items: TSamplerInputItemArray; Var ToolCount: Integer);
Var
  Index: Integer;
  CallItem: TSamplerToolCall;
  Item: TSamplerInputItem;
  Output: String;
  Media: TTurnMedia;
  Ok: Boolean;
  Started: QWord;
Begin
  For Index := 0 To High(Tools) Do
    Begin
      CallItem := Tools[Index];
      If CallItem.Arguments = '' Then
        CallItem.Arguments := '{}';
      Item := SamplerInputFunctionCall(CallItem.Id, CallItem.Name, CallItem.Arguments);
      If Index = 0 Then
        Item.Content := RoundText;
      AppendItem(Items, Item);
    End;
  For Index := 0 To High(Tools) Do
    Begin
      If StopRequested Then
        Exit;
      CallItem := Tools[Index];
      If CallItem.Arguments = '' Then
        CallItem.Arguments := '{}';
      Publish(aekToolStarted, AssistantPhaseRunning, EventText(CallItem.Arguments), CallItem.Name, CallItem.Id, True, 0);
      Started := GetTickCount64;
      Output := '';
      Media := Default(TTurnMedia);
      Try
        Ok := ExecuteTurnTool(Gateway, Input.RunId, CallItem.Id, CallItem.Name, CallItem.Arguments, Output, Media);
      Except
        On E: Exception Do
          Begin
            { A tool fault must be handed back. Escaping here ends the turn with only the exception message. }
            ReportPluginException('TCompatibleTurnThread.ExecuteTools', E);
            Ok := False;
            Output := 'Tool failed: ' + E.ClassName + ': ' + E.Message;
            Media := Default(TTurnMedia);
          End;
      End;
      Publish(aekToolCompleted, AssistantPhaseRunning, EventText(Output), CallItem.Name, CallItem.Id, Ok,
        Integer(GetTickCount64 - Started));
      Inc(ToolCount);
      AppendItem(Items, SamplerInputFunctionOutput(CallItem.Id, Output));
      If Length(Media.Refs) > 0 Then
        Begin
          Item := SamplerInputMessage('user', 'Image result for ' + CallItem.Name + '.');
          Item.ImageRefs := Copy(Media.Refs);
          AppendItem(Items, Item);
        End;
    End;
End;

Procedure TCompatibleTurnThread.FinishTurn(Const Content, Thinking, ErrorText, ReportedModel: String; Fault: TAssistantFaultKind;
  ReplaySafe, Truncated, ToolRoundCap: Boolean; ToolCount, Requests: Integer; Const Usage: TAssistantTurnUsage);
Var
  Final: TAssistantTurnSnapshot;
Begin
  Final := EmptyAssistantTurnSnapshot;
  Final.Content := Content;
  Final.Thinking := Thinking;
  Final.ErrorText := ErrorText;
  Final.Fault := Fault;
  Final.ReplaySafe := ReplaySafe;
  Final.Truncated := Truncated;
  Final.ToolRoundCap := ToolRoundCap;
  Final.ToolCount := ToolCount;
  Final.EventsFile := Input.EventsFile;
  Final.Usage := Usage;
  Final.Usage.Requests := Requests;
  If Usage.HasInput Then
    Final.Usage.ContextTokens := Usage.InputTokens;
  Final.Attribution := Input.Attribution;
  Final.Attribution.ReportedModel := ReportedModel;
  If Assigned(Sink) Then
    Sink.Finish(Input.RunId, Final);
End;

Procedure TCompatibleTurnThread.Execute;
Var
  Items: TSamplerInputItemArray;
  Item: TSamplerInputItem;
  Names: TStringList;
  Spec: TAssistantToolSpec;
  Options: TSamplerRequestOptions;
  Turn: TConversationTurn;
  Refs: TAssistantImageRefArray;
  ErrorText, Reported: String;
  Round, Limit, ToolCount: Integer;
  Usage: TAssistantTurnUsage;
  ToolsUsed, Truncated: Boolean;
Begin
  If Assigned(CancelRun) Then
    BindToolStopFlag(@CancelRun.StopFlag);
  Parser := TAssistantSseParser.Create;
  Try
    Try
      SetLength(Items, 0);
      If Trim(Input.Instructions) <> '' Then
        AppendItem(Items, SamplerInputMessage('system', Input.Instructions));
      For Turn In Input.History Do
        If Turn.Id <> Input.RunId Then
          Begin
            If Trim(Turn.Prompt) <> '' Then
              Begin
                Refs := Nil;
                If Turn.AttachmentsJson <> '' Then
                  ParseAssistantImageRefs(Turn.AttachmentsJson, Refs);
                Item := SamplerInputMessage('user', Turn.Prompt);
                Item.ImageRefs := Refs;
                AppendItem(Items, Item);
              End;
            If Trim(Turn.Response) <> '' Then
              AppendItem(Items, SamplerInputMessage('assistant', Turn.Response));
          End;
      Item := SamplerInputMessage('user', Input.ModelInput);
      Item.ImageRefs := Copy(Input.Attachments);
      AppendItem(Items, Item);
      Names := TStringList.Create;
      Try
        For Spec In Input.Tools Do
          Names.Add(Spec.Name);
        Options := DefaultSamplerRequestOptions;
        Options.Model := Trim(Input.Model);
        If Options.Model = '' Then
          Options.Model := Trim(Call.Model);
        Options.ProjectRoot := ProjectAssistantRoot;
        Options.MaxOutputTokens := Call.MaxOutputTokens;
        If Names.Count > 0 Then
          Options.ToolsJson := RenderAssistantToolNames(Names, twkOpenAI, False, EmptyToolRenderNotes)
        Else
          Options.ToolsJson := '';
      Finally
        Names.Free;
      End;
      Limit := RoundLimit(Input.Mode);
      Round := 0;
      ToolCount := 0;
      ToolsUsed := False;
      Truncated := False;
      Reported := '';
      Usage := Default(TAssistantTurnUsage);
      Publish(aekPhaseChanged, AssistantPhaseConnecting, AssistantPhaseConnecting, '', '', True, 0);
      While Round < Limit Do
        Begin
          If StopRequested Then
            Begin
              FinishTurn(Parser.Content, Parser.Thinking, 'Cancelled.', Reported, afkCancelled, False, False, False, ToolCount, Round, Usage);
              Exit;
            End;
          Inc(Round);
          Publish(aekLoopStarted, AssistantPhaseWaiting, IntToStr(Round), '', '', True, Round);
          Publish(aekPhaseChanged, AssistantPhaseStreaming, AssistantPhaseStreaming, '', '', True, 0);
          If Not StreamRound(BuildChatCompletionsRequestJson(Items, Options), ErrorText) Then
            Begin
              If StopRequested Or (ErrorText = 'Cancelled.') Then
                FinishTurn(Parser.Content, Parser.Thinking, 'Cancelled.', Reported, afkCancelled, Not ToolsUsed, False, False, ToolCount, Round, Usage)
              Else
                FinishTurn('', '', ErrorText, Reported, afkTurnFailed, Not ToolsUsed, False, False, ToolCount, Round, Usage);
              Exit;
            End;
          If Parser.ReportedModel <> '' Then
            Reported := Parser.ReportedModel;
          If Parser.UsageReported Then
            Usage := Parser.Usage;
          Truncated := Parser.Incomplete;
          If Length(Parser.ToolCalls) = 0 Then
            Begin
              FinishTurn(Parser.Content, Parser.Thinking, '', Reported, afkNone, Not ToolsUsed, Truncated, False, ToolCount, Round, Usage);
              Exit;
            End;
          If Round >= Limit Then
            Begin
              FinishTurn(Parser.Content, Parser.Thinking, '', Reported, afkNone, False, Truncated, True, ToolCount, Round, Usage);
              Exit;
            End;
          ToolsUsed := True;
          ExecuteTools(Parser.ToolCalls, Parser.Content, Items, ToolCount);
          If StopRequested Then
            Begin
              FinishTurn(Parser.Content, Parser.Thinking, 'Cancelled.', Reported, afkCancelled, False, False, False, ToolCount, Round, Usage);
              Exit;
            End;
          Parser.Reset;
        End;
      FinishTurn(Parser.Content, Parser.Thinking, '', Reported, afkNone, False, Truncated, True, ToolCount, Round, Usage);
    Except
      On E: Exception Do
        FinishTurn('', '', E.ClassName + ': ' + E.Message, '', afkTurnFailed, False, False, False, 0, 0, Default(TAssistantTurnUsage));
    End;
  Finally
    UnbindToolAbortThread;
    Parser.Free;
    Sink := Nil;
    Gateway := Nil;
    Gate := Nil;
  End;
End;

Procedure TCompatibleTurnBackend.Start(Const Request: TAssistantTurnRequest);
Var
  Value: TAssistantTurnInput;
  Call: TCompatibleCall;
  ErrorText, Headers: String;
  Worker: TCompatibleTurnThread;
  RunObject: TCompatibleRun;
  CancelGate: ICompatibleRun;
Begin
  If Assigned(Run) Then
    Raise EAssistantTurnUnavailable.Create(ConnectorLabel + ' turn already started.');
  Value := Request.Snapshot;
  If Value.RunId = '' Then
    Raise EAssistantTurnUnavailable.Create(ConnectorLabel + ' turn has no run.');
  If Not CopyCompatibleCall(Value.Attribution.ConnectionId, ExpectedBackend, ConnectorLabel, Call, ErrorText) Then
    Raise EAssistantTurnUnavailable.Create(ErrorText);
  If Trim(Value.Model) <> '' Then
    Call.Model := Value.Model;
  If Trim(Call.Model) = '' Then
    Raise EAssistantTurnUnavailable.Create('This connection has no model.');
  If Trim(Call.ApiBase) = '' Then
    Raise EAssistantTurnUnavailable.Create('This connection has no base URL.');
  If Not HeadersFor(Call, Headers, ErrorText) Then
    Raise EAssistantTurnUnavailable.Create(ErrorText);
  Headers := '';
  RunObject := TCompatibleRun.Create;
  CancelGate := RunObject;
  Worker := TCompatibleTurnThread.Create;
  Worker.CancelRun := RunObject;
  Worker.Gate := CancelGate;
  Worker.Sink := Events;
  Worker.Gateway := Tools;
  Worker.Input := Value;
  Worker.Call := Call;
  Run := CancelGate;
  Worker.Start;
End;

Procedure TCompatibleTurnBackend.Cancel(Const RunId: String);
Var
  Gate: ICompatibleRun;
Begin
  If RunId = '' Then
    Exit;
  If Not Supports(Run, ICompatibleRun, Gate) Then
    Exit;
  Gate.RequestCancel;
End;

Function TCompatibleTurnBackend.ExpectedBackend: String;
Begin
  Result := 'openai-compatible';
End;

Function TCompatibleTurnBackend.ConnectorLabel: String;
Begin
  Result := 'Generic Endpoint';
End;

Function TOpenRouterTurnBackend.ExpectedBackend: String;
Begin
  Result := 'openrouter';
End;

Function TOpenRouterTurnBackend.ConnectorLabel: String;
Begin
  Result := 'OpenRouter';
End;

Initialization

RegisterAssistantTurnFactory('openai-compatible', TCompatibleTurnBackend);
RegisterAssistantTurnFactory('openrouter', TOpenRouterTurnBackend);

End.
