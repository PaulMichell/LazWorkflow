Program AssistantMonitorFixtureTest;

{ Golden version 4 fixtures. The host encoders must produce these files.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms, Classes, SysUtils, Contnrs, fpjson, jsonparser, AssistantTestIDEHost, AssistantSessionObserve,
  AssistantMonitorSnapshot, AssistantMonitorCodec, AssistantMonitorPulse, AssistantPlanDocument,
  AssistantConversation, ProjectAssistantForm, AssistantMonitorMain;

Var
  FailCount: Integer;
  WriteMode: Boolean;
  PublishCount: Integer;
  FakeTick: QWord;

Type
  TBurstSource = Class(TMonitorSnapshotSource)
    Body: String;
    Revision: QWord;
    Live: Boolean;
    TurnId: String;
    StatusText: String;
    { A finished tool card listed after the answer when not empty. }
    ToolBody: String;
    LiveFills: Integer;
    CatalogueFills: Integer;
    Function FillLive(Snap: TMonitorSnapshot): Boolean; Override;
    Function FillCatalogue(Snap: TMonitorSnapshot): Boolean; Override;
  End;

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

Function RepositoryRoot: String;
Var
  Index: Integer;
  Dir: String;
Begin
  Dir := GetCurrentDir;
  For Index := 1 To 8 Do
    Begin
      If DirectoryExists(IncludeTrailingPathDelimiter(Dir) + 'Tests') And
        DirectoryExists(IncludeTrailingPathDelimiter(Dir) + 'Source') Then
        Exit(ExcludeTrailingPathDelimiter(Dir));
      Dir := ExpandFileName(IncludeTrailingPathDelimiter(Dir) + '..');
    End;
  Result := GetCurrentDir;
End;

Function FixtureDir: String;
Begin
  Result := IncludeTrailingPathDelimiter(RepositoryRoot) + 'Tests' + PathDelim + 'Fixtures' + PathDelim + 'Monitor' +
    PathDelim + 'v4';
End;

Function LoadText(Const Path: String): String;
Var
  Lines: TStringList;
Begin
  Lines := TStringList.Create;
  Try
    Lines.LoadFromFile(Path);
    Result := Trim(Lines.Text);
  Finally
    Lines.Free;
  End;
End;

Procedure Keep(Const Name, Body: String);
Var
  Path: String;
  Lines: TStringList;
Begin
  Path := IncludeTrailingPathDelimiter(FixtureDir) + Name;
  If WriteMode Or (Not FileExists(Path)) Then
    Begin
      ForceDirectories(FixtureDir);
      Lines := TStringList.Create;
      Try
        Lines.Text := Body + LineEnding;
        Lines.SaveToFile(Path);
      Finally
        Lines.Free;
      End;
    End;
  If Not FileExists(Path) Then
    Begin
      Check(Name + ' exists', False);
      WriteLn(Body);
      Exit;
    End;
  Check(Name, LoadText(Path) = Body);
  If LoadText(Path) <> Body Then
    WriteLn(Body);
End;

Function Capabilities: TStringList;
Const
  Names: Array[0..14] Of String = (
    'send', 'steer', 'stop', 'approval', 'set_mode', 'new_conversation', 'select_conversation', 'select_plan',
    'new_plan', 'close_plan', 'run_plan', 'stop_plan', 'work_on_plan', 'run_task', 'insert_task');
Var
  Index: Integer;
Begin
  Result := TStringList.Create;
  For Index := 0 To High(Names) Do
    Result.Add(Names[Index]);
End;

Function LivePulse: String;
Var
  Snap: TMonitorSnapshot;
Begin
  Snap := TMonitorSnapshot.Create;
  Snap.Rev := 18234;
  { 2026-11-24T10:15:02.080Z, 40 ms before server_time. }
  Snap.PublishedMs := 1795515302080;
  Snap.Available := True;
  Snap.Busy := True;
  Snap.Sending := True;
  Snap.PlanRunning := True;
  Snap.Mode := 'build';
  Snap.Phase := 'tool';
  Snap.StatusText := 'Running';
  Snap.Activity := 'Running build';
  Snap.ActivitySince := '2026-11-24T10:11:36.004Z';
  Snap.TurnStartedAt := '2026-11-24T10:11:36.004Z';
  Snap.CanSteer := True;
  Snap.CanStop := True;
  Snap.RemoteApproval := True;
  Snap.ConversationId := '11111111-1111-1111-1111-111111111111';
  Snap.ConversationTitle := 'Plan work';
  Snap.ConversationEtag := 'etag-conv';
  Snap.TurnCount := 37;
  Snap.HasLive := True;
  Snap.LiveTurnId := 'turn-live';
  Snap.LiveTurnIndex := 37;
  Snap.LiveRev := 96;
  SetLength(Snap.Items, 1);
  Snap.Items[0].Id := 'item-live';
  Snap.Items[0].Kind := 'thinking';
  Snap.Items[0].State := 'running';
  Snap.Items[0].Revision := 95;
  Snap.Items[0].Body := 'hello';
  Snap.PlanPath := 'Documents/Plan.md';
  Snap.PlanEtag := 'etag-plan';
  Snap.PlanItemRunning := True;
  Snap.PlanItem := '3.2';
  Snap.ListConversations := 'list-c';
  Snap.ListPlans := 'list-p';
  Snap.ListTasks := 'list-t';
  Snap.ApprovalActive := True;
  Snap.ApprovalId := 'tool-1';
  Snap.ApprovalTool := 'run_build';
  Result := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z');
  Snap.Release;
End;

Function IdlePulse: String;
Var
  Snap: TMonitorSnapshot;
Begin
  Snap := TMonitorSnapshot.Create;
  Snap.Rev := 10;
  Snap.PublishedMs := 1795515302080;
  Snap.Available := True;
  Snap.CanSend := True;
  Snap.CanChangeMode := True;
  Snap.Mode := 'agent';
  Snap.Phase := 'idle';
  Snap.StatusText := 'Ready';
  Snap.ConversationId := '11111111-1111-1111-1111-111111111111';
  Snap.ConversationTitle := 'Plan work';
  Snap.ConversationEtag := 'etag-conv';
  Snap.TurnCount := 4;
  Result := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z');
  Snap.Release;
End;

Procedure CheckAll;
Var
  Names: TStringList;
  Turn, Item, Rows, Args: String;
Begin
  Keep('pulse-live.json', LivePulse);
  Keep('pulse-idle.json', IdlePulse);
  Keep('pulse-sending.json', MonitorPulseJson(Nil, 'epoch-1', '2026-11-24T10:15:02.120Z', True));
  Keep('error-protocol.json', MonitorErrorJson('protocol', 'That request is not valid.'));
  Keep('error-auth.json', MonitorErrorJson('auth', 'The token was not accepted.'));
  Keep('error-revoked.json', MonitorErrorJson('revoked', 'This phone was revoked.'));
  Keep('error-not-found.json', MonitorErrorJson('not_found', 'That monitor path is not available.'));
  Keep('error-busy.json', MonitorErrorJson('busy', 'The assistant is busy.'));
  Keep('error-unsaved-edits.json', MonitorErrorJson('unsaved_edits', 'Save the editor changes first.'));
  Keep('error-too-large.json', MonitorErrorJson('too_large', 'That image is too large.'));
  Keep('error-no-session.json', MonitorErrorJson('no_session', 'The assistant window is closed.'));
  Keep('command-done.json', MonitorDoneJson('done', ''));
  Keep('command-done-turn.json', MonitorDoneJson('done', 'turn-1'));
  Keep('command-accepted.json', MonitorDoneJson('accepted', ''));
  Keep('pair.json', MonitorPairJson('token-1', 'desk', 'fingerprint-1'));
  Names := Capabilities;
  Try
    Keep('hello.json', MonitorHelloJson('epoch-1', 0, Names));
  Finally
    Names.Free;
  End;
  Keep('approval.json', MonitorApprovalBody('tool-1', 'run_build', 'Run the build', 'Ask', True));
  Rows := '[{"index":1,"level":2,"title":"Review","parent_title":"","status":"not started","actionable":true}]';
  Keep('plan.json', MonitorPlanJson('Documents/Plan.md', 'Plan', 'etag-plan', True, Rows));
  Keep('plan-document.json', '{"content_type":"text/markdown; charset=utf-8","body":"# Plan\n"}');
  Keep('plans.json', MonitorChoiceListJson('plans', '[{"path":"Documents/Plan.md","title":"Plan"}]'));
  Keep('tasks.json', MonitorChoiceListJson('tasks', '[{"id":"task-1","title":"Review","needs_note":false}]'));
  Keep('image-meta.json', MonitorImageMetaJson('image/png', 'immutable', 1048576));
  Keep('conversations.json', '[' + MonitorConversationJson('11111111-1111-1111-1111-111111111111', 'Plan work',
    '2026-11-24T10:00:00Z', 'etag-conv', 1, True) + ']');
  Item := '{"id":"item-1","kind":"answer","state":"done","rev":3,"bytes":5,"body":"hello"}';
  Turn := MonitorTurnJson('turn-1', 'etag-turn', 'build', 'ask', '2026-11-24T10:00:00Z', '', '[' + Item + ']', False);
  Keep('turn-bodies.json', Turn);
  Keep('turn-outline.json', MonitorTurnJson('turn-1', 'etag-turn', 'build', 'ask', '2026-11-24T10:00:00Z', '',
    '[{"id":"item-1","kind":"answer","state":"done","rev":3,"bytes":5}]', False));
  Keep('turns.json', MonitorTurnsPageJson('11111111-1111-1111-1111-111111111111', 'etag-conv', 0, 1, 1, '[' + Turn + ']'));
  Keep('item-full.json', MonitorItemJson('item-1', 'done', 'hello', 3, 5, 0));
  Keep('item-tail.json', MonitorItemJson('item-1', 'running', 'lo', 4, 5, 3));
  Args := '{"text":"Hello","save_first":false}';
  Keep('request-send.json', MonitorCommandRequestJson('cmd-send', 'send', Args));
  Keep('request-steer.json', MonitorCommandRequestJson('cmd-steer', 'steer', '{"text":"Stop there"}'));
  Keep('request-stop.json', MonitorCommandRequestJson('cmd-stop', 'stop', '{}'));
  Keep('request-approval.json', MonitorCommandRequestJson('cmd-approval', 'approval',
    '{"tool_id":"tool-1","decision":"allow"}'));
  Keep('request-set-mode.json', MonitorCommandRequestJson('cmd-mode', 'set_mode', '{"mode":"build"}'));
  Keep('request-new-conversation.json', MonitorCommandRequestJson('cmd-new', 'new_conversation', '{}'));
  Keep('request-select-conversation.json', MonitorCommandRequestJson('cmd-select', 'select_conversation',
    '{"id":"11111111-1111-1111-1111-111111111111"}'));
  Keep('request-select-plan.json', MonitorCommandRequestJson('cmd-plan', 'select_plan', '{"path":"Documents/Plan.md"}'));
  Keep('request-new-plan.json', MonitorCommandRequestJson('cmd-new-plan', 'new_plan', '{"title":"Plan"}'));
  Keep('request-close-plan.json', MonitorCommandRequestJson('cmd-close', 'close_plan', '{}'));
  Keep('request-run-plan.json', MonitorCommandRequestJson('cmd-run', 'run_plan', '{"save_first":true}'));
  Keep('request-stop-plan.json', MonitorCommandRequestJson('cmd-stop-plan', 'stop_plan', '{}'));
  Keep('request-work-on-plan.json', MonitorCommandRequestJson('cmd-work', 'work_on_plan', '{"section":2}'));
  Keep('request-run-task.json', MonitorCommandRequestJson('cmd-task', 'run_task',
    '{"task_id":"task-1","note":"","save_first":false}'));
  Keep('request-insert-task.json', MonitorCommandRequestJson('cmd-insert', 'insert_task',
    '{"task_id":"task-1","note":"Do this"}'));
  Check('conversation list sends an etag validator', Pos('"etag":', LoadText(IncludeTrailingPathDelimiter(FixtureDir) + 'conversations.json')) > 0);
  Check('turns page sends an etag validator', Pos('"etag":', LoadText(IncludeTrailingPathDelimiter(FixtureDir) + 'turns.json')) > 0);
  Check('plan sends an etag validator', Pos('"etag":', LoadText(IncludeTrailingPathDelimiter(FixtureDir) + 'plan.json')) > 0);
  Check('plan document records the markdown type', Pos(MonitorPlanDocumentContentType,
    LoadText(IncludeTrailingPathDelimiter(FixtureDir) + 'plan-document.json')) > 0);
  Check('pulse-idle.json still matches', LoadText(IncludeTrailingPathDelimiter(FixtureDir) + 'pulse-idle.json') = IdlePulse);
  Check('pulse-sending.json still matches', LoadText(IncludeTrailingPathDelimiter(FixtureDir) + 'pulse-sending.json') =
    MonitorPulseJson(Nil, 'epoch-1', '2026-11-24T10:15:02.120Z', True));
End;

Function TailHash(Const Body: AnsiString; Bytes: Integer): String;
Var
  Hash: UInt64;
  Index: Integer;
Begin
  Hash := UInt64(14695981039346656037);
  {$PUSH}{$Q-}{$R-}
  For Index := Bytes - 63 To Bytes Do
    Begin
      Hash := Hash Xor Ord(Body[Index]);
      Hash := Hash * UInt64(1099511628211);
    End;
  {$POP}
  Result := LowerCase(IntToHex(Hash, 16));
End;

Function DeliveredHas(Const Delivered: TMonitorPulseHeldArray; Const Id: String; Revision: QWord;
  Bytes: Integer): Boolean;
Var
  Index: Integer;
Begin
  Result := False;
  For Index := 0 To High(Delivered) Do
    If (Delivered[Index].Id = Id) And (Delivered[Index].Revision = Revision) And (Delivered[Index].Bytes = Bytes) Then
      Exit(True);
End;

Procedure TestJsonControls;
Var
  Body, Quoted, Json: String;
  Index: Integer;
  Parsed: TJSONData;
  Item: TJSONObject;
  Snap: TMonitorSnapshot;
Begin
  Body := 'before'#0'after';
  For Index := 1 To 31 Do
    Body := Body + Chr(Index);
  Body := Body + '"\'#$C3#$A9#$F0#$9F#$98#$80;
  Quoted := MonitorJsonQuote(Body);
  Check('NUL and ESC use Unicode escapes', (Pos('before\u0000after', Quoted) > 0) And (Pos('\u001B', Quoted) > 0));
  Check('short escapes stay intact', (Pos('\b\t\n\u000B\u000C\r', Quoted) > 0) And (Pos('\"\\', Quoted) > 0));
  For Index := 0 To 31 Do
    If Pos(Chr(Index), Quoted) > 0 Then
      Begin
        Check('no raw control byte ' + IntToStr(Index), False);
        Exit;
      End;
  Parsed := GetJSON(Quoted);
  Try
    Check('quoted controls round trip', Parsed.AsString = Body);
  Finally
    Parsed.Free;
  End;

  Snap := TMonitorSnapshot.Create;
  Try
    Snap.Sending := True;
    Snap.HasLive := True;
    Snap.LiveTurnId := 'turn';
    SetLength(Snap.Items, 1);
    Snap.Items[0].Id := 'answer';
    Snap.Items[0].State := 'running';
    Snap.Items[0].Body := StringOfChar('a', 64) + Body;
    Json := MonitorPulseJson(Snap, 'epoch', '', False, 'answer', 64, TailHash(Snap.Items[0].Body, 64), '');
    Parsed := GetJSON(Json);
    Try
      Item := Parsed.FindPath('live.items[0]') As TJSONObject;
      Check('pulse controls round trip', Item.Strings['text'] = Body);
      Check('pulse offsets count unescaped bytes', (Item.Integers['start'] = 64) And (Item.Integers['bytes'] = 64 + Length(Body)));
    Finally
      Parsed.Free;
    End;
  Finally
    Snap.Free;
  End;
End;

Procedure TestPulseTail;
Var
  Snap: TMonitorSnapshot;
  Body, Prefix, Json: String;
  Acked, Delivered: TMonitorPulseHeldArray;
Begin
  Snap := TMonitorSnapshot.Create;
  Try
    Snap.Rev := 3;
    Snap.Available := True;
    Snap.Sending := True;
    Snap.HasLive := True;
    Snap.LiveTurnId := 'turn-1';
    Snap.LiveTurnIndex := 1;
    Snap.LiveRev := 2;
    SetLength(Snap.Items, 2);
    Snap.Items[0].Id := 'tool';
    Snap.Items[0].Kind := 'tool';
    Snap.Items[0].State := 'done';
    Snap.Items[0].Title := 'build';
    Snap.Items[0].ToolName := 'run_compile';
    Snap.Items[0].Revision := 1;
    Snap.Items[1].Id := 'answer';
    Snap.Items[1].Kind := 'answer';
    Snap.Items[1].State := 'running';
    Snap.Items[1].Title := 'Reply';
    Snap.Items[1].Revision := 4;
    Prefix := StringOfChar('a', 70);
    Snap.Items[1].Body := Prefix + 'XYZ';
    Json := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z', False, 'answer', 64,
      TailHash(Snap.Items[1].Body, 64), '');
    Check('running item is listed first', Pos('"items":[{"id":"answer"', Json) > 0);
    Check('a matched cursor sends the suffix', Pos('"text":"aaaaaaXYZ","more":false,"gap":false', Json) > 0);
    Check('a matched cursor does not resend the prefix', Pos('"text":"' + Prefix, Json) = 0);
    Check('a pulse whose held_bytes matches returns the suffix', Pos('"start":64,"text":"aaaaaaXYZ"', Json) > 0);
    Snap.Items[1].Revision := 44;
    Json := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z', False, 'answer', 64,
      TailHash(Snap.Items[1].Body, 64), '');
    Check('a revision jump of forty with a matching cursor is still a suffix',
      Pos('"text":"aaaaaaXYZ","more":false,"gap":false', Json) > 0);
    Json := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z', False, 'answer', 64, 'dead', '');
    Check('a check mismatch returns gap and does not return a stitchable tail', (Pos('"gap":true', Json) > 0) And
      (Pos('"start":64', Json) = 0) And (Pos('"text":"aaaaaaXYZ"', Json) = 0));
    Check('a mismatched cursor that fits sends the whole body', Pos('"start":0,"text":"' + Prefix + 'XYZ"', Json) > 0);
    Check('an empty tool card is listed without text', Pos('"id":"tool","kind":"tool","state":"done","title":"build",' +
      '"tool_name":"run_compile","revision":1,"bytes":0}', Json) > 0);
    Snap.Items[1].Body := StringOfChar('b', MonitorPulseTextCap + 100);
    Json := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z');
    Check('a body over 16 KiB is not sent as a window', Pos('"text":"bbbb', Json) = 0);
    Check('an oversized body leaves text empty', Pos('"text":"","more":false,"gap":true', Json) > 0);
    Snap.Items[1].Body := StringOfChar('c', MonitorPulseTextCap + 40);
    Json := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z', False, 'answer', 64, 'dead', '');
    Check('a long check mismatch is not a stitchable tail', (Pos('"gap":true', Json) > 0) And (Pos('"start":64', Json) = 0) And
      (Pos('"text":"c', Json) = 0));
    SetLength(Acked, 1);
    Acked[0].Id := 'tool';
    Acked[0].Revision := 1;
    Acked[0].Bytes := 0;
    Snap.Items[1].Body := 'hi';
    Json := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z', False, '', 0, '', 'turn-old', Acked, Delivered);
    Check('closed_turn carries the finished turn id', Pos('"closed_turn":"turn-old"', Json) > 0);
    Check('an acknowledged empty card omits text', Pos('"bytes":0,"start"', Json) = 0);
    Snap.Items[1].Body := 'hi';
    Snap.Items[1].Revision := 7;
    SetLength(Acked, 1);
    Acked[0].Id := 'answer';
    Acked[0].Revision := 7;
    Acked[0].Bytes := Length(Snap.Items[1].Body);
    Json := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z', False, '', 0, '', '', Acked, Delivered);
    Check('an item unchanged since the acknowledged pulse carries no text', Pos('"text":"hi"', Json) = 0);
    Check('an unchanged acknowledged item is still delivered', DeliveredHas(Delivered, 'answer', 7, 2));
    Snap.Items[1].Revision := 8;
    Snap.Items[1].Body := 'hi there';
    Json := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z', False, '', 0, '', '', Acked, Delivered);
    Check('an item changed since the acknowledged pulse carries its text', Pos('"text":"hi there"', Json) > 0);
    Check('a whole body in a pulse is delivered', DeliveredHas(Delivered, 'answer', 8, 8));
    Check('an empty card is delivered', DeliveredHas(Delivered, 'tool', 1, 0));
    Json := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z', False, '', 0, '', '', Nil, Delivered);
    Check('an unknown acknowledgement sends the text', Pos('"text":"hi there"', Json) > 0);
    Snap.Items[1].Body := StringOfChar('d', MonitorPulseTextCap + 10);
    Json := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z', False, '', 0, '', '', Nil, Delivered);
    Check('a body too large for the pulse is not delivered',
      Not DeliveredHas(Delivered, 'answer', 8, MonitorPulseTextCap + 10));
    Snap.Items[1].Body := Prefix + 'XYZ' + StringOfChar('e', MonitorPulseTextCap);
    Json := MonitorPulseJson(Snap, 'epoch-1', '2026-11-24T10:15:02.120Z', False, 'answer', 64,
      TailHash(Snap.Items[1].Body, 64), '', Nil, Delivered);
    Check('a suffix cut by the cap is not delivered', (Pos('"more":true', Json) > 0) And
      Not DeliveredHas(Delivered, 'answer', 8, Length(Snap.Items[1].Body)));
  Finally
    Snap.Release;
  End;
