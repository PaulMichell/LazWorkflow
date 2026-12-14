Program AssistantCodexClientTest;
{$mode objfpc}{$H+}
Uses {$IFDEF UNIX}cthreads,{$ENDIF} Interfaces, FileUtil, Classes, SysUtils, fpjson, jsonparser, fpimage, fpwritepng,
  {$IFDEF UNIX}BaseUnix, {$ENDIF}
  Forms, AssistantChatGPTTurn, AssistantTurnContracts, AssistantEvents, AssistantToolSpecs,
  AssistantCodexClient, AssistantCodexHandshake, AssistantCodexRun, AssistantToolBroker,
  AssistantConversation, AssistantCodexAccount, AssistantCodexProfile, AssistantCodexQualification, AssistantImages, AssistantCodexContext;

{$IFDEF WINDOWS}
Function SetEnvironmentVariableW(Name, Value: PWideChar): LongBool; StdCall; External 'kernel32' Name 'SetEnvironmentVariableW';
{$ENDIF}

Function AssignContinueMode(Const Value: String): Boolean;
{$IFDEF WINDOWS}
Var
  WideName, WideValue: UnicodeString;
{$ENDIF}
Begin
  {$IFDEF WINDOWS}
  WideName := 'LAZ_TEST_CODEX_CONTINUE';
  WideValue := UnicodeString(Value);
  Result := SetEnvironmentVariableW(PWideChar(WideName), PWideChar(WideValue));
  {$ELSE}
  Result := fpsetenv('LAZ_TEST_CODEX_CONTINUE', PChar(Value), 1) = 0;
  {$ENDIF}
End;

Type
  TRunReaper = Class(TThread)
    Run: TAssistantCodexRun;
    Started, Reaped: LongInt;
    Procedure Execute; Override;
  End;
  TMemoryWorkspace = Class(TAssistantWorkspaceAdapter)
  Public
    Reads: Integer;
    Reaper: TRunReaper;
    ReaperWaited, WorkerStopped: Boolean;
    Function Identity: String; Override;
    Function ReadBuffer(Const Path: String; Out CanonicalPath, Text, ErrorText: String): Boolean; Override;
    Function ReplaceBuffer(Const Path, ExpectedText, NewText: String; Out ErrorText: String): Boolean; Override;
    Function SaveBuffer(Const Path, ExpectedText: String; Out ErrorText: String): Boolean; Override;
    Function Describe: String; Override;
  End;
Procedure TRunReaper.Execute;
Begin InterlockedExchange(Started, 1); Run.Free; InterlockedExchange(Reaped, 1); End;
Function TMemoryWorkspace.Identity: String;
Begin Result := 'project-test'; End;
Function TMemoryWorkspace.ReadBuffer(Const Path: String; Out CanonicalPath, Text, ErrorText: String): Boolean;
Var Deadline: QWord;
Begin
  Inc(Reads); CanonicalPath := Path; Text := 'unsaved IDE contents'; ErrorText := ''; Result := True;
  If Assigned(Reaper) Then
    Begin
      Reaper.Run.Cancel; Deadline := GetTickCount64 + 5000;
      While Not Reaper.Run.Snapshot.Done And (GetTickCount64 < Deadline) Do Sleep(1);
      WorkerStopped := Reaper.Run.Snapshot.Done;
      Reaper.Start;
      While (InterlockedCompareExchange(Reaper.Started, 0, 0) = 0) And (GetTickCount64 < Deadline) Do Sleep(1);
      Sleep(30);
      ReaperWaited := InterlockedCompareExchange(Reaper.Reaped, 0, 0) = 0;
    End;
End;
Function TMemoryWorkspace.ReplaceBuffer(Const Path, ExpectedText, NewText: String; Out ErrorText: String): Boolean;
Begin ErrorText := 'Test is read-only'; Result := False; End;
Function TMemoryWorkspace.SaveBuffer(Const Path, ExpectedText: String; Out ErrorText: String): Boolean;
Begin ErrorText := 'Test is read-only'; Result := False; End;
Function TMemoryWorkspace.Describe: String;
Begin Result := 'test project'; End;
Procedure Check(Const Name: String; OK: Boolean);
Begin
  If Not OK Then Begin WriteLn('FAIL ', Name); Halt(1); End;
  WriteLn('ok   ', Name);
End;
Procedure Send(Const Line: String);
Begin WriteLn(Line); Flush(Output); End;
Procedure ImageEvent(Const Method, Encoded, Artifact: String);
Var
  Root, Params, Item: TJSONObject;
Begin
  Item := TJSONObject.Create(['id', 'image-1', 'type', 'imageGeneration']);
  Params := TJSONObject.Create(['threadId', 'thread-1', 'turnId', 'turn-1', 'item', Item]);
  Root := TJSONObject.Create(['method', Method, 'params', Params]);
  Try
    If Method = 'item/completed' Then
      Begin
        Item.Add('status', 'completed');
        Item.Add('result', Encoded);
        Item.Add('savedPath', Artifact);
      End;
    Send(Root.AsJSON);
  Finally
    Root.Free;
  End;
End;

Const
  TinyPNG = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==';

Procedure FakeRuntime;
Var Line, Method, Id, Prompt, SecondText, ToolHeld, DynamicTools: String; Data: TJSONData; Obj, Params: TJSONObject;
  I, UsageSample, TurnStarts, ThreadStarts: Integer; AppsDisabled: Boolean;
