Program AssistantConversationIdentityTest;

{ A conversation id is a GUID, including a new unsaved chat, and it stays with the archive.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, DateUtils, Contnrs, FileUtil, LazFileUtils, fpjson, jsonparser, AssistantConversation;

Var
  FailCount: Integer;
  TempSerial: Integer;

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

Function MakeTempRoot: String;
Begin
  Inc(TempSerial);
  Result := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-conversation-id-' +
    FormatDateTime('hhnnsszzz', Now) + '-' + IntToStr(TempSerial);
  ForceDirectoriesUTF8(ExcludeTrailingPathDelimiter(Result));
End;

Function ReadIdentity(Const Path: String; Out Id, Epoch: String; Out Cursor: Int64): Boolean;
Var
  Lines: TStringList;
  Data: TJSONData;
  Obj: TJSONObject;
  Node: TJSONData;
Begin
  Result := False;
  Id := '';
  Epoch := '';
  Cursor := 0;
  If Not FileExistsUTF8(Path) Then
    Exit;
  Lines := TStringList.Create;
  Data := Nil;
  Try
    Try
      Lines.LoadFromFile(Path);
      Data := GetJSON(Lines.Text);
      If Not (Data Is TJSONObject) Then
        Exit;
      Obj := TJSONObject(Data);
      Id := Obj.Get('id', '');
      Epoch := Obj.Get('epoch', '');
      Node := Obj.Find('cursor');
      If Assigned(Node) And (Node.JSONType = jtNumber) Then
        Cursor := Node.AsInt64;
      Result := True;
    Except
      Result := False;
    End;
  Finally
    Data.Free;
    Lines.Free;
  End;
End;

Function AppendSample(Store: TAssistantConversationStore; Const Prompt: String): Boolean;
Var
  Turn: TConversationTurn;
  Entry: TConversationIndexEntry;
Begin
  Turn := Default(TConversationTurn);
  Turn.Id := 'turn-1';
  Turn.Mode := 'build';
  Turn.Prompt := Prompt;
  Turn.Response := 'answer';
  Turn.CreatedAt := '2026-01-01T00:00:00Z';
  Result := Store.AppendTurn(Turn, Entry);
End;

Procedure TestNewConversationHasAStableId;
Var
  Root, FirstId, SecondId, Epoch: String;
  Cursor: Int64;
  Store, Reloaded: TAssistantConversationStore;
Begin
  Root := MakeTempRoot;
  Store := TAssistantConversationStore.Create;
  Try
    Store.SetProjectRoot(ExcludeTrailingPathDelimiter(Root));
    FirstId := Store.MonitorConversationId;
    Check('unsaved id is a guid', MonitorConversationIdIsValid(FirstId));
    Check('unsaved id is not current', FirstId <> 'current');
    Check('open id matches', Store.OpenConversationId = FirstId);
    Check('identity file exists', FileExistsUTF8(Store.AssistantDirectory + 'conversation.identity.json'));
    Check('asking again keeps the id', Store.MonitorConversationId = FirstId);
    Store.NoteMonitorLogPosition('ab12cd34', 7);
    Store.ReadMonitorLogPosition(Epoch, Cursor);
    Check('log position remembered', (Epoch = 'ab12cd34') And (Cursor = 7));
  Finally
    Store.Free;
  End;
  Reloaded := TAssistantConversationStore.Create;
  Try
    Reloaded.SetProjectRoot(ExcludeTrailingPathDelimiter(Root));
    SecondId := Reloaded.MonitorConversationId;
    Check('reload keeps the id', SecondId = FirstId);
    Reloaded.ReadMonitorLogPosition(Epoch, Cursor);
    Check('reload keeps the log position', (Epoch = 'ab12cd34') And (Cursor = 7));
  Finally
    Reloaded.Free;
  End;
End;

Procedure TestArchiveKeepsTheId;
Var
  Root, OpenId, ArchivedId, NewId, Epoch: String;
  Cursor: Int64;
  Store: TAssistantConversationStore;
Begin
  Root := MakeTempRoot;
  Store := TAssistantConversationStore.Create;
  Try
    SetNextArchiveIdForTest('20200101T000000001');
    Store.SetProjectRoot(ExcludeTrailingPathDelimiter(Root));
    Check('turn appended', AppendSample(Store, 'keep this chat'));
    OpenId := Store.MonitorConversationId;
    Store.NoteMonitorLogPosition('epoch-one', 4);
    Check('start new', Store.StartNewConversation);
    NewId := Store.MonitorConversationId;
    Check('new chat has its own id', MonitorConversationIdIsValid(NewId) And (NewId <> OpenId));
    Check('new chat is not current', NewId <> 'current');
    Check('archive identity file exists',
      FileExistsUTF8(Store.AssistantDirectory + 'conversation-20200101T000000001.identity.json'));
    If Not ReadIdentity(Store.AssistantDirectory + 'conversation-20200101T000000001.identity.json',
      ArchivedId, Epoch, Cursor) Then
      Begin
        Check('archived identity readable', False);
        Exit;
      End;
    Check('archive kept the id', ArchivedId = OpenId);
    Check('archive kept the log position', (Epoch = 'epoch-one') And (Cursor = 4));
    Check('activate archive', Store.ActivateArchive('20200101T000000001'));
    Check('activated id is the archived one', Store.MonitorConversationId = OpenId);
    Store.ReadMonitorLogPosition(Epoch, Cursor);
    Check('activated log position restored', (Epoch = 'epoch-one') And (Cursor = 4));
  Finally
    Store.Free;
    SetNextArchiveIdForTest('');
  End;
End;

Procedure TestHistoryListShowsFirstLine;
Var
  Root, Stamp, Found: String;
  Store: TAssistantConversationStore;
  Items: TObjectList;
  Hist: TConversationHistoryItem;
  I: Integer;
Begin
  Stamp := FormatDateTime('yyyy-mm-dd hh:nn', UniversalTimeToLocal(ISO8601ToDate('2026-01-01T00:00:00Z', True)));
  Check('caption is the stamp and the first line',
    ConversationHistoryCaption('2026-01-01T00:00:00Z', 'First line' + LineEnding + 'Second line') = Stamp + ' First line');
  Check('caption does not include the second line',
    Pos('Second line', ConversationHistoryCaption('2026-01-01T00:00:00Z', 'First line' + LineEnding + 'Second line')) = 0);
  Check('caption without a prompt is the stamp', ConversationHistoryCaption('2026-01-01T00:00:00Z', '') = Stamp);
  Root := MakeTempRoot;
  SetNextArchiveIdForTest('20200101T000000002');
  Store := TAssistantConversationStore.Create;
  Items := TObjectList.Create(True);
  Try
    Store.SetProjectRoot(ExcludeTrailingPathDelimiter(Root));
    Check('history sample appended', AppendSample(Store, 'Open the plan' + LineEnding + 'and continue'));
    Check('history sample archived', Store.StartNewConversation);
    Check('history lists', Store.ListHistory(Items));
    Found := '';
    For I := 0 To Items.Count - 1 Do
      Begin
        Hist := TConversationHistoryItem(Items[I]);
        If Assigned(Hist) And (Hist.ArchiveId = '20200101T000000002') Then
          Found := Hist.Title;
      End;
    Check('prior row is the stamp and first line', Found = Stamp + ' Open the plan');
    Check('prior row omits the second line', Pos('and continue', Found) = 0);
    Check('prior row omits the turn count', Pos('(1)', Found) = 0);
  Finally
    Items.Free;
    Store.Free;
    SetNextArchiveIdForTest('');
  End;
End;

Procedure TestHistoryKeepsCurrentAtItsDate;
Var
  Items: TObjectList;
  CurrentItem, Newer, Older: TConversationHistoryItem;
Begin
  Items := TObjectList.Create(True);
  Try
    CurrentItem := TConversationHistoryItem.Create;
    CurrentItem.IsCurrent := True;
    CurrentItem.CreatedAt := '2020-01-01T00:00:00Z';
    CurrentItem.Title := 'old current';
    Newer := TConversationHistoryItem.Create;
    Newer.CreatedAt := '2026-06-01T00:00:00Z';
    Newer.ArchiveId := '20260601T000000000';
    Older := TConversationHistoryItem.Create;
    Older.CreatedAt := '2019-01-01T00:00:00Z';
    Older.ArchiveId := '20190101T000000000';
    Items.Add(CurrentItem);
    Items.Add(Older);
    Items.Add(Newer);
    SortConversationHistory(Items);
    Check('newest archive stays first', TConversationHistoryItem(Items[0]).ArchiveId = '20260601T000000000');
    Check('current stays at its date', TConversationHistoryItem(Items[1]).IsCurrent);
    Check('older archive stays last', TConversationHistoryItem(Items[2]).ArchiveId = '20190101T000000000');
  Finally
    Items.Free;
  End;
End;

Begin
  FailCount := 0;
  TestNewConversationHasAStableId;
  TestHistoryListShowsFirstLine;
  TestArchiveKeepsTheId;
  TestHistoryKeepsCurrentAtItsDate;
  If FailCount = 0 Then
    WriteLn('AssistantConversationIdentityTest passed')
  Else
    Begin
      WriteLn(FailCount, ' failure(s)');
      Halt(1);
    End;
End.
