Unit AssistantTurnContracts;

{ Interactive turn requests and backend factories (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
  {$MODESWITCH AdvancedRecords}
{$ENDIF}

Interface

Uses
  SysUtils, AssistantConversation, AssistantEvents, AssistantImages, AssistantToolSpecs;

Type
  EAssistantTurnUnavailable = Class(Exception);
  TAssistantTurnTools = Array Of TAssistantToolSpec;

  { Protocol retries and coordinator replays consume the same allowance.
    Adapters must never retry a request with an uncertain effect. }
  IAssistantRetryBudget = Interface
    Function TryRetry(ReplaySafe: Boolean): Boolean;
  End;

  TAssistantTurnInput = Record
    Attribution: TAssistantAttribution;
    PromptOrigin: TAssistantPromptOrigin;
    RetryBudget: IAssistantRetryBudget;
    History: Array Of TConversationTurn;
    RunId, ConversationId, Target, Model: String;
    SessionKey, EventsFile, FreshInput, Effort: String;
    PreferResume, IsolatedSession: Boolean;
    FreshAttachments: TAssistantImageRefArray;
    Mode: TAssistantMode;
    DisplayText, ModelInput, Instructions: String;
    Attachments: TAssistantImageRefArray;
    Tools: TAssistantTurnTools;
  End;

  TAssistantTurnRequest = Record
  Strict Private
    Input: TAssistantTurnInput;
    Function GetSnapshot: TAssistantTurnInput;
  Public
    /// Freeze the caller's offer. Each reader receives independent arrays.
    Class Function Create(Const Value: TAssistantTurnInput): TAssistantTurnRequest; Static;
    Property Snapshot: TAssistantTurnInput Read GetSnapshot;
  End;

  IAssistantTurnEvents = Interface
    Procedure Publish(Const RunId: String; Const Event: TAssistantEvent);
    Procedure Finish(Const RunId: String; Const Snapshot: TAssistantTurnSnapshot);
  End;

  IAssistantTurnTools = Interface
    Function Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
  End;

  TTurnImage = Record
    MimeType, Data: String;
  End;
  TTurnImages = Array Of TTurnImage;
  TTurnMedia = Record
    Refs: TAssistantImageRefArray;
    Images: TTurnImages;
  End;

  IAssistantMediaTools = Interface
    ['{9D6BC0E7-56C2-4311-857B-DC21A92BE59F}']
    Function ExecuteMedia(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String; Out Media: TTurnMedia): Boolean;
  End;

  IAssistantTurnBackend = Interface
    Procedure Start(Const Request: TAssistantTurnRequest);
    Procedure Cancel(Const RunId: String);
    Procedure Steer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin);
    Procedure Resume(Const Request: TAssistantTurnRequest);
  End;

  { One instance owns its runtime session. A rejected operation raises before accepting work.
    Accepted turns finish once through Events, including cancellation. }
  TAssistantTurnBackend = Class Abstract(TInterfacedObject, IAssistantTurnBackend)
  Strict Private
    BackendId: String;
  Protected
    Events: IAssistantTurnEvents;
    Tools: IAssistantTurnTools;
    Procedure DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin); Virtual;
    Procedure DoResume(Const Request: TAssistantTurnRequest); Virtual;
  Public
    /// Bind the session to the coordinator's event sink and tool gateway.
    Constructor Create(Const Id: String; Const EventSink: IAssistantTurnEvents; Const Gateway: IAssistantTurnTools); Virtual;
    Procedure Start(Const Request: TAssistantTurnRequest); Virtual; Abstract;
    Procedure Cancel(Const RunId: String); Virtual; Abstract;
    Procedure Steer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin);
    Procedure Resume(Const Request: TAssistantTurnRequest);
  End;
  TAssistantTurnFactory = Class Of TAssistantTurnBackend;

Function ExecuteTurnTool(Const Tools: IAssistantTurnTools; Const Id, CallId, Name, Args: String; Out Output: String; Out Media: TTurnMedia): Boolean;

/// Adapter units register after their capability descriptor during initialization.
Procedure RegisterAssistantTurnFactory(Const Id: String; Factory: TAssistantTurnFactory);
Function HasAssistantTurnFactory(Const Id: String): Boolean;
Function CreateAssistantTurnBackend(Const Id: String; Const Events: IAssistantTurnEvents; Const Tools: IAssistantTurnTools): IAssistantTurnBackend;

Implementation

Uses
  AssistantCapabilities;

Function ExecuteTurnTool(Const Tools: IAssistantTurnTools; Const Id, CallId, Name, Args: String; Out Output: String; Out Media: TTurnMedia): Boolean;
Var
  Rich: IAssistantMediaTools;
Begin
  Media := Default(TTurnMedia);
  If Supports(Tools, IAssistantMediaTools, Rich) Then
    Result := Rich.ExecuteMedia(Id, CallId, Name, Args, Output, Media)
  Else
    Result := Tools.Execute(Id, CallId, Name, Args, Output);