End;

Procedure CountPublish;
Begin
  Inc(PublishCount);
End;

Function TBurstSource.FillLive(Snap: TMonitorSnapshot): Boolean;
Begin
  Inc(LiveFills);
  Snap.Available := True;
  Snap.Sending := Live;
  Snap.HasLive := Live;
  Snap.LiveTurnId := TurnId;
  Snap.StatusText := StatusText;
  If Live Then
    Begin
      SetLength(Snap.Items, 1);
      Snap.Items[0].Id := 'answer';
      Snap.Items[0].Kind := 'answer';
      Snap.Items[0].State := 'running';
      Snap.Items[0].Title := 'Reply';
      Snap.Items[0].Revision := Revision;
      Snap.Items[0].Body := Body;
      If ToolBody <> '' Then
        Begin
          SetLength(Snap.Items, 2);
          Snap.Items[1].Id := 'tool';
          Snap.Items[1].Kind := 'tool';
          Snap.Items[1].State := 'done';
          Snap.Items[1].Title := 'build';
          Snap.Items[1].ToolName := 'run_compile';
          Snap.Items[1].Revision := 1;
          Snap.Items[1].Body := ToolBody;
        End;
    End
  Else
    SetLength(Snap.Items, 0);
  Result := True;
End;

Function TBurstSource.FillCatalogue(Snap: TMonitorSnapshot): Boolean;
Var
  History: TObjectList;
