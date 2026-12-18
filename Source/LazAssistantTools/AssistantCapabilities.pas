Unit AssistantCapabilities;

{ Capability support and the turn-backend registry (c) 2026 Michell Computing.

  Foundation only: no IDE units and no process. A backend registers itself.
  A missing id is unknown, not an error, and is not treated as Absent.
  IAssistantModelProvider remains the HTTP sign-in helper; it is not this registry. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Type
  { What the IDE path delivers. Native is that backend's own wire. Emulated is shared code standing in for a
    missing wire. Absent is not offered: the prompt section and the control stay out. }
  TAssistantSupport = (asNative, asEmulated, asAbsent);

  { Rows of the harness matrix. Mode gates stay with the catalogue; a Native row can still be limited to Plan
    and Build. }
  TAssistantCapability = (
    acHarnessPrompt,
    acSkillsAndAgents,
    acSubagents,
    acTodoWrite,
    acImageInput,
    acImageOutput,
    acWebSearch,
    acSteer,
    acPhoneApproval,
    acContextCompaction,
    acEventsJSONL,
    acRevisionEdits,
    acAsyncWork,
    acAccountUsage,
    acEffortControl);

  TAssistantCapabilitySet = Array[TAssistantCapability] Of TAssistantSupport;

  { How a registered engine becomes connected. erNone is not a turn engine.
    erModel is a saved endpoint whose chat model is set. The key is checked when the turn starts. }
  TAssistantEngineReady = (erNone, erSignedIn, erRuntimeAndModel, erModel);

  { How a turn keeps earlier messages. A backend sets this when it registers.
    Message history is the service array. It is not a session id. }
  TAssistantContinuity = (
    acoMessageHistory,
    acoRuntimeSession,
    acoRecapOnly
  );

  { How a backend receives the harness prompt. A program started for each conversation never takes it on its command
    line: Windows allows 32,767 characters, and a prompt with a skill body is longer. }
  TAssistantPromptDelivery = (
    apdSystemMessage,
    apdDeveloperInstructions,
    apdPromptFile
  );

  { What the form may decide. Framing and the handle itself stay in the adapter. }
  TAssistantTurnContinuity = Record
    { Grok sends the service message array. Codex and Claude do not. }
    ExportHistory: Boolean;
    { A live thread or Claude session. The adapter owns the handle. }
    KeepRuntime: Boolean;
    { A lost handle falls back to the bounded recap. Message history does not. }
    RecoverWithRecap: Boolean;
    { Only recap-only recovery re-sends stored pictures. A session already holds them. }
    ReattachImages: Boolean;
  End;

  TAssistantBackendInfo = Record
    Id: String;
    DisplayName: String;
    Support: TAssistantCapabilitySet;
    { Footer half of the effort row. Claude sends effort and does not show it. }
    ShowsEffort: Boolean;
    ReadyKind: TAssistantEngineReady;
    { Chosen by the backend. The form does not invent a fourth history path. }
    Continuity: TAssistantContinuity;
    PromptDelivery: TAssistantPromptDelivery;
    { The most tagged skill body text, in bytes, to attach to the harness prompt; 0 attaches all. A body over the
      budget is named with a read_skill call instead. }
    SkillBodyBudgetBytes: Integer;
  End;

/// Every capability Absent. A backend then sets the rows its path delivers.
Function AbsentCapabilitySet: TAssistantCapabilitySet;
/// A readable name for logs and tests. Not the user sentence.
Function AssistantCapabilityName(Capability: TAssistantCapability): String;
/// The one sentence for a missing capability. DisplayName is the connection name, such as Claude.
Function AssistantUnsupportedSentence(Capability: TAssistantCapability; Const DisplayName: String): String;
/// Replaces an existing id. An empty id is ignored.
Procedure RegisterAssistantBackend(Const Info: TAssistantBackendInfo);
/// False when the id is not registered. Info is cleared. Ids are the lowercase connection ids.
Function FindAssistantBackend(Const BackendId: String; Out Info: TAssistantBackendInfo): Boolean;
/// False when the backend is not registered. Support is not set in that case.
Function AssistantCapabilitySupport(Const BackendId: String; Capability: TAssistantCapability;
  Out Support: TAssistantSupport): Boolean;
/// True when the backend is registered and the row is not Absent. An unknown id is false, not Absent.
Function AssistantCapabilityDelivered(Const BackendId: String; Capability: TAssistantCapability): Boolean;
/// The effort footer. False for Claude, which sends effort and does not show it.
Function AssistantShowsEffort(Const BackendId: String): Boolean;
/// The registered continuity strategy. An unknown id is message history, not a session id.
Function AssistantBackendContinuity(Const BackendId: String): TAssistantContinuity;
/// True only for a recap-only thread. That path re-sends stored pictures. A session does not.
Function AssistantContinuityReattachesImages(Strategy: TAssistantContinuity): Boolean;
/// The registered strategy as a turn decision. An unknown id exports history.
Function AssistantTurnContinuity(Const BackendId: String): TAssistantTurnContinuity;
/// True when a runtime handle is still the same conversation. Message history ignores the flag.
Function AssistantContinuityReusesRuntime(Const BackendId: String; RuntimeCompatible: Boolean): Boolean;
/// True when a lost runtime should start again from the recap. A replay that already ran tools must not.
Function AssistantRecoverLostRuntime(Const BackendId: String; ReplaySafe, HandleMissing, AlreadyRetried: Boolean): Boolean;
/// Connection, work directory and identity. An empty expected value is not a check.
Function AssistantLiveTurnOwned(Const ExpectedConnection, ActiveConnection, ExpectedWork, ActiveWork: String;
  IdentityMatches: Boolean): Boolean;
/// How the backend receives the harness prompt. An unknown id is a system message.
Function AssistantPromptDelivery(Const BackendId: String): TAssistantPromptDelivery;
/// The backend's skill body budget in bytes; 0 (also for an unknown id) attaches every tagged body.
Function AssistantSkillBodyBudget(Const BackendId: String): Integer;
/// Steer during a turn. False when the row is Absent or the id is not registered.
Function AssistantCanSteer(Const BackendId: String): Boolean;
/// True when this id has a turn engine and that engine is signed in, or has a runtime and a model.
Function AssistantTurnEngineReady(Const BackendId, RuntimePath, Model: String; SignedIn: Boolean): Boolean;
/// The shared refusal for one capability. A known row is named. An empty id has no parentheses.
Function AssistantCapabilitySentence(Const BackendId: String; Capability: TAssistantCapability): String;
/// The shared refusal when no turn can start. A known row is named. An empty id has no parentheses.
Function AssistantTurnUnavailableSentence(Const BackendId: String): String;

Implementation

Uses
  SysUtils;

Var
  RegistryLock: TRTLCriticalSection;
  RegistryReady: Boolean;
  Registry: Array Of TAssistantBackendInfo;

Function AbsentCapabilitySet: TAssistantCapabilitySet;
Var
  Capability: TAssistantCapability;
Begin
  For Capability := Low(TAssistantCapability) To High(TAssistantCapability) Do
    Result[Capability] := asAbsent;
End;

Const
  CapabilityNames: Array[TAssistantCapability] Of String = (
    'harness system prompt',
    'skills and AGENTS.md',
    'subagents',
    'todo_write',
    'image input',
    'image output',
    'web search',
    'steer',
    'phone approval',
    'context compaction',
    'events JSONL',
    'revision-token edits',
    'async build, test, and command',
    'account usage query',
    'effort control');

Function AssistantCapabilityName(Capability: TAssistantCapability): String;
Begin
  Result := CapabilityNames[Capability];
End;

Function AssistantUnsupportedSentence(Capability: TAssistantCapability; Const DisplayName: String): String;
Var
  Name: String;
Begin
  { The row is the same sentence for every capability. The caller already knows which control was refused. }
  Name := Trim(DisplayName);
  If (Name = '') Or (AssistantCapabilityName(Capability) = '') Then
    Result := 'Not available with this connection.'
  Else
    Result := 'Not available with this connection (' + Name + ').';
End;

Procedure ClearBackendInfo(Out Info: TAssistantBackendInfo);
Begin
  Info.Id := '';
  Info.DisplayName := '';
  Info.Support := AbsentCapabilitySet;
  Info.ShowsEffort := False;
  Info.ReadyKind := erNone;
  Info.Continuity := acoMessageHistory;
  Info.PromptDelivery := apdSystemMessage;
  Info.SkillBodyBudgetBytes := 0;
End;

Procedure RegisterAssistantBackend(Const Info: TAssistantBackendInfo);
Var
  I, Count: Integer;
Begin
  If (Trim(Info.Id) = '') Or (Not RegistryReady) Then
    Exit;
  EnterCriticalSection(RegistryLock);
  Try
    For I := 0 To High(Registry) Do
      If Registry[I].Id = Info.Id Then
        Begin
          Registry[I] := Info;
          Exit;
        End;
    Count := Length(Registry);
    SetLength(Registry, Count + 1);
    Registry[Count] := Info;
  Finally
    LeaveCriticalSection(RegistryLock);
  End;
End;

Function FindAssistantBackend(Const BackendId: String; Out Info: TAssistantBackendInfo): Boolean;
Var
  I: Integer;
Begin
  ClearBackendInfo(Info);
  Result := False;
  If (BackendId = '') Or (Not RegistryReady) Then
    Exit;
  EnterCriticalSection(RegistryLock);
  Try
    For I := 0 To High(Registry) Do
      If Registry[I].Id = BackendId Then
        Begin
          Info := Registry[I];
          Result := True;
          Exit;
        End;
  Finally
    LeaveCriticalSection(RegistryLock);
  End;
End;

Function AssistantCapabilitySupport(Const BackendId: String; Capability: TAssistantCapability;
  Out Support: TAssistantSupport): Boolean;
Var
  Info: TAssistantBackendInfo;
Begin
  Result := FindAssistantBackend(BackendId, Info);
  If Result Then
    Support := Info.Support[Capability];
End;

Function AssistantCapabilityDelivered(Const BackendId: String; Capability: TAssistantCapability): Boolean;
Var
  Support: TAssistantSupport;
Begin
  Result := AssistantCapabilitySupport(BackendId, Capability, Support) And (Support <> asAbsent);
End;

Function AssistantShowsEffort(Const BackendId: String): Boolean;
Var
  Info: TAssistantBackendInfo;
Begin
  Result := FindAssistantBackend(BackendId, Info) And Info.ShowsEffort;
End;

Function AssistantBackendContinuity(Const BackendId: String): TAssistantContinuity;
Var
  Info: TAssistantBackendInfo;
Begin
  If FindAssistantBackend(BackendId, Info) Then
    Result := Info.Continuity
  Else
    Result := acoMessageHistory;
End;

Function AssistantContinuityReattachesImages(Strategy: TAssistantContinuity): Boolean;
Begin
  Result := Strategy = acoRecapOnly;
End;

Function AssistantTurnContinuity(Const BackendId: String): TAssistantTurnContinuity;
Var
  Strategy: TAssistantContinuity;
Begin
  Strategy := AssistantBackendContinuity(BackendId);
  Result.ExportHistory := Strategy = acoMessageHistory;
  { Codex is registered as recap-only because a replacement thread uses the recap.
    A compatible turn still keeps the live thread. Both native paths own a handle. }
  Result.KeepRuntime := Strategy <> acoMessageHistory;
  Result.RecoverWithRecap := Strategy <> acoMessageHistory;
  Result.ReattachImages := AssistantContinuityReattachesImages(Strategy);
End;

Function AssistantContinuityReusesRuntime(Const BackendId: String; RuntimeCompatible: Boolean): Boolean;
Begin
  Result := AssistantTurnContinuity(BackendId).KeepRuntime And RuntimeCompatible;
End;

Function AssistantRecoverLostRuntime(Const BackendId: String; ReplaySafe, HandleMissing, AlreadyRetried: Boolean): Boolean;
Begin
  Result := AssistantTurnContinuity(BackendId).RecoverWithRecap And ReplaySafe And HandleMissing And
    (Not AlreadyRetried);
End;

Function AssistantLiveTurnOwned(Const ExpectedConnection, ActiveConnection, ExpectedWork, ActiveWork: String;
  IdentityMatches: Boolean): Boolean;
Begin
  Result := IdentityMatches;
  If Not Result Then
    Exit;
  If (ExpectedConnection <> '') And (ExpectedConnection <> ActiveConnection) Then
    Exit(False);
  If (ExpectedWork <> '') And (ExpectedWork <> ActiveWork) Then
    Exit(False);
End;

Function AssistantPromptDelivery(Const BackendId: String): TAssistantPromptDelivery;
Var
  Info: TAssistantBackendInfo;
Begin
  If FindAssistantBackend(BackendId, Info) Then
    Result := Info.PromptDelivery
  Else
    Result := apdSystemMessage;
End;

Function AssistantSkillBodyBudget(Const BackendId: String): Integer;
Var
  Info: TAssistantBackendInfo;
Begin
  Result := 0;
  If FindAssistantBackend(BackendId, Info) Then
    Result := Info.SkillBodyBudgetBytes;
End;

Function AssistantCanSteer(Const BackendId: String): Boolean;
Begin
  Result := AssistantCapabilityDelivered(BackendId, acSteer);
End;

Function AssistantTurnEngineReady(Const BackendId, RuntimePath, Model: String; SignedIn: Boolean): Boolean;
Var
  Info: TAssistantBackendInfo;
Begin
  Result := False;
  If Not FindAssistantBackend(BackendId, Info) Then
    Exit;
  Case Info.ReadyKind Of
    erSignedIn: Result := SignedIn;
    erRuntimeAndModel: Result := (Trim(RuntimePath) <> '') And (Trim(Model) <> '');
    erModel: Result := Trim(Model) <> '';
  Else
    Result := False;
  End;
End;

Function AssistantCapabilitySentence(Const BackendId: String; Capability: TAssistantCapability): String;
Var
  Info: TAssistantBackendInfo;
  Name: String;
Begin
  Name := '';
  If FindAssistantBackend(BackendId, Info) Then
    Name := Info.DisplayName;
  Result := AssistantUnsupportedSentence(Capability, Name);
End;

Function AssistantTurnUnavailableSentence(Const BackendId: String): String;
Begin
  Result := AssistantCapabilitySentence(BackendId, acHarnessPrompt);
End;

Initialization

InitCriticalSection(RegistryLock);
RegistryReady := True;

Finalization

RegistryReady := False;
Registry := Nil;
DoneCriticalSection(RegistryLock);

End.
