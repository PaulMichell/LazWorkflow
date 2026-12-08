Program AssistantMonitorPairTest;

{ One session slot, with no stored clients. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, FileUtil, fpjson, jsonparser, AssistantMonitorPair, AssistantMonitorSettings,
  AssistantMonitorServer, AssistantMonitorPulse, WorkflowSettings;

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

Function AnswerField(Const Answer, FieldName: String): String;
Var
  Data: TJSONData;
Begin
  Result := '';
  Data := GetJSON(Answer);
  Try
    If Data Is TJSONObject Then
      Result := TJSONObject(Data).Get(FieldName, '');
  Finally
    Data.Free;
  End;
End;

Function Pair(Const Body: String; Out Status: Integer; Out Answer: String): Boolean;
Begin
  Result := ServeMonitorPair(Body, Status, Answer);
End;

Function ReadText(Const Path: String): String;
Var
  Lines: TStringList;
Begin
  Result := '';
  If Not FileExists(Path) Then
    Exit;
  Lines := TStringList.Create;
  Try
    Lines.LoadFromFile(Path);
    Result := Lines.Text;
  Finally
    Lines.Free;
  End;
End;

Procedure TestSlot;
Var
  Answer, Token, Other: String;
  Status, HelloStatus: Integer;
  HelloBody: String;
Begin
  BeginMonitorPairFixture(False);
  Try
    Check('first pair', Pair('{"code":"","client_id":"phone-1","client_name":"Phone"}', Status, Answer) And (Status = 200));
    Token := AnswerField(Answer, 'token');
    Check('token is issued', Length(Token) = 64);
    Check('host name is returned', AnswerField(Answer, 'host_name') <> '');
    Check('second pair is occupied', Pair('{"client_id":"phone-2"}', Status, Answer) And (Status = 409) And
      (AnswerField(Answer, 'reason') = 'occupied'));
    Check('hello with the held token', MonitorAuthorize(Token, HelloStatus, HelloBody) = maAccepted);
    Check('other token is 401', (MonitorAuthorize('not-the-held-token', HelloStatus, HelloBody) = maUnknown) And
      (HelloStatus = 401) And (AnswerField(HelloBody, 'reason') = 'auth'));
    Other := AnswerField(Answer, 'token');
    Check('occupied pair stored nothing', Other = '');
  Finally
    EndMonitorPairFixture;
  End;
End;

Procedure TestEmptySettings;
Var
  Root, Path, Before, After, Answer: String;
  Settings: TMonitorSettings;
  ErrorText: String;
  Status: Integer;
Begin
  Root := IncludeTrailingPathDelimiter(GetTempDir) + 'monitor-pair-slot';
  If DirectoryExists(Root) Then
    DeleteDirectory(Root, False, True);
  If Not ForceDirectories(Root) Then
    Begin
      Check('settings directory', False);
      Exit;
    End;
  SetWorkflowSettingsDirectory(Root);
  EndMonitorPairFixture;
  Try
    Settings := DefaultMonitorSettings;
    Check('default does not require a code', Not Settings.RequirePairCode);
    Check('settings save', SaveMonitorSettings(Settings, ErrorText));
    Path := WorkflowSettingsPath;
    Before := ReadText(Path);
    Check('empty settings file has no clients array', (Before <> '') And (Pos('"clients"', Before) = 0));
    Check('first pair against settings', Pair('{}', Status, Answer) And (Status = 200));
    Check('hello with the held token from settings', MonitorAuthorize(AnswerField(Answer, 'token'), Status, ErrorText) = maAccepted);
    After := ReadText(Path);
    Check('pair did not write a clients array', After = Before);
    Check('second pair is occupied', Pair('{"client_id":"other"}', Status, Answer) And (Status = 409) And
      (AnswerField(Answer, 'reason') = 'occupied'));
    Check('occupied pair left the settings file empty of clients', ReadText(Path) = Before);
  Finally
    EndMonitorPairFixture;
    SetWorkflowSettingsDirectory('');
    DeleteDirectory(Root, False, True);
  End;
End;

Procedure TestSlotRelease;
Var
  Answer, Token: String;
  Status: Integer;
  Body: String;
Begin
  BeginMonitorPairFixture(False);
  Try
    SetMonitorSlotNow(1000);
    Check('claim at the fake clock', Pair('{}', Status, Answer) And (Status = 200));
    Token := AnswerField(Answer, 'token');
    SetMonitorSlotNow(1000 + MonitorSlotSilenceMs - 1);
    Check('resume before 20 seconds', MonitorAuthorize(Token, Status, Body) = maAccepted);
    Check('new claim inside the window is occupied', Pair('{}', Status, Answer) And (Status = 409) And
      (AnswerField(Answer, 'reason') = 'occupied'));
    NoteMonitorSlotPulse(Token, True);
    SetMonitorSlotNow(1000 + MonitorSlotSilenceMs + 30000);
    Check('a pulse in flight keeps the slot', MonitorAuthorize(Token, Status, Body) = maAccepted);
    NoteMonitorSlotPulse(Token, False);
    Check('a dropped pulse starts the window', MonitorAuthorize(Token, Status, Body) = maAccepted);
    SetMonitorSlotNow(1000 + MonitorSlotSilenceMs + 30000 + MonitorSlotSilenceMs);
    Check('old token is 401 after 20 seconds', (MonitorAuthorize(Token, Status, Body) = maUnknown) And (Status = 401));
    Check('new claim succeeds after 20 seconds', Pair('{}', Status, Answer) And (Status = 200));
    Token := AnswerField(Answer, 'token');
    StopMonitorHttps;
    Check('listener stop frees the slot at once', (MonitorAuthorize(Token, Status, Body) = maUnknown) And (Status = 401));
    Check('a new claim follows listener stop', Pair('{}', Status, Answer) And (Status = 200));
  Finally
    EndMonitorPairFixture;
  End;
End;

Procedure TestCodePolicy;
Var
  Code, Answer: String;
  Attempt, Status: Integer;
Begin
  BeginMonitorPairFixture(True);
  Try
    Check('no active code asks for a new one', Pair('{"code":""}', Status, Answer) And (Status = 401) And
      (AnswerField(Answer, 'reason') = 'pair_required'));
    Check('code is issued for the lockout test', IssueMonitorPairCode(Code));
    Check('an empty resume asks for the code without counting a failed guess', Pair('{"code":""}', Status, Answer) And
      (Status = 401) And (AnswerField(Answer, 'reason') = 'pair_required'));
    For Attempt := 1 To MonitorPairLockoutAttempts - 1 Do
      Check('wrong code is identified', Pair('{"code":"wrong"}', Status, Answer) And (Status = 401) And
        (AnswerField(Answer, 'reason') = 'pair_wrong'));
    Check('last wrong attempt reports lockout', Pair('{"code":"wrong"}', Status, Answer) And (Status = 401) And
      (AnswerField(Answer, 'reason') = 'pair_locked'));
    Check('lockout refuses the correct code', Pair('{"code":"' + Code + '"}', Status, Answer) And (Status = 401) And
      (AnswerField(Answer, 'reason') = 'pair_locked'));
    Check('a new code follows lockout', IssueMonitorPairCode(Code) And (Length(Code) = MonitorPairCodeLength));
    ExpireMonitorPairCode;
    Check('expired code is identified', Pair('{"code":"' + Code + '"}', Status, Answer) And (Status = 401) And
      (AnswerField(Answer, 'reason') = 'pair_expired'));
  Finally
    EndMonitorPairFixture;
  End;
End;

Procedure TestFreshCodeThenEmpty;
Var
  Code, Answer, Token, PulseBody: String;
  Status: Integer;
Begin
  BeginMonitorPairFixture(True);
  Try
    SetMonitorSlotNow(1000);
    Check('first code claims the slot', IssueMonitorPairCode(Code) And Pair('{"code":"' + Code + '"}', Status, Answer) And
      (Status = 200));
    Token := AnswerField(Answer, 'token');
    Check('reused code is identified', Pair('{"code":"' + Code + '"}', Status, Answer) And (Status = 401) And
      (AnswerField(Answer, 'reason') = 'pair_used'));
    Check('held token does not need a new code', MonitorAuthorize(Token, Status, Answer) = maAccepted);
    SetMonitorPulseEpoch('epoch-a');
    ServeMonitorPulse(Token, 'other', 0, 0, Status, PulseBody);
    Check('held token receives a pulse', (Status = 200) And (Pos('"epoch":', PulseBody) > 0));
    Check('a new code is ready while the slot is held', IssueMonitorPairCode(Code));
    Check('occupied pair leaves the code unused', Pair('{"code":"' + Code + '"}', Status, Answer) And (Status = 409) And
      (AnswerField(Answer, 'reason') = 'occupied'));
    ReleaseMonitorSlot;
    Check('the same code works after the slot is free', Pair('{"code":"' + Code + '"}', Status, Answer) And (Status = 200));
  Finally
    EndMonitorPairFixture;
  End;
  BeginMonitorPairFixture(False);
  Try
    Check('option off accepts an empty code', Pair('{"code":""}', Status, Answer) And (Status = 200) And
      (Length(AnswerField(Answer, 'token')) = 64));
  Finally
    EndMonitorPairFixture;
  End;
End;

Begin
  FailCount := 0;
  TestSlot;
  TestEmptySettings;
  TestSlotRelease;
  TestCodePolicy;
  TestFreshCodeThenEmpty;
  If FailCount = 0 Then
    WriteLn('AssistantMonitorPairTest passed')
  Else
    Begin
      WriteLn(FailCount, ' check(s) failed');
      Halt(1);
    End;
End.