Begin
  Inc(CatalogueFills);
  AssistantPlanHashFile('');
  History := TObjectList.Create(True);
  Try
    If Assigned(ProjectAssistantConversation) Then
      ProjectAssistantConversation.ListHistory(History);
  Finally
    History.Free;
  End;
  Result := True;
End;

Procedure Pump(Milliseconds: Integer);
Var
  Started: QWord;
Begin
  Started := GetTickCount64;
  Repeat
    CheckSynchronize;
    Sleep(5);
  Until GetTickCount64 - Started >= QWord(Milliseconds);
End;

Procedure PumpUntilRev(Previous: Int64);
Var
  Started: QWord;
Begin
  Started := GetTickCount64;
  While (MonitorSnapshotRev <= Previous) And (GetTickCount64 - Started < 1000) Do
    Begin
      CheckSynchronize;
      Sleep(5);
    End;
End;

Function FakeClock: QWord;
Begin
  Result := FakeTick;
End;

{ Runs queued copies until none is due at the fake clock. The real timeout only guards a hang; the count of copies
  depends on the fake clock alone. }
Function PumpUntilSettled: Boolean;
Var
  Started: QWord;
Begin
  Started := GetTickCount64;
  Repeat
    CheckSynchronize;
    If MonitorSnapshotSettled Then
      Exit(True);
    Sleep(1);
  Until GetTickCount64 - Started >= 5000;
  Result := False;
