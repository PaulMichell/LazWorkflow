Unit AssistantCompatibleBackend;

{ Generic Endpoint capability row (c) 2026 Michell Computing.

  The stored id stays openai-compatible so an existing connection still opens.
  AssistantCompatibleTurn registers the chat-completions factory. Send is ready when a model is set.
  The key is checked when the turn starts. Context compaction stays Absent.
  Account usage belongs to OpenRouter, not to an arbitrary base URL. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  AssistantCapabilities, AssistantConnections, fpjson;

Function CompatibleCapabilitySet: TAssistantCapabilitySet;
Procedure ApplyCompatibleConfig(Item: TAssistantConnection; Config: TJSONObject);
Procedure CollectCompatibleConfig(Item: TAssistantConnection; Config: TJSONObject);

Implementation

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
  If Config.Find('insecure_http_accepted_for') <> Nil Then
    Item.InsecureHttpAcceptedFor := Config.Get('insecure_http_accepted_for', '');
End;

Procedure CollectCompatibleConfig(Item: TAssistantConnection; Config: TJSONObject);
Var
  Index: Integer;
Begin
  If Not Assigned(Item) Or Not Assigned(Config) Then
    Exit;
  Index := Config.IndexOfName('insecure_http_accepted_for');
  If Index >= 0 Then
    Config.Delete(Index);
  If Item.InsecureHttpAcceptedFor <> '' Then
    Config.Add('insecure_http_accepted_for', Item.InsecureHttpAcceptedFor);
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
End;

Procedure RegisterCompatibleBackend;
Var
  Info: TAssistantBackendInfo;
Begin
  Info.Id := 'openai-compatible';
  Info.DisplayName := 'Generic Endpoint';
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
