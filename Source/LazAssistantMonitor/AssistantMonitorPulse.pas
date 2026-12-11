Unit AssistantMonitorPulse;

{ Long poll for GET /v4/pulse (c) 2026 Michell Computing.

  The session holds one waiter. A second wait from the same token replaces the
  first. A different token is not answered. The waiter's event is reset under
  the lock before sleeping, so a change that arrives as it goes to sleep is not
  lost. interval is the shortest gap after this session's previous answer.
  Stop pending answers on the transition only; a sustained flag does not. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils;

Const
  MonitorPulseMaxWaitMs = 10000;
  MonitorPulseIntervalDefault = 250;
  MonitorPulseIntervalMin = 50;
  MonitorPulseIntervalMax = 10000;

Procedure SetMonitorPulseEpoch(Const Epoch: String);
Function MonitorPulseEpoch: String;
Procedure CancelMonitorPulses;
Procedure WaitMonitorPulses;
Procedure WakeMonitorPulse;
Function MonitorPulseWaiting(Const Token: String): Integer;
Procedure ResetMonitorPulseClients;
Procedure ServeMonitorPulse(Const Token, ClientEpoch: String; AfterRev: Int64; IntervalMs: Integer;
  Out Status: Integer; Out Body: String);
Procedure ServeMonitorPulse(Const Token, ClientEpoch: String; AfterRev: Int64; IntervalMs: Integer;
  Const HeldId: String; HeldBytes: Integer; Const HeldCheck: String; Out Status: Integer; Out Body: String);

Implementation

Uses
  DateUtils, SyncObjs, fpjson, AssistantMonitorSnapshot, AssistantMonitorCommands, AssistantMonitorCodec,
  AssistantMonitorPair;

Type
  TPulseWaiter = Class
    Token: String;
    Replaced: Boolean;
    Event: PRTLEvent;
    Started: QWord;
  End;

  TPulseClient = Class
    Token: String;
    LastAnswer: QWord;
    HasAnswer: Boolean;
    ToldStop: Boolean;
    LastLiveTurnId: String;
    ClosedTold: Boolean;
    Seen: TMonitorPulseSeenArray;
  End;

Var
  PulseLock: TRTLCriticalSection;
  PulseEpoch: String;
  PulseStopping: Boolean;
  PulseInFlight: Integer;
  HeldWaiter: TPulseWaiter;
  SessionClient: TPulseClient;

Function ClampInterval(IntervalMs: Integer): Integer;
Begin
  If IntervalMs <= 0 Then
    Result := MonitorPulseIntervalDefault
  Else If IntervalMs < MonitorPulseIntervalMin Then
    Result := MonitorPulseIntervalMin
  Else If IntervalMs > MonitorPulseIntervalMax Then
    Result := MonitorPulseIntervalMax
  Else
    Result := IntervalMs;
End;

Function FindClient(Const Token: String): TPulseClient;
Begin
  If Assigned(SessionClient) And (SessionClient.Token = Token) Then
    Result := SessionClient
  Else
    Result := Nil;
End;

Function IntervalElapsed(Const Token: String; IntervalMs: Integer; NowTick: QWord): Boolean;
Var
  Client: TPulseClient;
Begin
  Client := FindClient(Token);
  If (Client = Nil) Or (Not Client.HasAnswer) Then
    Exit(True);
  Result := NowTick - Client.LastAnswer >= QWord(IntervalMs);
End;

Procedure NoteAnswer(Const Token: String; NowTick: QWord);
Begin
  If (SessionClient = Nil) Or (SessionClient.Token <> Token) Then
    Begin
      SessionClient.Free;
      SessionClient := TPulseClient.Create;
      SessionClient.Token := Token;
    End;
  SessionClient.LastAnswer := NowTick;
  SessionClient.HasAnswer := True;
  SessionClient.ToldStop := MonitorCommandStopPending;
End;

Procedure SignalWaiters;
Begin
  EnterCriticalSection(PulseLock);
  Try
    If Assigned(HeldWaiter) Then
      RTLEventSetEvent(HeldWaiter.Event);
  Finally
    LeaveCriticalSection(PulseLock);
  End;
End;

Procedure NotifyPulsePublished;
Begin
  SignalWaiters;
End;

Procedure WakeMonitorPulse;
Begin
  SignalWaiters;
End;

Function CurrentRev: Int64;
Var
  Snap: TMonitorSnapshot;
Begin
  Snap := PublishedMonitorSnapshot;
  If Assigned(Snap) Then
    Begin
      Result := Snap.Rev;
      Snap.Release;
    End
  Else
    Result := 0;
End;

Function StopChanged(Const Token: String): Boolean;
Var
  Client: TPulseClient;
Begin
  Client := FindClient(Token);
  If Client = Nil Then
    Result := MonitorCommandStopPending
  Else
    Result := Client.ToldStop <> MonitorCommandStopPending;
End;

Function ReadyToAnswer(Waiter: TPulseWaiter; Const ClientEpoch: String; AfterRev: Int64; IntervalMs: Integer;
  StartTick, NowTick: QWord): Boolean;
Begin
  If PulseStopping Or Waiter.Replaced Then
    Exit(True);
  If ClientEpoch <> PulseEpoch Then
    Exit(True);
  { A sustained Stop flag must not answer every poll. A change since the last answer does. }
  If StopChanged(Waiter.Token) Then
    Exit(True);
  If NowTick - StartTick >= MonitorPulseMaxWaitMs Then
    Exit(True);
  Result := (CurrentRev > AfterRev) And IntervalElapsed(Waiter.Token, IntervalMs, NowTick);
End;

Function NextWaitMs(Waiter: TPulseWaiter; AfterRev: Int64; IntervalMs: Integer; StartTick, NowTick: QWord): Integer;
Var
  Client: TPulseClient;
  UntilDeadline, UntilInterval, WaitMs: QWord;
Begin
  If NowTick - StartTick >= MonitorPulseMaxWaitMs Then
    Exit(0);
  UntilDeadline := StartTick + MonitorPulseMaxWaitMs - NowTick;
  WaitMs := UntilDeadline;
  { Hold a change back until interval after the previous answer. No change waits out the cap. }
  If CurrentRev > AfterRev Then
    Begin
      Client := FindClient(Waiter.Token);
      If Assigned(Client) And Client.HasAnswer Then
        Begin
          If NowTick - Client.LastAnswer >= QWord(IntervalMs) Then
            UntilInterval := 0
          Else
            UntilInterval := Client.LastAnswer + QWord(IntervalMs) - NowTick;
          If UntilInterval < WaitMs Then
            WaitMs := UntilInterval;
        End;
    End;
  Result := Integer(WaitMs);
End;

Function PulseServerTime: String;
Var
  Utc: TDateTime;
Begin
  Utc := LocalTimeToUniversal(Now);
  Result := FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss', Utc) + '.' +
    Format('%.3d', [MilliSecondOf(Utc)]) + 'Z';
End;

Function ErrorBody(Const Reason, MessageText: String): String;
Var
  Obj: TJSONObject;
Begin
  Obj := TJSONObject.Create;
  Try
    Obj.Add('reason', Reason);
    Obj.Add('message', MessageText);
    Result := Obj.AsJSON;
  Finally
    Obj.Free;
  End;
End;

Procedure ClearClientTail;
Begin
  If Not Assigned(SessionClient) Then
    Exit;
  SessionClient.LastLiveTurnId := '';
  SessionClient.ClosedTold := False;
  SetLength(SessionClient.Seen, 0);
End;

Function TakeClosedTurn(Snap: TMonitorSnapshot): String;
Var
  LiveId: String;
Begin
  Result := '';
  If Not Assigned(SessionClient) Then
    Exit;
  LiveId := '';
  If Assigned(Snap) And Snap.HasLive And Snap.Sending And (Snap.LiveTurnId <> '') Then
    LiveId := String(Snap.LiveTurnId);
  If LiveId <> '' Then
    Begin
      SessionClient.LastLiveTurnId := LiveId;
      SessionClient.ClosedTold := False;
      Exit;
    End;
  If (SessionClient.LastLiveTurnId <> '') And (Not SessionClient.ClosedTold) Then
    Begin
      Result := SessionClient.LastLiveTurnId;
      SessionClient.ClosedTold := True;
    End;
End;

Procedure RememberSeen(Snap: TMonitorSnapshot);
Var
  Index: Integer;
Begin
  If Not Assigned(SessionClient) Then
    Exit;
  If Not Assigned(Snap) Then
    Begin
      SetLength(SessionClient.Seen, 0);
      Exit;
    End;
  SetLength(SessionClient.Seen, Length(Snap.Items));
  For Index := 0 To High(Snap.Items) Do
    Begin
      SessionClient.Seen[Index].Id := Snap.Items[Index].Id;
      SessionClient.Seen[Index].Revision := Snap.Items[Index].Revision;
      SessionClient.Seen[Index].Bytes := Length(Snap.Items[Index].Body);
    End;
End;

Function BuildPulseBody(Const Epoch, HeldId, HeldCheck: String; HeldBytes: Integer; Commit: Boolean): String;
Var
  Snap: TMonitorSnapshot;
  Closed: String;
  Seen: TMonitorPulseSeenArray;
Begin
  Snap := PublishedMonitorSnapshot;
  Closed := '';
  Seen := Nil;
  EnterCriticalSection(PulseLock);
  Try
    If Assigned(SessionClient) Then
      Seen := Copy(SessionClient.Seen, 0, MaxInt);
    If Commit Then
      Closed := TakeClosedTurn(Snap);
  Finally
    LeaveCriticalSection(PulseLock);
  End;
  Result := MonitorPulseJson(Snap, Epoch, PulseServerTime, MonitorCommandStopPending, HeldId, HeldBytes, HeldCheck,
    Closed, Seen);
  If Commit Then
    Begin
      EnterCriticalSection(PulseLock);
      Try
        RememberSeen(Snap);
      Finally
        LeaveCriticalSection(PulseLock);
      End;
    End;
  If Assigned(Snap) Then
    Snap.Release;
End;

Procedure ServeMonitorPulse(Const Token, ClientEpoch: String; AfterRev: Int64; IntervalMs: Integer;
  Out Status: Integer; Out Body: String);
Begin
  ServeMonitorPulse(Token, ClientEpoch, AfterRev, IntervalMs, '', 0, '', Status, Body);
End;

Procedure ServeMonitorPulse(Const Token, ClientEpoch: String; AfterRev: Int64; IntervalMs: Integer;
  Const HeldId: String; HeldBytes: Integer; Const HeldCheck: String; Out Status: Integer; Out Body: String);
Var
  Waiter: TPulseWaiter;
  Interval, Remaining: Integer;
  StartTick, NowTick: QWord;
  Stopping, Refused: Boolean;
Begin
  Status := 200;
  Body := '';
  Interval := ClampInterval(IntervalMs);
  Waiter := TPulseWaiter.Create;
  Waiter.Token := Token;
  Waiter.Replaced := False;
  Waiter.Event := RTLEventCreate;
  Waiter.Started := GetTickCount64;
  StartTick := Waiter.Started;
  Refused := False;
  EnterCriticalSection(PulseLock);
  Try
    If Assigned(HeldWaiter) And (HeldWaiter.Token <> Token) Then
      Refused := True
    Else
      Begin
        Inc(PulseInFlight);
        If Assigned(HeldWaiter) Then
          Begin
            HeldWaiter.Replaced := True;
            RTLEventSetEvent(HeldWaiter.Event);
          End;
        HeldWaiter := Waiter;
      End;
  Finally
    LeaveCriticalSection(PulseLock);
  End;
  If Refused Then
    Begin
      Status := 409;
      Body := ErrorBody('occupied', 'Another client holds the link.');
      RTLEventDestroy(Waiter.Event);
      Waiter.Free;
      Exit;
    End;
  NoteMonitorSlotPulse(Token, True);
  Try
    Repeat
      NowTick := GetTickCount64;
      EnterCriticalSection(PulseLock);
      Try
        Stopping := PulseStopping;
        If Not ReadyToAnswer(Waiter, ClientEpoch, AfterRev, Interval, StartTick, NowTick) Then
          Begin
            RTLEventResetEvent(Waiter.Event);
            If ReadyToAnswer(Waiter, ClientEpoch, AfterRev, Interval, StartTick, NowTick) Then
              Remaining := -1
            Else
              Remaining := NextWaitMs(Waiter, AfterRev, Interval, StartTick, NowTick);
          End
        Else
          Remaining := -1;
        { A replaced wait must not consume the Stop transition or the interval. }
        If (Remaining <= 0) And (Not Stopping) And (Not Waiter.Replaced) Then
          Begin
            NoteAnswer(Token, NowTick);
            NoteMonitorSlotAnswered(Token);
          End;
      Finally
        LeaveCriticalSection(PulseLock);
      End;
      If Remaining <= 0 Then
        Break;
      RTLEventWaitFor(Waiter.Event, Remaining);
    Until False;
    EnterCriticalSection(PulseLock);
    Try
      Stopping := PulseStopping;
      If Stopping Then
        Status := 503
      Else
        Status := 200;
    Finally
      LeaveCriticalSection(PulseLock);
    End;
    If Status = 503 Then
      Body := ErrorBody('no_session', 'The listener is stopping.')
    Else
      Body := BuildPulseBody(MonitorPulseEpoch, HeldId, HeldCheck, HeldBytes, Not Waiter.Replaced);
  Finally
    EnterCriticalSection(PulseLock);
    Try
      If HeldWaiter = Waiter Then
        HeldWaiter := Nil;
      Dec(PulseInFlight);
      NoteMonitorSlotPulse(Token, False);
    Finally
      LeaveCriticalSection(PulseLock);
    End;
    RTLEventDestroy(Waiter.Event);
    Waiter.Free;
  End;
End;

Procedure SetMonitorPulseEpoch(Const Epoch: String);
Var
  Changed: Boolean;
Begin
  EnterCriticalSection(PulseLock);
  Try
    Changed := PulseEpoch <> Epoch;
    PulseEpoch := Epoch;
    If Changed Then
      ClearClientTail;
    If Epoch <> '' Then
      PulseStopping := False;
  Finally
    LeaveCriticalSection(PulseLock);
  End;
  If Changed Then
    SignalWaiters;
End;

Function MonitorPulseEpoch: String;
Begin
  EnterCriticalSection(PulseLock);
  Try
    Result := PulseEpoch;
  Finally
    LeaveCriticalSection(PulseLock);
  End;
End;

Procedure CancelMonitorPulses;
Begin
  EnterCriticalSection(PulseLock);
  Try
    PulseStopping := True;
  Finally
    LeaveCriticalSection(PulseLock);
  End;
  SignalWaiters;
End;

Procedure WaitMonitorPulses;
Var
  Start: QWord;
Begin
  Start := GetTickCount64;
  While GetTickCount64 - Start < 2000 Do
    Begin
      EnterCriticalSection(PulseLock);
      Try
        If PulseInFlight = 0 Then
          Exit;
      Finally
        LeaveCriticalSection(PulseLock);
      End;
      Sleep(10);
    End;
End;

Function MonitorPulseWaiting(Const Token: String): Integer;
Begin
  Result := 0;
  EnterCriticalSection(PulseLock);
  Try
    If Assigned(HeldWaiter) And (HeldWaiter.Token = Token) And (Not HeldWaiter.Replaced) Then
      Result := 1;
  Finally
    LeaveCriticalSection(PulseLock);
  End;
End;

Procedure ResetMonitorPulseClients;
Begin
  EnterCriticalSection(PulseLock);
  Try
    FreeAndNil(SessionClient);
    PulseStopping := False;
  Finally
    LeaveCriticalSection(PulseLock);
  End;
End;

Initialization

  InitCriticalSection(PulseLock);
  SetMonitorPublishWake(@NotifyPulsePublished);

Finalization

  SetMonitorPublishWake(Nil);
  CancelMonitorPulses;
  WaitMonitorPulses;
  ResetMonitorPulseClients;
  DoneCriticalSection(PulseLock);

End.