End;

{ The first whole-number field Name in Body, or -1. }
Function NumberOf(Const Body, Name: String): Int64;
Var
  At, EndAt: Integer;
Begin
  Result := -1;
  At := Pos('"' + Name + '":', Body);
  If At = 0 Then
    Exit;
  At := At + Length(Name) + 3;
  EndAt := At;
  While (EndAt <= Length(Body)) And (Body[EndAt] In ['0'..'9']) Do
    Inc(EndAt);
  Result := StrToInt64Def(Copy(Body, At, EndAt - At), -1);
End;

Function RevOf(Const Body: String): Int64;
Begin
  Result := NumberOf(Body, 'rev');
End;

Procedure TestLatestBodyBurst;
Var
  Source: TBurstSource;
  Before, After, CopiesBefore, PublishedMs, WallMs: Int64;
  CatalogueBefore, FillsBefore: Integer;
  Settled: Boolean;
  Index: Integer;
  Snap: TMonitorSnapshot;
  Seen: String;
Begin
  Source := TBurstSource.Create;
  Source.Live := True;
  Source.TurnId := 'turn-live';
  Source.Body := 'start';
  Source.Revision := 1;
  Source.StatusText := 'Running';
  StartMonitorSnapshot(Source);
  Try
    { Nothing is pending after the first copy, so the clock can change here. }
    FakeTick := GetTickCount64;
    SetMonitorSnapshotClock(@FakeClock);
    FillsBefore := Source.LiveFills;
    Before := MonitorSnapshotRev;
    CopiesBefore := MonitorSnapshotLiveCopies;
    PublishCount := 0;
    SetMonitorPublishWake(@CountPublish);
    ResetAssistantPlanHashCallCount;
    ResetConversationListHistoryCallCount;
    CatalogueBefore := Source.CatalogueFills;
    Settled := True;
    For Index := 1 To 50 Do
      Begin
        Source.Revision := QWord(Index + 1);
        Source.Body := 'body-' + IntToStr(Index);
        Inc(FakeTick, 10);
        TouchAssistantMirror;
        If Not PumpUntilSettled Then
          Settled := False;
      End;
    { The slot opens at the first bump and copies 50 ms later, so bumps 6, 12, ... 48 each close a slot. }
    Check('every copy due at the fake clock ran', Settled);
    Check('fifty bumps 10 ms apart make eight copies by the last bump', Source.LiveFills - FillsBefore = 8);
    Pump(100);
    Check('a pending copy waits for the fake clock', Source.LiveFills - FillsBefore = 8);
    Inc(FakeTick, MonitorLiveDelayMs);
    Check('the last slot copies when it is due', PumpUntilSettled);
    Check('fifty bumps 10 ms apart make nine copies', Source.LiveFills - FillsBefore = 9);
    Seen := '';
    PublishedMs := 0;
    Snap := PublishedMonitorSnapshot;
    If Assigned(Snap) Then
      Begin
        If Length(Snap.Items) > 0 Then
          Seen := String(Snap.Items[0].Body);
        PublishedMs := Snap.PublishedMs;
        Snap.Release;
      End;
    WallMs := MonitorWallClockMs;
    After := MonitorSnapshotRev;
    Check('fifty body bumps publish the latest body', Seen = 'body-50');
    Check('fifty body bumps publish nine snapshots', (After - Before = 9) And (PublishCount = 9));
    Check('each of the nine is counted as a live copy', MonitorSnapshotLiveCopies - CopiesBefore = 9);
    { The fake clock drives the schedule only. published_ms is the wall clock, so it is at most a few seconds old. }
    Check('a published snapshot carries the wall-clock publish time',
      (PublishedMs > 0) And (PublishedMs <= WallMs) And (WallMs - PublishedMs < 10000));
    Check('a transcript burst does not call the plan hash', AssistantPlanHashCallCount = 0);
    Check('a transcript burst does not call the history list', ConversationListHistoryCallCount = 0);
    Check('transcript wakes do not fill the catalogue', Source.CatalogueFills = CatalogueBefore);
  Finally
    SetMonitorPublishWake(Nil);
    SetMonitorSnapshotClock(Nil);
    StopMonitorSnapshot;
  End;