Begin
  AppsDisabled := False;
  TurnStarts := 0;
  ThreadStarts := 0;
  ToolHeld := '';
  For I := 2 To ParamCount Do
    If (ParamStr(I - 1) = '-c') And (ParamStr(I) = 'features.apps=false') Then AppsDisabled := True;
  While Not EOF(Input) Do
    Begin
      ReadLn(Line); Data := GetJSON(Line);
      Try
        Obj := TJSONObject(Data); Method := Obj.Get('method', '');
        If Not Assigned(Obj.Find('id')) Then Continue;
        Id := Obj.Find('id').AsJSON;
        If Method = 'initialize' Then Send('{"id":' + Id + ',"result":{"userAgent":"codex/0.153.0"}}')
        Else If Method = 'account/read' Then Send('{"id":' + Id + ',"result":{"account":{"type":"chatgpt"},"requiresOpenaiAuth":true}}')
        Else If Method = 'thread/start' Then
          Begin
            Inc(ThreadStarts);
            DynamicTools := '';
            If Assigned(Obj.FindPath('params.dynamicTools')) Then DynamicTools := Obj.FindPath('params.dynamicTools').AsJSON;
            If (ThreadStarts > 1) And (GetEnvironmentVariable('LAZ_TEST_CODEX_CONTINUE') <> '') Then Halt(8);
            Params := TJSONObject(Obj.Find('params'));
            If (Params.Get('permissions', '') <> 'lazarus_ide') Or
              Assigned(Params.Find('sandbox')) Or
              (Params.Get('modelProvider', '') <> 'openai') Then Halt(2);
            Send('{"id":' + Id + ',"result":{"modelProvider":"openai","model":"codex-served","approvalPolicy":"on-request",' +
      '"sandbox":{"type":"readOnly","networkAccess":false},"thread":{"id":"thread-1"}}}');
          End
        Else If Method = 'mcpServerStatus/list' Then
          Begin
            If GetEnvironmentVariable('LAZ_TEST_EXTERNAL_MCP') = '1' Then
              Send('{"id":' + Id + ',"result":{"data":[{"name":"external"}],"nextCursor":null}}')
            Else If Not AppsDisabled Then
              { Real signed-in runtimes expose this server by default. }
              Send('{"id":' + Id + ',"result":{"data":[{"name":"codex_apps","tools":{"connector_tool":{}}}],"nextCursor":null}}')
            Else Send('{"id":' + Id + ',"result":{"data":[],"nextCursor":null}}');
          End
        Else If Method = 'model/list' Then
          Begin
            If Assigned(Data.FindPath('params.cursor')) Then
              Send('{"id":' + Id + ',"result":{"data":[{"id":"second-model"}],"nextCursor":null}}')
            Else Send('{"id":' + Id + ',"result":{"data":[{"id":"test-model","supportedReasoningEfforts":[{"reasoningEffort":"high"}]}],"nextCursor":"page-two"}}');
          End
        Else If Method = 'turn/start' Then
          Begin
            Params := TJSONObject(Obj.Find('params'));
            If (Params.Get('permissions', '') <> 'lazarus_ide') Or
              Assigned(Params.Find('sandboxPolicy')) Then
              Begin
                Send('{"id":' + Id + ',"error":{"code":-32600,"message":"Use named permissions for restricted reads"}}');
                Continue;
              End;
            If Params.Get('summary', '') <> 'auto' Then Halt(3);
            Prompt := '';
            If Assigned(Params.Find('input')) And (Params.Find('input') Is TJSONArray) Then
              For I := 0 To TJSONArray(Params.Find('input')).Count - 1 Do
                If (TJSONArray(Params.Find('input')).Items[I] Is TJSONObject) And
                  (TJSONObject(TJSONArray(Params.Find('input')).Items[I]).Get('type', '') = 'text') Then
                  Prompt := TJSONObject(TJSONArray(Params.Find('input')).Items[I]).Get('text', '');
            If Pos('matrix-', Prompt) = 1 Then
              Begin
                If Length(Line) - Length(StringReplace(Line, Prompt, '', [rfReplaceAll])) <> Length(Prompt) Then Halt(21);
                If Prompt = 'matrix-chat' Then
                  Begin
                    If Pos('"name"', DynamicTools) > 0 Then Halt(22);
                  End
                Else If Prompt = 'matrix-inspect' Then
                  Begin
                    If Pos('"read_file"', DynamicTools) = 0 Then Halt(23);
                  End
                Else If Prompt = 'matrix-build' Then
                  Begin
                    If Pos('"write_file"', DynamicTools) = 0 Then Halt(24);
                  End
                Else If Pos('"write_markdown"', DynamicTools) = 0 Then Halt(25);
              End;
            If (TurnStarts > 0) And (GetEnvironmentVariable('LAZ_TEST_CODEX_CONTINUE') <> '') Then
              Begin
                If GetEnvironmentVariable('LAZ_TEST_CODEX_CONTINUE') = 'reject' Then
                  Begin
                    Send('{"id":' + Id + ',"error":{"code":-32600,"message":"turn rejected before start"}}');
                    Continue;
                  End;
                If GetEnvironmentVariable('LAZ_TEST_CODEX_CONTINUE') = 'drop' Then
                  Begin
                    Send('{"id":' + Id + ',"result":{"turn":{"id":"turn-2","status":"inProgress"}}}');
                    Halt(0);
                  End;
                If (Pos('FIRST_SECRET', Line) > 0) Or (Pos('localImage', Line) > 0) Or
                  (Pos('PRIOR_TOOL_SECRET', Line) > 0) Or
                  ((ToolHeld <> '') And (Pos(ToolHeld, Line) > 0)) Or
                  (Params.Get('threadId', '') <> 'thread-1') Or
                  ((GetEnvironmentVariable('LAZ_TEST_CODEX_CONTINUE') = 'context') And (Prompt <> 'second-only')) Then
                  SecondText := 'replayed'
                Else
                  SecondText := 'continued';
                Send('{"id":' + Id + ',"result":{"turn":{"id":"turn-2","status":"inProgress"}}}');
                Send('{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","delta":"STALE"}}');
                Send('{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-2","delta":"' + SecondText + '"}}');
                Send('{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-2","status":"completed"}}}');
                Inc(TurnStarts);
                Continue;
              End;
            Inc(TurnStarts);
            If (GetEnvironmentVariable('LAZ_TEST_CODEX_CONTINUE') = 'context') And (Prompt = 'FIRST_SECRET') Then
              Begin
                If Pos('localImage', Line) = 0 Then Halt(9);
                Send('{"id":' + Id + ',"result":{"turn":{"id":"turn-1","status":"inProgress"}}}');
                Send('{"id":"context-tool","method":"item/tool/call","params":{"threadId":"thread-1","turnId":"turn-1",' +
                  '"callId":"prior-tool","tool":"write_file","arguments":{"path":"PRIOR_TOOL_SECRET.pas","content":"held"}}}');
                Continue;
              End;
            If ((GetEnvironmentVariable('LAZ_TEST_CODEX_CONTINUE') <> '') And (Prompt = 'FIRST_SECRET')) Or (Pos('matrix-', Prompt) = 1) Then
              Begin
                Send('{"id":' + Id + ',"result":{"turn":{"id":"turn-1","status":"inProgress"}}}');
                Send('{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","delta":"first"}}');
                Send('{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","status":"completed"}}}');
                Continue;
              End;
            If (Prompt = 'normal') And (Params.Get('effort', '') <> 'high') Then Halt(4);
            If (Prompt <> 'normal') And Assigned(Params.Find('effort')) Then Halt(5);
            Send('{"id":' + Id + ',"result":{"turn":{"id":"turn-1","status":"inProgress"}}}');
            If Prompt = 'authchange' Then
              Begin Send('{"method":"account/updated","params":{"authMode":"apikey"}}'); Continue; End;
            If Prompt = 'disconnect' Then
              Begin
                Send('{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","delta":"Partial"}}');
                Send('{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","status":"failed","error":{"message":"stream disconnected"}}}}');
                Continue;
              End;
            If Pos('image-', Prompt) = 1 Then
              Begin
                Send('{"id":"image-request","method":"item/tool/call","params":{"threadId":"thread-1","turnId":"turn-1",' +
                  '"callId":"reserve","tool":"write_image","arguments":{"path":"dot.png","prompt":"dot"}}}');
                Continue;
              End;
            If Prompt = 'hang' Then Continue;
            If Prompt = 'finalonly' Then
              Begin
                Send('{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"id":"answer-1","type":"agentMessage","text":"Final answer"}}}');
                Send('{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"id":"answer-1","type":"agentMessage","text":"Final answer"}}}');
                Send('{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"id":"answer-2","type":"agentMessage","text":"Second paragraph"}}}');
                Send('{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","status":"completed"}}}');
                Continue;
              End;
            Send('{"method":"item/reasoning/summaryTextDelta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"reason-1","summaryIndex":0,"delta":"Checking **"}}');
            Send('{"method":"item/reasoning/summaryTextDelta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"reason-1","summaryIndex":0,"delta":"buffers**"}}');
            Send('{"method":"item/reasoning/summaryTextDelta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"reason-1","summaryIndex":1,"delta":"Then dependencies"}}');
            Send('{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"id":"reason-1","type":"reasoning","summary":["Checking **buffers**","Then dependencies"],"content":[]}}}');
            Send('{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"id":"reason-2","type":"reasoning","summary":["Final-only summary"],"content":[]}}}');
            Send('{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"id":"reason-2","type":"reasoning","summary":["Final-only summary"],"content":[]}}}');
            Send('{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","delta":"**"}}');
            Send('{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","delta":"text"}}');
            Send('{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","delta":"**"}}');
            Send('{"id":"tool-request","method":"item/tool/call","params":{"threadId":"thread-1","turnId":"turn-1","callId":"call-1","tool":"read_file","arguments":{"path":"test.pas"}}}');
            If Prompt = 'duplicate' Then
              Send('{"id":"tool-request-2","method":"item/tool/call","params":{"threadId":"thread-1","turnId":"turn-1","callId":"call-1","tool":"read_file","arguments":{}}}');
          End
        Else If Method = 'turn/interrupt' Then
          Begin
            If Prompt = 'image-cancel' Then ImageEvent('item/completed', TinyPNG, '');
            Send('{"id":' + Id + ',"result":{}}');
            Send('{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","status":"interrupted"}}}');
          End
        Else If Id = '"image-request"' Then
          Begin
            ImageEvent('item/started', '', '');
            If Prompt = 'image-malformed' Then ImageEvent('item/completed', '!!!!', '')
            Else If Prompt = 'image-escape' Then ImageEvent('item/completed', '', GetEnvironmentVariable('CODEX_HOME') + PathDelim + 'tiny.png')
            Else If Prompt = 'image-file' Then ImageEvent('item/completed', '', GetEnvironmentVariable('CODEX_HOME') +
              PathDelim + 'generated_images' + PathDelim + 'thread-1' + PathDelim + 'tiny.png')
            Else If Prompt = 'image-large' Then
              Begin
                { JSON whitespace takes a valid PNG response beyond both ordinary receive limits. }
                Write(StringOfChar(' ', 5*1024*1024));
                ImageEvent('item/completed', TinyPNG, '');
              End
            Else If Prompt = 'image-oversize' Then ImageEvent('item/completed', StringOfChar('A', 12*1024*1024), '')
            Else If Prompt = 'image-cancel' Then Continue
            Else ImageEvent('item/completed', TinyPNG, '');
            If Prompt = 'image-duplicate' Then ImageEvent('item/completed', '!!!!', '');
            Send('{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","status":"completed"}}}');
          End
        Else If Id = '"context-tool"' Then
          Begin
            ToolHeld := '';
            If Assigned(Obj.FindPath('result.contentItems[0].text')) Then
              ToolHeld := Obj.FindPath('result.contentItems[0].text').AsString;
            If Length(ToolHeld) < 8 Then Halt(10);
            Send('{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","delta":"first"}}');
            Send('{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","status":"completed"}}}');
          End
        Else If Id = '"tool-request-2"' Then
          Begin
            If Obj.FindPath('result.success').AsBoolean Then Halt(2);
          End
        Else If (Method = '') And Assigned(Obj.Find('result')) Then
          Begin
            If (Prompt = 'drop-after-tool') Or (Prompt = 'exit-after-tool') Then
              Begin
                If (Id <> '"tool-request"') Or Not Assigned(Obj.FindPath('result.contentItems[0].text')) Or
                  (Obj.FindPath('result.contentItems[0].text').AsString <> 'gateway result') Then Halt(12);
                If Prompt = 'exit-after-tool' Then Halt(0);
                Send('{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","status":"failed",' +
                  '"error":{"message":"stream disconnected"}}}}');
                Continue;
              End;
            For UsageSample := 1 To 2 Do
              Send('{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":' +
                '{"modelContextWindow":200000,"last":{"totalTokens":50000},"total":{"totalTokens":900000}}}}');
            Send('{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"previous-turn","tokenUsage":' +
              '{"modelContextWindow":1,"last":{"totalTokens":1},"total":{"totalTokens":850000}}}}');
            Send('{"method":"thread/tokenUsage/updated","params":{"threadId":"other-thread","tokenUsage":' +
              '{"modelContextWindow":1,"last":{"totalTokens":1}}}}');
            Send('{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","status":"completed"}}}');
          End;
      Finally Data.Free; End;
    End;
