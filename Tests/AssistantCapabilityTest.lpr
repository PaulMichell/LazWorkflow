Program AssistantCapabilityTest;

{ Checks the turn-backend capability registry against today's matrix (c) 2026 Michell Computing.

  Lookup by grok, codex, claude, and openai-compatible returns a set. Context compaction for the
  compatible id stays Absent. No send path is called. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, SysUtils, AssistantCapabilities, AssistantGrokBackend, AssistantChatGPTBackend,
  AssistantClaudeBackend, AssistantCompatibleBackend, AssistantOpenRouterBackend;

Var
  FailCount: Integer;

Procedure Check(Const Title: String; Condition: Boolean);
Begin
  If Condition Then
    WriteLn('ok   ', Title)
  Else
    Begin
      WriteLn('FAIL ', Title);
      Inc(FailCount);
    End;
End;

Function ExpectSet(Const BackendId: String): TAssistantCapabilitySet;
Begin
  Result := AbsentCapabilitySet;
  If BackendId = 'grok' Then
    Begin
      Result[acHarnessPrompt] := asNative;
      Result[acSkillsAndAgents] := asNative;
      Result[acSubagents] := asNative;
      Result[acTodoWrite] := asNative;
      Result[acImageInput] := asNative;
      Result[acImageOutput] := asNative;
      Result[acWebSearch] := asNative;
      Result[acSteer] := asNative;
      Result[acPhoneApproval] := asNative;
      Result[acContextCompaction] := asNative;
      Result[acEventsJSONL] := asNative;
      Result[acAccountUsage] := asNative;
      Result[acEffortControl] := asNative;
    End
  Else If BackendId = 'codex' Then
    Begin
      Result[acHarnessPrompt] := asNative;
      Result[acSkillsAndAgents] := asNative;
      Result[acTodoWrite] := asNative;
      Result[acImageInput] := asNative;
      Result[acSteer] := asNative;
      Result[acAccountUsage] := asNative;
      Result[acEffortControl] := asNative;
    End
  Else If BackendId = 'claude' Then
    Begin
      Result[acHarnessPrompt] := asNative;
      Result[acSkillsAndAgents] := asNative;
      Result[acTodoWrite] := asNative;
      Result[acImageInput] := asNative;
      Result[acSteer] := asNative;
      Result[acRevisionEdits] := asNative;
      Result[acAsyncWork] := asNative;
      Result[acEffortControl] := asNative;
    End
  Else If BackendId = 'openai-compatible' Then
    Begin
      Result[acHarnessPrompt] := asNative;
      Result[acSkillsAndAgents] := asNative;
      Result[acTodoWrite] := asNative;
      Result[acImageOutput] := asNative;
      Result[acPhoneApproval] := asNative;
      Result[acEventsJSONL] := asNative;
    End
  Else If BackendId = 'openrouter' Then
    Begin
      Result[acHarnessPrompt] := asNative;
      Result[acSkillsAndAgents] := asNative;
      Result[acTodoWrite] := asNative;
      Result[acImageOutput] := asNative;
      Result[acPhoneApproval] := asNative;
      Result[acEventsJSONL] := asNative;
      Result[acAccountUsage] := asNative;
    End;
End;

Function ExpectShowsEffort(Const BackendId: String): Boolean;
Begin
  Result := (BackendId = 'grok') Or (BackendId = 'codex');
End;

Function ExpectContinuity(Const BackendId: String): TAssistantContinuity;
Begin
  If BackendId = 'codex' Then
    Result := acoRecapOnly
  Else If BackendId = 'claude' Then
    Result := acoRuntimeSession
  Else
    Result := acoMessageHistory;
End;

Procedure CheckBackend(Const BackendId, DisplayName: String);
Var
  Info: TAssistantBackendInfo;
  Support: TAssistantSupport;
  Capability: TAssistantCapability;
  Expected: TAssistantCapabilitySet;
Begin
  Check(BackendId + ' is registered', FindAssistantBackend(BackendId, Info));
  Check(BackendId + ' display name', Info.DisplayName = DisplayName);
  Check(BackendId + ' id', Info.Id = BackendId);
  Expected := ExpectSet(BackendId);
  For Capability := Low(TAssistantCapability) To High(TAssistantCapability) Do
    Begin
      Check(BackendId + ' ' + AssistantCapabilityName(Capability),
        AssistantCapabilitySupport(BackendId, Capability, Support) And (Support = Expected[Capability]));
      Check(BackendId + ' set ' + AssistantCapabilityName(Capability), Info.Support[Capability] = Expected[Capability]);
    End;
  Check(BackendId + ' effort footer', Info.ShowsEffort = ExpectShowsEffort(BackendId));
  Check(BackendId + ' continuity', Info.Continuity = ExpectContinuity(BackendId));
  Check(BackendId + ' continuity query', AssistantBackendContinuity(BackendId) = ExpectContinuity(BackendId));
  Check(BackendId + ' effort footer query', AssistantShowsEffort(BackendId) = ExpectShowsEffort(BackendId));
  If (BackendId = 'grok') Or (BackendId = 'codex') Or (BackendId = 'claude') Or (BackendId = 'openai-compatible') Or
    (BackendId = 'openrouter') Then
    Check(BackendId + ' has a turn engine', Info.ReadyKind <> erNone)
  Else
    Check(BackendId + ' has no turn engine', Info.ReadyKind = erNone);
End;

Procedure CheckMissing(Const BackendId: String);
Var
  Info: TAssistantBackendInfo;
  Support: TAssistantSupport;
Begin
  Support := asNative;
  Check(BackendId + ' is not a turn backend', Not FindAssistantBackend(BackendId, Info));
  Check(BackendId + ' lookup leaves the id empty', Info.Id = '');
  Check(BackendId + ' support is unknown', Not AssistantCapabilitySupport(BackendId, acContextCompaction, Support));
  Check(BackendId + ' support is not invented', Support = asNative);
End;

Begin
  FailCount := 0;
  CheckBackend('grok', 'Grok');
  CheckBackend('codex', 'ChatGPT');
  CheckBackend('claude', 'Claude');
  CheckBackend('openai-compatible', 'Generic Endpoint');
  CheckBackend('openrouter', 'OpenRouter');
  Check('openai-compatible compaction is false', Not AssistantCapabilityDelivered('openai-compatible', acContextCompaction));
  Check('signed-in grok can send', AssistantTurnEngineReady('grok', '', 'grok-4', True));
  Check('unsigned grok cannot send', Not AssistantTurnEngineReady('grok', '', 'grok-4', False));
  Check('codex with a runtime can send', AssistantTurnEngineReady('codex', 'codex', 'gpt-5', False));
  Check('codex without a runtime cannot send', Not AssistantTurnEngineReady('codex', '', 'gpt-5', True));
  Check('claude with a runtime can send', AssistantTurnEngineReady('claude', 'claude', 'opus', False));
  Check('claude without a model cannot send', Not AssistantTurnEngineReady('claude', 'claude', '', True));
  Check('openai-compatible with a model can send', AssistantTurnEngineReady('openai-compatible', '', 'gpt-4o', False));
  Check('openai-compatible without a model cannot send', Not AssistantTurnEngineReady('openai-compatible', '', '  ', True));
  Check('no selection cannot send', Not AssistantTurnEngineReady('', '', '', True));
  Check('unknown backend cannot send', Not AssistantTurnEngineReady('mystery', 'runtime', 'model', True));
  Check('openai-compatible sentence', AssistantTurnUnavailableSentence('openai-compatible') =
    'Not available with this connection (Generic Endpoint).');
  Check('no selection sentence', AssistantTurnUnavailableSentence('') = 'Not available with this connection.');
  Check('openai-compatible still draws', AssistantCapabilityDelivered('openai-compatible', acImageOutput));
  Check('openai-compatible cannot steer', Not AssistantCanSteer('openai-compatible'));
  Check('claude can steer its kept program', AssistantCanSteer('claude'));
  Check('claude takes its harness prompt from a file, never the command line',
    AssistantPromptDelivery('claude') = apdPromptFile);
  Check('chatgpt takes developer instructions', AssistantPromptDelivery('codex') = apdDeveloperInstructions);
  Check('grok takes a system message', AssistantPromptDelivery('grok') = apdSystemMessage);
  Check('an unknown backend takes a system message', AssistantPromptDelivery('none') = apdSystemMessage);
  Check('grok can steer', AssistantCanSteer('grok'));
  Check('codex can steer', AssistantCanSteer('codex'));
  Check('claude steer sentence', AssistantCapabilitySentence('claude', acSteer) =
    'Not available with this connection (Claude).');
  Check('claude effort is sent', AssistantCapabilityDelivered('claude', acEffortControl));
  Check('claude effort is not shown', Not AssistantShowsEffort('claude'));
  Check('grok exports local history', AssistantTurnContinuity('grok').ExportHistory And
    (Not AssistantTurnContinuity('grok').KeepRuntime));
  Check('codex keeps a runtime handle', AssistantTurnContinuity('codex').KeepRuntime And
    AssistantTurnContinuity('codex').RecoverWithRecap And AssistantTurnContinuity('codex').ReattachImages);
  Check('claude keeps a session and does not reattach pictures', AssistantTurnContinuity('claude').KeepRuntime And
    (Not AssistantTurnContinuity('claude').ReattachImages) And (Not AssistantTurnContinuity('claude').ExportHistory));
  Check('a matching session is reused', AssistantContinuityReusesRuntime('claude', True));
  Check('message history does not reuse a runtime flag', Not AssistantContinuityReusesRuntime('grok', True));
  Check('a lost claude session recovers once', AssistantRecoverLostRuntime('claude', True, True, False));
  Check('a tool-using turn is not replayed', Not AssistantRecoverLostRuntime('claude', False, True, False));
  Check('a second recovery is refused', Not AssistantRecoverLostRuntime('claude', True, True, True));
  Check('the live turn stays owned', AssistantLiveTurnOwned('conn', 'conn', 'C:\Work', 'C:\Work', True));
  Check('a connection change drops ownership', Not AssistantLiveTurnOwned('conn', 'other', '', '', True));
  Check('an identity change drops ownership', Not AssistantLiveTurnOwned('', '', '', '', False));
  CheckMissing('');
  CheckMissing('Grok');
  Check('unsupported sentence names the connection',
    AssistantUnsupportedSentence(acImageOutput, 'Claude') = 'Not available with this connection (Claude).');
  Check('unsupported sentence without a name',
    AssistantUnsupportedSentence(acSteer, '') = 'Not available with this connection.');
  If FailCount = 0 Then
    WriteLn('All capability lookups matched.')
  Else
    Begin
      WriteLn(FailCount, ' capability check(s) failed.');
      Halt(1);
    End;
End.
