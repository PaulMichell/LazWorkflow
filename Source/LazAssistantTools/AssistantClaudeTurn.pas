Unit AssistantClaudeTurn;

{ Claude Code launch, run-scoped MCP service and session continuity (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$MODESWITCH ADVANCEDRECORDS}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  AssistantClaudeClient, AssistantConversation, AssistantEvents, AssistantMCPBridge, AssistantMCPListener,
  AssistantToolBroker, AssistantTurnContracts;

Type
  TClaudeConnection = Record
    Executable, Model, Effort, Directory, ProjectRoot, ConnectionId, Target, SessionFile: String;
  End;

  { Owned by one main-thread controller. A tool-enabled process has a single
    bearer token for its lifetime and cannot be handed to another run. }
  TClaudeRuntime = Record
  Private
    Bridge: TMCPBrokerBridge;
    Listener: TMCPListener;
  Public
    Worker: TAssistantClaudeRun;
    Catalogue, ConfigFile: String;
    Procedure Launch(Settings: TClaudeTurnSettings; Mode: TAssistantMode; Const Root, Prompt, Refs: String;
      Broker: TAssistantToolBroker; Const RunId: String; Const Channel: IAssistantTurnTools; Const ToolList: String;
      Const ConfigDirectory: String = '');
    Function Snapshot: TAssistantTurnSnapshot;
    Function CanPark: Boolean;
    Procedure Cancel;
    Procedure Close;
  End;

  TClaudeSubmission = Record
    SessionId, SessionKey, SubmitText, Prompt, Images: String;
    Resume, FreshRetried: Boolean;
    Procedure Prepare(Var Item: TClaudePlanItemSession; PlanRunning: Boolean; Const StoreFile, Key, MessageText, RecapText, Refs: String);
    Function Recover(Var Item: TClaudePlanItemSession; Const State: TAssistantTurnSnapshot; Const RecapText: String): Boolean;
  End;

/// Capture the active trusted connection before creating a registered backend.
Procedure ConfigureClaude(Const Value: TClaudeConnection);

Implementation

Uses
  SysUtils, ExtCtrls, AssistantClaudeBackend, AssistantClaudeInput, AssistantCapabilities, AssistantImages, AssistantRecovery,
  AssistantToolWire, AssistantToolSpecs, AssistantWorkerReaper;

Type
  TClaudeTurn = Class(TAssistantTurnBackend)
  Private
    Runtime: TClaudeRuntime;
    Connection: TClaudeConnection;
    PollTimer: TTimer;
    ActiveId, SessionKey, SessionId: String;
    Resuming: Boolean;
    ContentLength, ThoughtLength: Integer;
    Procedure Launch(Const Request: TAssistantTurnRequest; ContinueSession: Boolean);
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
  ActiveConnection: TClaudeConnection;

Procedure ConfigureClaude(Const Value: TClaudeConnection);
Begin
  ActiveConnection := Value;
End;

Procedure TClaudeSubmission.Prepare(Var Item: TClaudePlanItemSession; PlanRunning: Boolean;
  Const StoreFile, Key, MessageText, RecapText, Refs: String);
Begin
  Images := Refs;
  SubmitText := MessageText;
  FreshRetried := False;
  If (SessionId = '') Or (SessionKey <> Key) Then
    Begin
      SessionId := LoadClaudeSession(StoreFile, Key);
      SessionKey := Key;
      If SessionId <> '' Then NoteClaudeHarnessDelivered(SessionId);
    End;
  If ApplyClaudePlanItemSession(Item, SessionId, SessionKey, Resume, PlanRunning, SubmitText, Prompt) Then Exit;
  Resume := AssistantContinuityReusesRuntime('claude', (SessionId <> '') And (SessionKey = Key));
  If Resume Then
    Prompt := SubmitText
  Else
    Begin
      SessionId := NewClaudeSessionId;
      Prompt := RecapText;
    End;
End;

Function TClaudeSubmission.Recover(Var Item: TClaudePlanItemSession; Const State: TAssistantTurnSnapshot; Const RecapText: String): Boolean;
Begin
  Result := Resume And AssistantRecoverLostRuntime('claude', AssistantMayReplayTurn(State.ReplaySafe),
    ClaudeSessionMissing(State.ErrorText), FreshRetried);
  If Not Result Then Exit;
  FreshRetried := True;
  SessionId := NewClaudeSessionId;
  Resume := False;
  If Item.Active Then
    Begin
      Item.Resume := False;
      Item.SessionId := SessionId;
      Prompt := SubmitText;
    End
  Else
    Prompt := RecapText;
End;

Procedure TClaudeRuntime.Cancel;
Begin
  If Assigned(Bridge) Then Bridge.Cancel;
  If Assigned(Worker) Then Worker.Cancel;
End;

Procedure TClaudeRuntime.Close;
Var
  OldWorker: TAssistantClaudeRun;
  OldBridge: TMCPBrokerBridge;
  OldListener: TMCPListener;
Begin
  Cancel;
  OldWorker := Worker;
  OldBridge := Bridge;
  OldListener := Listener;
  Worker := Nil;
  Bridge := Nil;
  Listener := Nil;
  ConfigFile := '';
  Catalogue := '';
  If Assigned(OldWorker) Then ReapAssistantWorker(OldWorker);
  { Abandon queued calls before joining connections. The executor outlives those connections. }
  OldListener.Free;
  OldBridge.Free;
End;

Function TClaudeRuntime.CanPark: Boolean;
Begin
  Result := Assigned(Worker) And Not Assigned(Listener) And Worker.KeepsSession;
End;

Function TClaudeRuntime.Snapshot: TAssistantTurnSnapshot;
Begin
  Result := Worker.TurnSnapshot;
  If Result.Done And Assigned(Bridge) Then
    Begin
      Bridge.Cancel;
      If Bridge.ToolRequested Then Result.ReplaySafe := False;
    End;
End;

Procedure TClaudeRuntime.Launch(Settings: TClaudeTurnSettings; Mode: TAssistantMode; Const Root, Prompt, Refs: String;
  Broker: TAssistantToolBroker; Const RunId: String; Const Channel: IAssistantTurnTools; Const ToolList, ConfigDirectory: String);
Var
  Pictures: TClaudeImageArray;
  Failure, MessageLine: String;
Begin
  Settings.ToolScope := ClaudeToolScopeForMode(Mode);
  Settings.StreamInput := True;
  Settings.Session := True;
  Settings.TimeoutMs := 3600000;
  Settings.MCPConfigFile := '';
  If Not ClaudeImagesFromRefs(Root, Refs, Pictures, Failure) Then Raise EAssistantTurnUnavailable.Create(Failure);
  MessageLine := ClaudeUserMessageLine(Prompt, Pictures);
  If Settings.Resume And CanPark And Worker.CanContinue(Settings) And Worker.BeginNextTurn(MessageLine, Settings.EventsFile) Then Exit;
  Close;
  Try
    If ClaudeTurnUsesMCP(Mode) Then
      Begin
        If Assigned(Channel) Then
          Bridge := TMCPBrokerBridge.CreateForTurn(RunId, ToolList, Channel)
        Else
          Begin
            If Not Assigned(Broker) Then Raise EAssistantTurnUnavailable.Create('Claude requires a tool broker.');
            Bridge := TMCPBrokerBridge.Create(Broker);
            Bridge.BeginRun(Settings.ToolScope, Mode);
          End;
        Catalogue := Bridge.ToolsJSON;
        Listener := TMCPListener.Create(Catalogue, @Bridge.Execute);
        If Not Listener.Start(Failure, ConfigDirectory) Then
          Raise EAssistantTurnUnavailable.Create('The Lazarus tools could not start: ' + Failure);
        ConfigFile := Listener.ConfigFileName;
        Settings.MCPConfigFile := ConfigFile;
      End;
    If Settings.Resume Then Settings.SystemPrompt := ''
    Else If Assigned(Listener) Then Settings.SystemPrompt += LineEnding + LineEnding + ClaudeReadImageNote;
    Worker := TAssistantClaudeRun.Create(Settings, MessageLine);
    NoteClaudeHarnessDelivered(Settings.SessionId);
  Except
    Close;
    Raise;
  End;
End;

Destructor TClaudeTurn.Destroy;
Begin
  FreeAndNil(PollTimer);
  Runtime.Close;
  Inherited Destroy;
End;

Procedure TClaudeTurn.Start(Const Request: TAssistantTurnRequest);
Begin
  Launch(Request, False);
End;

Procedure TClaudeTurn.DoResume(Const Request: TAssistantTurnRequest);
Begin
  Launch(Request, True);
End;

Procedure TClaudeTurn.Launch(Const Request: TAssistantTurnRequest; ContinueSession: Boolean);
Var
  Value: TAssistantTurnInput;
  Settings: TClaudeTurnSettings;
  Offered: String;
  Spec: TAssistantToolSpec;
Begin
  If Assigned(Runtime.Worker) Then Raise EAssistantTurnUnavailable.Create('Claude is busy.');
  Connection := ActiveConnection;
  Value := Request.Snapshot;
  If (Connection.Executable = '') Or (Connection.Model <> Value.Model) Or (Connection.Target <> Value.Target) Or
    (Value.RunId = '') Or (Value.ConversationId = '') Then Raise EAssistantTurnUnavailable.Create('Claude connection or target unavailable.');
  SessionKey := Connection.ConnectionId + '|' + Connection.Directory + '|' + Value.ConversationId;
  If ContinueSession Then SessionId := LoadClaudeSession(Connection.SessionFile, SessionKey)
  Else SessionId := NewClaudeSessionId;
  If SessionId = '' Then Raise EAssistantTurnUnavailable.Create('Claude session unavailable.');
  Settings := Default(TClaudeTurnSettings);
  Settings.Executable := Connection.Executable;
  Settings.Model := Value.Model;
  Settings.WorkingDirectory := Connection.Directory;
  Settings.Effort := Connection.Effort;
  Settings.SessionId := SessionId;
  Settings.Resume := ContinueSession;
  Settings.SystemPrompt := Value.Instructions;
  Offered := '[';
  For Spec In Value.Tools Do
    Begin
      If Length(Offered) > 1 Then Offered += ',';
      Offered += RenderAssistantTool(Spec, twkMCP, True, EmptyToolRenderNotes);
    End;
  Offered += ']';
  If Not Assigned(PollTimer) Then
    Begin
      PollTimer := TTimer.Create(Nil);
      PollTimer.Enabled := False;
      PollTimer.Interval := 20;
      PollTimer.OnTimer := @DoPoll;
    End;
  ActiveId := Value.RunId;
  Resuming := ContinueSession;
  ContentLength := 0;
  ThoughtLength := 0;
  Runtime.Launch(Settings, Value.Mode, Connection.ProjectRoot, Value.ModelInput, AssistantImageRefsToJson(Value.Attachments),
    Nil, ActiveId, Tools, Offered);
  PollTimer.Enabled := True;
End;

Procedure TClaudeTurn.DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray);
Var
  Pictures: TClaudeImageArray;
  Failure: String;