End;
Type
  TChatGPTFixture = Class(TInterfacedObject, IAssistantTurnEvents, IAssistantTurnTools)
    Calls, Finished: Integer;
    LastRun, LastCall, Stream: String;
    State: TAssistantTurnSnapshot;
    Procedure Publish(Const RunId: String; Const Event: TAssistantEvent);
    Procedure Finish(Const RunId: String; Const Snapshot: TAssistantTurnSnapshot);
    Function Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
  End;

Procedure TChatGPTFixture.Publish(Const RunId: String; Const Event: TAssistantEvent);
Begin
  If Event.Kind = aekContentDelta Then Stream += Event.Text;
End;

Procedure TChatGPTFixture.Finish(Const RunId: String; Const Snapshot: TAssistantTurnSnapshot);
Begin
  Inc(Finished);
  LastRun := RunId;
  State := Snapshot;
End;

Function TChatGPTFixture.Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
Begin
  Inc(Calls);
  LastCall := RunId + '/' + CallId;
  Result := (ToolName = 'read_file') And (Pos('test.pas', ArgumentsJSON) > 0);
  If Result Then Output := 'gateway result' Else Output := 'unexpected request';
End;

Procedure TestChatGPTAdapter;
Var
  Fixture: TChatGPTFixture;
  Sink: IAssistantTurnEvents;
  Backend: IAssistantTurnBackend;
  Binding: TCodexThreadBinding;
  Value: TAssistantTurnInput;
  TestMode: TAssistantMode;
  Marker: String;

  Procedure ExpectUnavailable(Const Reason: String);
  Var
    Failure: String;
  Begin
    Failure := '';
    Backend := CreateAssistantTurnBackend('codex', Sink, Fixture);
    Try
      Backend.Start(TAssistantTurnRequest.Create(Value));
    Except
      On Error: EAssistantTurnUnavailable Do Failure := Error.Message;
    End;
    Backend := Nil;
    Check(Reason, Failure = 'ChatGPT ' + Reason + '.');
  End;

  Procedure RunTurn(Const Id, Prompt: String; Resume, Interrupt: Boolean);
  Var
    Deadline: QWord;
    Before: Integer;
  Begin
    Before := Fixture.Finished;
    Fixture.Stream := '';
    Backend := CreateAssistantTurnBackend('codex', Sink, Fixture);
    Value.RunId := Id;
    Value.ModelInput := Prompt;
    If Resume Then Backend.Resume(TAssistantTurnRequest.Create(Value))
    Else Backend.Start(TAssistantTurnRequest.Create(Value));
    Deadline := GetTickCount64 + 8000;
    Repeat
      Application.ProcessMessages;
      If Interrupt And (GetTickCount64 + 7400 >= Deadline) Then Backend.Cancel(Id);
      Sleep(5);
    Until (Fixture.Finished > Before) Or (GetTickCount64 > Deadline);
    Check(Id + ' finishes once', (Fixture.Finished = Before + 1) And (Fixture.LastRun = Id) And Fixture.State.Done);
    Backend := Nil;
  End;

Begin
  Fixture := TChatGPTFixture.Create;
  Sink := Fixture;
  Value := Default(TAssistantTurnInput);
  Value.Model := 'test-model';
  Value.Mode := amInspect;
  Value.Target := 'fixture';
  Value.ConversationId := 'conversation';
  SetLength(Value.Tools, 1);
  Check('fixture read tool', FindAssistantToolSpec('read_file', Value.Tools[0]));
  Binding := EmptyCodexThreadBinding;
  Binding.Runtime := ParamStr(0);
  Binding.WorkingDirectory := ExtractFilePath(ParamStr(0));
  Binding.Model := Value.Model;
  Value.RunId := 'startup';
  Binding.TargetIdentity := 'before-restore';
  ConfigureChatGPT(Binding, Fixture);
  ExpectUnavailable('target does not match the active connection');
  Binding.TargetIdentity := Value.Target;
  ConfigureChatGPT(Binding, Fixture);
  Value.Model := 'other';
  ExpectUnavailable('model does not match the active connection');
  Value.Model := Binding.Model;
  Value.RunId := '';
  ExpectUnavailable('run identifier is missing');
  Value.RunId := 'startup';
  Value.ConversationId := '';
  ExpectUnavailable('conversation identifier is missing');
  Value.ConversationId := 'conversation';
  ReleaseChatGPTConnection(Nil);
  AssignContinueMode('ok');
  Try
    Value.PromptOrigin := poHarness;
    RunTurn('first-run', 'FIRST_SECRET', False, False);
    Check('generated Codex prompt', (Length(Fixture.State.PromptOrigins) = 1) And (Fixture.State.PromptOrigins[0] = poHarness));
    Value.PromptOrigin := poManual;
    Check('adapter streams first turn', Fixture.Stream = 'first');
    Check('Codex records the thread model', Fixture.State.Attribution.ReportedModel = 'codex-served');
    RunTurn('next-run', 'second-only', True, False);
    Check('reused Codex thread accepts manual origin', (Length(Fixture.State.PromptOrigins) = 1) And (Fixture.State.PromptOrigins[0] = poManual));
    Check('adapter reuses live thread without stale output', (Fixture.State.Content = 'continued') And (Fixture.Stream = 'continued'));
    Value.Target := 'second-folder';
    ExpectUnavailable('target does not match the active connection');
    Binding.TargetIdentity := Value.Target;
    ConfigureChatGPT(Binding, Fixture);
    Value.PreferResume := True;
    RunTurn('switch-run', 'FIRST_SECRET', True, False);
    Check('changed target starts a fresh thread', Fixture.Stream = 'first');
    ReleaseChatGPTConnection(Fixture);
    ExpectUnavailable('runtime is missing');
    ConfigureChatGPT(Binding, Fixture);
    RunTurn('reconnect-run', 'FIRST_SECRET', True, False);
    Check('reconnect starts a fresh thread', Fixture.Stream = 'first');
    AssignContinueMode('');
    Value.PreferResume := False;
    RunTurn('tool-run', 'drop-after-tool', False, False);
    Check('gateway received one correlated call', (Fixture.Calls = 1) And (Fixture.LastCall = 'tool-run/call-1'));
    Check('replay refusal retains cause', Pos('network connection failed', Fixture.State.ErrorText) > 0);
    Check('disconnect after reply prevents replay', Not Fixture.State.ReplaySafe And (Pos('after a tool', Fixture.State.ErrorText) > 0));
    RunTurn('exit-run', 'exit-after-tool', False, False);
    Check('process exit after reply cannot repeat a tool', (Fixture.Calls = 2) And (Fixture.LastCall = 'exit-run/call-1') And
      Not Fixture.State.ReplaySafe And (Fixture.State.ErrorText <> ''));
    RunTurn('cancel-run', 'hang', False, True);
    Check('interruption stops the adapter', Fixture.State.ErrorText <> '');
    For TestMode := Low(TAssistantMode) To High(TAssistantMode) Do
      Begin
        Value.Mode := TestMode;
        Marker := 'matrix-' + AssistantModeToStr(TestMode);
        If TestMode = amChat Then Value.Tools := Nil
        Else
          Begin
            SetLength(Value.Tools, 1);
            Case TestMode Of
              amDocument, amPlan: Check(Marker, FindAssistantToolSpec('write_markdown', Value.Tools[0]));
              amBuild: Check(Marker, FindAssistantToolSpec('write_file', Value.Tools[0]));
            Else
              Check(Marker, FindAssistantToolSpec('read_file', Value.Tools[0]));
            End;
          End;
        RunTurn(Marker, Marker, False, False);
        Check(Marker + ' reply', (Fixture.Stream = 'first') And (Fixture.State.ErrorText = ''));
      End;
  Finally
    AssignContinueMode('');
    ConfigureChatGPT(EmptyCodexThreadBinding);
  End;
