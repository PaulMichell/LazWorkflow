Program AssistantAccountUsageTest;

{ Fixture checks for account allowance captions. No socket, no codex binary, and no key.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, DateUtils, AssistantConnections, AssistantAccountUsage, AssistantAccountWorker,
  AssistantCodexUsage, GrokOAuth;

Var
  FailCount: Integer;
  TransportCalls: Integer;
  SignedConnection: TAssistantConnection;
  SignedSnapshot: TAccountUsageSnapshot;
  SignedError: String;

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

Procedure CheckText(Const Title, Actual, Expected: String);
Begin
  Check(Title, Actual = Expected);
  If Actual <> Expected Then
    Begin
      WriteLn('  actual: [', Actual, ']');
      WriteLn('  expected: [', Expected, ']');
    End;
End;

{$PUSH}{$HINTS OFF}
Function CountingGet(Const Url, ExtraHeaders: String; Out ResponseBody: String; Out StatusCode: Integer;
  Out ErrorText: String): Boolean;
Begin
  Inc(TransportCalls);
  ResponseBody := '';
  StatusCode := 500;
  ErrorText := 'Account usage fixture must not call transport.';
  Result := False;
End;

Function CountingPost(Const Url, JsonBody, ExtraHeaders: String; Out ResponseBody: String; Out StatusCode: Integer;
  Out ErrorText: String): Boolean;
Begin
  Inc(TransportCalls);
  ResponseBody := '';
  StatusCode := 500;
  ErrorText := 'Account usage fixture must not call transport.';
  Result := False;
End;

Function GrokFixtureGet(Const Url, ExtraHeaders: String; Out ResponseBody: String; Out StatusCode: Integer;
  Out ErrorText: String): Boolean;
Begin
  Inc(TransportCalls);
  ErrorText := '';
  If Pos('billing?format=credits', Url) = 0 Then
    Begin
      ResponseBody := '';
      StatusCode := 404;
      Result := False;
      Exit;
    End;
  { ExtraHeaders carries the bearer token. Do not write it. }
  If ExtraHeaders = '' Then
    Begin
      ResponseBody := '';
      StatusCode := 401;
      Result := False;
      Exit;
    End;
  ResponseBody := '{"config":{"creditUsagePercent":25,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY",' +
    '"end":"2026-10-11T20:55:00Z"}}}';
  StatusCode := 200;
  Result := True;
End;
{$POP}

Procedure TestOpenRouterBodies;
Var
  Snapshot: TAccountUsageSnapshot;
  ErrorText: String;
Begin
  Check('openrouter balance is known', ParseOpenRouterAccountUsage(
    '{"data":{"limit_remaining":18.2,"usage_daily":1.25}}', 'or-1', Snapshot, ErrorText) And Snapshot.Known And
    (ErrorText = '') And (Snapshot.ConnectionId = 'or-1'));
  CheckText('openrouter balance caption is Left', Snapshot.Caption, 'Left $18.20');
  CheckText('openrouter daily use has two decimal places', Snapshot.Hint,
    'Remaining 18.20 credits ($18.20). Daily 1.25 credits ($1.25). Fetched ' + FormatDateTime('yyyy-mm-dd hh:nn', Now));
  Check('openrouter monetary use rounds to two decimals', ParseOpenRouterAccountUsage(
    '{"data":{"limit_remaining":18.236,"usage_daily":2,"usage_weekly":3.456,"usage_monthly":4.2}}',
    'or-rounded', Snapshot, ErrorText) And Snapshot.Known);
  CheckText('openrouter rounded balance is Left', Snapshot.Caption, 'Left $18.24');
  CheckText('openrouter rounded use has two decimal places', Snapshot.Hint,
    'Remaining 18.24 credits ($18.24). Daily 2.00 credits ($2.00). This week 3.46 credits ($3.46). ' +
    'This month 4.20 credits ($4.20). Fetched ' + FormatDateTime('yyyy-mm-dd hh:nn', Now));

  Check('free request counter is shown', ParseOpenRouterAccountUsage(
    '{"data":{"limit_remaining":null,"free_model_daily_requests":{"remaining":12}}}', 'or-free', Snapshot, ErrorText) And
    Snapshot.Known And (Snapshot.Caption = 'Free 12 left') And (ErrorText = ''));

  Check('null limit without a counter is unknown', ParseOpenRouterAccountUsage('{"data":{"limit_remaining":null}}',
    'or-open', Snapshot, ErrorText) And (Not Snapshot.Known) And (Snapshot.Caption = '') And (ErrorText = ''));
  Check('null limit does not need a transport call', TransportCalls = 0);
End;

Procedure TestQuietConnections;
Var
  Connection: TAssistantConnection;
  Snapshot: TAccountUsageSnapshot;
  ErrorText: String;
Begin
  Connection := TAssistantConnection.Create;
  Try
    Connection.Preset := 'custom';
    Connection.Backend := 'openai-compatible';
    Connection.ApiBase := 'https://example.invalid/v1';
    Connection.Id := 'custom-1';
    Connection.KeySource := 'stored';
    Connection.KeyValue := '';
    Check('generic endpoint is not registered and stays unknown', (Not AccountUsageRegistered('openai-compatible')) And
      QueryAccountUsage(Connection, '', '', Snapshot, ErrorText) And (Not Snapshot.Known) And (ErrorText = '') And
      (Snapshot.Caption = ''));
    Check('custom connection leaves the usage label hidden', AccountUsageCaption(Snapshot, Connection.Id) = '');
    Check('custom base does not call transport', TransportCalls = 0);

    Connection.Backend := 'grok';
    Connection.Preset := 'grok';
    Connection.ApiBase := '';
    Connection.Id := 'grok-1';
    Connection.KeyValue := '';
    SetGrokCliAuthBody('');
    Check('unsigned grok is registered but unknown', AccountUsageRegistered('grok') And
      QueryAccountUsage(Connection, '', '', Snapshot, ErrorText) And (Not Snapshot.Known) And (ErrorText = '') And
      (Snapshot.Caption = ''));
    Check('unsigned grok leaves the usage label hidden', AccountUsageCaption(Snapshot, Connection.Id) = '');
    Check('unsigned grok does not call transport', TransportCalls = 0);
  Finally
    Connection.Free;
  End;
End;

Procedure TestCodexResult;
Const
  PrimaryReset = 1730937600;
  SecondaryReset = 1731542400;
Var
  Snapshot: TAccountUsageSnapshot;
  ErrorText, Body, PrimaryWhen, SecondaryWhen: String;
Begin
  PrimaryWhen := FormatDateTime('yyyy-mm-dd hh:nn', UnixToDateTime(PrimaryReset, False));
  SecondaryWhen := FormatDateTime('yyyy-mm-dd hh:nn', UnixToDateTime(SecondaryReset, False));
  Check('reset times are distinct', (PrimaryWhen <> '') And (PrimaryWhen <> SecondaryWhen));
  Body := Format('{"rateLimits":{"primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":%d},' +
    '"secondary":{"usedPercent":7,"windowDurationMins":10080,"resetsAt":%d}}}', [PrimaryReset, SecondaryReset]);
  Check('codex result parses', ParseCodexAccountUsage(Body, 'codex-1', Snapshot, ErrorText) And Snapshot.Known And
    (ErrorText = '') And (Pos('left', Snapshot.Hint) > 0));
  Check('codex parser stores the primary reset', Snapshot.HasReset And
    (Abs(Snapshot.ResetsAt - UnixToDateTime(PrimaryReset, False)) < (2 / 86400)));
  CheckText('codex result is remaining, matching Usage remaining', Snapshot.Caption, '5h 75% left · 7d 93% left');
  Check('settings can read the codex plan usage', Pos('5h 75% left · 7d 93% left', AccountUsageSettingsText('codex-1')) > 0);
  Check('codex hint contains both reset times', (Pos(PrimaryWhen, Snapshot.Hint) > 0) And
    (Pos(SecondaryWhen, Snapshot.Hint) > 0));
  If (Pos(PrimaryWhen, Snapshot.Hint) = 0) Or (Pos(SecondaryWhen, Snapshot.Hint) = 0) Then
    WriteLn('  hint: [', Snapshot.Hint, ']');

  Body := Format('{"rateLimits":{"rateLimitReachedType":"primary","primary":{"usedPercent":100,' +
    '"windowDurationMins":300,"resetsAt":%d}}}', [PrimaryReset]);
  Check('reached rate limit parses', ParseCodexAccountUsage(Body, 'codex-1', Snapshot, ErrorText) And Snapshot.Known And
    (ErrorText = ''));
  CheckText('reached rate limit captions Limit', Snapshot.Caption, 'Limit');

  Body := '{"rateLimits":{"primary":{"usedPercent":0,"windowDurationMins":300,"resetsAt":1},' +
    '"secondary":{"usedPercent":0,"windowDurationMins":10080,"resetsAt":2}}}';
  Check('unused codex windows parse', ParseCodexAccountUsage(Body, 'codex-1', Snapshot, ErrorText) And Snapshot.Known);
  CheckText('unused codex windows are 100% left', Snapshot.Caption, '5h 100% left · 7d 100% left');
End;

Procedure TestGrokBilling;
Var
  Snapshot: TAccountUsageSnapshot;
  ErrorText, When: String;
Begin
  When := FormatDateTime('mmmm d, hh:nn', UniversalTimeToLocal(ISO8601ToDate('2026-10-11T20:55:00Z', True)));
  Check('grok weekly pool parses', ParseGrokAccountUsage(
    '{"config":{"creditUsagePercent":25,"subscriptionTier":"SuperGrok Heavy","currentPeriod":{' +
    '"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2026-10-11T20:55:00.959221+00:00"},' +
    '"productUsage":[{"product":"GrokBuild","usagePercent":20},{"product":"GrokChat","usagePercent":5}]}}',
    'grok-1', Snapshot, ErrorText) And Snapshot.Known And (ErrorText = ''));
  Check('grok parser stores the billing window', Snapshot.HasReset And
    (Abs(Snapshot.ResetsAt - UniversalTimeToLocal(ISO8601ToDate('2026-10-11T20:55:00Z', True))) < (2 / 86400)));
  CheckText('grok weekly pool captions used percent', Snapshot.Caption, 'Credits used: 25%');
  Check('grok hint matches the Build usage summary', (Pos('Weekly limit: 25%', Snapshot.Hint) > 0) And
    (Pos('Next reset: ' + When, Snapshot.Hint) > 0) And (Pos('Grok Build: 20%', Snapshot.Hint) > 0) And
    (Pos('Plan: SuperGrok Heavy', Snapshot.Hint) > 0));
  If (Pos(When, Snapshot.Hint) = 0) Then
    WriteLn('  hint: [', Snapshot.Hint, ']');
  CheckText('settings can read the plan summary', AccountUsagePlanText('grok-1'), Snapshot.Hint);
  ClearAccountUsageSnapshot(Snapshot);
  Snapshot := AccountUsageForFooter('grok-1', Snapshot);
  Check('footer uses the published plan when the slot is empty', Snapshot.Caption = 'Credits used: 25%');

  Check('omitted grok percent on a fresh week is zero used', ParseGrokAccountUsage(
    '{"config":{"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2026-10-11T20:55:00Z"}}}', 'grok-1', Snapshot,
    ErrorText) And Snapshot.Known And (Snapshot.Caption = 'Credits used: 0%'));
  Check('Build session is preferred over an API key', SelectGrokCliCredential(
    '{"xai::api_key":{"key":"xai-secret","user_id":""},' +
    '"https://accounts.x.ai/sign-in":{"key":"session-token","user_id":"user-1","email":"hidden@example.com"}}',
    ErrorText, When) And (ErrorText = 'session-token') And (When = 'user-1'));
  Check('official Build slot does not need a user id', SelectGrokCliCredential(
    '{"https://auth.x.ai::b1a00492-073a-47ea-816f-4c329264a828":{"key":"session-jwt","auth_mode":"oauth"}}',
    ErrorText, When) And (ErrorText = 'session-jwt'));
End;

Type
  TFailedRefresh = Class(TGrokOAuthClient)
    Function HttpPostForm(Const Url, FormBody: String; Out ResponseBody: String; Out StatusCode: Integer): Boolean; Override;
  End;

Var
  RefreshCalls, QueryEntered, ReleaseQuery: LongInt;
  SawSettings, SawProject, SawCompatible: Boolean;

Function TFailedRefresh.HttpPostForm(Const Url, FormBody: String; Out ResponseBody: String; Out StatusCode: Integer): Boolean;
Begin
  InterlockedIncrement(RefreshCalls);
  ResponseBody := '{}';
  StatusCode := 503;
  Result := False;
End;

Function InspectRequest(Connection: TAssistantConnection; Const RuntimePath, ProfileDir: String; Out Snapshot: TAccountUsageSnapshot;
  Out ErrorText: String): Boolean;
Var
  ProjectFields: Boolean;
Begin
  ProjectFields := (Connection.Model = 'model') And (Connection.ApiBase = 'base') And (Connection.KeyEnv = 'KEY') And
    (Connection.Preset = 'preset') And (Connection.WireApi = 'wire') And (RuntimePath = 'runtime') And (ProfileDir = 'profile');
  If Connection.Backend = 'grok' Then
    Begin
      If (Connection.KeySource = 'stored') And (Connection.KeyValue = '') And (Connection.Id = 'original') Then
        If ProjectFields Then
          SawProject := True
        Else
          SawSettings := (Connection.Model = '') And (Connection.ApiBase = '') And (Connection.KeyEnv = '') And
            (Connection.Preset = '') And (Connection.WireApi = '') And (RuntimePath = '') And (ProfileDir = '');
    End
  Else
    Begin
      SawCompatible := ProjectFields And (Connection.KeySource = 'env') And (Connection.KeyValue = 'configured');
      InterlockedIncrement(QueryEntered);
      While InterlockedCompareExchange(ReleaseQuery, 0, 0) = 0 Do
        Sleep(1);
    End;
  ClearAccountUsageSnapshot(Snapshot);
  Snapshot.ConnectionId := Connection.Id;
  Snapshot.Known := True;
  Snapshot.Caption := 'fixture';
  ErrorText := '';
  Result := True;
End;

Procedure TestWorkerRequests;
Var
  Worker: TAccountUsageWorker;
  Item: TAssistantConnection;
  Slot: TAccountUsageSlot;
  Tokens: TGrokOAuthTokens;
  PreviousClient: TGrokOAuthClient;
  Deadline: QWord;

  Function ProjectWorker: TAccountUsageWorker;
  Begin
    Result := TAccountUsageWorker.CreateForProject(Slot, Item.Id, Item.Backend, 'model', 'base', 'env', 'KEY', 'configured',
      'preset', 'wire', 'runtime', 'profile');
  End;

Begin
  Item := TAssistantConnection.Create;
  Slot := TAccountUsageSlot.Create;
  PreviousClient := GrokOAuthClient;
  GrokOAuthClient := TFailedRefresh.Create;
  Try
    Tokens := Default(TGrokOAuthTokens);
    Tokens.AccessToken := 'expired';
    Tokens.RefreshToken := 'refreshable';
    Tokens.ExpiresAt := Now - 1;
    GrokOAuthClient.SetTokens(Tokens);
    RegisterAccountUsageQuery('grok', @InspectRequest);
    Item.Id := 'original';
    Item.Backend := 'grok';
    Item.Model := 'settings model';
    Item.KeyValue := 'settings key';
    Slot.SetActive(Item.Id);
    Worker := TAccountUsageWorker.CreateForSettings(Item);
    Worker.Start;
    Worker.WaitFor;
    Worker.Free;
    Worker := ProjectWorker;
    Worker.Start;
    Worker.WaitFor;
    Worker.Free;
    Check('both Grok requests discard stale credentials and preserve caller-specific fields', SawSettings And SawProject And (RefreshCalls = 2));
    Item.Backend := 'openai-compatible';
    RegisterAccountUsageQuery(Item.Backend, @InspectRequest);
    Worker := ProjectWorker;
    Worker.Start;
    Deadline := GetTickCount64 + 3000;
    While (InterlockedCompareExchange(QueryEntered, 0, 0) = 0) And (GetTickCount64 < Deadline) Do
      Sleep(1);
    Slot.SetActive('new-selection');
    InterlockedIncrement(ReleaseQuery);
    Worker.WaitFor;
    Check('compatible request retains project inputs', SawCompatible And (QueryEntered = 1));
    Check('pending result belongs only to the original account', Worker.QueryOk And (Worker.Snapshot.ConnectionId = 'original') And
      (AccountUsageCaption(Slot.ReadSnapshot, 'new-selection') = '') And (Slot.ReadSnapshot.Caption = ''));
    Worker.Free;
  Finally
    GrokOAuthClient.Free;
    GrokOAuthClient := PreviousClient;
    Slot.Release;
    Item.Free;
  End;
End;

Function FixturePlanUsage(Connection: TAssistantConnection; Const RuntimePath, ProfileDir: String;
  Out Snapshot: TAccountUsageSnapshot; Out ErrorText: String): Boolean;
Begin
  ClearAccountUsageSnapshot(Snapshot);
  ErrorText := '';
  Result := True;
  If Not Assigned(Connection) Then
    Exit;
  Snapshot.ConnectionId := Connection.Id;
  Snapshot.Known := True;
  Snapshot.Caption := 'Credits used: 12%';
  Snapshot.Hint := 'Weekly limit: 12%';
  Snapshot.FetchedAt := Now;
End;

Procedure TestPausedCodexDoesNotDropOtherFigures;
Var
  Worker: TAccountUsageWorker;
  Slot: TAccountUsageSlot;
Begin
  CancelCodexAccountUsage;
  Check('Codex reader pause is set', CodexAccountUsageCancelled);
  Slot := TAccountUsageSlot.Create;
  Try
    Slot.SetActive('grok-1');
    RegisterAccountUsageQuery('grok', @FixturePlanUsage);
    Worker := TAccountUsageWorker.CreateForProject(Slot, 'grok-1', 'grok', '', '', '', '', '', '', '', '', '');
    Try
      Worker.Start;
      Worker.WaitFor;
      Check('Grok figure is stored while the Codex reader is paused', Worker.QueryOk And
        (AccountUsageCaption(Slot.ReadSnapshot, 'grok-1') = 'Credits used: 12%'));
      Check('stored Grok figure is published for the footer',
        Pos('Credits used: 12%', AccountUsageSettingsText('grok-1')) > 0);
    Finally
      Worker.Free;
    End;
    Slot.SetActive('codex-1');
    RegisterAccountUsageQuery('codex', @FixturePlanUsage);
    Worker := TAccountUsageWorker.CreateForProject(Slot, 'codex-1', 'codex', '', '', '', '', '', '', '', 'runtime', 'profile');
    Try
      Worker.Start;
      Worker.WaitFor;
      Check('paused Codex read does not replace the figure', Worker.QueryOk And (Worker.Snapshot.Caption = 'Credits used: 12%') And
        (AccountUsageCaption(Slot.ReadSnapshot, 'codex-1') = ''));
    Finally
      Worker.Free;
    End;
  Finally
    Slot.Release;
    SetCodexAccountUsageIdle(False);
  End;
End;

Procedure TestFooterChoice;
Var
  Snapshot: TAccountUsageSnapshot;
  ErrorText, Applied: String;
Begin
  Check('footer fixture has a known caption', ParseOpenRouterAccountUsage('{"data":{"limit_remaining":18.2}}', 'or-1',
    Snapshot, ErrorText) And Snapshot.Known And (Snapshot.Caption <> ''));
  Applied := AccountUsageCaption(Snapshot, 'other-connection');
  Check('other connection is not the footer text', (Applied = '') And (Applied <> Snapshot.Caption));
  Check('other connection does not keep the hint', AccountUsageHint(Snapshot, 'other-connection') = '');
  Check('matching connection is the footer text', AccountUsageCaption(Snapshot, Snapshot.ConnectionId) = Snapshot.Caption);
End;

Procedure TestNoConnectionClick;
Var
  Click: TAccountUsageClick;
Begin
  { A running worker and a stored caption must not turn a missing connection into a read. }
  Click := AccountUsageClick('', 'grok', '', 'Credits used: 25%', 'Weekly limit', 'old-id', True, True);
  Check('empty connection warns', Click.Warning);
  Check('empty connection does not start a read', Not Click.StartRead);
  Check('empty connection does not follow up', Not Click.FollowUp);
  CheckText('empty connection warning', Click.Body, 'No connection is active. Choose a connection before reading plan usage.');
  Check('empty connection does not claim a connection', Pos('for this connection', Click.Body) = 0);
  Check('empty connection decision does not call transport', TransportCalls = 0);
End;

Procedure CheckDoesNotReport(Const Title, Backend, ApiBase: String);
Var
  Click: TAccountUsageClick;
Begin
  Check(Title + ' is not a plan report', Not AccountUsageReportsPlan(Backend, ApiBase));
  { A stored caption and a running worker must not turn this into a query or a not-yet message. }
  Click := AccountUsageClick('conn-1', Backend, ApiBase, 'Credits used: 25%', 'Weekly limit', 'conn-1', True, True);
  Check(Title + ' is information', Not Click.Warning);
  Check(Title + ' does not start a read', Not Click.StartRead);
  Check(Title + ' does not follow up', Not Click.FollowUp);
  CheckText(Title + ' message', Click.Body, 'This connection does not report plan usage.');
  Check(Title + ' does not say the figure is pending', Pos('not been reported', Click.Body) = 0);
End;

Procedure TestClaudeClick;
Var
  Click: TAccountUsageClick;
Begin
  Check('claude has no plan-usage query', Not AccountUsageReportsPlan('claude', ''));
  { The figure comes from the turn stream. A click shows it and never starts a read or a turn. }
  Click := AccountUsageClick('conn-1', 'claude', '', '5h 81% left', 'Weekly 98% left', '', False, True);
  Check('claude figure is information', Not Click.Warning);
  Check('claude figure does not start a read', Not Click.StartRead);
  Check('claude figure does not follow up', Not Click.FollowUp);
  CheckText('claude figure message', Click.Body, '5h 81% left' + LineEnding + LineEnding + 'Weekly 98% left');
  Click := AccountUsageClick('conn-1', 'claude', '', '', '', '', False, True);
  Check('claude without a figure is information', Not Click.Warning);
  Check('claude without a figure does not start a read', Not Click.StartRead);
  Check('claude without a figure says when it fills in', Pos('next turn starts', Click.Body) > 0);
  Check('claude without a figure does not say it is not reported', Pos('does not report', Click.Body) = 0);
  Check('claude click does not call transport', TransportCalls = 0);
End;

Procedure TestCannotReportClick;
Var
  Click: TAccountUsageClick;
Begin
  CheckDoesNotReport('custom compatible base', 'openai-compatible', 'https://example.invalid/v1');
  Check('openrouter can report plan usage', AccountUsageReportsPlan('openrouter', AssistantOpenRouterApiBase));
  Check('grok can report plan usage', AccountUsageReportsPlan('grok', ''));
  Check('codex can report plan usage', AccountUsageReportsPlan('codex', ''));
  Click := AccountUsageClick('conn-1', 'grok', '', 'Credits used: 25%', 'Weekly limit', 'conn-1', True, False);
  Check('closed slot warns', Click.Warning);
  Check('closed slot does not start a read', Not Click.StartRead);
  Check('closed slot does not follow up', Not Click.FollowUp);
  CheckText('closed slot message', Click.Body, 'Plan usage cannot be read right now.');
  Check('closed slot does not claim a read started', Pos('Reading plan usage', Click.Body) = 0);
  Check('cannot-report decision does not call transport', TransportCalls = 0);
End;

Procedure CheckFirstRead(Const Backend, ApiBase: String);
Var
  Click: TAccountUsageClick;
  Expected: String;
Begin
  Expected := 'Plan usage has not been reported for this connection yet.' + LineEnding + LineEnding +
    'Reading plan usage for the active connection. The Credits item will update when the read finishes.';
  Click := AccountUsageClick('conn-1', Backend, ApiBase, '', '', '', False, True);
  Check(Backend + ' first click is information', Not Click.Warning);
  Check(Backend + ' first click starts a read', Click.StartRead);
  Check(Backend + ' first click does not follow up', Not Click.FollowUp);
  CheckText(Backend + ' first click body', Click.Body, Expected);
End;

Procedure CheckInFlightRead(Const Backend, ApiBase: String);
Var
  Click: TAccountUsageClick;
  Expected: String;
Begin
  Expected := 'Plan usage has not been reported for this connection yet.' + LineEnding + LineEnding +
    'A read of the active connection is already in progress.';
  Click := AccountUsageClick('conn-1', Backend, ApiBase, '', '', 'conn-1', True, True);
  Check(Backend + ' in-flight read is information', Not Click.Warning);
  Check(Backend + ' in-flight read does not start another', Not Click.StartRead);
  Check(Backend + ' in-flight read does not follow up', Not Click.FollowUp);
  CheckText(Backend + ' in-flight read body', Click.Body, Expected);
End;

Procedure TestUsageClickRead;
Var
  Click: TAccountUsageClick;
  Figure, Expected: String;
Begin
  CheckFirstRead('grok', '');
  CheckFirstRead('codex', '');
  CheckFirstRead('openrouter', AssistantOpenRouterApiBase);
  CheckInFlightRead('grok', '');
  CheckInFlightRead('codex', '');
  CheckInFlightRead('openrouter', AssistantOpenRouterApiBase);
  Click := AccountUsageClick('conn-1', 'codex', '', '', '', 'other-id', True, True);
  Check('other attempt follows up', Click.FollowUp);
  Check('other attempt does not start a second read', Not Click.StartRead);
  Expected := 'Plan usage was not returned for this connection.' + LineEnding + LineEnding +
    'Reading plan usage for the active connection. The Credits item will update when the read finishes.';
  Click := AccountUsageClick('conn-1', 'openrouter', AssistantOpenRouterApiBase, '', '', 'conn-1', False, True);
  Check('missed read retries', Click.StartRead);
  Check('missed read does not follow up', Not Click.FollowUp);
  Check('missed read does not say not yet', Pos('not been reported', Click.Body) = 0);
  CheckText('missed read body', Click.Body, Expected);
  Figure := 'Credits used: 25%' + LineEnding + LineEnding + 'Weekly limit';
  Click := AccountUsageClick('conn-1', 'grok', '', 'Credits used: 25%', 'Weekly limit', '', False, True);
  Check('known figure refreshes', Click.StartRead);
  Check('known figure does not follow up', Not Click.FollowUp);
  CheckText('known figure body', Click.Body, Figure);
  Check('known figure does not say refreshing', Pos('Refreshing', Click.Body) = 0);
  Click := AccountUsageClick('conn-1', 'grok', '', '72% left', '', '', False, True);
  CheckText('caption without a hint', Click.Body, '72% left');
  Click := AccountUsageClick('conn-1', 'grok', '', '', 'Weekly limit', '', False, True);
  CheckText('hint without a caption', Click.Body, 'Weekly limit');
  Click := AccountUsageClick('conn-1', 'grok', '', 'Credits used: 25%', 'Weekly limit', 'conn-1', True, True);
  Check('in-flight known figure does not refresh', Not Click.StartRead);
  Check('in-flight known figure does not follow up', Not Click.FollowUp);
  CheckText('in-flight known figure body', Click.Body, Figure);
  Click := AccountUsageClick('conn-1', 'grok', '', 'Credits used: 25%', 'Weekly limit', 'old-id', True, True);
  Check('stale in-flight figure follows up', Click.FollowUp);
  Check('stale in-flight figure does not start a second read', Not Click.StartRead);
  CheckText('stale in-flight figure body', Click.Body, Figure);
  Check('read decision does not call transport', TransportCalls = 0);
End;

Procedure TestFooterAfterRead;
Var
  Empty, Kept, Fresh: TAccountUsageSnapshot;
  Decision: TAccountUsageClick;
  NowTime: TDateTime;
Begin
  ClearAccountUsageSnapshot(Empty);
  Empty.ConnectionId := 'conn-1';
  NowTime := EncodeDate(2026, 12, 8) + EncodeTime(12, 0, 0, 0);
  Kept := AccountUsageKeepOnFailure(Empty, 'conn-1', NowTime);
  Check('failed first read clears the figure', (Not Kept.Known) And (Kept.Caption = '') And (Kept.Hint = ''));
  Check('failed first read leaves the footer caption empty', AccountUsageCaption(Kept, 'conn-1') = '');
  Check('failed first read leaves the phone caption empty', AccountUsageHint(Kept, 'conn-1') = '');
  Decision := AccountUsageClick('conn-1', 'grok', '', '', '', '', False, True);
  Check('progress sentence stays in the dialog', Pos('Reading plan usage', Decision.Body) > 0);
  Check('progress sentence is not a footer caption', AccountUsageCaption(Kept, 'conn-1') <> Decision.Body);
  Check('progress ellipsis is not a footer caption', Pos('Reading…', AccountUsageCaption(Kept, 'conn-1')) = 0);
  ClearAccountUsageSnapshot(Fresh);
  Fresh.Known := True;
  Fresh.ConnectionId := 'conn-1';
  Fresh.Caption := 'Credits used: 25%';
  Fresh.Hint := 'Weekly limit';
  Fresh.FetchedAt := NowTime;
  Check('later read replaces the empty label', AccountUsageCaption(Fresh, 'conn-1') = 'Credits used: 25%');
  Kept := AccountUsageKeepOnFailure(Fresh, 'conn-1', NowTime + EncodeTime(0, 1, 0, 0));
  Check('recent failed refresh keeps the figure', Kept.Known And (Kept.Caption = 'Credits used: 25%') And
    (Kept.Hint = 'Could not refresh account usage.'));
  Check('kept figure is the phone caption', AccountUsageCaption(Kept, 'conn-1') = 'Credits used: 25%');
  Check('kept hint is not a progress sentence', Pos('Reading', AccountUsageHint(Kept, 'conn-1')) = 0);
  Check('footer test does not call transport', TransportCalls = 0);
End;

Procedure TestRefreshDue;
Var
  NowTime: TDateTime;
Begin
  NowTime := EncodeDate(2026, 12, 11) + EncodeTime(12, 0, 0, 0);
  Check('a wanted read is due at once', AccountUsageRefreshDue(True, False, 'conn-1', 'conn-1', NowTime, NowTime, True));
  Check('no attempt yet is due', AccountUsageRefreshDue(False, False, '', 'conn-1', 0, NowTime, False));
  Check('a changed connection is due', AccountUsageRefreshDue(False, False, 'old', 'conn-1', NowTime, NowTime, True));
  Check('a missing figure retries after 15 seconds',
    AccountUsageRefreshDue(False, False, 'conn-1', 'conn-1', NowTime, NowTime + EncodeTime(0, 0, 15, 0), False));
  Check('a missing figure waits out the 15 seconds',
    Not AccountUsageRefreshDue(False, False, 'conn-1', 'conn-1', NowTime, NowTime + EncodeTime(0, 0, 14, 0), False));
  Check('a running turn retries a known figure after 15 seconds',
    AccountUsageRefreshDue(False, True, 'conn-1', 'conn-1', NowTime, NowTime + EncodeTime(0, 0, 15, 0), True));
  Check('a quiet figure waits a minute',
    Not AccountUsageRefreshDue(False, False, 'conn-1', 'conn-1', NowTime, NowTime + EncodeTime(0, 0, 30, 0), True));
  Check('a quiet figure retries after a minute',
    AccountUsageRefreshDue(False, False, 'conn-1', 'conn-1', NowTime, NowTime + EncodeTime(0, 1, 0, 0), True));
  CheckText('the bar keeps the Build credit caption', AccountUsageBarText('Credits used: 25%'), 'Credits used: 25%');
  CheckText('another caption is unchanged', AccountUsageBarText('5h 88% left'), '5h 88% left');
  Check('refresh decision does not call transport', TransportCalls = 0);
End;

Begin
  FailCount := 0;
  TransportCalls := 0;
  SetAccountUsageCompatibleTransport(@CountingGet, @CountingPost);
  Try
    TestOpenRouterBodies;
    TestQuietConnections;
    TestCodexResult;
    TestGrokBilling;
    TestFooterChoice;
    TestNoConnectionClick;
    TestCannotReportClick;
  TestClaudeClick;
    TestUsageClickRead;
    TestFooterAfterRead;
    TestRefreshDue;
    Check('fixture never called transport', TransportCalls = 0);
  Finally
    SetAccountUsageCompatibleTransport(Nil, Nil);
  End;
  TransportCalls := 0;
  SetAccountUsageCompatibleTransport(@GrokFixtureGet, @CountingPost);
  Try
    SetGrokCliAuthBody('');
    SignedConnection := TAssistantConnection.Create;
    Try
      SignedConnection.Backend := 'grok';
      SignedConnection.Id := 'grok-signed';
      SignedConnection.KeyValue := 'fixture-token-not-a-real-key';
      Check('signed-in grok uses the injected billing call', QueryAccountUsage(SignedConnection, '', '', SignedSnapshot,
        SignedError) And SignedSnapshot.Known And (SignedSnapshot.Caption = 'Credits used: 25%') And (TransportCalls = 1) And
        (SignedError = ''));
      Check('signed-in grok shows the usage label', AccountUsageCaption(SignedSnapshot, SignedConnection.Id) =
        'Credits used: 25%');
    Finally
      SignedConnection.Free;
    End;
  Finally
    ClearGrokCliAuthBody;
    SetAccountUsageCompatibleTransport(Nil, Nil);
  End;
  TestWorkerRequests;
  TestPausedCodexDoesNotDropOtherFigures;
  If FailCount = 0 Then
    Begin
      WriteLn('All AssistantAccountUsage tests passed.');
      Halt(0);
    End
  Else
    Begin
      WriteLn(FailCount, ' AssistantAccountUsage test(s) failed.');
      Halt(1);
    End;
End.
