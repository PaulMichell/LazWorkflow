Program AssistantEventsTest;

{ Console checks for turn events, steer buffer, and tool JSON helpers (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, AssistantProtocol, AssistantEvents, AssistantRecovery;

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

Procedure TestSteerBuffer;
Var
  Buf: TAssistantSteerBuffer;
  Combined, Attachments: String;
  Origins: TAssistantPromptOrigins;
Begin
  Buf := TAssistantSteerBuffer.Create;
  Try
    Check('steer empty', Not Buf.HasPending);
    Buf.Enqueue('  use replace_in_file  ');
    Buf.Enqueue('and skip the probe unit');
    Check('steer pending', Buf.HasPending);
    Combined := Buf.DrainConcat;
    Check('steer drained', Not Buf.HasPending);
    Check('steer first note', Pos('use replace_in_file', Combined) > 0);
    Check('steer second note', Pos('skip the probe unit', Combined) > 0);
    Check('steer concat sep', Pos(LineEnding + LineEnding, Combined) > 0);
    Buf.Enqueue('look here', '[{"id":"img1","name":"shot.png"}]', poHarness);
    Buf.Enqueue('', '[{"id":"img2","name":"other.png"}]', poManual);
    Check('image steer pending', Buf.HasPending);
    Check('image steer drain', Buf.Drain(Combined, Attachments, Origins));
    Check('steers preserve separate origins even without text', (Length(Origins) = 2) And (Origins[0] = poHarness) And (Origins[1] = poManual));
    Check('image steer keeps words', Combined = 'look here');
    Check('image steer refs merged', (Pos('img1', Attachments) > 0) And (Pos('img2', Attachments) > 0));
    Check('image steer cleared', Not Buf.HasPending);
    Buf.Enqueue('', '');
    Check('blank steer stays empty', Not Buf.HasPending);
  Finally
    Buf.Free;
  End;
End;

Procedure TestSteerEnvelope;
Var
  Env: String;
Begin
  Env := FormatSteerEnvelope('do not compile yet');
  Check('envelope note', Pos('while you were working', Env) > 0);
  Check('envelope query', Pos('<user_query>', Env) > 0);
  Check('envelope body', Pos('do not compile yet', Env) > 0);
  Check('envelope close', Pos('</user_query>', Env) > 0);
End;

Procedure TestEventJson;
Var
  Event: TAssistantEvent;
  Line: String;
Begin
  Event := Default(TAssistantEvent);
  Event.Kind := aekToolStarted;
  Event.Phase := apTools;
  Event.ToolName := 'read_file';
  Event.ToolId := 'call_1';
  Event.Text := '{"path":"Foo.pas"}';
  Event.LoopIndex := 2;
  Line := AssistantEventToJson(Event);
  Check('json type', Pos('"type":"tool_started"', Line) > 0);
  Check('json tool', Pos('"tool":"read_file"', Line) > 0);
  Check('json escaped path', Pos('Foo.pas', Line) > 0);
  Check('json loop', Pos('"loop":2', Line) > 0);
End;

Procedure TestTurnEventLog;
Var
  Log: TAssistantEventLog;
  Path: String;
  Event: TAssistantEvent;
  Pending, Loaded: TAssistantEventArray;
  Snapshot: TAssistantTurnSnapshot;
Begin
  Path := IncludeTrailingPathDelimiter(GetTempDir) + 'lazworkflow-turn-log.jsonl';
  DeleteFile(Path);
  Log := TAssistantEventLog.Create(Path);
  Try
    Snapshot := EmptyAssistantTurnSnapshot;
    Check('fresh snapshot is replay-safe', Snapshot.ReplaySafe And (Not Log.ToolRan));
    Event := MakeAssistantEvent(aekToolStarted, apTools, '{"path":"Foo.pas"}', 'read_file', 'call_9');
    Log.Append(Event);
    Check('a tool request is not replay-safe', Log.ToolRan);
    Pending := Log.TakePending;
    Check('pending tool event', (Length(Pending) = 1) And (Pending[0].ToolId = 'call_9') And
      (Pending[0].ToolName = 'read_file'));
    Pending := Log.TakePending;
    Check('pending queue drains once', Length(Pending) = 0);
    Check('log reloads the tool step', LoadAssistantEventsFile(Path, Loaded) And (Length(Loaded) = 1) And
      (Loaded[0].Kind = aekToolStarted) And (Loaded[0].ToolName = 'read_file') And (Loaded[0].ToolId = 'call_9'));
    Snapshot.ReplaySafe := AssistantMayReplayTurn(Not Log.ToolRan);
    Check('recovery refuses a replay after a tool', Not Snapshot.ReplaySafe);
  Finally
    Log.Free;
    DeleteFile(Path);
  End;
End;

Procedure TestEventFile;
Var
  Event: TAssistantEvent;
  Path: String;
  SL: TStringList;
Begin
  Path := IncludeTrailingPathDelimiter(GetTempDir) + 'lazworkflow-events-test.jsonl';
  DeleteFile(Path);
  Event := Default(TAssistantEvent);
  Event.Kind := aekTurnStarted;
  Event.Text := 'grok-4.5';
  Check('append event', AppendAssistantEvent(Path, Event));
  SL := TStringList.Create;
  Try
    SL.LoadFromFile(Path);
    Check('file lines', SL.Count = 1);
    Check('file payload', Pos('turn_started', SL[0]) > 0);
  Finally
    SL.Free;
    DeleteFile(Path);
  End;
End;

Procedure TestParseToolCalls;
Var
  Calls: TSamplerToolCallArray;
  Json: String;
Begin
  Json := '[{"id":"call_1","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"A.pas\"}"}}]';
  Check('parse tools', ParseOpenAiToolCallsJson(Json, Calls));
  Check('parse count', Length(Calls) = 1);
  Check('parse id', (Length(Calls) = 1) And (Calls[0].Id = 'call_1'));
  Check('parse name', (Length(Calls) = 1) And (Calls[0].Name = 'read_file'));
  Check('parse args', (Length(Calls) = 1) And (Pos('A.pas', Calls[0].Arguments) > 0));
End;

Procedure TestProgressStatus;
Var
  Phase: String;
Begin
  Check('waiting is status', IsAssistantProgressStatus(AssistantPhaseWaiting));
  Check('thinking is status', IsAssistantProgressStatus(AssistantPhaseThinking));
  Check('streaming is status', IsAssistantProgressStatus(AssistantPhaseStreaming));
  Check('running is status', IsAssistantProgressStatus(AssistantPhaseRunning));
  Check('steering is status', IsAssistantProgressStatus(AssistantPhaseSteering));
  Check('connecting is status', IsAssistantProgressStatus(AssistantPhaseConnecting));
  Check('old first token is status', IsAssistantProgressStatus('Waiting for first token…'));
  Check('model wait is status', IsAssistantProgressStatus('Waiting'));
  Check('old model wait is status', IsAssistantProgressStatus('Waiting for model…'));
  Check('old tools is status', IsAssistantProgressStatus('Running tools…'));
  Check('old steer is status', IsAssistantProgressStatus('Steering at next model gap…'));
  Check('ascii dots are not status', Not IsAssistantProgressStatus('Waiting...'));
  Check('running phase paints itself', AssistantProgressPhase(AssistantPhaseRunning) = AssistantPhaseRunning);
  Check('connecting phase paints itself', AssistantProgressPhase(AssistantPhaseConnecting) = AssistantPhaseConnecting);
  Check('sentence paints as waiting', AssistantProgressPhase('Waiting for credits.') = AssistantPhaseWaiting);
  Check('empty phase paints as waiting', AssistantProgressPhase('') = AssistantPhaseWaiting);
  Check('reconnect sentence is connecting', AssistantRecoveryStatusPhase('Connection lost. Waiting to reconnect.', Phase) And
    (Phase = AssistantPhaseConnecting));
  Check('credit sentence is waiting', AssistantRecoveryStatusPhase(
    'Out of credits. Waiting for credits. Retry at 2026-01-01 00:00.', Phase) And (Phase = AssistantPhaseWaiting));
  Check('resume sentence returns to waiting', AssistantRecoveryStatusPhase('Resuming the call.', Phase) And
    (Phase = AssistantPhaseWaiting));
  Check('http retry is connecting', AssistantRecoveryStatusPhase('Retrying the HTTP round.', Phase) And
    (Phase = AssistantPhaseConnecting));
  Check('tool retry is running', AssistantRecoveryStatusPhase('Retrying the read-only tool.', Phase) And
    (Phase = AssistantPhaseRunning));
  Check('hand back is waiting', AssistantRecoveryStatusPhase('Handing the tool error back to the model.', Phase) And
    (Phase = AssistantPhaseWaiting));
  Check('ignore note does not change phase', Not AssistantRecoveryStatusPhase('Ignoring a paint fault.', Phase));
  Check('plan stall does not become the phase', Not AssistantRecoveryStatusPhase(
    'The plan stopped with items still open. Waiting to reconnect.', Phase));
  Check('plan resume does not become the phase', Not AssistantRecoveryStatusPhase(
    'Resuming the call. The plan still has open items.', Phase));
  Check('http is error', Not IsAssistantProgressStatus('HTTP 400: invalid_grant'));
  Check('empty is error', Not IsAssistantProgressStatus(''));
  Check('access violation is error', Not IsAssistantProgressStatus('Access violation'));
End;

Procedure TestParseEventRoundTrip;
Var
  Event, Loaded: TAssistantEvent;
  Line: String;
Begin
  Event := Default(TAssistantEvent);
  Event.Kind := aekSubagentCompleted;
  Event.Phase := apTools;
  Event.ToolName := 'pascal-naming';
  Event.ToolId := 'sub_1';
  Event.Text := 'No F-prefix issues.';
  Event.Ok := True;
  Event.DurationMs := 1200;
  Event.LoopIndex := 1;
  Line := AssistantEventToJson(Event);
  Check('parse roundtrip', ParseAssistantEventJson(Line, Loaded));
  Check('parse kind', Loaded.Kind = aekSubagentCompleted);
  Check('parse tool', Loaded.ToolName = 'pascal-naming');
  Check('parse id', Loaded.ToolId = 'sub_1');
  Check('parse text', Pos('F-prefix', Loaded.Text) > 0);
  Check('parse duration', Loaded.DurationMs = 1200);
  Check('kind from name', AssistantEventKindFromName('loop_started') = aekLoopStarted);
  Check('unknown kind is error', AssistantEventKindFromName('nope') = aekError);
End;

Procedure TestEventsFileLoad;
Var
  Event: TAssistantEvent;
  Path: String;
  Events: TAssistantEventArray;
Begin
  Path := IncludeTrailingPathDelimiter(GetTempDir) + 'lazworkflow-replay-events.jsonl';
  DeleteFile(Path);
  Event := Default(TAssistantEvent);
  Event.Kind := aekTurnStarted;
  Event.Text := 'grok-4.5';
  Check('write start', AppendAssistantEvent(Path, Event));
  Event := Default(TAssistantEvent);
  Event.Kind := aekToolStarted;
  Event.ToolName := 'read_file';
  Event.ToolId := 'call_1';
  Event.Text := '{"path":"Foo.pas"}';
  Check('write tool', AppendAssistantEvent(Path, Event));
  Check('load events', LoadAssistantEventsFile(Path, Events));
  Check('load count', Length(Events) = 2);
  Check('load tool', (Length(Events) = 2) And (Events[1].Kind = aekToolStarted) And
    (Events[1].ToolId = 'call_1'));
  Check('relative path', Pos('events/', AssistantEventsRelativePath(
    '/proj/.assistant/events/a.jsonl', '/proj')) > 0);
  Check('absolute stays', AssistantEventsAbsolutePath('/tmp/x.jsonl', '/proj') = '/tmp/x.jsonl');
  DeleteFile(Path);
End;

Procedure TestJsonEscapeKeepsUnicodeScalars;
Var
  Escaped, Body: String;
  Items: TSamplerInputItemArray;
  Options: TSamplerRequestOptions;
Begin
  Check('quotes and slashes are escaped', JsonEscapeText('a"b\c') = 'a\"b\\c');
  Check('controls use a short escape', JsonEscapeText(#1) = '\u0001');
  Check('a utf-8 letter stays', JsonEscapeText(#$C3#$A9) = #$C3#$A9);
  Escaped := JsonEscapeText(#$A5);
  Check('a lone high byte is replaced', (Pos(#$A5, Escaped) = 0) And (Pos(#$EF#$BF#$BD, Escaped) > 0));
  Escaped := JsonEscapeText(#$ED#$A0#$80);
  Check('a utf-8 surrogate is replaced', Pos(#$ED#$A0#$80, Escaped) = 0);
  SetLength(Items, 1);
  Items[0] := SamplerInputFunctionOutput('call-1', 'plan '#$A5);
  Options := DefaultSamplerRequestOptions;
  Options.Model := 'grok-4';
  Body := BuildResponsesRequestJson(Items, Options);
  Check('function output omits the invalid byte', Pos(#$A5, Body) = 0);
End;

Procedure TestToolsFlatten;
Var
  Completions, Responses: String;
Begin
  Completions := '[{"type":"function","function":{"name":"read_file","description":"Read a file","parameters":{"type":"object"}}}]';
  Responses := CompletionsToolsToResponsesTools(Completions);
  Check('flat has name', (Pos('"name" : "read_file"', Responses) > 0) Or (Pos('"name":"read_file"', Responses) > 0));
  Check('flat has parameters', Pos('"parameters"', Responses) > 0);
  Check('flat is array', (Length(Responses) > 0) And (Responses[1] = '['));
End;

Procedure TestSharedTurnBoundary;
Var
  Events: TAssistantEventArray;
  Usage: TAssistantTurnUsage;
  InputTokens, OutputTokens, ReasoningTokens: Integer;
  HasReasoning: Boolean;
Begin
  SetLength(Events, 3);
  Events[0] := MakeAssistantEvent(aekToolStarted, apTools, '', 'read_file', 'call_1');
  Events[1] := MakeAssistantEvent(aekToolCompleted, apTools, 'ok', 'read_file', 'call_1');
  Events[2] := MakeAssistantEvent(aekTurnEnded, apStreaming, 'done', '', '');
  Check('tool completion follows its start', AssistantEventOrderPreserved(Events));
  Events[0] := MakeAssistantEvent(aekToolCompleted, apTools, 'ok', 'read_file', 'call_9');
  Check('a completion before its start is rejected', Not AssistantEventOrderPreserved(Events));
  Check('a finish after cancel is late', AssistantFinishIsLate(False));
  Check('a finish while sending is owned', Not AssistantFinishIsLate(True));
  Usage := Default(TAssistantTurnUsage);
  Usage.Reported := True;
  Usage.HasInput := True;
  Usage.HasOutput := True;
  Usage.HasReasoning := True;
  Usage.InputTokens := 21;
  Usage.OutputTokens := 8;
  Usage.ReasoningTokens := 3;
  Check('snapshot usage publishes for every runtime',
    AssistantUsageFromSnapshot(Usage, InputTokens, OutputTokens, ReasoningTokens, HasReasoning) And
    (InputTokens = 21) And (OutputTokens = 8) And (ReasoningTokens = 3) And HasReasoning);
  Usage := Default(TAssistantTurnUsage);
  Check('an empty snapshot publishes nothing',
    Not AssistantUsageFromSnapshot(Usage, InputTokens, OutputTokens, ReasoningTokens, HasReasoning));
End;

Begin
  FailCount := 0;
  TestSharedTurnBoundary;
  TestSteerBuffer;
  TestSteerEnvelope;
  TestEventJson;
  TestTurnEventLog;
  TestEventFile;
  TestParseToolCalls;
  TestParseEventRoundTrip;
  TestEventsFileLoad;
  TestProgressStatus;
  TestJsonEscapeKeepsUnicodeScalars;
  TestToolsFlatten;
  If FailCount = 0 Then
    Begin
      WriteLn('All AssistantEvents tests passed.');
      Halt(0);
    End
  Else
    Begin
      WriteLn(FailCount, ' AssistantEvents test(s) failed.');
      Halt(1);
    End;
End.