End;

Procedure TestCodexThreadBinding;
Var
  Left, Right: TCodexThreadBinding;
Begin
  Left := EmptyCodexThreadBinding;
  Right := Left;
  Check('empty bindings match', SameCodexThreadBinding(Left, Right) And CodexThreadIdentityMatches(Left, Right));
  Left.ConversationId := 'conversation-1';
  Left.ConnectionId := 'connection-1';
  Left.Runtime := 'codex';
  Left.Model := 'gpt';
  Left.Effort := 'medium';
  Left.Profile := 'profile';
  Left.WorkingDirectory := 'profile';
  Left.ProjectRoot := 'project';
  Left.Approval := 'ask';
  Left.TargetIdentity := 'target';
  Left.Mode := amBuild;
  Left.WriteScope := awsProject;
  Left.Instructions := 'harness';
  Left.ToolsJson := '[]';
  Right := Left;
  Check('full binding matches', SameCodexThreadBinding(Left, Right));
  Right.Instructions := 'other harness';
  Check('changed instructions block continuation but not identity', CodexThreadIdentityMatches(Left, Right) And
    Not SameCodexThreadBinding(Left, Right));
  Right := Left;
  Right.WorkingDirectory := 'other';
  Check('changed working directory blocks identity', Not CodexThreadIdentityMatches(Left, Right));
  Right := Left;
  Right.ToolsJson := '[{"name":"read_file"}]';
  Check('changed tool offer blocks continuation', Not SameCodexThreadBinding(Left, Right));
  Right := Left;
  Right.Approval := 'always';
  Check('changed approval blocks identity', Not CodexThreadIdentityMatches(Left, Right));
  Right := Left;
  Right.ConversationId := 'conversation-2';
  Check('changed conversation blocks identity', Not CodexThreadIdentityMatches(Left, Right));
  Right := Left;
  Right.Mode := amChat;
  Right.WriteScope := awsNone;
  Check('changed mode and scope block identity', Not CodexThreadIdentityMatches(Left, Right));
  Right := Left;
  Right.TargetIdentity := 'other-target';
  Check('changed target blocks identity', Not CodexThreadIdentityMatches(Left, Right));
  Check('rejected continuation is replaced only before side effects',
    CodexReplaceRejectedContinuation(True, True, False) And
    Not CodexReplaceRejectedContinuation(True, False, False) And
    Not CodexReplaceRejectedContinuation(False, True, False) And
    Not CodexReplaceRejectedContinuation(True, True, True));
End;
Procedure TestCodexContinuation(Const Mode: String);
Var
  Run: TAssistantCodexRun;
  Binding, Changed: TCodexThreadBinding;
  Snapshot: TCodexRunSnapshot;
  Settled: Boolean;
  Deadline: QWord;
  Procedure WaitCodex(Out SettledTurn: Boolean);
  Begin
    Deadline := GetTickCount64 + 8000;
    SettledTurn := False;
    Repeat
      Run.ServiceTool;
      Snapshot := Run.Snapshot;
      If Run.TakeSettledTurn Then
        Begin
          SettledTurn := True;
          Exit;
        End;
      Sleep(1);
    Until Snapshot.Done Or (GetTickCount64 >= Deadline);
  End;
Begin
  AssignContinueMode(Mode);
  Binding := EmptyCodexThreadBinding;
  Binding.ConversationId := 'conversation-1';
  Binding.TargetIdentity := 'target';
  Binding.Mode := amInspect;
  Binding.WriteScope := awsReadOnly;
  Run := TAssistantCodexRun.Create(ParamStr(0), GetTempDir, 'test-model', 'FIRST_SECRET', '[]', 'run', 8000);
  Try
    Run.BindForReuse(Binding);
    Run.Start;
    WaitCodex(Settled);
    Check(Mode + ' first turn parks on one thread', Settled And Not Snapshot.Done And (Snapshot.Content = 'first'));
    Check(Mode + ' compatible follow-up is queued', Run.BeginNextTurn('second-only', '', ''));
    WaitCodex(Settled);
    If Mode = 'ok' Then
      Begin
        Check(Mode + ' second turn keeps the thread and drops the recap', Settled And (Snapshot.Content = 'continued') And
          (Pos('STALE', Snapshot.Content) = 0) And (Pos('FIRST_SECRET', Snapshot.Content) = 0));
        Check(Mode + ' successful continuation is not a pre-start rejection', Not Run.ContinuationRejectedBeforeStart);
        Changed := Binding;
        Changed.TargetIdentity := 'other-target';
        Check(Mode + ' changed target blocks a parked continuation', Not Run.CanContinue(Changed) And Run.CanContinue(Binding));
        Changed := Binding;
        Changed.WriteScope := awsProject;
        Check(Mode + ' changed scope blocks a parked continuation', Not Run.CanContinue(Changed) And Run.CanContinue(Binding));
        Changed := Binding;
        Changed.Mode := amBuild;
        Check(Mode + ' changed mode blocks a parked continuation', Not Run.CanContinue(Changed) And Run.CanContinue(Binding));
        Changed := Binding;
        Changed.ConversationId := 'conversation-2';
        Check(Mode + ' changed conversation blocks a parked continuation', Not Run.CanContinue(Changed) And Run.CanContinue(Binding));
        Run.Cancel;
        WaitCodex(Settled);
        Check(Mode + ' cancel tears the session down', Snapshot.Done And Not Settled);
      End
    Else If Mode = 'reject' Then
      Begin
        Check(Mode + ' rejected continuation finishes', Snapshot.Done And Not Settled);
        Check(Mode + ' rejection happened before the turn started', Run.ContinuationRejectedBeforeStart);
      End
    Else
      Begin
        Check(Mode + ' process loss finishes the session', Snapshot.Done);
        Check(Mode + ' process loss is not a pre-start rejection', Not Run.ContinuationRejectedBeforeStart);
      End;
    Check(Mode + ' teardown refuses another turn', Snapshot.Done And Not Run.KeepsSession And
      Not Run.CanContinue(Binding) And Not Run.BeginNextTurn('after-teardown', '', ''));
  Finally
    Run.Free;
    AssignContinueMode('');
  End;
End;
Procedure TestContextUsage;
Var
  Data: TJSONData;
  Usage: TCodexContextUsage;
Begin
  Usage := EmptyCodexContextUsage;
  Check('unknown context has no percentage', Pos('%', CodexContextCaption(Usage, 123)) = 0);
  Data := GetJSON('{"modelContextWindow":200000,"last":{"totalTokens":50000,"inputTokens":48000,' +
    '"cachedInputTokens":40000,"outputTokens":2000,"reasoningOutputTokens":1000},"total":{"totalTokens":900000}}');
  Try
    Check('runtime context parses', ParseCodexContextUsage(Data, Usage));
    Check('percentage uses latest request, not cumulative usage', Pos('25', CodexContextCaption(Usage, 123)) > 0);
    Check('all runtime counters retained', (Usage.Last.InputTokens = 48000) And
      (Usage.Last.CachedInputTokens = 40000) And (Usage.Last.OutputTokens = 2000) And
      (Usage.Last.ReasoningOutputTokens = 1000) And (Usage.Total.TotalTokens = 900000));
    Check('details distinguish cumulative usage', Pos('not context occupancy', CodexContextDetails(Usage, 123)) > 0);
  Finally
    Data.Free;
  End;
  Data := GetJSON('{"modelContextWindow":null,"last":{"totalTokens":0,"inputTokens":-2,"outputTokens":"bad"}}');
  Try
    Check('nullable capacity parses', ParseCodexContextUsage(Data, Usage));
    Check('zero preserved and invalid counters unknown', (Usage.Last.TotalTokens = 0) And
      (Usage.ModelContextWindow = -1) And (Usage.Last.InputTokens = -1) And (Usage.Last.OutputTokens = -1));
    Check('unknown capacity never invents percentage', Pos('%', CodexContextCaption(Usage, 123)) = 0);
    Check('missing counters labelled', Pos('not reported', CodexContextDetails(Usage, 123)) > 0);
    Check('nonobject rejected', Not ParseCodexContextUsage(Nil, Usage));
  Finally
    Data.Free;
  End;
End;

Procedure TestDynamicTools;
Var
  Catalogue, Dynamic, Params: String;
  Data: TJSONData;
  Tool: TJSONObject;
