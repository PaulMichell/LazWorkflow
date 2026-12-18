Unit AssistantCompatibleBackend;

{ OpenAI-compatible capability row (c) 2026 Michell Computing.

  AssistantCompatibleTurn registers the chat-completions factory. Send is ready when a model is set.
  The key is checked when the turn starts. Context compaction stays Absent. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Implementation

Uses
  AssistantCapabilities, AssistantConnections, fpjson;

Procedure ApplyCompatibleConfig(Item: TAssistantConnection; Config: TJSONObject);
Begin
  If Not Assigned(Item) Or Not Assigned(Config) Then
    Exit;
  If Config.Find('api_base') <> Nil Then
    Item.ApiBase := Config.Get('api_base', Item.ApiBase);
  If Config.Find('preset') <> Nil Then
    Item.Preset := Config.Get('preset', Item.Preset);
  If Config.Find('key_source') <> Nil Then
    Item.KeySource := Config.Get('key_source', Item.KeySource);
  If Config.Find('key_env') <> Nil Then
    Item.KeyEnv := Config.Get('key_env', Item.KeyEnv);
  If Config.Find('key_value') <> Nil Then
    Item.KeyValue := Config.Get('key_value', Item.KeyValue);
  If Config.Find('wire_api') <> Nil Then
    Item.WireApi := Config.Get('wire_api', Item.WireApi);
End;

Procedure CollectCompatibleConfig(Item: TAssistantConnection; Config: TJSONObject);
Begin
  If Not Assigned(Item) Or Not Assigned(Config) Then
    Exit;
End;

Function CompatibleCapabilitySet: TAssistantCapabilitySet;
Begin
  Result := AbsentCapabilitySet;
  Result[acHarnessPrompt] := asNative;
  Result[acSkillsAndAgents] := asNative;
  Result[acTodoWrite] := asNative;
  Result[acImageOutput] := asNative;
  Result[acPhoneApproval] := asNative;
  Result[acEventsJSONL] := asNative;
  Result[acAccountUsage] := asNative;
End;

Procedure RegisterCompatibleBackend;
Var
  Info: TAssistantBackendInfo;
Begin
  Info.Id := 'openai-compatible';
  Info.DisplayName := 'OpenAI-compatible';
  Info.Support := CompatibleCapabilitySet;
  Info.ShowsEffort := False;
  Info.ReadyKind := erModel;
  { The turn sends the stored conversation. There is no provider session id. }
  Info.Continuity := acoMessageHistory;
  Info.PromptDelivery := apdSystemMessage;
  Info.SkillBodyBudgetBytes := 0;
  RegisterAssistantBackend(Info);
  RegisterConnectionConfig('openai-compatible', @ApplyCompatibleConfig, @CollectCompatibleConfig);
End;

Initialization

RegisterCompatibleBackend;

End.
