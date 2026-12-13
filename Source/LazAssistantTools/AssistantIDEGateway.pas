Unit AssistantIDEGateway;

{ Run-scoped IDE tool dispatch for interactive turns (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  AssistantTurnContracts, AssistantTurnCoordinator, AssistantToolBroker;

Function OpenIDEGateway(Const Input: TAssistantTurnInput; Var Options: TAssistantTurnOptions; Broker: TAssistantToolBroker): IAssistantRunGateway;

Implementation

Uses
  Classes, SysUtils, AssistantCapabilities, AssistantConversation, AssistantTools, AssistantToolGateway, AssistantWorkTarget,
  AssistantMCPProtocol;

Type
  TIDEGateway = Class(TInterfacedObject, IAssistantRunGateway, IAssistantMediaTools)
  Private
    Policy: IAssistantToolGateway;
    Broker: TAssistantToolBroker;
    BrokerId: String;
  Public
    Procedure Revoke(Const RunId: String);
    Procedure CancelApprovals(Const RunId: String);
    Function Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
    Function ExecuteMedia(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String; Out Media: TTurnMedia): Boolean;
  End;

Function OpenIDEGateway(Const Input: TAssistantTurnInput; Var Options: TAssistantTurnOptions; Broker: TAssistantToolBroker): IAssistantRunGateway;
Var
  Channel: TIDEGateway;
  Scope: TAssistantWriteScope;
Begin
  Channel := TIDEGateway.Create;
  Result := Channel;
  Scope := AssistantWriteScopeForMode(Input.Mode);
  If Scope = awsNone Then Options.Catalogue := '[]'
  Else If Assigned(Broker) Then
    Begin
      Channel.Broker := Broker;
      Channel.BrokerId := Broker.BeginRun(Scope, Input.Mode);
      Options.Catalogue := Broker.ToolsJSON;
    End
  Else If Options.Offer.Subagents Then
    Options.Catalogue := AssistantParentToolsJson(Input.Mode)
  Else
    Options.Catalogue := BuildAssistantToolsJsonForMode(Input.Mode);
  If Options.Catalogue = '' Then Options.Catalogue := '[]';
  Channel.Policy := NewToolGateway(Input.RunId, Input.Target, Options.Catalogue, Input.Mode, Scope);
End;

Procedure TIDEGateway.Revoke(Const RunId: String);
Begin
  If RunId = Policy.RunId Then Policy.Revoke;
End;

Procedure TIDEGateway.CancelApprovals(Const RunId: String);
Begin
  If RunId <> Policy.RunId Then Exit;
  If Assigned(Broker) And (Broker.RunId = BrokerId) Then Broker.Cancel;
  Broker := Nil;
End;

Function TIDEGateway.Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
Var
  Media: TTurnMedia;
Begin
  Result := ExecuteMedia(RunId, CallId, ToolName, ArgumentsJSON, Output, Media);
End;

Function TIDEGateway.ExecuteMedia(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String; Out Media: TTurnMedia): Boolean;
Var
  Failure: String;
  Pictures: TMCPToolImages;
  Index: Integer;
Begin
  Media := Default(TTurnMedia);
  If Not Policy.Submit(RunId, CallId, ToolName, ArgumentsJSON, AssistantTarget.Identity, Output) Then Exit(False);
  If BrokerId <> '' Then
    Begin
      If (GetCurrentThreadID <> MainThreadID) Or Not Assigned(Broker) Or (Broker.RunId <> BrokerId) Then
        Begin
          Output := 'Inactive IDE broker run.';
          Exit(False);
        End;
      Result := Broker.ExecuteCall(BrokerId, CallId, ToolName, ArgumentsJSON, Output, Failure, Pictures);
      If Result Then
        Begin
          SetLength(Media.Images, Length(Pictures));
          For Index := 0 To High(Pictures) Do
            Begin
              Media.Images[Index].MimeType := Pictures[Index].MimeType;
              Media.Images[Index].Data := Pictures[Index].Data;
            End;
        End;
    End
  Else
    Result := ExecuteAssistantToolForMode(ToolName, ArgumentsJSON, CallId, Policy.Mode, Output, Failure, Media.Refs, False, Policy);
  If Not Result Then Output := Failure;
End;

End.