Begin
  Catalogue := '[{"type":"function","function":{"name":"write_markdown","description":"Write the plan.",' +
    '"parameters":{"type":"object","properties":{"content":{"type":"string"}},"required":["content"]}}},' +
    '{"type":"function","function":{"name":"open_markdown","description":"Open the viewer.","parameters":{"type":"object"}}}]';
  Dynamic := CodexDynamicToolsFromCatalogue(Catalogue);
  Data := GetJSON(Dynamic);
  Try
    Check('converted two tools', TJSONArray(Data).Count = 2);
    Tool := TJSONObject(TJSONArray(Data)[0]);
    Check('name lifted', Tool.Get('name', '') = 'write_markdown');
    Check('description kept', Tool.Get('description', '') = 'Write the plan.');
    Check('parameters become inputSchema', Tool.Find('inputSchema').FindPath('properties.content.type').AsString = 'string');
    Check('no nested function wrapper', Tool.Find('function') = Nil);
  Finally
    Data.Free;
  End;
  Check('empty catalogue is an empty array', CodexDynamicToolsFromCatalogue('') = '[]');
  Check('empty array stays empty', CodexDynamicToolsFromCatalogue('[]') = '[]');
  Params := CodexThreadStartParams('/tmp', 'model', Dynamic, 'Use write_markdown.');
  Data := GetJSON(Params);
  Try
    Check('thread/start embeds write_markdown', Data.FindPath('dynamicTools[0].name').AsString = 'write_markdown');
    Check('thread/start embeds open_markdown', Data.FindPath('dynamicTools[1].name').AsString = 'open_markdown');
  Finally
    Data.Free;
  End;
  Check('thread/start uses the passed instructions', Pos('Use write_markdown.', Params) > 0);
  Check('thread/start has no lazarus tool essay', Pos('use the lazarus tools', LowerCase(Params)) = 0);
  Check('chat thread/start has an empty tool array', Pos('"dynamicTools":[]', CodexThreadStartParams('/tmp', 'model', '[]', 'chat')) > 0);
  Check('command approval is a decline', Pos('"decision":"decline"',
    CodexNativeApprovalReply('item/commandExecution/requestApproval', '"req-1"')) > 0);
  Check('file approval is a decline', Pos('"decision":"decline"',
    CodexNativeApprovalReply('item/fileChange/requestApproval', '7')) > 0);
  Check('permission approval grants nothing', (Pos('"permissions":{}',
    CodexNativeApprovalReply('item/permissions/requestApproval', '9')) > 0) And
    (Pos('"decision":"accept"', CodexNativeApprovalReply('item/permissions/requestApproval', '9')) = 0));
  Check('permission refusal uses a supported scope', Pos('"scope":"turn"',
    CodexNativeApprovalReply('item/permissions/requestApproval', '9')) > 0);
  Check('unknown approval has no guessed decision', Pos('"code":-32601',
    CodexNativeApprovalReply('item/future/requestApproval', '10')) > 0);
  Check('approval method is recognised', IsCodexApprovalRequest('item/fileChange/requestApproval'));
  Check('tool call is not an approval', Not IsCodexApprovalRequest('item/tool/call'));
End;

Procedure TestWorkerBridge;
Var Workspace: TMemoryWorkspace; Broker: TAssistantToolBroker; Run: TAssistantCodexRun;
  RunId, Profile: String; Snapshot: TCodexRunSnapshot; Deadline: QWord;
Begin
  Workspace := TMemoryWorkspace.Create;
  Broker := TAssistantToolBroker.Create(Workspace);
  Run := Nil;
  Profile := GetTempFileName;
  DeleteFile(Profile);
  Try
    RunId := Broker.BeginRun(awsReadOnly);
    Run := TAssistantCodexRun.Create(ParamStr(0), GetTempDir, 'test-model',
      'normal', Broker.ToolsJson, RunId, 3000, Profile, 'high');
    Run.Start;
    Deadline := GetTickCount64 + 5000;
    Repeat
      Run.ServiceTool;
      Snapshot := Run.Snapshot;
      Sleep(1);
    Until Snapshot.Done Or (GetTickCount64 >= Deadline);
    Check('worker run completes', Snapshot.Done And (Snapshot.State = crsCompleted));
    Check('first run creates its managed profile', FileExists(Profile + '/config.toml'));
    Check('worker does not dispatch broker tools', Workspace.Reads = 0);
    Check('worker streams answer snapshot', Snapshot.Content = '**text**');
    Check('worker publishes runtime context for the UI', Snapshot.ContextUsage.Reported And
      (Snapshot.ContextUsage.Last.TotalTokens = 50000) And (Snapshot.ContextUsage.Total.TotalTokens = 900000));
    Check('worker publishes reasoning for the UI', Pos('Final-only summary', Snapshot.Thinking) > 0);
    Run.Free; Run := Nil;
    RunId := Broker.BeginRun(awsReadOnly);
    Run := TAssistantCodexRun.Create(ParamStr(0), GetTempDir, 'test-model',
      'normal', Broker.ToolsJson, RunId, 3000, '', 'high');
    Run.Start; Run.Cancel; Broker.Cancel;
    Deadline := GetTickCount64 + 7000;
    Repeat Run.ServiceTool; Snapshot := Run.Snapshot; Sleep(1);
    Until Snapshot.Done Or (GetTickCount64 >= Deadline);
    Check('cancelled worker finishes', Snapshot.Done);
    Check('cancelled worker executes no IDE tools', Workspace.Reads = 0);
  Finally
    Run.Free; Broker.Free; Workspace.Free;
    DeleteFile(Profile + '/config.toml');
    RemoveDir(Profile);
  End;
End;
Procedure TestCancellationDuringTool;
Var Workspace: TMemoryWorkspace; Broker: TAssistantToolBroker; Run: TAssistantCodexRun;
  Snapshot: TCodexRunSnapshot; Deadline: QWord;
Begin
  Workspace := TMemoryWorkspace.Create; Broker := TAssistantToolBroker.Create(Workspace);
  Broker.BeginRun(awsReadOnly);
  Run := TAssistantCodexRun.Create(ParamStr(0), GetTempDir, 'test-model',
    'normal', Broker.ToolsJson, Broker.RunId, 3000, '', 'high');
  Try
    Run.Start; Deadline := GetTickCount64 + 5000;
    Repeat
      Run.ServiceTool;
      Snapshot := Run.Snapshot;
      Sleep(1);
    Until Snapshot.Done Or (GetTickCount64 >= Deadline);
    Check('rejected broker tool does not touch the workspace', Workspace.Reads = 0);
    Check('rejected tool run still finishes', Snapshot.Done);
  Finally Run.Free; Broker.Free; Workspace.Free; End;
End;
Procedure TestAccount;
Var Job: TAssistantCodexAccount; Value: TCodexAccountSnapshot;
  Profile: String; Deadline: QWord; Env: TStringList; Client: TAssistantCodexClient; Id: TGuid;
Begin
  CreateGUID(Id); Profile := GetTempDir + 'laz-codex-account-' + GUIDToString(Id);
  Job := TAssistantCodexAccount.Create(ParamStr(0), Profile, False);
  Try
    Job.Start; Deadline := GetTickCount64 + 5000;
    Repeat Value := Job.Snapshot; Sleep(1); Until Value.Done Or (GetTickCount64 >= Deadline);
    Check('account worker completes discovery without a model turn', Value.Done And
      (Value.State = ccsSubscriptionAuthenticated) And (Pos('test-model', Value.ModelsJson) > 0));
  Finally Job.Cancel; Job.Free; End;
  Env := TStringList.Create; Client := TAssistantCodexClient.Create(500);
  Try
    CodexProfileEnvironment(Profile, Env);
    Check('isolated home set', Env.Values['CODEX_HOME'] = Profile);
    Check('metered API keys absent', (Env.Values['OPENAI_API_KEY'] = '') And (Env.Values['CODEX_API_KEY'] = ''));
    Env.Values['LAZ_TEST_EXTERNAL_MCP'] := '1';
    Check('external tools test connects', Client.Connect(ParamStr(0), Profile, Env));
    Deadline := GetTickCount64 + 3000;
    Repeat Client.Pump; Sleep(1); Until (Client.State = crsReady) Or (GetTickCount64 >= Deadline);
    Check('thread blocked before isolation check', Not Client.StartThread(Profile, 'test-model', '[]'));
    Client.CheckToolIsolation;
    Deadline := GetTickCount64 + 3000;
    Repeat Client.Pump; Sleep(1); Until (Client.State = crsFailed) Or (GetTickCount64 >= Deadline);
    Check('external MCP configuration rejected', (Client.State = crsFailed) And Not Client.ToolIsolationChecked);
  Finally Client.Free; Env.Free; DeleteFile(Profile + '/config.toml'); RemoveDir(Profile); End;
End;
Function CodexFixturePath: String;
Var Dir, Probe: String;
Begin
  Dir := IncludeTrailingPathDelimiter(GetCurrentDir);
  Probe := Dir + 'Tests/Fixtures/CodexTurnStartParams.json';
  If FileExists(Probe) Then Exit(Probe);
  Dir := ExtractFilePath(ParamStr(0));
  While (Dir <> '') And (ExcludeTrailingPathDelimiter(Dir) <> Dir) Do
    Begin
      Probe := IncludeTrailingPathDelimiter(Dir) + 'Tests/Fixtures/CodexTurnStartParams.json';
      If FileExists(Probe) Then Exit(Probe);
      Dir := ExtractFilePath(ExcludeTrailingPathDelimiter(Dir));
    End;
  Result := '';
