Program AssistantMonitorStoreTest;

{ Conversation, turn and item reads from the monitor store. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, FileUtil, fpjson, jsonparser, AssistantPlanDocument, AssistantSessionObserve,
  AssistantMonitorSnapshot,
  AssistantMonitorStore;

Var
  FailCount: Integer;
  TempSerial: Integer;

Type
  TFakeSource = Class(TMonitorSnapshotSource)
    LiveId, ItemId, ItemBody, PlanEtag, PlanTitle, PlanRows, PlanDocument, PlansJson, TasksJson: String;
    PlanRunning: Boolean;
    Live: Boolean;
    Function Fill(Snap: TMonitorSnapshot): Boolean; Override;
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

Function TFakeSource.Fill(Snap: TMonitorSnapshot): Boolean;
Begin
  Snap.Available := True;
  Snap.HasLive := Live;
  Snap.Sending := Live;
  Snap.LiveTurnId := LiveId;
  SetLength(Snap.Items, 1);
  Snap.Items[0].Id := ItemId;
  Snap.Items[0].Kind := 'answer';
  Snap.Items[0].State := 'done';
  Snap.Items[0].Revision := 1;
  Snap.Items[0].Body := ItemBody;
  Snap.PlanPath := 'Documents/Plan.md';
  Snap.PlanEtag := PlanEtag;
  Snap.PlanTitle := PlanTitle;
  Snap.PlanRowsJson := PlanRows;
  Snap.PlanDocument := PlanDocument;
  Snap.PlansJson := PlansJson;
  Snap.TasksJson := TasksJson;
  Snap.PlanItemRunning := PlanRunning;
  Result := True;
End;

Function MakeRoot: String;
Begin
  Inc(TempSerial);
  Result := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-monitor-store-' +
    FormatDateTime('hhnnsszzz', Now) + '-' + IntToStr(TempSerial);
  ForceDirectories(Result + PathDelim + '.assistant');
  SetMonitorStoreRoot(ExcludeTrailingPathDelimiter(Result));
End;

Procedure WriteText(Const Path, Text: String);
Var
  Lines: TStringList;
Begin
  Lines := TStringList.Create;
  Try
    Lines.Text := Text;
    Lines.SaveToFile(Path);
  Finally
    Lines.Free;
  End;
End;

Procedure WriteRaw(Const Path, Text: String);
Var
  Stream: TFileStream;
Begin
  Stream := TFileStream.Create(Path, fmCreate);
  Try
    If Text <> '' Then
      Stream.WriteBuffer(Text[1], Length(Text));
  Finally
    Stream.Free;
  End;
End;

Function TurnLine(Const Id, Body: String): String;
Begin
  Result := '{"id":"' + Id + '","mode":"build","prompt":"ask","created_at":"2026-01-01T00:00:00Z",' +
    '"trace":[{"id":"item-' + Id + '","kind":"answer","state":"done","rev":3,"body":"' + Body + '"}]}';
End;

Function HashRange(Const Text: AnsiString; StartAt, Count: Integer): String;
Var
  Hash: UInt64;
Begin
  Hash := AssistantPlanHashStart;
  If Count > 0 Then
    AssistantPlanHashFold(Hash, Text[StartAt], Count);
  Result := AssistantPlanHashHex(Hash);
End;

Procedure Pump;
Var
  Start: QWord;
Begin
  Start := GetTickCount64;
  While GetTickCount64 - Start < 400 Do
    CheckSynchronize(20);
End;

Function JsonField(Const Body, Name: String): String;
Var
  Data: TJSONData;
Begin
  Result := '';
  Data := GetJSON(Body);
  Try
    If Data Is TJSONObject Then
      Result := TJSONObject(Data).Get(Name, '');
  Finally
    Data.Free;
  End;
End;

Function JsonInt(Const Body, Name: String): Integer;
Var
  Data: TJSONData;
Begin
  Result := -1;
  Data := GetJSON(Body);
  Try
    If Data Is TJSONObject Then
      Result := TJSONObject(Data).Get(Name, -1);
  Finally
    Data.Free;
  End;
End;

Procedure TestPages;
Var
  Root, Body, ETag: String;
  Status: Integer;
  Data: TJSONData;
  Turns: TJSONArray;
Begin
  Root := MakeRoot;
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.identity.json',
    '{"id":"11111111-1111-1111-1111-111111111111"}');
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.jsonl',
    TurnLine('turn-a', StringOfChar('a', 100)) + LineEnding +
    TurnLine('turn-b', StringOfChar('b', 100)) + LineEnding);
  Check('first page fits one turn', ServeMonitorRead('/v4/conversations/11111111-1111-1111-1111-111111111111/turns',
    '/v4/conversations/11111111-1111-1111-1111-111111111111/turns?from=0&max_bytes=100', '', Status, ETag, Body) And
    (Status = 200));
  Data := GetJSON(Body);
  Try
    Turns := TJSONObject(Data).Arrays['turns'];
    Check('page stops on the byte boundary', (Turns.Count = 1) And (TJSONObject(Turns.Items[0]).Get('id', '') = 'turn-a'));
    Check('next page starts at the following turn', TJSONObject(Data).Get('next', -1) = 1);
  Finally
    Data.Free;
  End;
  Check('larger budget takes both turns', ServeMonitorRead('/v4/conversations/11111111-1111-1111-1111-111111111111/turns',
    '/v4/conversations/11111111-1111-1111-1111-111111111111/turns?max_bytes=200', '', Status, ETag, Body));
  Data := GetJSON(Body);
  Try
    Check('both turns are on the page', TJSONObject(Data).Arrays['turns'].Count = 2);
    Check('finished page has no next', TJSONObject(Data).Find('next').JSONType = jtNull);
  Finally
    Data.Free;
  End;
