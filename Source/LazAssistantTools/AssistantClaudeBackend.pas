Unit AssistantClaudeBackend;

{ Claude turn-backend registration (c) 2026 Michell Computing.

  Reports the section 5 matrix. Does not start Claude Code. A new Claude Code session receives the harness prompt,
  with the mode's skills, through --append-system-prompt-file (AssistantClaudeClient), as Codex receives it as
  developer instructions. Context compaction stays Absent: that row is the IDE's own history compactor, and Claude
  Code compacts its session itself.
  Effort is sent on the turn and is not shown in the footer yet; the row is still Native because the wire
  delivers it. Image output is withheld. Account usage stays unregistered on purpose. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Implementation

Uses
  AssistantCapabilities, AssistantConnections, fpjson;

Procedure ApplyClaudeConfig(Item: TAssistantConnection; Config: TJSONObject);
Begin
  If Not Assigned(Item) Or Not Assigned(Config) Then
    Exit;
  If Config.Find('runtime') <> Nil Then
    Item.Runtime := Config.Get('runtime', Item.Runtime);
  If Config.Find('models_json') <> Nil Then
    Item.CachedModelsJson := Config.Get('models_json', Item.CachedModelsJson);
End;

Procedure CollectClaudeConfig(Item: TAssistantConnection; Config: TJSONObject);
Begin
  If Not Assigned(Item) Or Not Assigned(Config) Then
    Exit;
End;

Function ClaudeCapabilitySet: TAssistantCapabilitySet;
Begin
  Result := AbsentCapabilitySet;
  Result[acHarnessPrompt] := asNative;
  Result[acSkillsAndAgents] := asNative;
  Result[acTodoWrite] := asNative;
  Result[acImageInput] := asNative;
  { A message, with pictures, is added to the kept program's running turn. }
  Result[acSteer] := asNative;
  Result[acRevisionEdits] := asNative;
  Result[acAsyncWork] := asNative;
  Result[acEffortControl] := asNative;
End;

Procedure RegisterClaudeBackend;
Var
  Info: TAssistantBackendInfo;
Begin
  Info.Id := 'claude';
  Info.DisplayName := 'Claude';
  Info.Support := ClaudeCapabilitySet;
  { Sent on the turn. The footer does not show it. }
  Info.ShowsEffort := False;
  Info.ReadyKind := erRuntimeAndModel;
  { Claude Code keeps the session. A recap is only for a session it no longer has. }
  Info.Continuity := acoRuntimeSession;
  { --append-system-prompt-file: the prompt with a skill body is longer than a Windows command line. }
  Info.PromptDelivery := apdPromptFile;
  { A new session per plan item would otherwise pay for a 59 KB skill every time; read_skill loads it on demand. }
  Info.SkillBodyBudgetBytes := 16384;
  RegisterAssistantBackend(Info);
  RegisterConnectionConfig('claude', @ApplyClaudeConfig, @CollectClaudeConfig);
End;

Initialization

RegisterClaudeBackend;

End.