End;
Procedure AssertTextOnly(Const Name, Body: String);
Var Data: TJSONData; Input: TJSONData;
Begin
  Check(Name + ' has no local_image', (Pos('local_image', Body) = 0) And (Pos('localImage', Body) = 0));
  Check(Name + ' has no image item', Pos('"type":"image"', Body) = 0);
  Data := GetJSON(Body);
  Try
    Check(Name + ' is an object', Data Is TJSONObject);
    Input := TJSONObject(Data).Find('input');
    Check(Name + ' has one text item', (Input Is TJSONArray) And (TJSONArray(Input).Count = 1) And
      (TJSONObject(TJSONArray(Input).Items[0]).Get('type', '') = 'text'));
  Finally Data.Free; End;
End;
Function WriteTinyPng(Const Directory: String): Boolean;
Var
  Img: TFPMemoryImage;
  Writer: TFPWriterPNG;
Begin
  Result := False;
  Img := TFPMemoryImage.Create(1, 1);
  Writer := TFPWriterPNG.Create;
  Try
    Img.Colors[0, 0] := colRed;
    Img.SaveToFile(IncludeTrailingPathDelimiter(Directory) + 'tiny.png', Writer);
    Result := True;
  Finally
    Writer.Free;
    Img.Free;
  End;
End;
Procedure DeleteTree(Const Directory: String);
Var
  Info: TSearchRec;
  Child: String;
Begin
  If FindFirst(IncludeTrailingPathDelimiter(Directory) + '*', faAnyFile, Info) <> 0 Then
    Begin
      RemoveDir(Directory);
      Exit;
    End;
  Try
    Repeat
      If (Info.Name = '.') Or (Info.Name = '..') Then Continue;
      Child := IncludeTrailingPathDelimiter(Directory) + Info.Name;
      If (Info.Attr And faDirectory) <> 0 Then DeleteTree(Child)
      Else DeleteFile(Child);
    Until FindNext(Info) <> 0;
  Finally
    FindClose(Info);
  End;
  RemoveDir(Directory);
End;
Procedure TestCodexPreservedContext;
Var
  Run: TAssistantCodexRun;
  Binding: TCodexThreadBinding;
  Snapshot: TCodexRunSnapshot;
  Stored: TAssistantStoredImage;
  Refs: TAssistantImageRefArray;
  Settled: Boolean;
  Deadline: QWord;
  Root, ErrorText: String;
  Procedure WaitCodex(Out SettledTurn: Boolean);
  Begin
    Deadline := GetTickCount64 + 8000;
    SettledTurn := False;
    Repeat
      Run.ServiceTool;
      Snapshot := Run.Snapshot;
      If Run.TakeSettledTurn Then
        Begin
          SettledTurn := True;
          Exit;
        End;
      Sleep(1);
    Until Snapshot.Done Or (GetTickCount64 >= Deadline);
  End;
Begin
  AssignContinueMode('context');
  Root := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-codex-context-' + IntToStr(GetProcessID);
  ForceDirectories(Root);
  Run := Nil;
  Try
    Check('context image stored', WriteTinyPng(Root) And StoreAssistantImageFromFile(Root,
      IncludeTrailingPathDelimiter(Root) + 'tiny.png', Stored, ErrorText));
    SetLength(Refs, 1);
    Refs[0] := ImageRefFromStored(Stored);
    Binding := EmptyCodexThreadBinding;
    Binding.ConversationId := 'conversation-1';
    Binding.TargetIdentity := 'target';
    Binding.Mode := amInspect;
    Binding.WriteScope := awsReadOnly;
    Run := TAssistantCodexRun.Create(ParamStr(0), GetTempDir, 'test-model', 'FIRST_SECRET', '[]', 'run', 8000,
      '', '', '', amInspect, Root, AssistantImageRefsToJson(Refs));
    Run.BindForReuse(Binding);
    Run.Start;
    WaitCodex(Settled);
    Check('context first turn keeps the image and tool on the thread: ' + Snapshot.ErrorText,
      Settled And Not Snapshot.Done And (Snapshot.Content = 'first'));
    Check('context follow-up sends only the current text', Run.BeginNextTurn('second-only', '', ''));
    WaitCodex(Settled);
    Check('context second turn does not replay the image or tool: ' + Snapshot.Content,
      Settled And (Snapshot.Content = 'continued') And Not Run.ContinuationRejectedBeforeStart);
    Run.Cancel;
    WaitCodex(Settled);
    Check('context teardown drops the session', Snapshot.Done And Not Run.KeepsSession And
      Not Run.CanContinue(Binding) And Not Run.BeginNextTurn('after-teardown', '', ''));
  Finally
    If Assigned(Run) Then Run.Free;
    DeleteTree(Root);
    AssignContinueMode('');
  End;
End;
Procedure TestSharedImageWire;
Var
  Root, Built, ErrorText, FullPath: String;
  Stored: TAssistantStoredImage;
  Refs: TAssistantImageRefArray;
  Data, Input: TJSONData;
  Item: TJSONObject;
Begin
  Root := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-codex-image-' + IntToStr(GetProcessID);
  ForceDirectories(Root);
  Data := Nil;
  Try
    Check('unresolved image is not sent as text', Not CodexUserInputJson(Root, 'look',
      '[{"id":"missing","uploadPath":".assistant/images/missing.png"}]', Built, ErrorText));
    Check('unresolved image names the failure', Pos(AssistantImageSendFailedPrefix, ErrorText) > 0);
    Check('unresolved image has no body', Built = '');
    Check('text-only model refuses images', CodexModelImageInput(
      '{"data":[{"model":"gpt-text","inputModalities":["text"]}]}', 'gpt-text') = aiiAbsent);
    Check('vision model accepts images', CodexModelImageInput(
      '{"data":[{"model":"gpt-vision","inputModalities":["text","image"]}]}', 'gpt-vision') = aiiAccepted);
    Check('missing modalities allow images', CodexModelImageInput(
      '{"data":[{"model":"gpt-old"}]}', 'gpt-old') = aiiUnknown);
    Check('unknown model allows images', CodexModelImageInput(
      '{"data":[{"model":"gpt-vision","inputModalities":["text"]}]}', 'other') = aiiUnknown);
    Check('snake_case modalities accept images', CodexModelImageInput(
      '{"data":[{"id":"gpt-snake","input_modalities":["image"]}]}', 'gpt-snake') = aiiAccepted);
    Check('one pixel stored', WriteTinyPng(Root) And StoreAssistantImageFromFile(Root,
      IncludeTrailingPathDelimiter(Root) + 'tiny.png', Stored, ErrorText));
    SetLength(Refs, 1);
    Refs[0] := ImageRefFromStored(Stored);
    Check('shared upload file resolves', AssistantImageUploadFile(Root, Refs[0], FullPath, ErrorText) And
      (FullPath <> '') And (Pos('data:', FullPath) = 0));
    Check('codex input uses localImage', CodexUserInputJson(Root, 'See the note', AssistantImageRefsToJson(Refs),
      Built, ErrorText) And (ErrorText = ''));
    Check('localImage is the documented name', (Pos('"type":"localImage"', Built) > 0) And
      (Pos('local_image', Built) = 0) And (Pos('"type":"image"', Built) = 0) And (Pos('data:', Built) = 0));
    Data := GetJSON('{"input":' + Built + '}');
    Check('input is an object wrapper', Data Is TJSONObject);
    Input := TJSONObject(Data).Find('input');
    Check('image then text', (Input Is TJSONArray) And (TJSONArray(Input).Count = 2));
    If (Input Is TJSONArray) And (TJSONArray(Input).Count = 2) Then
      Begin
        Item := TJSONObject(TJSONArray(Input).Items[0]);
        Check('first item is localImage', Item.Get('type', '') = 'localImage');
        Check('path is absolute', Item.Get('path', '') = FullPath);
        Item := TJSONObject(TJSONArray(Input).Items[1]);
        Check('second item is the prompt', (Item.Get('type', '') = 'text') And (Item.Get('text', '') = 'See the note'));
      End;
  Finally
    Data.Free;
    DeleteTree(Root);
  End;
