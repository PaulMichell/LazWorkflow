Unit AssistantGrokTurn;

{ Interactive Grok session over the Responses actor (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  AssistantTurnContracts, AssistantImages, AssistantEvents, AssistantService;

Type
  TGrokTurnBackend = Class(TAssistantTurnBackend)
  Private
    Service: TAssistantService;
    ActiveId: String;
  Protected
    Function CreateService: TAssistantService; Virtual;
    Procedure DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin); Override;
  Public
    Destructor Destroy; Override;
    /// Keep the form's live history and callbacks while binding its actual turn ID to the actor.
    Class Function StartLocal(Client: TAssistantService; Const RunId: String; AllowTools: Boolean; OnToken: TAssistantStreamEvent): Boolean; Static;
    /// Each coordinator attempt owns an independent history and actor.
    Procedure Start(Const Request: TAssistantTurnRequest); Override;
    /// Signal the worker without waiting inside an approval callback.
    Procedure Cancel(Const RunId: String); Override;
  End;

Implementation

Uses
  SysUtils, AssistantGrokBackend;

Function TGrokTurnBackend.CreateService: TAssistantService;
Begin
  Result := TAssistantService.Create;
End;

Destructor TGrokTurnBackend.Destroy;
Begin
  FreeAndNil(Service);
  Inherited Destroy;
End;

Class Function TGrokTurnBackend.StartLocal(Client: TAssistantService; Const RunId: String; AllowTools: Boolean;
  OnToken: TAssistantStreamEvent): Boolean;
Begin
  If (RunId = '') Or Client.IsBusy Then Exit(False);
  Client.ToolsEnabled := AllowTools;
  Result := Client.StartStream(OnToken, RunId);
End;

Procedure TGrokTurnBackend.Start(Const Request: TAssistantTurnRequest);
Var
  Value: TAssistantTurnInput;
Begin
  If Assigned(Service) Then Raise EAssistantTurnUnavailable.Create('Grok attempt already started.');
  Value := Request.Snapshot;
  Service := CreateService;
  ActiveId := Value.RunId;
  If Not Service.StartTurn(Value, Events, Tools) Then Raise EAssistantTurnUnavailable.Create(Service.LastError);
End;

Procedure TGrokTurnBackend.Cancel(Const RunId: String);
Begin
  If Assigned(Service) And (RunId = ActiveId) Then Service.RequestCancel;
End;

Procedure TGrokTurnBackend.DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin);
Begin
  If Not Assigned(Service) Or (RunId <> ActiveId) Or Not Service.EnqueueSteer(MessageText, Attachments, Origin) Then
    Raise EAssistantTurnUnavailable.Create('Grok turn cannot accept steering.');
End;

Initialization
  RegisterAssistantTurnFactory('grok', TGrokTurnBackend);

End.