End;

Procedure TestTails;
Var
  Root, Body, Full, CheckHash, ETag: String;
  Status, StartAt: Integer;
  ItemBody: AnsiString;
Begin
  Root := MakeRoot;
  ItemBody := StringOfChar('a', 80) + 'TAIL';
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.identity.json',
    '{"id":"22222222-2222-2222-2222-222222222222"}');
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.jsonl',
    TurnLine('turn-tail', ItemBody) + LineEnding);
  CheckHash := HashRange(ItemBody, 80 - 63, 64);
  Check('matching tail is served', ServeMonitorRead('/v4/items/item-turn-tail',
    '/v4/items/item-turn-tail?from=80&check=' + CheckHash, '', Status, ETag, Body) And (Status = 200));
  Check('matching check returns only the tail', JsonField(Body, 'text') = 'TAIL');
  Check('matching check keeps the offset', JsonInt(Body, 'start') = 80);
  Check('bad check is served', ServeMonitorRead('/v4/items/item-turn-tail',
    '/v4/items/item-turn-tail?from=80&check=0000000000000000', '', Status, ETag, Full) And (Status = 200));
  Check('bad check returns the full body', JsonField(Full, 'text') = String(ItemBody));
  Check('bad check starts at zero', JsonInt(Full, 'start') = 0);
  ItemBody := StringOfChar('a', 64) + #$C3#$A9 + 'z';
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.jsonl',
    TurnLine('turn-utf', ItemBody) + LineEnding);
  CheckHash := HashRange(ItemBody, 65 - 63, 64);
  Check('utf-8 tail is served', ServeMonitorRead('/v4/items/item-turn-utf',
    '/v4/items/item-turn-utf?from=65&check=' + CheckHash, '', Status, ETag, Body) And (Status = 200));
  StartAt := JsonInt(Body, 'start');
  Check('offset inside a character moves back', StartAt = 64);
  Check('text starts on the character', JsonField(Body, 'text') = #$C3#$A9 + 'z');
End;

Procedure TestLiveThenStored;
Var
  Source: TFakeSource;
  Body, ETag: String;
  Status: Integer;
  Root: String;
Begin
  Root := MakeRoot;
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.identity.json',
    '{"id":"33333333-3333-3333-3333-333333333333"}');
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.jsonl',
    TurnLine('turn-same', 'stored-body') + LineEnding);
  Source := TFakeSource.Create;
  Source.Live := True;
  Source.LiveId := 'turn-same';
  Source.ItemId := 'item-live';
  Source.ItemBody := 'live-body';
  StartMonitorSnapshot(Source);
  TouchAssistantMirror;
  Pump;
  Check('live turn is served', ServeMonitorRead('/v4/turns/turn-same', '/v4/turns/turn-same?bodies=1', '', Status, ETag, Body) And
    (Status = 200));
  Check('live body comes from the snapshot', Pos('live-body', Body) > 0);
  Check('live turn keeps its id', Pos('turn-same', Body) > 0);
  Source.Live := False;
  TouchAssistantMirror;
  Pump;
  Check('stored turn is served', ServeMonitorRead('/v4/turns/turn-same', '/v4/turns/turn-same?bodies=1', '', Status, ETag, Body) And
    (Status = 200));
  Check('stored body comes from the file', Pos('stored-body', Body) > 0);
  Check('stored turn keeps the same id', Pos('"id" : "turn-same"', Body) > 0);
  StopMonitorSnapshot;
