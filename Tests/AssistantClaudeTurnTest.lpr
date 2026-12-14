Program AssistantClaudeTurnTest;

{ Managed Claude turn and loopback MCP integration (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads, BaseUnix,
  {$ENDIF}
  {$IFDEF WINDOWS}
  Windows,
  {$ENDIF}
  Interfaces, Forms, Classes, SysUtils, FileUtil, fpjson, jsonparser, fphttpclient, AssistantEvents,
  AssistantClaudeTurn, AssistantClaudeClient, AssistantConversation, AssistantTurnCoordinator, AssistantTurnContracts;

Type
  TGateway = Class(TInterfacedObject, IAssistantRunGateway)
    Calls, Terminals: Integer;
    LastCall: String;
    Procedure Revoke(Const RunId: String);
    Procedure CancelApprovals(Const RunId: String);
    Function Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
    Procedure Observe(Const Update: TAssistantTurnUpdate);
  End;

Procedure Check(Value: Boolean; Const Description: String);
Begin
  If Not Value Then Raise Exception.Create('FAIL ' + Description);
  WriteLn('ok   ', Description);
End;

Procedure TGateway.Revoke(Const RunId: String);
Begin
End;

Procedure TGateway.CancelApprovals(Const RunId: String);
Begin
End;

Function TGateway.Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
Begin
  Inc(Calls);
  LastCall := RunId + '/' + CallId + '/' + ToolName;
  Result := (GetCurrentThreadID = MainThreadID) And (Pos('example.pas', ArgumentsJSON) > 0);
  If Result Then Output := 'gateway-answer' Else Output := 'unexpected call';
End;

Procedure TGateway.Observe(Const Update: TAssistantTurnUpdate);
Begin
  If Update.Snapshot.Done Then Inc(Terminals);
End;

Function AskGateway(Const ConfigFile: String): Boolean;
Var
  Config: TJSONData;
  Client: TFPHTTPClient;
  Lines: TStringList;
  Reply: String;
Begin
  Lines := TStringList.Create;
  Client := TFPHTTPClient.Create(Nil);
  Config := Nil;
  Try
    Lines.LoadFromFile(ConfigFile);
    Config := GetJSON(Lines.Text);
    Client.AddHeader('Authorization', Config.FindPath('mcpServers.lazarus.headers.Authorization').AsString);
    Client.AddHeader('Content-Type', 'application/json');
    Client.AddHeader('Accept', 'application/json, text/event-stream');
    Client.IOTimeout := 5000;
    Client.RequestBody := TStringStream.Create('{"jsonrpc":"2.0","id":"fixture-call","method":"tools/call",' +
      '"params":{"name":"read_file","arguments":{"path":"example.pas"}}}');
    Reply := Client.Post(Config.FindPath('mcpServers.lazarus.url').AsString);
    Result := Pos('gateway-answer', Reply) > 0;
  Finally
    Client.RequestBody.Free;
    Client.RequestBody := Nil;
    Client.Free;
    Config.Free;
    Lines.Free;
  End;
End;

Procedure FakeClaude;
Var
  Index: Integer;
  ConfigFile, PromptFile, Previous, Line, Answer: String;
  Lines: TStringList;
Begin
  If ParamStr(1) = 'auth' Then
    Begin
      WriteLn('{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","subscriptionType":"pro"}');
      Exit;
    End;
  ConfigFile := '';
  PromptFile := '';
  Previous := '';
  For Index := 1 To ParamCount Do
    Begin
      If Pos('--mcp-config=', ParamStr(Index)) = 1 Then ConfigFile := Copy(ParamStr(Index), Length('--mcp-config=') + 1);
      If Pos(ClaudeSystemPromptFileOption, ParamStr(Index)) = 1 Then
        PromptFile := Copy(ParamStr(Index), Length(ClaudeSystemPromptFileOption) + 1);
      If ParamStr(Index) = '--resume' Then Previous := ParamStr(Index + 1);
    End;
  ReadLn(Line);
  Lines := TStringList.Create;
  Try
    Lines.Add(IntToStr(GetProcessID));
    Lines.Add(ConfigFile);
    Lines.Add(PromptFile);
    Lines.Add(Previous);
    Lines.Add(Line);
    If (Previous <> '') And (Pos('lost-session', Line) > 0) Then
      Lines.SaveToFile('missing.txt')
    Else
      Lines.SaveToFile('launch.txt');
  Finally
    Lines.Free;
  End;
  WriteLn('{"type":"user","isReplay":true,"message":{"role":"user","content":[{"type":"text","text":"received"}]}}');
  If (Pos('hold-open', Line) > 0) And (Pos('matrix-', Line) = 0) Then
    Begin
      Flush(Output);
      Sleep(30000);
      Exit;
    End;
  If (Previous <> '') And ((Pos('lost-session', Line) > 0) Or (Pos('unsafe-recovery', Line) > 0)) Then
    Begin
      If (Pos('unsafe-recovery', Line) > 0) And Not AskGateway(ConfigFile) Then Halt(14);
      WriteLn('{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["No conversation found"]}');
    End
  Else
    Begin
      If Previous = '' Then
        Begin
          If Not FileExists(PromptFile) Then Halt(11);
          Answer := 'fresh';
        End
      Else
        Begin
          If PromptFile <> '' Then Halt(12);
          Answer := 'resumed';
        End;
      If Pos('matrix-chat', LowerCase(Line)) > 0 Then
        Begin
          If ConfigFile <> '' Then Halt(15);
        End
      Else If Not AskGateway(ConfigFile) Then Halt(13);
      WriteLn('{"type":"assistant","message":{"model":"claude-served","content":[{"type":"text","text":"' + Answer + '"}]}}');
      WriteLn('{"type":"result","subtype":"success","is_error":false,"result":"' + Answer + '"}');
    End;
  Flush(Output);
  Sleep(30000);
End;

Function Exited(ProcessId: Integer): Boolean;
{$IFDEF WINDOWS}
Var
  ProcessHandle: THandle;
{$ENDIF}
Begin
  {$IFDEF WINDOWS}
  ProcessHandle := OpenProcess(SYNCHRONIZE, False, ProcessId);
  If ProcessHandle = 0 Then Exit(True);
  Try
    Result := WaitForSingleObject(ProcessHandle, 0) = WAIT_OBJECT_0;
  Finally
    CloseHandle(ProcessHandle);
  End;
  {$ELSE}
  Result := FpKill(ProcessId, 0) <> 0;
  {$ENDIF}
End;

Procedure Exercise;
Var
  Root, LogFile, Key, FirstId: String;
  History: TAssistantConversationStore;
  Controller: TAssistantTurnCoordinator;
  Gateway: TGateway;
  Owner: IAssistantRunGateway;
  Connection: TClaudeConnection;
  Value: TAssistantTurnInput;
  Options: TAssistantTurnOptions;
  Runtime: TClaudeRuntime;
  Settings: TClaudeTurnSettings;
  Failed: Boolean;
  TestMode: TAssistantMode;

  Procedure Run(Const Id, MessageText, Answer: String; Resume, Cancel: Boolean);
  Var
    Deadline: QWord;
    Before, ProcessId: Integer;
    Lines: TStringList;
    Turn: TConversationTurn;
  Begin
    DeleteFile(LogFile);
    Before := Gateway.Terminals;
    Value.RunId := Id;
    Value.ModelInput := MessageText;
    Value.DisplayText := MessageText;
    Options.Resume := Resume;
    Check(Controller.Start(Value, Options), 'accepted ' + Id);
    Deadline := GetTickCount64 + 12000;
    Repeat
      Application.ProcessMessages;
      CheckSynchronize;
      If Cancel And FileExists(LogFile) Then
        Begin
          Sleep(30);
          Controller.Stop;
        End;
      Sleep(5);
    Until (Gateway.Terminals > Before) Or (GetTickCount64 >= Deadline);
    If Controller.LastUpdate.Snapshot.ErrorText <> '' Then WriteLn(Controller.LastUpdate.Snapshot.ErrorText);
    Check((Gateway.Terminals = Before + 1) And (History.TurnCount = Before + 1) And History.GetTurn(Before, Turn),
      Id + ' settles once');
    If Cancel Then Check(Turn.ErrorText = 'cancelled', 'cancelled turn')
    Else If Id = 'unsafe' Then
      Check(ClaudeSessionMissing(Turn.ErrorText) And (Gateway.Calls = 4) And (Gateway.LastCall = 'unsafe/fixture-call/read_file'),
        'a missing session after an MCP call cannot replay')
    Else If Value.Mode = amChat Then Check((Turn.Response = Answer) And (Turn.Prompt = MessageText), 'tool-free chat')
    Else Check((Turn.Response = Answer) And (Gateway.LastCall = Id + '/fixture-call/read_file'), Id + ' gateway and response');
    Lines := TStringList.Create;
    Try
      Lines.LoadFromFile(LogFile);
      If Pos('matrix-', MessageText) = 1 Then
        Check(Length(Lines[4]) - Length(StringReplace(Lines[4], MessageText, '', [rfReplaceAll])) = Length(MessageText), Id + ' prompt once');
      ProcessId := StrToInt(Lines[0]);
      Deadline := GetTickCount64 + 5000;
      While (Not Exited(ProcessId) Or FileExists(Lines[1]) Or FileExists(Lines[2])) And (GetTickCount64 < Deadline) Do
        Sleep(10);
      Check(Exited(ProcessId) And Not FileExists(Lines[1]) And Not FileExists(Lines[2]), Id + ' process, config and prompt released');
      If Answer = 'resumed' Then Check(Lines[3] = FirstId, 'saved session ID passed to Claude');
      If Id = 'recover' Then
        Begin
          Lines.LoadFromFile(IncludeTrailingPathDelimiter(Root) + 'missing.txt');
          Check((Lines[3] = FirstId) And Exited(StrToInt(Lines[0])) And Not FileExists(Lines[1]),
            'failed resume released its process and listener before recovery completed');
        End;
    Finally
      Lines.Free;
    End;
  End;

Begin
  Root := ExpandFileName('Temporary/ClaudeTurn-' + NewMonitorConversationId);
  ForceDirectories(Root);
  LogFile := IncludeTrailingPathDelimiter(Root) + 'launch.txt';
  History := TAssistantConversationStore.Create;
  Controller := Nil;
  Try
    History.SetProjectRoot(Root);
    History.Load;
    Gateway := TGateway.Create;
    Owner := Gateway;
    Controller := TAssistantTurnCoordinator.Create(History, Owner, @Gateway.Observe);
    Connection := Default(TClaudeConnection);
    Connection.Executable := ExpandFileName(ParamStr(0));
    Connection.Model := 'fake-model';
    Connection.Directory := Root;
    Connection.ProjectRoot := Root;
    Connection.ConnectionId := 'fixture';
    Connection.Target := Root;
    Connection.SessionFile := IncludeTrailingPathDelimiter(Root) + 'sessions.json';
    ConfigureClaude(Connection);
    Value := Default(TAssistantTurnInput);
    Value.Target := Root;
    Value.Mode := amInspect;
    Value.Model := Connection.Model;
    Value.ConversationId := History.OpenConversationId;
    Key := 'fixture|' + Root + '|' + Value.ConversationId;
    Options := Default(TAssistantTurnOptions);
    Options.BackendId := 'claude';
    Options.Offer.InspectFiles := True;
    Options.RetryLimit := 1;
    Runtime := Default(TClaudeRuntime);
    Settings := Default(TClaudeTurnSettings);
    Settings.Executable := Connection.Executable;
    Settings.WorkingDirectory := Root;
    Failed := False;
    Try
      Try
        Runtime.Launch(Settings, amInspect, Root, 'failed', '', Nil, 'fail', Owner, '[]', Root + PathDelim + 'absent');
      Except
        On Error: EAssistantTurnUnavailable Do Failed := Pos('tools could not start', Error.Message) > 0;
      End;
      Check(Failed And (Runtime.Worker = Nil) And (Runtime.ConfigFile = '') And Not FileExists(LogFile), 'listener failure prevents launch');
    Finally
      Runtime.Close;
    End;
    Value.PromptOrigin := poHarness;
    Run('first', 'hello', 'fresh', False, False);
    Check((Length(Controller.LastUpdate.Snapshot.PromptOrigins) = 1) And
      (Controller.LastUpdate.Snapshot.PromptOrigins[0] = poHarness), 'generated Claude prompt');
    Value.PromptOrigin := poManual;
    Check((Controller.LastUpdate.Snapshot.Attribution.RequestedModel = 'fake-model') And
      (Controller.LastUpdate.Snapshot.Attribution.ReportedModel = 'claude-served'), 'Claude message reports the serving model');
    FirstId := LoadClaudeSession(Connection.SessionFile, Key);
    Check(FirstId <> '', 'saved session');
    Run('second', 'follow-up', 'resumed', True, False);
    Check((Length(Controller.LastUpdate.Snapshot.PromptOrigins) = 1) And
      (Controller.LastUpdate.Snapshot.PromptOrigins[0] = poManual), 'resumed Claude prompt is manual');
    Run('recover', 'lost-session', 'fresh', True, False);
    Check((LoadClaudeSession(Connection.SessionFile, Key) <> FirstId) And (Gateway.Calls = 3), 'one replacement without duplicate tools');
    Run('unsafe', 'unsafe-recovery', '', True, False);
    Run('cancel', 'hold-open', '', False, True);
    For TestMode := Low(TAssistantMode) To High(TAssistantMode) Do
      Begin
        Value.Mode := TestMode;
        Run('claude-' + AssistantModeToStr(TestMode), 'matrix-' + AssistantModeToStr(TestMode), 'fresh', False, False);
      End;
  Finally
    Controller.Free;
    History.Free;
    DeleteDirectory(Root, False, False);
    RemoveDir(Root);
  End;
End;

Begin
  If ParamCount > 0 Then FakeClaude Else Exercise;
End.