Begin
  If (RunId <> ActiveId) Or Not Assigned(Runtime.Worker) Then Raise EAssistantTurnUnavailable.Create('Inactive Claude turn.');
  If Not ClaudeImagesFromRefs(Connection.ProjectRoot, AssistantImageRefsToJson(Attachments), Pictures, Failure) Then
    Raise EAssistantTurnUnavailable.Create(Failure);
  If Not Runtime.Worker.Steer(ClaudeUserMessageLine(AssistantImageModelText(MessageText, Length(Attachments)), Pictures)) Then
    Raise EAssistantTurnUnavailable.Create('Claude could not queue the message.');
End;

Procedure TClaudeTurn.Cancel(Const RunId: String);
Begin
  If ActiveId = RunId Then Runtime.Cancel;
End;

Procedure TClaudeTurn.DoPoll(Sender: TObject);
Var
  State: TAssistantTurnSnapshot;
  Event: TAssistantEvent;
Begin
  If (Sender <> PollTimer) Or Not Assigned(Runtime.Worker) Then Exit;
  _AddRef;
  PollTimer.Enabled := False;
  Try
    State := Runtime.Snapshot;
    For Event In Runtime.Worker.TakeEvents Do
      If Not (Event.Kind In [aekTurnEnded, aekError]) Then Events.Publish(ActiveId, Event);
    If Length(State.Thinking) > ThoughtLength Then
      Events.Publish(ActiveId, MakeAssistantEvent(aekThoughtDelta, apThinking, Copy(State.Thinking, ThoughtLength + 1), '', ''));
    If Length(State.Content) > ContentLength Then
      Events.Publish(ActiveId, MakeAssistantEvent(aekContentDelta, apStreaming, Copy(State.Content, ContentLength + 1), '', ''));
    ContentLength := Length(State.Content);
    ThoughtLength := Length(State.Thinking);
    If Not State.Done Then Exit;
    Runtime.Close;
    State.SessionMissing := Resuming And ClaudeSessionMissing(State.ErrorText);
    If (State.ErrorText = '') And (Connection.SessionFile <> '') Then
      Try
        SaveClaudeSession(Connection.SessionFile, SessionKey, SessionId);
      Except
        On Error: Exception Do Events.Publish(ActiveId, MakeAssistantEvent(aekError, apWaiting, Error.Message, '', '', False));
      End;
    Events.Finish(ActiveId, State);
  Finally
    PollTimer.Enabled := Assigned(Runtime.Worker);
    _Release;
  End;
End;

Initialization

RegisterAssistantTurnFactory('claude', TClaudeTurn);

End.