End;

Procedure TestNotModified;
Var
  Root, Body, ETag, Again: String;
  Status: Integer;
Begin
  Root := MakeRoot;
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.identity.json',
    '{"id":"44444444-4444-4444-4444-444444444444"}');
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.jsonl',
    TurnLine('turn-etag', 'same') + LineEnding);
  Check('conversation turns are readable', ServeMonitorRead('/v4/conversations/44444444-4444-4444-4444-444444444444/turns',
    '/v4/conversations/44444444-4444-4444-4444-444444444444/turns', '', Status, ETag, Body) And (Status = 200) And (ETag <> ''));
  Check('unchanged conversation is not modified', ServeMonitorRead('/v4/conversations/44444444-4444-4444-4444-444444444444/turns',
    '/v4/conversations/44444444-4444-4444-4444-444444444444/turns', '"' + ETag + '"', Status, Again, Body) And (Status = 304));
  Check('not modified has an empty body', Body = '');
End;

Procedure TestIncompleteFirstLine;
Var
  Root, Body, ETag: String;
  Status: Integer;
Begin
  Root := MakeRoot;
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.identity.json',
    '{"id":"77777777-7777-7777-7777-777777777777"}');
  WriteRaw(Root + PathDelim + '.assistant' + PathDelim + 'conversation.jsonl',
    '{not-json' + LineEnding + TurnLine('turn-kept', 'kept-body') + LineEnding);
  Check('incomplete first line is skipped', ServeMonitorRead('/v4/conversations/77777777-7777-7777-7777-777777777777/turns',
    '/v4/conversations/77777777-7777-7777-7777-777777777777/turns', '', Status, ETag, Body) And (Status = 200));
  Check('the complete turn is served', Pos('turn-kept', Body) > 0);
  Check('the incomplete line is not a turn', Pos('not-json', Body) = 0);
  Check('one complete turn is counted', JsonInt(Body, 'from') = 0);
End;

Procedure TestArchiveAndProjectSwitch;
Var
  OldRoot, NewRoot, Body, ETag, OriginalETag, IdentityPath, ArchiveId: String;
  Status: Integer;