End;

Procedure TestClosedTurnTransition;
Var
  Source: TBurstSource;
  Status: Integer;
  Body: String;
  Rev: Int64;
Begin
  Source := TBurstSource.Create;
  Source.Live := True;
  Source.TurnId := 'turn-1';
  Source.Body := 'hello';
  Source.Revision := 1;
  Source.StatusText := 'Running';
  ResetMonitorPulseClients;
  SetMonitorPulseEpoch('epoch-tail');
  StartMonitorSnapshot(Source);
  Try
    ServeMonitorPulse('phone', 'epoch-tail', 0, 50, '', 0, '', Status, Body);
    Check('a live pulse has no closed_turn', (Status = 200) And (Pos('"closed_turn":null', Body) > 0));
    Check('a served pulse carries the publish time of its snapshot',
      (NumberOf(Body, 'published_ms') > 0) And (NumberOf(Body, 'published_ms') <= MonitorWallClockMs));
    Rev := RevOf(Body);
    Source.Live := False;
    Source.StatusText := 'done';
    TouchAssistantMirror;
    PumpUntilRev(Rev);
    Check('the transition published', MonitorSnapshotRev > Rev);
    ServeMonitorPulse('phone', 'epoch-tail', Rev, 50, '', 0, '', Status, Body);
    Check('closed_turn is present on the transition', (Status = 200) And (Pos('"closed_turn":"turn-1"', Body) > 0));
    Rev := RevOf(Body);
    Source.StatusText := 'idle';
    TouchAssistantMirror;
    PumpUntilRev(Rev);
    ServeMonitorPulse('phone', 'epoch-tail', Rev, 50, '', 0, '', Status, Body);
    Check('closed_turn is absent after the transition', (Status = 200) And (Pos('"closed_turn":null', Body) > 0));
  Finally
    StopMonitorSnapshot;
    ResetMonitorPulseClients;
  End;
