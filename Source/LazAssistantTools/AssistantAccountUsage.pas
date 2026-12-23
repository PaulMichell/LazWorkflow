Unit AssistantAccountUsage;

{ Account allowance for the status footer. Not the per-turn usage log.

  Size note: exceeds the 1000 line preference. OpenRouter, Codex and Grok
  share one snapshot and one registry; the Grok fetch stays here so the
  credential and HTTP bounds are not copied into a second unit.
  Reviewed 2026-12-11: the refresh decision stays beside the caption.
  It does not query, and no second service was added.

  grok is registered. The desktop OAuth token has grok-cli:access, which is
  the credential Grok Build uses for GET /v1/billing?format=credits. That is
  the weekly pool the Build usage screen shows. The status caption matches
  Build's credit bar ("Credits used: N%"). The hint matches Build's /usage
  summary ("Weekly limit" or "Monthly limit", then the reset). It is not the
  team management API, and this unit does not read a team id. claude stays
  unregistered: plan
  quota is an interactive screen, not a JSON result this program owns.
  openrouter is registered. GET /credits is the account balance and needs a
  management key; GET /key is the per-key limit and works with the chat key.
  A Generic Endpoint is not registered and does not open a socket. codex is registered. That read is a short-lived app-server and is
  not sent on the live turn client. A plan run does not pause it.
  Codex captions are remaining percent, matching the app's Usage remaining
  panel, not the raw usedPercent field. A missing registration is unknown,
  not an error, and does not open a socket.

  OpenRouter and Codex response parsers are plain functions so a fixture can
  fill a snapshot without a socket or a process. Caption and hint never receive
  a key, token, Authorization header, or account email.

  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils, AssistantConnections, AssistantCompatibleClient;

Type
  TAccountUsageSnapshot = Record
    Known: Boolean;
    ConnectionId: String;
    Caption: String;
    Hint: String;
    FetchedAt: TDateTime;
    { Parser reset. Not copied from the hint text. }
    ResetsAt: TDateTime;
    HasReset: Boolean;
  End;

  { HTTP backends ignore RuntimePath and ProfileDir. Codex uses them so this unit does not reach into the form. }
  TAccountUsageQuery = Function(Connection: TAssistantConnection; Const RuntimePath, ProfileDir: String;
    Out Snapshot: TAccountUsageSnapshot; Out ErrorText: String): Boolean;

Procedure ClearAccountUsageSnapshot(Out Snapshot: TAccountUsageSnapshot);
Procedure RegisterAccountUsageQuery(Const BackendId: String; Query: TAccountUsageQuery);
/// Does not append a turn-usage line and does not change the Settings usage sentence.
Function QueryAccountUsage(Connection: TAssistantConnection; Const RuntimePath, ProfileDir: String;
  Out Snapshot: TAccountUsageSnapshot; Out ErrorText: String): Boolean;
Function QueryWindowAccountUsage(Connection: TAssistantConnection; Const RuntimePath, ProfileDir: String;
  Out Snapshot: TAccountUsageSnapshot; Out ErrorText: String): Boolean;
Function AccountUsageRegistered(Const BackendId: String): Boolean;
/// Keeps a known figure for the same connection when it is under 15 minutes old. The caption is never an error. 
Function AccountUsageKeepOnFailure(Const Current: TAccountUsageSnapshot; Const ConnectionId: String;
  NowTime: TDateTime): TAccountUsageSnapshot;

Type
  { Shared by the footer and the usage worker. The worker may outlive the form. }
  TAccountUsageSlot = Class
  Private
    FLock: TRTLCriticalSection;
    FSnapshot: TAccountUsageSnapshot;
    FActiveId: String;
    FClosed: LongInt;
    FRefs: LongInt;
  Public
    Constructor Create;
    Destructor Destroy; Override;
    Procedure Retain;
    Procedure Release;
    Procedure Close;
    Function IsClosed: Boolean;
    Procedure SetActive(Const ConnectionId: String);
    Function ReadSnapshot: TAccountUsageSnapshot;
    { True when the caller should log one generic warning. A discarded result returns false. }
    Function StoreResult(Const Item: TAccountUsageSnapshot; QueryOk: Boolean): Boolean;
  End;
Function AccountUsageApplies(Const Snapshot: TAccountUsageSnapshot; Const ActiveConnectionId: String): Boolean;
Function AccountUsageCaption(Const Snapshot: TAccountUsageSnapshot; Const ActiveConnectionId: String): String;
Function AccountUsageHint(Const Snapshot: TAccountUsageSnapshot; Const ActiveConnectionId: String): String;

Type
  { Credits click. Does not open a socket, start a process, or read a key. }
  TAccountUsageClick = Record
    Warning: Boolean;
    StartRead: Boolean;
    FollowUp: Boolean;
    Body: String;
  End;

/// False for an unregistered backend, including a Generic Endpoint. Does not open a socket.
Function AccountUsageReportsPlan(Const Backend, ApiBase: String): Boolean;
/// Dialog text and whether the click should start or follow a plan-usage read. Does not query.
Function AccountUsageClick(Const ConnectionId, Backend, ApiBase, Caption, Hint, AttemptId: String;
  WorkerRunning, SlotOpen: Boolean): TAccountUsageClick;
/// True when the one-second timer should start another plan-usage read. Does not query.
/// A missing figure, a running turn, and a running plan retry every 15 seconds.
/// A quiet window with a figure retries every 60 seconds. Wanted is always due.
Function AccountUsageRefreshDue(Wanted, Active: Boolean; Const AttemptId, ConnectionId: String;
  AttemptAt, NowTime: TDateTime; HasCaption: Boolean): Boolean;
/// Painted allowance text. Grok stays "Credits used: N%", matching Build. A narrow bar keeps the percent.
Function AccountUsageBarText(Const Caption: String): String;
/// Last known plan summary for this connection, or empty. Not a turn-usage line.
Function AccountUsagePlanText(Const ConnectionId: String): String;
/// Caption the status bar shows, then the longer hint. Empty when this connection has no plan figure.
Function AccountUsageSettingsText(Const ConnectionId: String): String;
/// Makes a footer snapshot readable by Settings. Unknown or blank snapshots are ignored.
Procedure PublishAccountUsageSnapshot(Const Snapshot: TAccountUsageSnapshot);
/// Newest published snapshot, including a reset when a parser stored one.
Function LastAccountUsageSnapshot(Out Snapshot: TAccountUsageSnapshot): Boolean;
/// Newer of the footer slot and the last successful query. Empty connection id yields the slot item.
Function AccountUsageForFooter(Const ConnectionId: String; Const SlotItem: TAccountUsageSnapshot): TAccountUsageSnapshot;
Function ParseOpenRouterAccountUsage(Const Body, ConnectionId: String; Out Snapshot: TAccountUsageSnapshot;
  Out ErrorText: String): Boolean;
Function ParseCodexAccountUsage(Const Body, ConnectionId: String; Out Snapshot: TAccountUsageSnapshot;
  Out ErrorText: String): Boolean;
Function ParseGrokAccountUsage(Const Body, ConnectionId: String; Out Snapshot: TAccountUsageSnapshot;
  Out ErrorText: String): Boolean;
/// Reads rate_limit_info from a Claude Code rate_limit_event: the subscription's five-hour and seven-day windows.
Function ParseClaudeAccountUsage(Const RateLimitJson, ConnectionId: String; Out Snapshot: TAccountUsageSnapshot;
  Out ErrorText: String): Boolean;
/// Picks the Grok Build session from auth.json. Does not return an API key, email, or refresh token.
Function SelectGrokCliCredential(Const AuthBody: String; Out Token, UserId: String): Boolean;
/// Tests pass a stand-in auth.json. Empty body means no CLI session. Nil the override to read the file.
Procedure SetGrokCliAuthBody(Const Body: String);
Procedure ClearGrokCliAuthBody;
/// Both functions are required. A nil pair uses the real HTTPS client. Do not log the headers.
Procedure SetAccountUsageCompatibleTransport(GetFn: TCompatibleHttpGet; PostFn: TCompatibleHttpPost);

Implementation

Uses
  Classes, DateUtils, base64, fpjson, jsonparser, AssistantCodexUsage, AssistantHttps, AssistantOpenRouter, WorkflowLog;

Type
  TAccountUsageRegistration = Record
    BackendId: String;
    Query: TAccountUsageQuery;
  End;

  TUsageWindow = Record
    Present: Boolean;
    UsedPercent: Double;
    Minutes: Integer;
    ResetsAt: Int64;
    HasReset: Boolean;
  End;

Const
  { Secondary window joins the caption only while the whole line stays this short. }
  AccountUsageCaptionLimit = 32;

Var
  Registry: Array Of TAccountUsageRegistration;
  PublishedUsage: Array Of TAccountUsageSnapshot;
  RegistryLock: TRTLCriticalSection;
  RegistryReady: Boolean;
  AccountGet: TCompatibleHttpGet;
  AccountPost: TCompatibleHttpPost;

Procedure ClearAccountUsageSnapshot(Out Snapshot: TAccountUsageSnapshot);
Begin
  Snapshot.Known := False;
  Snapshot.ConnectionId := '';
  Snapshot.Caption := '';
  Snapshot.Hint := '';
  Snapshot.FetchedAt := 0;
  Snapshot.ResetsAt := 0;
  Snapshot.HasReset := False;
End;

Function FindQuery(Const BackendId: String): TAccountUsageQuery;
Var
  I: Integer;
Begin
  Result := Nil;
  If Not RegistryReady Then
    Exit;
  EnterCriticalSection(RegistryLock);
  Try
    For I := 0 To High(Registry) Do
      If Registry[I].BackendId = BackendId Then
        Exit(Registry[I].Query);
  Finally
    LeaveCriticalSection(RegistryLock);
  End;
End;

Procedure RegisterAccountUsageQuery(Const BackendId: String; Query: TAccountUsageQuery);
Var
  I, Count: Integer;
Begin
  If (BackendId = '') Or (Not Assigned(Query)) Or (Not RegistryReady) Then
    Exit;
  EnterCriticalSection(RegistryLock);
  Try
    For I := 0 To High(Registry) Do
      If Registry[I].BackendId = BackendId Then
        Begin
          Registry[I].Query := Query;
          Exit;
        End;
    Count := Length(Registry);
    SetLength(Registry, Count + 1);
    Registry[Count].BackendId := BackendId;
    Registry[Count].Query := Query;
  Finally
    LeaveCriticalSection(RegistryLock);
  End;
End;

Function QueryAccountUsage(Connection: TAssistantConnection; Const RuntimePath, ProfileDir: String;
  Out Snapshot: TAccountUsageSnapshot; Out ErrorText: String): Boolean;
Var
  Query: TAccountUsageQuery;
Begin
  ClearAccountUsageSnapshot(Snapshot);
  ErrorText := '';
  Result := True;
  If Not Assigned(Connection) Or (Connection.Backend = '') Then
    Exit;
  Snapshot.ConnectionId := Connection.Id;
  Query := FindQuery(Connection.Backend);
  If Not Assigned(Query) Then
    Exit;
  Try
    Result := Query(Connection, RuntimePath, ProfileDir, Snapshot, ErrorText);
  Except
    On E: Exception Do
      Begin
        ClearAccountUsageSnapshot(Snapshot);
        Snapshot.ConnectionId := Connection.Id;
        ErrorText := 'Account usage query failed.';
        Result := False;
        Exit;
      End;
  End;
  If Snapshot.ConnectionId = '' Then
    Snapshot.ConnectionId := Connection.Id;
  If (Not Result) And (ErrorText = '') Then
    ErrorText := 'Account usage query failed.';
End;

ThreadVar
  DeferGrokPublication: Boolean;

Function QueryWindowAccountUsage(Connection: TAssistantConnection; Const RuntimePath, ProfileDir: String;
  Out Snapshot: TAccountUsageSnapshot; Out ErrorText: String): Boolean;
Begin
  DeferGrokPublication := True;
  Try
    Result := QueryAccountUsage(Connection, RuntimePath, ProfileDir, Snapshot, ErrorText);
  Finally
    DeferGrokPublication := False;
  End;
End;

Function AccountUsageRegistered(Const BackendId: String): Boolean;
Begin
  Result := Assigned(FindQuery(BackendId));
End;

Function AccountUsageReportsPlan(Const Backend, ApiBase: String): Boolean;
Begin
  { ApiBase stays in the signature. A Generic Endpoint is not registered, so it never reports. }
  Result := AccountUsageRegistered(Backend);
  If ApiBase = '' Then
    Result := Result;
End;

Function AccountUsageClick(Const ConnectionId, Backend, ApiBase, Caption, Hint, AttemptId: String;
  WorkerRunning, SlotOpen: Boolean): TAccountUsageClick;
Var
  Attempted: Boolean;
Begin
  Result.Warning := False;
  Result.StartRead := False;
  Result.FollowUp := False;
  Result.Body := '';
  { No query, process, or credential read. The form starts the worker after this returns. }
  If ConnectionId = '' Then
    Begin
      Result.Warning := True;
      Result.Body := 'No connection is active. Choose a connection before reading plan usage.';
      Exit;
    End;
  If Backend = 'claude' Then
    Begin
      { Claude Code reports the subscription windows only inside a turn, so there is no read to start. A turn is never
        spent just to read them. }
      If (Caption <> '') Or (Hint <> '') Then
        Begin
          Result.Body := Caption;
          If (Hint <> '') And (Result.Body <> '') Then
            Result.Body := Result.Body + LineEnding + LineEnding;
          Result.Body := Result.Body + Hint;
        End
      Else
        Result.Body := 'Claude Code reports plan usage only while a turn runs, so it cannot be read on demand.' +
          LineEnding + LineEnding + 'The Credits item fills in when the next turn starts.';
      Exit;
    End;
  If Not AccountUsageReportsPlan(Backend, ApiBase) Then
    Begin
      Result.Body := 'This connection does not report plan usage.';
      Exit;
    End;
  If Not SlotOpen Then
    Begin
      Result.Warning := True;
      Result.Body := 'Plan usage cannot be read right now.';
      Exit;
    End;
  Attempted := AttemptId = ConnectionId;
  If WorkerRunning And (Not Attempted) Then
    Result.FollowUp := True;
  If (Caption <> '') Or (Hint <> '') Then
    Begin
      Result.Body := Caption;
      If Hint <> '' Then
        Begin
          If Result.Body <> '' Then
            Result.Body := Result.Body + LineEnding + LineEnding;
          Result.Body := Result.Body + Hint;
        End;
      If Not WorkerRunning Then
        Result.StartRead := True;
      Exit;
    End;
  If WorkerRunning Then
    Begin
      Result.Body := 'Plan usage has not been reported for this connection yet.' + LineEnding + LineEnding +
        'A read of the active connection is already in progress.';
      Exit;
    End;
  Result.StartRead := True;
  If Attempted Then
    Result.Body := 'Plan usage was not returned for this connection.' + LineEnding + LineEnding +
      'Reading plan usage for the active connection. The Credits item will update when the read finishes.'
  Else
    Result.Body := 'Plan usage has not been reported for this connection yet.' + LineEnding + LineEnding +
      'Reading plan usage for the active connection. The Credits item will update when the read finishes.';
End;

Function AccountUsageRefreshDue(Wanted, Active: Boolean; Const AttemptId, ConnectionId: String;
  AttemptAt, NowTime: TDateTime; HasCaption: Boolean): Boolean;
Begin
  If Wanted Or (AttemptAt <= 0) Or (AttemptId <> ConnectionId) Then
    Exit(True);
  If Not HasCaption Or Active Then
    Result := (NowTime - AttemptAt) >= EncodeTime(0, 0, 15, 0)
  Else
    Result := (NowTime - AttemptAt) >= EncodeTime(0, 1, 0, 0);
End;

Function AccountUsageBarText(Const Caption: String): String;
Begin
  { Do not rewrite "Credits used: N%" to "N% used". That hid that the figure is credits. }
  Result := Caption;
End;

Constructor TAccountUsageSlot.Create;
Begin
  Inherited Create;
  InitCriticalSection(FLock);
  FRefs := 1;
End;

Destructor TAccountUsageSlot.Destroy;
Begin
  DoneCriticalSection(FLock);
  Inherited Destroy;
End;

Procedure TAccountUsageSlot.Retain;
Begin
  InterlockedIncrement(FRefs);
End;

Procedure TAccountUsageSlot.Release;
Begin
  If InterlockedDecrement(FRefs) = 0 Then
    Free;
End;

Procedure TAccountUsageSlot.Close;
Begin
  EnterCriticalSection(FLock);
  Try
    FClosed := 1;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAccountUsageSlot.IsClosed: Boolean;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FClosed <> 0;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Procedure TAccountUsageSlot.SetActive(Const ConnectionId: String);
Begin
  EnterCriticalSection(FLock);
  Try
    FActiveId := ConnectionId;
    ClearAccountUsageSnapshot(FSnapshot);
    FSnapshot.ConnectionId := ConnectionId;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Function TAccountUsageSlot.ReadSnapshot: TAccountUsageSnapshot;
Begin
  EnterCriticalSection(FLock);
  Try
    Result := FSnapshot;
  Finally
    LeaveCriticalSection(FLock);
  End;
End;

Procedure RememberAccountUsage(Const Snapshot: TAccountUsageSnapshot); Forward;

Function TAccountUsageSlot.StoreResult(Const Item: TAccountUsageSnapshot; QueryOk: Boolean): Boolean;
Var
  Published: TAccountUsageSnapshot;
  ShouldPublish: Boolean;
Begin
  Result := False;
  ShouldPublish := False;
  EnterCriticalSection(FLock);
  Try
    If (FClosed <> 0) Or (Item.ConnectionId <> FActiveId) Then
      Exit;
    If QueryOk Then
      FSnapshot := Item
    Else
      Begin
        Result := True;
        FSnapshot := AccountUsageKeepOnFailure(FSnapshot, FActiveId, Now);
      End;
    Published := FSnapshot;
    ShouldPublish := True;
  Finally
    LeaveCriticalSection(FLock);
  End;
  If ShouldPublish Then
    RememberAccountUsage(Published);
End;

Function AccountUsageKeepOnFailure(Const Current: TAccountUsageSnapshot; Const ConnectionId: String;
  NowTime: TDateTime): TAccountUsageSnapshot;
Begin
  Result := Current;
  If (Not Current.Known) Or (Current.Caption = '') Or (Current.ConnectionId = '') Or
    (Current.ConnectionId <> ConnectionId) Or (Current.FetchedAt <= 0) Or
    ((NowTime - Current.FetchedAt) >= (15 / (24 * 60))) Then
    Begin
      ClearAccountUsageSnapshot(Result);
      Result.ConnectionId := ConnectionId;
      Exit;
    End;
  Result.Hint := 'Could not refresh account usage.';
End;

Function AccountUsageApplies(Const Snapshot: TAccountUsageSnapshot; Const ActiveConnectionId: String): Boolean;
Begin
  Result := Snapshot.Known And (Snapshot.Caption <> '') And (Snapshot.ConnectionId <> '') And
    (Snapshot.ConnectionId = ActiveConnectionId);
End;

Function AccountUsageCaption(Const Snapshot: TAccountUsageSnapshot; Const ActiveConnectionId: String): String;
Begin
  If AccountUsageApplies(Snapshot, ActiveConnectionId) Then
    Result := Snapshot.Caption
  Else
    Result := '';
End;

Function AccountUsageHint(Const Snapshot: TAccountUsageSnapshot; Const ActiveConnectionId: String): String;
Begin
  If AccountUsageApplies(Snapshot, ActiveConnectionId) Then
    Result := Snapshot.Hint
  Else
    Result := '';
End;

Procedure RememberAccountUsage(Const Snapshot: TAccountUsageSnapshot);
Var
  I: Integer;
Begin
  If (Not Snapshot.Known) Or (Snapshot.ConnectionId = '') Or (Not RegistryReady) Then
    Exit;
  EnterCriticalSection(RegistryLock);
  Try
    For I := 0 To High(PublishedUsage) Do
      If PublishedUsage[I].ConnectionId = Snapshot.ConnectionId Then
        Begin
          PublishedUsage[I] := Snapshot;
          Exit;
        End;
    SetLength(PublishedUsage, Length(PublishedUsage) + 1);
    PublishedUsage[High(PublishedUsage)] := Snapshot;
  Finally
    LeaveCriticalSection(RegistryLock);
  End;
End;

Function PublishedAccountUsage(Const ConnectionId: String; Out Snapshot: TAccountUsageSnapshot): Boolean;
Var
  I: Integer;
Begin
  Result := False;
  ClearAccountUsageSnapshot(Snapshot);
  If (ConnectionId = '') Or (Not RegistryReady) Then
    Exit;
  EnterCriticalSection(RegistryLock);
  Try
    For I := 0 To High(PublishedUsage) Do
      If (PublishedUsage[I].ConnectionId = ConnectionId) And PublishedUsage[I].Known And
        (PublishedUsage[I].Caption <> '') Then
        Begin
          Snapshot := PublishedUsage[I];
          Exit(True);
        End;
  Finally
    LeaveCriticalSection(RegistryLock);
  End;
End;

Function AccountUsagePlanText(Const ConnectionId: String): String;
Var
  Snapshot: TAccountUsageSnapshot;
Begin
  If PublishedAccountUsage(ConnectionId, Snapshot) Then
    Result := Snapshot.Hint
  Else
    Result := '';
End;

Function AccountUsageSettingsText(Const ConnectionId: String): String;
Var
  Snapshot: TAccountUsageSnapshot;
Begin
  Result := '';
  If Not PublishedAccountUsage(ConnectionId, Snapshot) Then
    Exit;
  Result := Snapshot.Caption;
  If (Snapshot.Hint <> '') And (Snapshot.Hint <> Result) Then
    Begin
      If Result <> '' Then
        Result := Result + LineEnding;
      Result := Result + Snapshot.Hint;
    End;
End;

Procedure PublishAccountUsageSnapshot(Const Snapshot: TAccountUsageSnapshot);
Begin
  RememberAccountUsage(Snapshot);
End;

Function LastAccountUsageSnapshot(Out Snapshot: TAccountUsageSnapshot): Boolean;
Var
  I: Integer;
  Best: TDateTime;
Begin
  Result := False;
  ClearAccountUsageSnapshot(Snapshot);
  If Not RegistryReady Then
    Exit;
  Best := 0;
  EnterCriticalSection(RegistryLock);
  Try
    For I := 0 To High(PublishedUsage) Do
      If PublishedUsage[I].Known And (PublishedUsage[I].FetchedAt >= Best) Then
        Begin
          Best := PublishedUsage[I].FetchedAt;
          Snapshot := PublishedUsage[I];
          Result := True;
        End;
  Finally
    LeaveCriticalSection(RegistryLock);
  End;
End;

Function AccountUsageForFooter(Const ConnectionId: String; Const SlotItem: TAccountUsageSnapshot): TAccountUsageSnapshot;
Var
  Published: TAccountUsageSnapshot;
Begin
  Result := SlotItem;
  If Not PublishedAccountUsage(ConnectionId, Published) Then
    Exit;
  If (Not AccountUsageApplies(Result, ConnectionId)) Or (Published.FetchedAt >= Result.FetchedAt) Then
    Result := Published;
End;

Function DotDecimal(Const Text: String): String;
Begin
  Result := StringReplace(Text, ',', '.', []);
End;

Function FormatCredits(Value: Double): String;
Var
  Text: String;
  DotAt: Integer;
Begin
  Text := DotDecimal(FormatFloat('0.00####', Value));
  DotAt := Pos('.', Text);
  While (DotAt > 0) And (Length(Text) > DotAt + 2) And (Text[Length(Text)] = '0') Do
    Delete(Text, Length(Text), 1);
  Result := 'Left $' + Text;
End;

Function FormatAmount(Value: Double): String;
Var
  Text: String;
  DotAt: Integer;
Begin
  Text := DotDecimal(FormatFloat('0.####', Value));
  DotAt := Pos('.', Text);
  If DotAt = Length(Text) Then
    Delete(Text, DotAt, 1);
  Result := Text;
End;

Function PercentText(Value: Double): String;
Begin
  If Abs(Value - Round(Value)) < 0.05 Then
    Result := IntToStr(Round(Value))
  Else
    Result := DotDecimal(FormatFloat('0.0', Value));
  Result := Result + '%';
End;

Function WindowTag(Minutes: Integer): String;
Begin
  If Minutes = 300 Then
    Result := '5h'
  Else If Minutes = 10080 Then
    Result := '7d'
  Else
    Result := IntToStr(Minutes) + 'm';
End;

Function SafeToken(Const Value: String): String;
Var
  I: Integer;
Begin
  Result := '';
  If (Value = '') Or (Length(Value) > 32) Then
    Exit;
  For I := 1 To Length(Value) Do
    If Not (Value[I] In ['a'..'z', 'A'..'Z', '0'..'9', '_', '-']) Then
      Exit;
  Result := Value;
End;

Function JsonObject(Data: TJSONData): TJSONObject;
Begin
  If Data Is TJSONObject Then
    Result := TJSONObject(Data)
  Else
    Result := Nil;
End;

Function NumberValue(Node: TJSONData; Out Value: Double): Boolean;
Var
  Text: String;
Begin
  Result := False;
  Value := 0;
  If Not Assigned(Node) Then
    Exit;
  If Node.JSONType = jtNumber Then
    Begin
      Value := Node.AsFloat;
      Exit(True);
    End;
  If Node.JSONType <> jtString Then
    Exit;
  Text := DotDecimal(Trim(Node.AsString));
  Result := TryStrToFloat(Text, Value, DefaultFormatSettings);
  If Result Then
    Exit;
  { DefaultFormatSettings may still expect a comma. Accept a dot either way. }
  Result := TryStrToFloat(StringReplace(Text, '.', ',', []), Value);
End;

Procedure NoteFetched(Var Snapshot: TAccountUsageSnapshot);
Begin
  Snapshot.FetchedAt := Now;
End;

Function CreditAndMoney(Value: Double): String;
Begin
  { OpenRouter credits are denominated in US dollars. Show both figures. }
  Result := FormatAmount(Value) + ' credits ($' + FormatAmount(Value) + ')';
End;

Function AppendUsageWindow(Const LabelText: String; Payload: TJSONObject; Const FieldName, Current: String): String;
Var
  Amount: Double;
Begin
  Result := Current;
  If Not NumberValue(Payload.Find(FieldName), Amount) Then
    Exit;
  If Result <> '' Then
    Result := Result + '. ';
  Result := Result + LabelText + ' ' + CreditAndMoney(Amount);
End;

Function OpenRouterHint(Payload: TJSONObject): String;
Begin
  Result := '';
  Result := AppendUsageWindow('Daily', Payload, 'usage_daily', Result);
  Result := AppendUsageWindow('This week', Payload, 'usage_weekly', Result);
  Result := AppendUsageWindow('This month', Payload, 'usage_monthly', Result);
  If Result <> '' Then
    Result := Result + '. ';
  Result := Result + 'Fetched ' + FormatDateTime('yyyy-mm-dd hh:nn', Now);
End;

Function ParseOpenRouterAccountUsage(Const Body, ConnectionId: String; Out Snapshot: TAccountUsageSnapshot;
  Out ErrorText: String): Boolean;
Var
  Data: TJSONData;
  Root, Payload, FreeRequests: TJSONObject;
  LimitNode, RemainNode: TJSONData;
  Amount, Remaining: Double;
Begin
  Result := False;
  ErrorText := '';
  ClearAccountUsageSnapshot(Snapshot);
  Snapshot.ConnectionId := ConnectionId;
  Data := Nil;
  Try
    Try
      Data := GetJSON(Body);
    Except
      On E: Exception Do
        Begin
          ErrorText := 'OpenRouter key usage was not JSON.';
          Exit;
        End;
    End;
    Root := JsonObject(Data);
    If Not Assigned(Root) Then
      Begin
        ErrorText := 'OpenRouter key usage was not an object.';
        Exit;
      End;
    Payload := JsonObject(Root.Find('data'));
    If Not Assigned(Payload) Then
      Begin
        ErrorText := 'OpenRouter key usage had no data object.';
        Exit;
      End;
    LimitNode := Payload.Find('limit_remaining');
    If NumberValue(LimitNode, Amount) Then
      Begin
        Snapshot.Known := True;
        Snapshot.Caption := FormatCredits(Amount);
        Snapshot.Hint := 'Remaining ' + CreditAndMoney(Amount) + '. ' + OpenRouterHint(Payload);
        NoteFetched(Snapshot);
        Result := True;
        Exit;
      End;
    If Assigned(LimitNode) And (LimitNode.JSONType = jtNull) Then
      Begin
        FreeRequests := JsonObject(Payload.Find('free_model_daily_requests'));
        RemainNode := Nil;
        If Assigned(FreeRequests) Then
          RemainNode := FreeRequests.Find('remaining');
        If NumberValue(RemainNode, Remaining) Then
          Begin
            Snapshot.Known := True;
            Snapshot.Caption := Format('Free %d left', [Round(Remaining)]);
            Snapshot.Hint := OpenRouterHint(Payload);
            NoteFetched(Snapshot);
            Result := True;
            Exit;
          End;
        { Explicit null limit and no free-request counter: unlimited, nothing to show. }
        NoteFetched(Snapshot);
        Result := True;
        Exit;
      End;
    ErrorText := 'OpenRouter key usage did not include a balance.';
  Finally
    Data.Free;
  End;
End;

Function ResetText(ResetsAt: Int64): String;
Begin
  If ResetsAt <= 0 Then
    Result := ''
  Else
    { UnixToDateTime without the flag returns UTC. The footer clock is local. }
    Result := FormatDateTime('yyyy-mm-dd hh:nn', UnixToDateTime(ResetsAt, False));
End;

Function ReadWindow(Node: TJSONData; Out Window: TUsageWindow; Out ErrorText: String): Boolean;
Var
  Obj: TJSONObject;
  Used: Double;
  Minutes: Double;
  ResetAt: Double;
Begin
  Result := False;
  ErrorText := '';
  Window.Present := False;
  Window.UsedPercent := 0;
  Window.Minutes := 0;
  Window.ResetsAt := 0;
  Window.HasReset := False;
  If (Node = Nil) Or (Node.JSONType = jtNull) Then
    Begin
      Result := True;
      Exit;
    End;
  Obj := JsonObject(Node);
  If Not Assigned(Obj) Then
    Begin
      ErrorText := 'Codex rate-limit window was not an object.';
      Exit;
    End;
  If Not NumberValue(Obj.Find('usedPercent'), Used) Then
    Begin
      ErrorText := 'Codex rate-limit window had no used percent.';
      Exit;
    End;
  If Not NumberValue(Obj.Find('windowDurationMins'), Minutes) Then
    Begin
      ErrorText := 'Codex rate-limit window had no duration.';
      Exit;
    End;
  If Minutes < 0 Then
    Begin
      ErrorText := 'Codex rate-limit window had no duration.';
      Exit;
    End;
  Window.Present := True;
  Window.UsedPercent := Used;
  Window.Minutes := Round(Minutes);
  If NumberValue(Obj.Find('resetsAt'), ResetAt) And (ResetAt > 0) Then
    Begin
      Window.ResetsAt := Round(ResetAt);
      Window.HasReset := Window.ResetsAt > 0;
    End;
  Result := True;
End;

Function RemainingPercent(Used: Double): Double;
Begin
  Result := 100 - Used;
  If Result < 0 Then
    Result := 0
  Else If Result > 100 Then
    Result := 100;
End;

Function WindowCaption(Const Window: TUsageWindow): String;
Begin
  { Codex Usage remaining shows 100 - usedPercent. 0% used is 100% left. }
  Result := WindowTag(Window.Minutes) + ' ' + PercentText(RemainingPercent(Window.UsedPercent)) + ' left';
End;

Procedure NoteSnapshotUnixReset(Var Snapshot: TAccountUsageSnapshot; ResetUnix: Int64);
Begin
  Snapshot.HasReset := False;
  Snapshot.ResetsAt := 0;
  If ResetUnix <= 0 Then
    Exit;
  { Same local clock as the hint. Not parsed back out of the hint text. }
  Snapshot.ResetsAt := UnixToDateTime(ResetUnix, False);
  Snapshot.HasReset := Snapshot.ResetsAt > 0;
End;

Function ChosenCodexReset(Const Primary, Secondary: TUsageWindow; Const ReachedName: String): Int64;
Begin
  Result := 0;
  If SameText(ReachedName, 'secondary') And Secondary.HasReset Then
    Exit(Secondary.ResetsAt);
  If SameText(ReachedName, 'primary') And Primary.HasReset Then
    Exit(Primary.ResetsAt);
  If Primary.HasReset And (Primary.UsedPercent >= 100) Then
    Exit(Primary.ResetsAt);
  If Secondary.HasReset And (Secondary.UsedPercent >= 100) Then
    Exit(Secondary.ResetsAt);
  If Primary.HasReset Then
    Exit(Primary.ResetsAt);
  If Secondary.HasReset Then
    Result := Secondary.ResetsAt;
End;

Function WindowHint(Const Window: TUsageWindow): String;
Var
  When: String;
Begin
  Result := PercentText(RemainingPercent(Window.UsedPercent)) + ' of the ' + WindowTag(Window.Minutes) + ' window left';
  When := ResetText(Window.ResetsAt);
  If When <> '' Then
    Result := Result + ', resets ' + When;
End;

Function SelectCodexLimits(Root: TJSONObject): TJSONObject;
Var
  Node: TJSONData;
  ById: TJSONObject;
Begin
  Result := Nil;
  If Not Assigned(Root) Then
    Exit;
  Node := Root.Find('result');
  If Node Is TJSONObject Then
    Root := TJSONObject(Node);
  Node := Root.Find('rateLimitsByLimitId');
  If Node Is TJSONObject Then
    Begin
      ById := TJSONObject(Node);
      If ById.Find('codex') Is TJSONObject Then
        Exit(TJSONObject(ById.Find('codex')));
    End;
  If Root.Find('rateLimits') Is TJSONObject Then
    Exit(TJSONObject(Root.Find('rateLimits')));
  If Root.Find('primary') Is TJSONObject Then
    Result := Root;
End;

Function LimitReachedName(Limits: TJSONObject; Out Name: String): Boolean;
Var
  Node: TJSONData;
Begin
  Result := False;
  Name := '';
  If Not Assigned(Limits) Then
    Exit;
  Node := Limits.Find('rateLimitReachedType');
  If (Node = Nil) Or (Node.JSONType = jtNull) Then
    Exit;
  If Node.JSONType = jtString Then
    Begin
      Name := SafeToken(Node.AsString);
      Result := Name <> '';
    End
  Else If Node.JSONType = jtBoolean Then
    Result := Node.AsBoolean;
End;

Function ParseCodexAccountUsage(Const Body, ConnectionId: String; Out Snapshot: TAccountUsageSnapshot;
  Out ErrorText: String): Boolean;
Var
  Data: TJSONData;
  Limits: TJSONObject;
  Primary, Secondary: TUsageWindow;
  Caption, Hint, ReachedName: String;
  Reached: Boolean;
Begin
  Result := False;
  ErrorText := '';
  ClearAccountUsageSnapshot(Snapshot);
  Snapshot.ConnectionId := ConnectionId;
  Data := Nil;
  Try
    Try
      Data := GetJSON(Body);
    Except
      On E: Exception Do
        Begin
          ErrorText := 'Codex rate limits were not JSON.';
          Exit;
        End;
    End;
    Limits := SelectCodexLimits(JsonObject(Data));
    If Not Assigned(Limits) Then
      Begin
        ErrorText := 'Codex rate limits were not in the result.';
        Exit;
      End;
    If Not ReadWindow(Limits.Find('primary'), Primary, ErrorText) Then
      Exit;
    If Not Primary.Present Then
      Begin
        ErrorText := 'Codex rate limits had no primary window.';
        Exit;
      End;
    If Not ReadWindow(Limits.Find('secondary'), Secondary, ErrorText) Then
      Exit;
    Caption := WindowCaption(Primary);
    Hint := WindowHint(Primary);
    If Secondary.Present Then
      Begin
        If Length(Caption + ' · ' + WindowCaption(Secondary)) <= AccountUsageCaptionLimit Then
          Caption := Caption + ' · ' + WindowCaption(Secondary);
        Hint := Hint + '. ' + WindowHint(Secondary);
      End;
    Reached := LimitReachedName(Limits, ReachedName);
    If Reached Then
      Begin
        Caption := 'Limit';
        If ReachedName <> '' Then
          Hint := 'Rate limit reached (' + ReachedName + '). ' + Hint
        Else
          Hint := 'Rate limit reached. ' + Hint;
      End;
    Snapshot.Known := True;
    Snapshot.Caption := Caption;
    Snapshot.Hint := Hint;
    NoteSnapshotUnixReset(Snapshot, ChosenCodexReset(Primary, Secondary, ReachedName));
    NoteFetched(Snapshot);
    RememberAccountUsage(Snapshot);
    Result := True;
  Finally
    Data.Free;
  End;
End;

{ Claude Code reports utilization as a fraction, not a percentage. }
Function ReadClaudeWindow(Windows: TJSONObject; Const Key: String; Minutes: Integer; Out Window: TUsageWindow): Boolean;
Var
  Node: TJSONObject;
  Utilisation, ResetAt: Double;
Begin
  Result := False;
  Window.Present := False;
  Window.UsedPercent := 0;
  Window.Minutes := Minutes;
  Window.ResetsAt := 0;
  Window.HasReset := False;
  If Not Assigned(Windows) Then
    Exit;
  Node := JsonObject(Windows.Find(Key));
  If (Not Assigned(Node)) Or (Not NumberValue(Node.Find('utilization'), Utilisation)) Then
    Exit;
  Window.Present := True;
  Window.UsedPercent := Utilisation * 100;
  If NumberValue(Node.Find('resetsAt'), ResetAt) And (ResetAt > 0) Then
    Begin
      Window.ResetsAt := Trunc(ResetAt);
      Window.HasReset := True;
    End;
  Result := True;
End;

Function ParseClaudeAccountUsage(Const RateLimitJson, ConnectionId: String; Out Snapshot: TAccountUsageSnapshot;
  Out ErrorText: String): Boolean;
Var
  Data: TJSONData;
  Info, Windows: TJSONObject;
  FiveHour, SevenDay: TUsageWindow;
  Caption, Hint, LimitType: String;
Begin
  Result := False;
  ErrorText := '';
  ClearAccountUsageSnapshot(Snapshot);
  Snapshot.ConnectionId := ConnectionId;
  Data := Nil;
  Try
    Try
      Data := GetJSON(RateLimitJson);
    Except
      On EParserError Do
        Begin
          ErrorText := 'Claude rate limits were not JSON.';
          Exit;
        End;
    End;
    Info := JsonObject(Data);
    If Not Assigned(Info) Then
      Begin
        ErrorText := 'Claude rate limits were not an object.';
        Exit;
      End;
    Windows := JsonObject(Info.Find('unifiedWindows'));
    ReadClaudeWindow(Windows, 'five_hour', 300, FiveHour);
    ReadClaudeWindow(Windows, 'seven_day', 10080, SevenDay);
    If (Not FiveHour.Present) And (Not SevenDay.Present) Then
      Begin
        ErrorText := 'Claude rate limits had no usage window.';
        Exit;
      End;
    If FiveHour.Present Then
      Begin
        Caption := WindowCaption(FiveHour);
        Hint := WindowHint(FiveHour);
        If SevenDay.Present Then
          Begin
            If Length(Caption + ' · ' + WindowCaption(SevenDay)) <= AccountUsageCaptionLimit Then
              Caption := Caption + ' · ' + WindowCaption(SevenDay);
            Hint := Hint + '. ' + WindowHint(SevenDay);
          End;
      End
    Else
      Begin
        Caption := WindowCaption(SevenDay);
        Hint := WindowHint(SevenDay);
      End;
    LimitType := Info.Get('rateLimitType', '');
    If (Info.Find('status') Is TJSONString) And (Info.Get('status', '') <> 'allowed') Then
      Begin
        Caption := 'Limit';
        Hint := 'Claude subscription limit reached. ' + Hint;
        If (LimitType = 'seven_day') And SevenDay.HasReset Then
          NoteSnapshotUnixReset(Snapshot, SevenDay.ResetsAt)
        Else If FiveHour.HasReset Then
          NoteSnapshotUnixReset(Snapshot, FiveHour.ResetsAt)
        Else
          NoteSnapshotUnixReset(Snapshot, SevenDay.ResetsAt);
      End
    Else If FiveHour.HasReset Then
      NoteSnapshotUnixReset(Snapshot, FiveHour.ResetsAt)
    Else
      NoteSnapshotUnixReset(Snapshot, SevenDay.ResetsAt);
    Snapshot.Known := True;
    Snapshot.Caption := Caption;
    Snapshot.Hint := Hint;
    NoteFetched(Snapshot);
    RememberAccountUsage(Snapshot);
    Result := True;
  Finally
    Data.Free;
  End;
End;

Procedure SetAccountUsageCompatibleTransport(GetFn: TCompatibleHttpGet; PostFn: TCompatibleHttpPost);
Begin
  If Assigned(GetFn) And Assigned(PostFn) Then
    Begin
      AccountGet := GetFn;
      AccountPost := PostFn;
    End
  Else
    Begin
      AccountGet := Nil;
      AccountPost := Nil;
    End;
End;

Procedure ApplyOpenRouterCredits(Var Snapshot: TAccountUsageSnapshot; Purchased, Used: Double);
Var
  AccountText: String;
Begin
  AccountText := 'Account ' + CreditAndMoney(Purchased - Used) + ' of ' + CreditAndMoney(Purchased) + ' purchased.';
  Snapshot.Known := True;
  Snapshot.Caption := FormatCredits(Purchased - Used);
  If Snapshot.Hint = '' Then
    Snapshot.Hint := AccountText
  Else If Pos('Account ', Snapshot.Hint) <> 1 Then
    Snapshot.Hint := AccountText + ' ' + Snapshot.Hint;
  NoteFetched(Snapshot);
End;

Function QueryOpenRouterAccountUsage(Connection: TAssistantConnection; Const RuntimePath, ProfileDir: String;
  Out Snapshot: TAccountUsageSnapshot; Out ErrorText: String): Boolean;
Var
  Client: TOpenRouterClient;
  KeyBody, CreditsBody, KeyError, CreditsError: String;
  KeyStatus, CreditsStatus: Integer;
  Purchased, Used, Remaining: Double;
  KeyOk, CreditsOk: Boolean;
Begin
  ClearAccountUsageSnapshot(Snapshot);
  ErrorText := '';
  Result := True;
  { RuntimePath and ProfileDir are for the Codex query. }
  If Not Assigned(Connection) Then
    Exit;
  Snapshot.ConnectionId := Connection.Id;
  If Assigned(AccountGet) And Assigned(AccountPost) Then
    Client := TOpenRouterClient.CreateForTransport(AccountGet, AccountPost)
  Else
    Client := TOpenRouterClient.Create;
  Try
    KeyOk := Client.FetchKey(Connection, KeyBody, KeyStatus, KeyError);
    CreditsOk := Client.FetchCredits(Connection, CreditsBody, CreditsStatus, CreditsError);
  Finally
    Client.Free;
  End;
  If KeyOk And (KeyStatus = 200) Then
    KeyOk := ParseOpenRouterAccountUsage(KeyBody, Connection.Id, Snapshot, KeyError)
  Else
    KeyOk := False;
  If CreditsOk And (CreditsStatus = 200) And ParseOpenRouterCredits(CreditsBody, Purchased, Used, Remaining, CreditsError) Then
    Begin
      ApplyOpenRouterCredits(Snapshot, Purchased, Used);
      If Snapshot.Caption = '' Then
        Snapshot.Caption := FormatCredits(Remaining);
      ErrorText := '';
      Result := True;
      Exit;
    End;
  { A parsed key with no balance is still a completed read. Credits may be refused. }
  If KeyOk Then
    Begin
      If CreditsStatus = 403 Then
        Snapshot.Hint := Trim(Snapshot.Hint + ' Account credits need a management key.');
      ErrorText := '';
      Result := True;
      Exit;
    End;
  Result := False;
  Snapshot.Known := False;
  If CreditsError <> '' Then
    ErrorText := CreditsError
  Else If KeyError <> '' Then
    ErrorText := KeyError
  Else
    ErrorText := 'OpenRouter credit usage was not returned.';
End;

Const
  GrokBillingUrl = 'https://cli-chat-proxy.grok.com/v1/billing?format=credits';
  GrokLegacyAuthScope = 'https://accounts.x.ai/sign-in';
  { Current Grok Build auth.json slot: issuer::client_id. Same public client as GrokOAuth. }
  GrokSessionScope = 'https://auth.x.ai::b1a00492-073a-47ea-816f-4c329264a828';
  { Proxy rejects older client versions with HTTP 426. Use this when no installed Build version can be read. }
  GrokClientVersionFallback = '1.0.50';
  GrokClientVersionFloor = '1.0.13';

Var
  GrokAuthOverride: Boolean;
  GrokAuthBody: String;

Function GrokHomeDir: String;
Begin
  Result := GetEnvironmentVariable('GROK_HOME');
  If Result = '' Then
    Result := IncludeTrailingPathDelimiter(GetUserDir) + '.grok'
  Else
    Result := IncludeTrailingPathDelimiter(Result);
End;

Function LooksLikeVersion(Const Text: String): Boolean;
Var
  I: Integer;
  SawDigit: Boolean;
Begin
  Result := False;
  SawDigit := False;
  If (Text = '') Or (Length(Text) > 32) Then
    Exit;
  For I := 1 To Length(Text) Do
    If Text[I] In ['0'..'9'] Then
      SawDigit := True
    Else If Not (Text[I] In ['.', '-', '+', 'a'..'z', 'A'..'Z']) Then
      Exit;
  Result := SawDigit;
End;

Function ReadWholeFile(Const Path: String): String;
Var
  Lines: TStringList;
Begin
  Result := '';
  If Not FileExists(Path) Then
    Exit;
  Lines := TStringList.Create;
  Try
    Try
      Lines.LoadFromFile(Path);
      Result := Trim(Lines.Text);
    Except
      On E: Exception Do
        Result := '';
    End;
  Finally
    Lines.Free;
  End;
End;

Function VersionParts(Const Text: String; Out Major, Minor, Patch: Integer): Boolean;
Var
  Rest, Piece: String;
  DotAt, Value: Integer;
Begin
  Result := False;
  Major := 0;
  Minor := 0;
  Patch := 0;
  Rest := Trim(Text);
  DotAt := Pos('.', Rest);
  If DotAt < 2 Then
    Exit;
  Piece := Copy(Rest, 1, DotAt - 1);
  If Not TryStrToInt(Piece, Value) Then
    Exit;
  Major := Value;
  Rest := Copy(Rest, DotAt + 1, MaxInt);
  DotAt := Pos('.', Rest);
  If DotAt < 2 Then
    Exit;
  Piece := Copy(Rest, 1, DotAt - 1);
  If Not TryStrToInt(Piece, Value) Then
    Exit;
  Minor := Value;
  Rest := Copy(Rest, DotAt + 1, MaxInt);
  Piece := '';
  While (Rest <> '') And (Rest[1] In ['0'..'9']) Do
    Begin
      Piece := Piece + Rest[1];
      Delete(Rest, 1, 1);
    End;
  If Not TryStrToInt(Piece, Value) Then
    Exit;
  Patch := Value;
  Result := True;
End;

Function VersionBelow(Const Left, Right: String): Boolean;
Var
  LeftMajor, LeftMinor, LeftPatch, RightMajor, RightMinor, RightPatch: Integer;
Begin
  Result := False;
  If Not VersionParts(Left, LeftMajor, LeftMinor, LeftPatch) Then
    Exit;
  If Not VersionParts(Right, RightMajor, RightMinor, RightPatch) Then
    Exit;
  If LeftMajor <> RightMajor Then
    Exit(LeftMajor < RightMajor);
  If LeftMinor <> RightMinor Then
    Exit(LeftMinor < RightMinor);
  Result := LeftPatch < RightPatch;
End;

Function VersionNamedIn(Const Body: String): String;
Var
  I, StartAt, StopAt: Integer;
  Piece: String;
Begin
  { The 426 body names the rejected version first and the required version last. }
  Result := '';
  I := 1;
  While I <= Length(Body) Do
    If Body[I] In ['0'..'9'] Then
      Begin
        StartAt := I;
        StopAt := I;
        While (StopAt <= Length(Body)) And (Body[StopAt] In ['0'..'9', '.']) Do
          Inc(StopAt);
        Piece := Copy(Body, StartAt, StopAt - StartAt);
        If LooksLikeVersion(Piece) And (Pos('.', Piece) > 0) Then
          Result := Piece;
        I := StopAt;
      End
    Else
      Inc(I);
End;

Function GrokClientVersion: String;
Var
  Home, Text: String;
  Data: TJSONData;
  Root: TJSONObject;
Begin
  Home := GrokHomeDir;
  Text := ReadWholeFile(Home + '.metadata_version');
  If Pos(LineEnding, Text) > 0 Then
    Text := Trim(Copy(Text, 1, Pos(LineEnding, Text) - 1));
  If Not LooksLikeVersion(Text) Then
    Begin
      Text := '';
      Data := Nil;
      Try
        Try
          If FileExists(Home + 'version.json') Then
            Begin
              Data := GetJSON(ReadWholeFile(Home + 'version.json'));
              Root := JsonObject(Data);
              If Assigned(Root) Then
                Begin
                  Text := Trim(Root.Get('version', ''));
                  If Not LooksLikeVersion(Text) Then
                    Text := Trim(Root.Get('currentVersion', ''));
                End;
            End;
        Except
          On E: Exception Do
            Text := '';
        End;
      Finally
        Data.Free;
      End;
    End;
  { An old marker is rejected by the proxy. A missing marker uses the same floor. }
  If (Not LooksLikeVersion(Text)) Or VersionBelow(Text, GrokClientVersionFloor) Then
    Result := GrokClientVersionFallback
  Else
    Result := Text;
End;

Function HeaderSafe(Const Value: String): String;
Var
  I: Integer;
Begin
  Result := Trim(Value);
  If (Result = '') Or (Length(Result) > 128) Or (Pos('@', Result) > 0) Then
    Exit('');
  For I := 1 To Length(Result) Do
    If Result[I] In [#10, #13, ':'] Then
      Exit('');
End;

Function GrokBillingHeaders(Const Token, UserId, Version: String): String;
Var
  SafeUser, SafeVersion: String;
Begin
  SafeVersion := Version;
  If Not LooksLikeVersion(SafeVersion) Then
    SafeVersion := GrokClientVersionFallback;
  SafeUser := HeaderSafe(UserId);
  { Same headers as Grok Build's x.ai/billing handler. No identifier the billing call does not send. }
  Result := 'Authorization: Bearer ' + Token + LineEnding +
    'Accept: application/json' + LineEnding +
    'X-XAI-Token-Auth: xai-grok-cli' + LineEnding +
    'x-grok-client-version: ' + SafeVersion + LineEnding +
    'x-grok-client-mode: interactive' + LineEnding +
    'User-Agent: xai-grok-cli/' + SafeVersion;
  If SafeUser <> '' Then
    Result := Result + LineEnding + 'x-userid: ' + SafeUser;
End;

Function JsonString(Node: TJSONData): String;
Begin
  Result := '';
  If Assigned(Node) And (Node.JSONType = jtString) Then
    Result := Trim(Node.AsString);
End;

Function PlanLabel(Const Text: String): String;
Var
  I: Integer;
Begin
  Result := Trim(Text);
  If (Result = '') Or (Length(Result) > 40) Or (Pos('@', Result) > 0) Then
    Exit('');
  For I := 1 To Length(Result) Do
    If Not (Result[I] In ['A'..'Z', 'a'..'z', '0'..'9', ' ', '-', '_', '+']) Then
      Exit('');
End;

Function NormalizeIsoTimestamp(Const Text: String): String;
Var
  DotAt, I: Integer;
Begin
  Result := Trim(Text);
  DotAt := Pos('.', Result);
  If DotAt < 11 Then
    Exit;
  I := DotAt + 1;
  While (I <= Length(Result)) And (Result[I] In ['0'..'9']) Do
    Inc(I);
  Delete(Result, DotAt, I - DotAt);
End;

Function IsoToLocal(Const Text: String; Out When: TDateTime): Boolean;
Begin
  Result := False;
  When := 0;
  If Trim(Text) = '' Then
    Exit;
  Try
    When := UniversalTimeToLocal(ISO8601ToDate(NormalizeIsoTimestamp(Text), True));
    Result := When > 0;
  Except
    On E: Exception Do
      Result := False;
  End;
End;

Function WeeklyWindow(Const PeriodType: String; StartAt, EndAt: TDateTime): Boolean;
Begin
  Result := Pos('WEEKLY', UpperCase(PeriodType)) > 0;
  If Result Then
    Exit;
  If (StartAt > 0) And (EndAt > StartAt) And (Abs((EndAt - StartAt) - 7) < 0.5) Then
    Result := True;
End;

Function CredentialFromEntry(Obj: TJSONObject; Out Token, UserId: String): Boolean;
Begin
  Result := False;
  Token := '';
  UserId := '';
  If Not Assigned(Obj) Then
    Exit;
  Token := Trim(Obj.Get('key', ''));
  If Token = '' Then
    Token := Trim(Obj.Get('access_token', ''));
  UserId := HeaderSafe(Obj.Get('user_id', ''));
  If Token = '' Then
    Exit;
  { An API key is not the SuperGrok weekly session. }
  If (Pos('api_key', LowerCase(Obj.Get('auth_mode', ''))) > 0) Or
    ((Copy(Token, 1, 4) = 'xai-') And (UserId = '')) Then
    Exit;
  Result := True;
End;

Function JwtSubject(Const Token: String): String; Forward;

Procedure FinishGrokCredential(Entry: TJSONObject; Var Token, UserId: String);
Begin
  If UserId = '' Then
    UserId := JwtSubject(Token);
  If (UserId = '') And Assigned(Entry) Then
    UserId := HeaderSafe(Entry.Get('principal_id', ''));
End;

Function SelectGrokCliCredential(Const AuthBody: String; Out Token, UserId: String): Boolean;
Var
  Data: TJSONData;
  Root, Entry, Chosen: TJSONObject;
  I: Integer;
  Scope, FallbackToken, FallbackUser, OtherToken, OtherUser: String;
Begin
  Result := False;
  Token := '';
  UserId := '';
  FallbackToken := '';
  FallbackUser := '';
  OtherToken := '';
  OtherUser := '';
  Chosen := Nil;
  Data := Nil;
  Try
    Try
      Data := GetJSON(AuthBody);
    Except
      On E: Exception Do
        Exit;
    End;
    Root := JsonObject(Data);
    If Not Assigned(Root) Then
      Exit;
    { Current Build slot, then the pre-OIDC slot. user_id is optional; the billing call can derive it. }
    If Root.Find(GrokSessionScope) Is TJSONObject Then
      Begin
        Chosen := TJSONObject(Root.Find(GrokSessionScope));
        If CredentialFromEntry(Chosen, Token, UserId) Then
          Begin
            FinishGrokCredential(Chosen, Token, UserId);
            Exit(True);
          End;
      End;
    If Root.Find(GrokLegacyAuthScope) Is TJSONObject Then
      Begin
        Chosen := TJSONObject(Root.Find(GrokLegacyAuthScope));
        If CredentialFromEntry(Chosen, Token, UserId) Then
          Begin
            FinishGrokCredential(Chosen, Token, UserId);
            Exit(True);
          End;
      End;
    For I := 0 To Root.Count - 1 Do
      Begin
        If Not (Root.Items[I] Is TJSONObject) Then
          Continue;
        Entry := TJSONObject(Root.Items[I]);
        If Not CredentialFromEntry(Entry, OtherToken, OtherUser) Then
          Continue;
        FinishGrokCredential(Entry, OtherToken, OtherUser);
        Scope := LowerCase(Root.Names[I]);
        If Pos('auth.x.ai', Scope) > 0 Then
          Begin
            Token := OtherToken;
            UserId := OtherUser;
            Exit(True);
          End;
        If FallbackToken = '' Then
          Begin
            FallbackToken := OtherToken;
            FallbackUser := OtherUser;
          End;
      End;
    If FallbackToken <> '' Then
      Begin
        Token := FallbackToken;
        UserId := FallbackUser;
        Result := True;
      End;
  Finally
    Data.Free;
  End;
End;

Procedure SetGrokCliAuthBody(Const Body: String);
Begin
  GrokAuthOverride := True;
  GrokAuthBody := Body;
End;

Procedure ClearGrokCliAuthBody;
Begin
  GrokAuthOverride := False;
  GrokAuthBody := '';
End;

Function GrokAuthPath: String;
Begin
  Result := GetEnvironmentVariable('GROK_AUTH_PATH');
  If Result <> '' Then
    Exit;
  Result := GrokHomeDir + 'auth.json';
End;

Function JwtSubject(Const Token: String): String;
Var
  Dot, Second: Integer;
  Payload, Pad: String;
  Data: TJSONData;
  Root: TJSONObject;
Begin
  Result := '';
  Dot := Pos('.', Token);
  If Dot < 2 Then
    Exit;
  Payload := Copy(Token, Dot + 1, MaxInt);
  Second := Pos('.', Payload);
  If Second > 1 Then
    Payload := Copy(Payload, 1, Second - 1);
  Payload := StringReplace(Payload, '-', '+', [rfReplaceAll]);
  Payload := StringReplace(Payload, '_', '/', [rfReplaceAll]);
  Case Length(Payload) Mod 4 Of
    2: Pad := '==';
    3: Pad := '=';
  Else
    Pad := '';
  End;
  Data := Nil;
  Try
    Try
      Data := GetJSON(DecodeStringBase64(Payload + Pad));
      Root := JsonObject(Data);
      If Assigned(Root) Then
        Result := HeaderSafe(Root.Get('sub', ''));
    Except
      On E: Exception Do
        Result := '';
    End;
  Finally
    Data.Free;
  End;
End;

Function UsageLimitLabel(Const PeriodType: String; StartAt, EndAt: TDateTime): String;
Begin
  If Pos('MONTHLY', UpperCase(PeriodType)) > 0 Then
    Exit('Monthly limit');
  If WeeklyWindow(PeriodType, StartAt, EndAt) Then
    Exit('Weekly limit');
  Result := 'Usage';
End;

Function WholePercentText(Value: Double): String;
Begin
  If Value < 0 Then
    Value := 0;
  { Same rounding as Grok Build's credit bar ("Credits used: N%"). }
  Result := IntToStr(Round(Value)) + '%';
End;

Function ProductDisplayName(Const Raw: String): String;
Var
  I: Integer;
  Text: String;
Begin
  Text := Trim(Raw);
  If Copy(UpperCase(Text), 1, 8) = 'PRODUCT_' Then
    Delete(Text, 1, 8);
  Text := StringReplace(Text, '_', ' ', [rfReplaceAll]);
  Result := '';
  For I := 1 To Length(Text) Do
    Begin
      If (I > 1) And (Text[I] In ['A'..'Z']) And (Text[I - 1] In ['a'..'z', '0'..'9']) Then
        Result := Result + ' ';
      Result := Result + Text[I];
    End;
  Result := PlanLabel(Result);
End;

Function ProductUsageLines(Payload: TJSONObject): String;
Var
  Products: TJSONArray;
  Item: TJSONObject;
  I: Integer;
  Name: String;
  Share: Double;
Begin
  Result := '';
  If Not Assigned(Payload) Or Not (Payload.Find('productUsage') Is TJSONArray) Then
    Exit;
  Products := TJSONArray(Payload.Find('productUsage'));
  For I := 0 To Products.Count - 1 Do
    Begin
      If Not (Products.Items[I] Is TJSONObject) Then
        Continue;
      Item := TJSONObject(Products.Items[I]);
      Name := ProductDisplayName(JsonString(Item.Find('product')));
      If (Name = '') Or (Not NumberValue(Item.Find('usagePercent'), Share)) Then
        Continue;
      If (Share < 0) Or (Share > 100) Then
        Continue;
      If Result <> '' Then
        Result := Result + LineEnding;
      Result := Result + Name + ': ' + WholePercentText(Share);
    End;
End;

Function ParseGrokAccountUsage(Const Body, ConnectionId: String; Out Snapshot: TAccountUsageSnapshot;
  Out ErrorText: String): Boolean;
Var
  Data: TJSONData;
  Root, Payload, Period: TJSONObject;
  Percent: Double;
  PeriodType, ResetText, Tier, Products: String;
  StartAt, EndAt: TDateTime;
  HasEnd: Boolean;
Begin
  Result := False;
  ErrorText := '';
  ClearAccountUsageSnapshot(Snapshot);
  Snapshot.ConnectionId := ConnectionId;
  Data := Nil;
  Try
    Try
      Data := GetJSON(Body);
    Except
      On E: Exception Do
        Begin
          ErrorText := 'Grok usage was not JSON.';
          Exit;
        End;
    End;
    Root := JsonObject(Data);
    If Not Assigned(Root) Then
      Begin
        ErrorText := 'Grok usage was not an object.';
        Exit;
      End;
    Payload := JsonObject(Root.Find('config'));
    If Not Assigned(Payload) Then
      Payload := Root;
    Period := JsonObject(Payload.Find('currentPeriod'));
    PeriodType := '';
    StartAt := 0;
    EndAt := 0;
    HasEnd := False;
    If Assigned(Period) Then
      Begin
        PeriodType := JsonString(Period.Find('type'));
        IsoToLocal(JsonString(Period.Find('start')), StartAt);
        HasEnd := IsoToLocal(JsonString(Period.Find('end')), EndAt);
      End;
    If Not HasEnd Then
      HasEnd := IsoToLocal(JsonString(Payload.Find('billingPeriodEnd')), EndAt);
    If Not NumberValue(Payload.Find('creditUsagePercent'), Percent) Then
      Begin
        { A fresh weekly period omits the percent. That is 0% used, not unknown. }
        If Not WeeklyWindow(PeriodType, StartAt, EndAt) Then
          Begin
            ErrorText := 'Grok usage did not include a weekly percent.';
            Exit;
          End;
        Percent := 0;
      End;
    If (Percent < 0) Or (Percent > 1000) Then
      Begin
        ErrorText := 'Grok usage percent was out of range.';
        Exit;
      End;
    Snapshot.Known := True;
    { credit_bar.rs: "Credits used: N%". /usage summary is the limit label plus the reset. }
    Snapshot.Caption := 'Credits used: ' + WholePercentText(Percent);
    Tier := PlanLabel(JsonString(Payload.Find('subscriptionTier')));
    If Tier = '' Then
      Tier := PlanLabel(JsonString(Root.Find('subscriptionTier')));
    If Tier = '' Then
      Tier := PlanLabel(JsonString(Root.Find('subscription_tier_display')));
    Snapshot.Hint := UsageLimitLabel(PeriodType, StartAt, EndAt) + ': ' + WholePercentText(Percent);
    If HasEnd Then
      Begin
        Snapshot.ResetsAt := EndAt;
        Snapshot.HasReset := True;
        ResetText := FormatDateTime('mmmm d, hh:nn', EndAt);
        Snapshot.Hint := Snapshot.Hint + LineEnding + 'Next reset: ' + ResetText;
      End;
    Products := ProductUsageLines(Payload);
    If Products <> '' Then
      Snapshot.Hint := Snapshot.Hint + LineEnding + Products;
    If Tier <> '' Then
      Snapshot.Hint := Snapshot.Hint + LineEnding + 'Plan: ' + Tier;
    NoteFetched(Snapshot);
    If Not DeferGrokPublication Then
      RememberAccountUsage(Snapshot);
    Result := True;
  Finally
    Data.Free;
  End;
End;

Function FetchGrokBilling(Const Token, UserId, Version: String; Out Body: String; Out StatusCode: Integer;
  Out ErrorText: String): Boolean;
Var
  Headers, RequiredVersion: String;
Begin
  Body := '';
  StatusCode := 0;
  ErrorText := '';
  Headers := GrokBillingHeaders(Token, UserId, Version);
  If Assigned(AccountGet) Then
    Result := AccountGet(GrokBillingUrl, Headers, Body, StatusCode, ErrorText)
  Else
    Result := HttpsGet(GrokBillingUrl, Body, StatusCode, ErrorText, Headers);
  { The proxy answers 426 when x-grok-client-version is below its floor. Retry once with the named version. }
  If Result And (StatusCode = 426) Then
    Begin
      RequiredVersion := VersionNamedIn(Body);
      If LooksLikeVersion(RequiredVersion) And (RequiredVersion <> Version) Then
        Begin
          Headers := GrokBillingHeaders(Token, UserId, RequiredVersion);
          If Assigned(AccountGet) Then
            Result := AccountGet(GrokBillingUrl, Headers, Body, StatusCode, ErrorText)
          Else
            Result := HttpsGet(GrokBillingUrl, Body, StatusCode, ErrorText, Headers);
        End;
    End;
  If Result And (ErrorText = '') And (StatusCode <> 200) Then
    ErrorText := 'Grok usage was not returned.';
  If (Not Result) And (ErrorText = '') Then
    ErrorText := 'Grok usage request failed.';
End;

Function TryGrokBilling(Const Token, UserId, ConnectionId: String; Out Snapshot: TAccountUsageSnapshot;
  Out StatusCode: Integer; Out ErrorText: String): Boolean;
Var
  Body, ParseError: String;
Begin
  Result := False;
  StatusCode := 0;
  ErrorText := '';
  Body := '';
  If Token = '' Then
    Exit;
  If Not FetchGrokBilling(Token, UserId, GrokClientVersion, Body, StatusCode, ErrorText) Then
    Exit;
  If StatusCode <> 200 Then
    Exit;
  ParseError := '';
  Result := ParseGrokAccountUsage(Body, ConnectionId, Snapshot, ParseError);
  If Not Result Then
    ErrorText := ParseError;
End;

Function QueryGrokAccountUsage(Connection: TAssistantConnection; Const RuntimePath, ProfileDir: String;
  Out Snapshot: TAccountUsageSnapshot; Out ErrorText: String): Boolean;
Var
  AuthText, Token, UserId, FallbackToken, FallbackUser: String;
  StatusCode: Integer;
Begin
  ClearAccountUsageSnapshot(Snapshot);
  ErrorText := '';
  Result := True;
  { RuntimePath and ProfileDir are for the Codex query. }
  If Not Assigned(Connection) Then
    Exit;
  Snapshot.ConnectionId := Connection.Id;
  If GrokAuthOverride Then
    AuthText := GrokAuthBody
  Else
    AuthText := ReadWholeFile(GrokAuthPath);
  Token := '';
  UserId := '';
  SelectGrokCliCredential(AuthText, Token, UserId);
  FallbackToken := Trim(Connection.KeyValue);
  FallbackUser := JwtSubject(FallbackToken);
  If (Token = '') And (FallbackToken = '') Then
    Exit;
  StatusCode := 0;
  { A 200 that is not the credits pool is not success. Try the other session before giving up. }
  If Token <> '' Then
    Result := TryGrokBilling(Token, UserId, Connection.Id, Snapshot, StatusCode, ErrorText);
  If (Not Snapshot.Known) And (FallbackToken <> '') And (FallbackToken <> Token) Then
    Begin
      ErrorText := '';
      Result := TryGrokBilling(FallbackToken, FallbackUser, Connection.Id, Snapshot, StatusCode, ErrorText);
    End;
  If Snapshot.Known Then
    Begin
      Result := True;
      ErrorText := '';
      Exit;
    End;
  If (Token = '') And (FallbackToken = '') Then
    Begin
      Result := True;
      Exit;
    End;
  Result := False;
  If StatusCode <> 0 Then
    ErrorText := 'Grok usage was not returned (HTTP ' + IntToStr(StatusCode) + ').'
  Else If ErrorText = '' Then
    ErrorText := 'Grok usage was not returned.';
  WorkflowLogger.Warning('AccountUsage', ErrorText);
End;

Initialization

InitCriticalSection(RegistryLock);
RegistryReady := True;
{ claude and a Generic Endpoint stay quiet. A later official call is a new query here. }
RegisterAccountUsageQuery('openrouter', @QueryOpenRouterAccountUsage);
RegisterAccountUsageQuery('codex', @QueryCodexAccountUsage);
RegisterAccountUsageQuery('grok', @QueryGrokAccountUsage);

Finalization

RegistryReady := False;
DoneCriticalSection(RegistryLock);

End.