Begin
  OldRoot := MakeRoot;
  WriteText(OldRoot + PathDelim + '.assistant' + PathDelim + 'conversation.identity.json',
    '{"id":"55555555-5555-5555-5555-555555555555"}');
  WriteText(OldRoot + PathDelim + '.assistant' + PathDelim + 'conversation.jsonl',
    TurnLine('turn-old', 'old-body') + LineEnding);
  WriteText(OldRoot + PathDelim + '.assistant' + PathDelim + 'conversation-20260101T000000.identity.json',
    '{"id":"66666666-6666-6666-6666-666666666666"}');
  WriteText(OldRoot + PathDelim + '.assistant' + PathDelim + 'conversation-20260101T000000.jsonl',
    TurnLine('turn-stolen', 'stolen-body') + LineEnding);
  Check('phone conversation id resolves to the desktop archive id',
    FindMonitorArchiveId('66666666-6666-6666-6666-666666666666', ArchiveId) And (ArchiveId = '20260101T000000'));
  Check('current conversation id does not name an archive',
    FindMonitorArchiveId('55555555-5555-5555-5555-555555555555', ArchiveId) And (ArchiveId = ''));
  Check('archived id is served from its file', ServeMonitorRead('/v4/conversations/66666666-6666-6666-6666-666666666666/turns',
    '/v4/conversations/66666666-6666-6666-6666-666666666666/turns', '', Status, ETag, Body) And (Status = 200) And
    (Pos('stolen-body', Body) > 0));
  Check('conversation list returns its validator',
    ServeMonitorRead('/v4/conversations', '/v4/conversations', '', Status, OriginalETag, Body) And (Status = 200));
  Check('unchanged conversation list is not modified',
    ServeMonitorRead('/v4/conversations', '/v4/conversations', OriginalETag, Status, ETag, Body) And (Status = 304));
  IdentityPath := OldRoot + PathDelim + '.assistant' + PathDelim + 'conversation.identity.json';
  WriteText(IdentityPath, '{"id":"77777777-7777-7777-7777-777777777777"}');
  Check('identity-only change invalidates the conversation list',
    ServeMonitorRead('/v4/conversations', '/v4/conversations', OriginalETag, Status, ETag, Body) And (Status = 200) And
    (ETag <> OriginalETag) And (Pos('77777777-7777-7777-7777-777777777777', Body) > 0));
  NewRoot := MakeRoot;
  WriteText(NewRoot + PathDelim + '.assistant' + PathDelim + 'conversation.identity.json',
    '{"id":"66666666-6666-6666-6666-666666666666"}');
  WriteText(NewRoot + PathDelim + '.assistant' + PathDelim + 'conversation.jsonl',
    TurnLine('turn-new', 'new-body') + LineEnding);
  Check('project switch reads the new store', ServeMonitorRead('/v4/conversations/66666666-6666-6666-6666-666666666666/turns',
    '/v4/conversations/66666666-6666-6666-6666-666666666666/turns', '', Status, ETag, Body) And (Status = 200));
  Check('project switch does not read the new id from the old store', Pos('new-body', Body) > 0);
  Check('old store body is not returned', Pos('stolen-body', Body) = 0);
  Check('old project id is not visible after the switch',
    ServeMonitorRead('/v4/conversations/55555555-5555-5555-5555-555555555555/turns',
    '/v4/conversations/55555555-5555-5555-5555-555555555555/turns', '', Status, ETag, Body) And (Status = 404));
End;

Procedure TestPlanValidator;
Var
  Source: TFakeSource;
  Body, ETag: String;
  Status: Integer;
Begin
  Source := TFakeSource.Create;
  Source.PlanEtag := 'etag-plan';
  StartMonitorSnapshot(Source);
  TouchAssistantMirror;
  Pump;
  Check('plan validator is not modified', ServeMonitorRead('/v4/plan', '/v4/plan', '"etag-plan"', Status, ETag, Body) And
    (Status = 304));
  Check('plan not modified has an empty body', Body = '');
  StopMonitorSnapshot;
End;

Procedure TestPlanRoutes;
Var
  Source: TFakeSource;
  Body, ETag, Rows: String;
  Status: Integer;
Begin
  Source := TFakeSource.Create;
  Source.PlanEtag := 'etag-plan';
  Source.PlanTitle := 'Plan';
  Source.PlanRunning := True;
  Rows := '[{"index":1,"level":2,"title":"Review","parent_title":"","status":"not started","actionable":true}]';
  Source.PlanRows := Rows;
  Source.PlanDocument := '# Plan' + LineEnding;
  Source.PlansJson := '[{"path":"Documents/Plan.md","title":"Plan"}]';
  Source.TasksJson := '[{"id":"task-1","title":"Review","needs_note":false}]';
  StartMonitorSnapshot(Source);
  TouchAssistantMirror;
  Pump;
  Check('plan route is served', ServeMonitorRead('/v4/plan', '/v4/plan', '', Status, ETag, Body) And (Status = 200) And
    (ETag = 'etag-plan') And (Pos('"title":"Plan"', Body) > 0) And (Pos('Review', Body) > 0));
  Check('plan document is the preview', ServeMonitorRead('/v4/plan/document', '/v4/plan/document', '', Status, ETag, Body) And
    (Status = 200) And (Body = '# Plan' + LineEnding));
  Check('plans route lists choices', ServeMonitorRead('/v4/plans', '/v4/plans', '', Status, ETag, Body) And (Status = 200) And
    (Pos('"kind":"plans"', Body) > 0) And (Pos('Documents/Plan.md', Body) > 0));
  Check('tasks route lists choices', ServeMonitorRead('/v4/tasks', '/v4/tasks', '', Status, ETag, Body) And (Status = 200) And
    (Pos('"kind":"tasks"', Body) > 0) And (Pos('task-1', Body) > 0));
  StopMonitorSnapshot;