End;
Procedure TestTurnStartBody;
Var Lines: TStringList; Data: TJSONData; Obj: TJSONObject; Built, ErrorText: String; SteerClient: TAssistantCodexClient;
Begin
  Lines := TStringList.Create;
  Data := Nil;
  Try
    Check('turn/start fixture found', CodexFixturePath <> '');
    Lines.LoadFromFile(CodexFixturePath);
    Data := GetJSON(Lines.Text);
    Check('turn/start fixture is an object', Data Is TJSONObject);
    Obj := TJSONObject(Data);
    Built := CodexTurnStartParams(Obj.Get('threadId', ''), Obj.Get('prompt', ''), Obj.Get('effort', ''));
    Check('turn/start body matches fixture', Built = Obj.Get('withEffort', ''));
    AssertTextOnly('with effort', Built);
    Built := CodexTurnStartParams(Obj.Get('threadId', ''), Obj.Get('prompt', ''), '');
    Check('turn/start without effort matches fixture', Built = Obj.Get('withoutEffort', ''));
    AssertTextOnly('without effort', Built);
    Built := CodexTurnStartParams('thread-1', 'data:image/png;base64,AAAA', '');
    AssertTextOnly('data uri stays text', Built);
    Built := CodexTurnSteerParams('thread-1', 'turn-9', 'look at this');
    AssertTextOnly('turn/steer', Built);
    Check('turn/steer names the turn', Pos('"expectedTurnId":"turn-9"', Built) > 0);
    SteerClient := TAssistantCodexClient.Create(500);
    Try
      Check('steer does not invent an image from unresolved refs', Not SteerClient.Steer('look', '[{"id":"img1"}]'));
      Check('unresolved steer names the failure', Pos(AssistantImageSendFailedPrefix, SteerClient.LastError) > 0);
      Check('text steer has no image item', (Pos('"type":"image"', CodexTurnSteerParams('thread-1', 'turn-9', 'look')) = 0) And
        (Pos('"type":"image"', CodexTurnStartParams('thread-1', 'look', '')) = 0) And
        (Pos('localImage', CodexTurnStartParams('thread-1', 'look', '')) = 0));
    Finally SteerClient.Free; End;
    TestSharedImageWire;
    Check('empty attachments still build', CodexUserInputJson('', 'look', '', Built, ErrorText) And (ErrorText = '') And
      (Pos('"type":"text"', Built) > 0) And (Pos('localImage', Built) = 0));
  Finally Data.Free; Lines.Free; End;
End;
Var Client: TAssistantCodexClient; Tool: TCodexToolRequest; Deadline: QWord; VersionEnv: TStringList;
Procedure WaitState(State: TCodexRunState);
Begin
  Deadline := GetTickCount64 + 3000;
  Repeat Client.Pump; Sleep(1);
  Until (Client.State In [State, crsFailed]) Or (GetTickCount64 > Deadline);
  Check('state ' + IntToStr(Ord(State)) + ': ' + Client.LastError, Client.State = State);
End;
Procedure Start(Const Catalogue: String = '[]'; Environment: TStrings = Nil);
Begin
  Check('start client process', Client.Connect(ParamStr(0), GetTempDir, Environment));
  WaitState(crsReady);
  Check('subscription account required', Client.Authentication.State = ccsSubscriptionAuthenticated);
  Check('isolation check queued', Client.CheckToolIsolation);
  Deadline := GetTickCount64 + 3000;
  Repeat Client.Pump; Sleep(1); Until Client.ToolIsolationChecked Or (GetTickCount64 >= Deadline);
  Check('isolation verified', Client.ToolIsolationChecked);
  Check('thread queued', Client.StartThread(GetTempDir, 'test-model', Catalogue));
  WaitState(crsReady);
End;
Procedure TestImageEvent(Const CaseName: String);
Var
  Received: Boolean;
  Environment: TStringList;
  Profile, ThreadDirectory: String;
  Identifier: TGUID;
Begin
  CreateGUID(Identifier);
  Profile := ExtractFilePath(ExpandFileName(ParamStr(0))) + GUIDToString(Identifier);
  ThreadDirectory := Profile + PathDelim + 'generated_images' + PathDelim + 'thread-1';
  Environment := TStringList.Create;
  Try
    Check('create fixture profile', ForceDirectories(ThreadDirectory));
    If CaseName = 'image-escape' Then Check('valid PNG outside thread', WriteTinyPng(Profile));
    If CaseName = 'image-file' Then Check('valid PNG inside thread', WriteTinyPng(ThreadDirectory));
    CodexProfileEnvironment(Profile, Environment);
    Start('[{"name":"write_image","description":"Reserve PNG","inputSchema":{"type":"object"}}]', Environment);
  Finally
    Environment.Free;
  End;
  Check(CaseName + ' queued', Client.StartTurn(CaseName));
  Deadline := GetTickCount64 + 5000;
  Repeat
    Client.Pump;
    Received := Client.TakeTool(Tool);
    If Not Received Then Sleep(1);
  Until Received Or (GetTickCount64 >= Deadline);
  Check(CaseName + ' reservation', Received And (Tool.Tool = 'write_image') And (Tool.CallId = 'reserve'));
  Check(CaseName + ' decision sent', Client.CompleteTool(Tool.CallId, 'fixture decision', CaseName <> 'image-declined'));
  If CaseName = 'image-cancel' Then Client.Interrupt;
  Deadline := GetTickCount64 + 10000;
  Repeat Client.Pump; Sleep(1);
  Until (Client.State In [crsCompleted, crsFailed, crsWaitingReconnect]) Or (GetTickCount64 >= Deadline);
  If (CaseName = 'image-large') Or (CaseName = 'image-duplicate') Or (CaseName = 'image-file') Then
    Check(CaseName + ' accepts the expected PNG', (Client.State = crsCompleted) And (Client.CompletedImageCall = 'reserve') And
      (Client.GeneratedImage.Mime = 'image/png') And (Client.GeneratedImage.Width = 1) And (Client.GeneratedImageError = ''))
  Else
    Begin
      Check(CaseName + ' publishes no image or success text', (Length(Client.GeneratedImage.Bytes) = 0) And (Client.Content = ''));
      If (CaseName = 'image-malformed') Or (CaseName = 'image-escape') Then
        Check(CaseName + ' rejected at retrieval', (Client.CompletedImageCall = 'reserve') And (Client.GeneratedImageError <> ''))
      Else If CaseName = 'image-oversize' Then
        Check('oversized frame rejected', Client.State In [crsFailed, crsWaitingReconnect])
      Else Check(CaseName + ' completion ignored', (Client.CompletedImageCall = '') And (GetTickCount64 < Deadline));
    End;
  Client.Disconnect;
  DeleteTree(Profile);
End;

Procedure WriteSchemaFixture;
Var
  Directory, Source: String;
  I: Integer;
Begin
  Directory := '';
  For I := 1 To ParamCount - 1 Do
    If ParamStr(I) = '--out' Then Directory := ParamStr(I + 1);
  If Directory = '' Then Halt(1);
  If GetEnvironmentVariable('LAZ_TEST_CODEX_SCHEMA') = 'fail' Then Halt(1);
  Source := ExtractFilePath(ExpandFileName(ParamStr(0))) + 'codex-schema-fixtures';
  If Not CopyDirTree(Source, Directory, [cffCreateDestDirectory]) Then Halt(1);
  If GetEnvironmentVariable('LAZ_TEST_CODEX_SCHEMA') = 'missing' Then
    DeleteFile(IncludeTrailingPathDelimiter(Directory) + 'v2/LoginAccountResponse.json');
End;
{$IFDEF UNIX}
Function PaddedCodexRuntime: String;
Const
  PadBytes = 268435457;
Var
  Source, Dest: TFileStream;
  Buffer: Array[0..65535] Of Byte;
  Count: Integer;
  Marker: Byte;
Begin
  Result := '';
  Try
    Result := IncludeTrailingPathDelimiter(ExtractFilePath(ExpandFileName(ParamStr(0)))) + 'laz-codex-large-' + IntToStr(GetProcessID);
    Source := TFileStream.Create(ParamStr(0), fmOpenRead Or fmShareDenyNone);
    Try
      Dest := TFileStream.Create(Result, fmCreate);
      Try
        Repeat
          Count := Source.Read(Buffer, SizeOf(Buffer));
          If Count > 0 Then Dest.WriteBuffer(Buffer, Count);
        Until Count < SizeOf(Buffer);
        If Dest.Size < PadBytes Then
          Begin
            Dest.Seek(PadBytes - 1, soBeginning);
            Marker := 0;
            Dest.WriteBuffer(Marker, 1);
          End;
      Finally
        Dest.Free;
      End;
    Finally
      Source.Free;
    End;
    If fpChmod(Result, &755) <> 0 Then
      Begin
        DeleteFile(Result);
        Result := '';
      End;
  Except
    If Result <> '' Then DeleteFile(Result);
    Result := '';
  End;
End;
Procedure CheckLargeRuntime;
Var
  Runtime: String;
  Connected: Boolean;
Begin
  Runtime := PaddedCodexRuntime;
  Try
    If Runtime = '' Then
      Check('release larger than 256 MiB connects: could not prepare runtime', False)
    Else
      Begin
        Connected := Client.Connect(Runtime, GetTempDir, VersionEnv);
        Check('release larger than 256 MiB connects: ' + Client.LastError, Connected);
        Client.Disconnect;
      End;
  Finally
    If Runtime <> '' Then DeleteFile(Runtime);
  End;