End;

Procedure TestAppliedAcknowledgement;
Var
  Source: TBurstSource;
  Status: Integer;
  Body: String;
  FirstRev, SecondRev: Int64;
Begin
  Source := TBurstSource.Create;
  Source.Live := True;
  Source.TurnId := 'turn-ack';
  Source.Body := 'acknowledged body';
  Source.ToolBody := 'tool output';
  Source.Revision := 1;
  Source.StatusText := 'Running';
  ResetMonitorPulseClients;
  SetMonitorPulseEpoch('epoch-ack');
  StartMonitorSnapshot(Source);
  Try
    ServeMonitorPulse('phone', 'epoch-ack', 0, 50, '', 0, '', True, Status, Body);
    Check('the first applied pulse carries the body', (Status = 200) And (Pos('"text":"acknowledged body"', Body) > 0));
    Check('the first applied pulse carries the finished item', Pos('"text":"tool output"', Body) > 0);
    FirstRev := RevOf(Body);
    Source.StatusText := 'Still running';
    TouchAssistantMirror;
    PumpUntilRev(FirstRev);
    ServeMonitorPulse('phone', 'epoch-ack', FirstRev, 50, '', 0, '', True, Status, Body);
    SecondRev := RevOf(Body);
    Check('an applied pulse lists the held item without text', (Status = 200) And (SecondRev > FirstRev) And
      (Pos('"id":"answer"', Body) > 0) And (Pos('"text":', Body) = 0));
    Check('a finished item unchanged since after is listed without text',
      (Pos('"id":"tool"', Body) > 0) And (Pos('"text":"tool output"', Body) = 0));
    ServeMonitorPulse('phone', 'epoch-ack', FirstRev, 50, '', 0, '', False, Status, Body);
    Check('without applied=1 the body is sent again', (Status = 200) And (Pos('"text":"acknowledged body"', Body) > 0));
    ServeMonitorPulse('phone', 'epoch-ack', 0, 50, '', 0, '', True, Status, Body);
    Check('an after outside the ring sends the body', (Status = 200) And (Pos('"text":"acknowledged body"', Body) > 0));
    Check('an after outside the ring sends the finished item too', Pos('"text":"tool output"', Body) > 0);
    ServeMonitorPulse('phone', 'epoch-old', FirstRev, 50, '', 0, '', True, Status, Body);
    Check('another epoch sends the body', (Status = 200) And (Pos('"text":"acknowledged body"', Body) > 0));
    Source.Body := 'acknowledged body grew';
    Source.Revision := 2;
    TouchAssistantMirror;
    PumpUntilRev(SecondRev);
    ServeMonitorPulse('phone', 'epoch-ack', SecondRev, 50, '', 0, '', True, Status, Body);
    Check('an item changed since after carries its new text',
      (Status = 200) And (Pos('"text":"acknowledged body grew"', Body) > 0));
    Check('the unchanged finished item still has no text',
      (Pos('"id":"tool"', Body) > 0) And (Pos('"text":"tool output"', Body) = 0));
  Finally
    StopMonitorSnapshot;
    ResetMonitorPulseClients;
  End;