End;

Procedure TestPinnedTurnSurvivesEviction;
Var
  Root, Body, ETag: String;
  Status, Index: Integer;
Begin
  Root := MakeRoot;
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.identity.json',
    '{"id":"88888888-8888-8888-8888-888888888888"}');
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.jsonl',
    TurnLine('turn-pin', 'pinned-body') + LineEnding);
  Check('pinned turn is readable', ServeMonitorRead('/v4/turns/turn-pin', '/v4/turns/turn-pin?bodies=1', '', Status, ETag, Body) And
    (Status = 200) And (Pos('pinned-body', Body) > 0));
  For Index := 1 To 20 Do
    Begin
      WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation-' + IntToStr(Index) + '.jsonl',
        TurnLine('turn-other-' + IntToStr(Index), 'other-' + IntToStr(Index)) + LineEnding);
      ServeMonitorRead('/v4/turns/turn-other-' + IntToStr(Index), '/v4/turns/turn-other-' + IntToStr(Index) + '?bodies=1',
        '', Status, ETag, Body);
    End;
  Check('evicting the cache does not drop the serialised turn',
    ServeMonitorRead('/v4/turns/turn-pin', '/v4/turns/turn-pin?bodies=1', '', Status, ETag, Body) And
    (Status = 200) And (Pos('pinned-body', Body) > 0));
End;

Procedure TestOutlineRevision;
Var
  Turn: TAssistantMonitorTurn;
  Snap: TMonitorSnapshot;
  First, Closed, Added, Changed: QWord;
  Bump: Integer;
  Steady: Boolean;
Begin
  Snap := TMonitorSnapshot.Create;
  SetLength(Turn.Blocks, 1);
  Turn.Blocks[0].BlockId := 'a';
  Turn.Blocks[0].Kind := 'thinking';
  Turn.Blocks[0].Running := True;
  Turn.Blocks[0].Ok := True;
  Turn.Blocks[0].Revision := 9;
  Turn.Blocks[0].Body := 'one';
  CopyMonitorTurn(Turn, Snap);
  First := Snap.LiveRev;
  Check('outline revision is not only the maximum item revision', First <> 9);
  Turn.Blocks[0].Running := False;
  CopyMonitorTurn(Turn, Snap);
  Closed := Snap.LiveRev;
  Check('closing an item changes the outline revision', (Closed <> 0) And (Closed <> First));
  SetLength(Turn.Blocks, 2);
  Turn.Blocks[1].BlockId := 'b';
  Turn.Blocks[1].Kind := 'tool';
  Turn.Blocks[1].Title := 'Search';
  Turn.Blocks[1].ToolName := 'grep';
  Turn.Blocks[1].Running := True;
  Turn.Blocks[1].Ok := True;
  Turn.Blocks[1].Revision := 1;
  Turn.Blocks[1].DurationMs := 40;
  CopyMonitorTurn(Turn, Snap);
  Added := Snap.LiveRev;
  Check('a new item changes the outline revision', Added <> Closed);
  Steady := True;
  For Bump := 1 To 50 Do
    Begin
      Turn.Blocks[1].Revision := 1 + Bump;
      Turn.Blocks[1].DurationMs := 40 + Bump * 100;
      Turn.Blocks[1].Body := Turn.Blocks[1].Body + 'x';
      CopyMonitorTurn(Turn, Snap);
      If Snap.LiveRev <> Added Then
        Steady := False;
    End;
  Check('fifty token bumps on one item keep the outline revision', Steady);
  Turn.Blocks[1].Title := 'Search again';
  CopyMonitorTurn(Turn, Snap);
  Changed := Snap.LiveRev;
  Check('renaming an item changes the outline revision', Changed <> Added);
  SetLength(Turn.Blocks, 3);
  Turn.Blocks[2].BlockId := 'c';
  Turn.Blocks[2].Kind := 'tool';
  Turn.Blocks[2].Running := True;
  Turn.Blocks[2].Ok := True;
  CopyMonitorTurn(Turn, Snap);
  Check('adding a tool card changes the outline revision', Snap.LiveRev <> Changed);
  Snap.Release;
End;

Procedure TestItemSwitch;
Var
  Source: TFakeSource;
  Body, Other, ETag: String;
  Status: Integer;