End;

Type
  TFactoryEntry = Record
    Id: String;
    Factory: TAssistantTurnFactory;
  End;

Var
  Factories: Array Of TFactoryEntry;
  FactoryLock: TRTLCriticalSection;

Function CopyInput(Const Value: TAssistantTurnInput): TAssistantTurnInput;
Begin
  Result := Value;
  Result.FreshAttachments := Copy(Value.FreshAttachments);
  Result.Attachments := Copy(Value.Attachments);
  Result.Tools := Copy(Value.Tools);
  Result.History := Copy(Value.History);
End;

Class Function TAssistantTurnRequest.Create(Const Value: TAssistantTurnInput): TAssistantTurnRequest;
Begin
  Result.Input := CopyInput(Value);
End;

Function TAssistantTurnRequest.GetSnapshot: TAssistantTurnInput;
Begin
  Result := CopyInput(Input);
End;

Constructor TAssistantTurnBackend.Create(Const Id: String; Const EventSink: IAssistantTurnEvents; Const Gateway: IAssistantTurnTools);
Begin
  Inherited Create;
  If Not Assigned(EventSink) Or Not Assigned(Gateway) Then
    Raise EAssistantTurnUnavailable.Create('Turn events and tool gateway are required.');
  BackendId := Id;
  Events := EventSink;
  Tools := Gateway;
End;

Procedure TAssistantTurnBackend.Steer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin);
Begin
  If Not AssistantCanSteer(BackendId) Then
    Raise EAssistantTurnUnavailable.Create(AssistantCapabilitySentence(BackendId, acSteer));
  DoSteer(RunId, MessageText, Attachments, Origin);
End;

Procedure TAssistantTurnBackend.Resume(Const Request: TAssistantTurnRequest);
Begin
  If Not AssistantTurnContinuity(BackendId).KeepRuntime Then
    Raise EAssistantTurnUnavailable.Create(BackendId + ' has no resumable runtime.');
  DoResume(Request);
End;

{$PUSH}{$HINTS OFF}
Procedure TAssistantTurnBackend.DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin);
Begin
  Raise EAssistantTurnUnavailable.Create(BackendId + ' cannot steer this turn.');
End;

Procedure TAssistantTurnBackend.DoResume(Const Request: TAssistantTurnRequest);
Begin
  Raise EAssistantTurnUnavailable.Create(BackendId + ' cannot resume this session.');
End;
{$POP}

Function LookupFactory(Const Id: String): TAssistantTurnFactory;
Var
  Entry: TFactoryEntry;
Begin
  For Entry In Factories Do
    If Entry.Id = Id Then
      Exit(Entry.Factory);
  Result := Nil;
End;

Procedure RegisterAssistantTurnFactory(Const Id: String; Factory: TAssistantTurnFactory);
Var
  Info: TAssistantBackendInfo;
  Index: Integer;
Begin
  If Not Assigned(Factory) Or Not FindAssistantBackend(Id, Info) Or (Info.ReadyKind = erNone) Then
    Raise EAssistantTurnUnavailable.Create('Invalid interactive backend registration for ' + Id);
  EnterCriticalSection(FactoryLock);
  Try
    If Assigned(LookupFactory(Id)) Then
      Raise EAssistantTurnUnavailable.Create('Duplicate interactive factory for ' + Id);
    Index := Length(Factories);
    SetLength(Factories, Index + 1);
    Factories[Index].Id := Id;
    Factories[Index].Factory := Factory;
  Finally
    LeaveCriticalSection(FactoryLock);
  End;
End;

Function FindFactory(Const Id: String): TAssistantTurnFactory;
Var
  Info: TAssistantBackendInfo;
Begin
  If Not FindAssistantBackend(Id, Info) Or (Info.ReadyKind = erNone) Then
    Exit(Nil);
  EnterCriticalSection(FactoryLock);
  Try
    Result := LookupFactory(Id);
  Finally
    LeaveCriticalSection(FactoryLock);
  End;
End;

Function HasAssistantTurnFactory(Const Id: String): Boolean;
Begin
  Result := Assigned(FindFactory(Id));
End;

Function CreateAssistantTurnBackend(Const Id: String; Const Events: IAssistantTurnEvents; Const Tools: IAssistantTurnTools): IAssistantTurnBackend;
Var
  Factory: TAssistantTurnFactory;
Begin
  Factory := FindFactory(Id);
  If Not Assigned(Factory) Then
    Raise EAssistantTurnUnavailable.Create('No interactive factory for ' + Id);
  Result := Factory.Create(Id, Events, Tools);
End;

Initialization
  InitCriticalSection(FactoryLock);

Finalization
  DoneCriticalSection(FactoryLock);

End.
