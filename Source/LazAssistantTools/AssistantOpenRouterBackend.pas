Unit AssistantOpenRouterBackend;

{ OpenRouter capability row. The client and the turn are children of the Generic Endpoint.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Implementation

Uses
  AssistantCapabilities, AssistantConnections, AssistantCompatibleBackend;

Procedure RegisterOpenRouterBackend;
Var
  Info: TAssistantBackendInfo;
Begin
  Info.Id := 'openrouter';
  Info.DisplayName := 'OpenRouter';
  Info.Support := CompatibleCapabilitySet;
  Info.Support[acAccountUsage] := asNative;
  Info.ShowsEffort := False;
  Info.ReadyKind := erModel;
  { The same chat-completions turn sends the stored conversation. }
  Info.Continuity := acoMessageHistory;
  Info.PromptDelivery := apdSystemMessage;
  Info.SkillBodyBudgetBytes := 0;
  RegisterAssistantBackend(Info);
  RegisterConnectionConfig('openrouter', @ApplyCompatibleConfig, @CollectCompatibleConfig);
End;

Initialization

RegisterOpenRouterBackend;

End.