End;

Procedure TestPlanEtag;
Const
  StaleRows = '[{"index":0,"level":3,"title":"6.4 Resume","parent_title":"","status":"in progress","actionable":true}]';
  FreshRows = '[{"index":0,"level":3,"title":"6.4 Resume","parent_title":"","status":"complete","actionable":true}]';
Begin
  Check('the plan etag is stable for the same file and rows',
    MonitorPlanEtag('filehash', FreshRows) = MonitorPlanEtag('filehash', FreshRows));
  Check('rows that catch up with an unchanged file change the plan etag',
    MonitorPlanEtag('filehash', StaleRows) <> MonitorPlanEtag('filehash', FreshRows));
  Check('a changed file changes the plan etag', MonitorPlanEtag('filehash', FreshRows) <> MonitorPlanEtag('other', FreshRows));
  Check('no plan file gives no plan etag', MonitorPlanEtag('', FreshRows) = '');
End;

Procedure TestInFlightTurnIndex;
Begin
  Check('an in-flight turn follows the stored turns', MonitorInFlightTurnIndex(27, 'turn-27', 'turn-28') = 27);
  Check('a recorded in-flight turn keeps the last stored place', MonitorInFlightTurnIndex(28, 'turn-28', 'turn-28') = 27);
  Check('the first turn of a conversation is index zero', MonitorInFlightTurnIndex(0, '', 'turn-1') = 0);
  Check('an in-flight turn index is never negative', MonitorInFlightTurnIndex(-2, '', '') = 0);
  Check('an empty id does not match an empty last id', MonitorInFlightTurnIndex(3, '', '') = 3);