End;
{$ENDIF}
Begin
  If ParamStr(1) = '--version' Then
    Begin
      If GetEnvironmentVariable('LAZ_TEST_CODEX_VERSION') <> '' Then WriteLn(GetEnvironmentVariable('LAZ_TEST_CODEX_VERSION'))
      Else WriteLn('codex-cli 0.167.0-alpha.3.2');
      Halt;
    End;
  If (ParamCount > 0) And (ParamStr(1) = 'app-server') Then
    Begin
      WriteSchemaFixture;
      Halt;
    End;
  If ParamCount > 0 Then Begin FakeRuntime; Halt; End;
  Check('copy schema fixtures', CopyDirTree(ExtractFilePath(CodexFixturePath) + 'CodexSchema',
    ExtractFilePath(ExpandFileName(ParamStr(0))) + 'codex-schema-fixtures', [cffCreateDestDirectory, cffOverwriteFile]));
  TestDynamicTools;
  TestTurnStartBody;
  TestCodexThreadBinding;
  TestChatGPTAdapter;
  TestCodexContinuation('ok');
  TestCodexContinuation('reject');
  TestCodexContinuation('drop');
  TestCodexPreservedContext;
  TestContextUsage;
  Client := TAssistantCodexClient.Create(500);
  Try
    TestImageEvent('image-duplicate');
    TestImageEvent('image-malformed');
    TestImageEvent('image-file');
    TestImageEvent('image-escape');
    TestImageEvent('image-cancel');
    TestImageEvent('image-declined');
    TestImageEvent('image-large');
    TestImageEvent('image-oversize');
    VersionEnv := TStringList.Create;
    Try
      ClearCodexQualificationCache;
      Check('release version shape accepted', CodexVersionIsRelease('codex-cli 0.160.0') And
        CodexVersionIsRelease('codex-cli 0.153.99'));
      Check('alpha and short versions rejected', (Not CodexVersionIsRelease('codex-cli 0.154.0-alpha.6.1')) And
        (Not CodexVersionIsRelease('codex-cli 0.160')) And (Not CodexVersionIsRelease('codex-cli 0.160.0 ')));
      CodexProfileEnvironment(GetTempDir, VersionEnv);
      VersionEnv.Values['LAZ_TEST_CODEX_VERSION'] := 'codex-cli 0.154.0-alpha.6.1';
      Check('compatible alpha runtime connects: ' + Client.LastError, Client.Connect(ParamStr(0), GetTempDir, VersionEnv));
      Client.Disconnect;
      ClearCodexQualificationCache;
      VersionEnv.Values['LAZ_TEST_CODEX_SCHEMA'] := 'missing';
      VersionEnv.Values['LAZ_TEST_CODEX_VERSION'] := 'codex-cli 0.160.0';
      Check('missing login schema preserves execution', Client.Connect(ParamStr(0), GetTempDir, VersionEnv));
      Check('missing login schema disables browser login', Client.Compatibility.Support[ccLogin] = csUnsupported);
      Client.Disconnect;
      ClearCodexQualificationCache;
      VersionEnv.Values['LAZ_TEST_CODEX_SCHEMA'] := '';
      VersionEnv.Values['LAZ_TEST_CODEX_VERSION'] := 'codex-cli 0.160.0';
      Check('current release connects', Client.Connect(ParamStr(0), GetTempDir, VersionEnv));
      Client.Disconnect;
      ClearCodexQualificationCache;
      VersionEnv.Values['LAZ_TEST_CODEX_VERSION'] := 'codex future build';
      Check('unrecognized version remains informational', Client.Connect(ParamStr(0), GetTempDir, VersionEnv));
      Client.Disconnect;
      ClearCodexQualificationCache;
      VersionEnv.Values['LAZ_TEST_CODEX_SCHEMA'] := 'fail';
      Check('missing schema blocks execution', Not Client.Connect(ParamStr(0), GetTempDir, VersionEnv));
      Check('missing schema permits stable account handshake', Client.Connect(ParamStr(0), GetTempDir, VersionEnv, True));
      WaitState(crsReady);
      Check('account-only mode cannot start thread', Not Client.StartThread(GetTempDir, 'test-model', '[]'));
      Client.Disconnect;
      VersionEnv.Values['LAZ_TEST_CODEX_SCHEMA'] := '';
      {$IFDEF UNIX}
      ClearCodexQualificationCache;
      CheckLargeRuntime;
      {$ENDIF}
      VersionEnv.Values['LAZ_TEST_CODEX_VERSION'] := 'codex-cli 0.153.4';
      Check('older release connects', Client.Connect(ParamStr(0), GetTempDir, VersionEnv));
      Client.Disconnect;
      VersionEnv.Values['LAZ_TEST_CODEX_VERSION'] := 'codex-cli 0.153.99';
      Check('unlisted release connects when schema matches', Client.Connect(ParamStr(0), GetTempDir, VersionEnv));
      Client.Disconnect;
    Finally VersionEnv.Free; End;
    Check('unauthenticated turn rejected', Not Client.StartTurn('test'));
    Start;
    Check('model discovery queued', Client.ListModels);
    Deadline := GetTickCount64 + 3000;
    Repeat Client.Pump; Sleep(1); Until (Client.ModelsJson <> '') Or (GetTickCount64 > Deadline);
    Check('model discovery received', Pos('test-model', Client.ModelsJson) > 0);
    Check('all model pages received', Pos('second-model', Client.ModelsJson) > 0);
    Check('current model and effort accepted', CodexModelSelectionValid(Client.ModelsJson, 'test-model', 'high'));
    Check('stale model rejected', Not CodexModelSelectionValid(Client.ModelsJson, 'removed-model', ''));
    Check('stale effort rejected', Not CodexModelSelectionValid(Client.ModelsJson, 'test-model', 'removed-effort'));
    Check('turn queued', Client.StartTurn('normal', 'high'));
    WaitState(crsRunning);
    Deadline := GetTickCount64 + 3000;
    Repeat Client.Pump; Sleep(1); Until Client.TakeTool(Tool) Or (GetTickCount64 > Deadline);
    Check('tool correlated', (Tool.CallId = 'call-1') And (Tool.TurnId = 'turn-1'));
    Check('streamed formatting intact', Client.Content = '**text**');
    Check('tool carries its exact preceding text', Tool.ContentBefore = '**text**');
    Check('reasoning sections and final-only summaries retained once', Client.Thinking =
      'Checking **buffers**' + LineEnding + LineEnding + 'Then dependencies' +
      LineEnding + LineEnding + 'Final-only summary');
    Check('tool preserves preceding reasoning', Tool.ThinkingBefore = Client.Thinking);
    Check('wrong tool completion refused', Not Client.CompleteTool('wrong', 'result', True));
    Check('escaped oversized tool result sent without disconnecting',
      Client.CompleteTool('call-1', StringOfChar(#9, 1100000) + 'é', True));
    Check('tool cannot complete twice', Not Client.CompleteTool('call-1', 'result', True));
    WaitState(crsCompleted);
    Check('thread usage notification correlated', Client.ContextUsage.Reported And
      (Client.ContextUsage.Last.TotalTokens = 50000) And (Client.ContextUsage.ModelContextWindow = 200000));
    Start;
    Check('new connection clears context usage', Not Client.ContextUsage.Reported);
    Client.StartTurn('finalonly'); WaitState(crsCompleted);
    Check('final-only messages retained once with paragraph separation',
      Client.Content = 'Final answer' + LineEnding + LineEnding + 'Second paragraph');
    Start; Client.StartTurn('duplicate'); WaitState(crsRunning);
    Deadline := GetTickCount64 + 3000;
    Repeat Client.Pump; Sleep(1); Until Client.TakeTool(Tool) Or (GetTickCount64 > Deadline);
    Check('original call survives duplicate', Client.CompleteTool('call-1', 'result', True));
    WaitState(crsCompleted);
    Start; Client.StartTurn('disconnect'); WaitState(crsWaitingReconnect);
    Check('interruption includes category and timing', (Pos('network connection failed', Client.Interruption) > 0) And
      (Pos('local, running, last message ', Client.Interruption) > 0));
    Check('resume on existing thread', Client.StartTurn('finalonly'));
    WaitState(crsCompleted);
    Check('partial output survives reconnect', Client.Content = 'Partial' + LineEnding + LineEnding +
      'Final answer' + LineEnding + LineEnding + 'Second paragraph');
    Start; Client.StartTurn('authchange'); WaitState(crsFailed);
    Check('authentication change stops run', Pos('authentication changed', Client.LastError) > 0);
    Start; Client.StartTurn('hang'); WaitState(crsRunning);
    Client.Interrupt; WaitState(crsCompleted);
    Check('cancelled tool cannot execute', Not Client.TakeTool(Tool));
  Finally Client.Free; End;
  TestWorkerBridge;
  TestCancellationDuringTool;
  TestAccount;
  WriteLn('All Codex client tests passed.');
End.