Begin
  Source := TFakeSource.Create;
  Source.Live := True;
  Source.LiveId := 'turn-live';
  Source.ItemId := 'item-a';
  Source.ItemBody := 'alpha';
  StartMonitorSnapshot(Source);
  TouchAssistantMirror;
  Pump;
  Check('first live item is served', ServeMonitorRead('/v4/items/item-a', '/v4/items/item-a', '', Status, ETag, Body) And
    (Status = 200) And (JsonField(Body, 'text') = 'alpha') And (JsonField(Body, 'id') = 'item-a'));
  Source.ItemId := 'item-b';
  Source.ItemBody := 'beta';
  TouchAssistantMirror;
  Pump;
  Check('switched item is served', ServeMonitorRead('/v4/items/item-b', '/v4/items/item-b', '', Status, ETag, Other) And
    (Status = 200) And (JsonField(Other, 'text') = 'beta'));
  Check('old item is not the new body', ServeMonitorRead('/v4/items/item-a', '/v4/items/item-a', '', Status, ETag, Body) And
    (Status = 404));
  StopMonitorSnapshot;
End;

Procedure TestDisplayFieldsAndLegacyAnswer;
Var
  Root, Body, ETag: String;
  Status: Integer;
Begin
  Root := MakeRoot;
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.identity.json',
    '{"id":"99999999-9999-9999-9999-999999999999"}');
  WriteText(Root + PathDelim + '.assistant' + PathDelim + 'conversation.jsonl',
    '{"id":"turn-fields","mode":"build","prompt":"ask","created_at":"2026-01-01T00:00:00Z",' +
    '"trace":[{"id":"item-fields","kind":"tool","state":"done","title":"Search","tool":"grep",' +
    '"duration_ms":1200,"rev":4,"body":"found","images":[{"id":"img-1","name":"shot.png"}]}]}' + LineEnding +
    '{"id":"turn-titles","mode":"build","prompt":"plan","connection_name":"Review","prompt_origins":["harness"],' +
    '"trace":[{"id":"prompt","kind":"user","title":"User","body":"plan"},' +
    '{"id":"reply","kind":"answer","title":"Assistant","body":"partial"}]}' + LineEnding +
    '{"id":"turn-old","mode":"build","prompt":"ask","answer":"plain answer","created_at":"2026-01-01T00:00:00Z"}' +
    LineEnding);
  Check('display fields are served', ServeMonitorRead('/v4/turns/turn-fields', '/v4/turns/turn-fields?bodies=1', '',
    Status, ETag, Body) And (Status = 200));
  Check('title is carried', Pos('Search', Body) > 0);
  Check('tool name is carried', Pos('grep', Body) > 0);
  Check('timing is carried', Pos('1200', Body) > 0);
  Check('image reference is carried', (Pos('img-1', Body) > 0) And (Pos('shot.png', Body) > 0));
  Check('older answer line is served', ServeMonitorRead('/v4/turns/turn-old', '/v4/turns/turn-old?bodies=1', '',
    Status, ETag, Body) And (Status = 200));
  Check('older top-level answer text is an item', (Pos('plain answer', Body) > 0) And (Pos('answer', Body) > 0));
  Check('legacy answer has unknown model', Pos('Unknown model', Body) > 0);
  Check('stored headings are served', ServeMonitorRead('/v4/turns/turn-titles', '/v4/turns/turn-titles?bodies=1', '',
    Status, ETag, Body) And (Status = 200));
  Check('stored headings use origin and attribution', (Pos('Assistant', Body) > 0) And (Pos('Review', Body) > 0) And (Pos('User', Body) = 0));
End;

Begin
  FailCount := 0;
  TempSerial := 0;
  TestPages;
  TestTails;
  TestLiveThenStored;
  TestNotModified;
  TestIncompleteFirstLine;
  TestArchiveAndProjectSwitch;
  TestPlanValidator;
  TestPlanRoutes;
  TestPinnedTurnSurvivesEviction;
  TestOutlineRevision;
  TestItemSwitch;
  TestDisplayFieldsAndLegacyAnswer;
  If FailCount = 0 Then
    WriteLn('AssistantMonitorStoreTest passed')
  Else
    Begin
      WriteLn(FailCount, ' check(s) failed');
      Halt(1);
    End;
End.