End;

Procedure TestLinkFigures;
Var
  Earlier, Later, Before, After: TMonitorLinkCounters;
  Rates: TMonitorLinkRates;
  Caption: String;
Begin
  Earlier := Default(TMonitorLinkCounters);
  Earlier.Tick := 10000;
  Earlier.Pulses := 100;
  Earlier.PulseBytes := 100000;
  Earlier.LiveCopies := 40;
  Later := Earlier;
  Later.Tick := 12000;
  Later.Pulses := 140;
  Later.PulseBytes := 100000 + 40 * 1536;
  Later.LiveCopies := 78;
  Later.ClientAddress := '192.168.1.20';
  Later.ClientAgent := 'okhttp/4.12.0';
  Later.LastPulseTick := 11800;
  Rates := MonitorLinkRates(Earlier, Later);
  Check('forty pulses in two seconds are twenty a second', Abs(Rates.PulsesPerSecond - 20) < 0.001);
  Check('the average pulse size covers only the pulses between samples', Abs(Rates.AveragePulseBytes - 1536) < 0.001);
  Check('thirty-eight live copies in two seconds are nineteen a second', Abs(Rates.LiveCopiesPerSecond - 19) < 0.001);
  Caption := MonitorLinkCaption(Later, Rates, 20000);
  Check('the caption names the client and its agent', Pos('Client  192.168.1.20 (okhttp/4.12.0)', Caption) = 1);
  Check('the caption gives the figures', (Pos('Pulses  20.0/s', Caption) > 0) And (Pos('1.5 KiB', Caption) > 0) And
    (Pos('Live copies  19.0/s', Caption) > 0));
  Later.Tick := Later.LastPulseTick + 20000;
  Check('a client silent for the slot window is not shown as connected',
    Pos('Client  none connected', MonitorLinkCaption(Later, Rates, 20000)) = 1);
  Check('samples out of order give no rates', MonitorLinkRates(Later, Earlier).PulsesPerSecond = 0);
  Before := MonitorLinkCounters;
  NoteMonitorPulseAnswered('10.0.0.7', 'phone-agent', 300);
  NoteMonitorPulseAnswered('10.0.0.7', 'phone-agent', 500);
  After := MonitorLinkCounters;
  Check('answered pulses are counted with their size',
    (After.Pulses - Before.Pulses = 2) And (After.PulseBytes - Before.PulseBytes = 800));
  Check('the last answered pulse names the client', (After.ClientAddress = '10.0.0.7') And (After.ClientAgent = 'phone-agent'));
End;

Procedure TestLiveCopySkipsCatalogue;
Var
  Form: TProjectAssistantForm;
  View: TAssistantMonitorView;
  Turn: TAssistantMonitorTurn;
  ErrorText: String;
  Sent: TAssistantMonitorBlockArray;
Begin
  Form := TProjectAssistantForm.Create(Nil);
  Try
    Form.ArmMonitorLiveCopyProbe('item-live', 'latest body');
    Try
      Form.FillMonitorView(View);
      Check('live view fills', True);
    Except
      On E: Exception Do
        Check('live view fills (' + E.ClassName + ': ' + E.Message + ')', False);
    End;
    Try
      SetLength(Sent, 0);
      Form.FillMonitorLiveChanges(Sent, Turn, ErrorText);
      Check('live changes fill', True);
    Except
      On E: Exception Do
        Check('live changes fill (' + E.ClassName + ': ' + E.Message + ')', False);
    End;
  Finally
    Form.Free;
  End;
  Try
    Check('the live copy does not call the plan hash or the history list', MonitorLiveCopySkippedCatalogue);
    Check('a live image is checked for presence once across twenty more live copies', MonitorLiveCopyImageChecks(20) = 1);
  Except
    On E: Exception Do
      Check('the live copy does not call the plan hash or the history list (' + E.Message + ')', False);
  End;
End;

Begin
  FailCount := 0;
  Application.Initialize;
  WriteMode := (ParamCount >= 1) And (ParamStr(1) = '--write');
  CheckAll;
  TestJsonControls;
  TestPulseTail;
  TestLatestBodyBurst;
  TestClosedTurnTransition;
  TestAppliedAcknowledgement;
  TestPlanEtag;
  TestInFlightTurnIndex;
  TestLinkFigures;
  TestLiveCopySkipsCatalogue;
  If FailCount = 0 Then
    WriteLn('All monitor fixture checks passed.')
  Else
    Begin
      WriteLn(FailCount, ' monitor fixture check(s) failed.');
      Halt(1);
    End;
End.
