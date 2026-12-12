Unit AssistantMonitorPulse;

{ Long poll for GET /v4/pulse (c) 2026 Michell Computing.

  The session holds one waiter. A second wait from the same token replaces the
  first. A different token is not answered. The waiter's event is reset under
  the lock before sleeping, so a change that arrives as it goes to sleep is not
  lost. interval is the shortest gap after this session's previous answer.
  Stop pending answers on the transition only; a sustained flag does not.

  A phone that sends applied=1 promises that after is the revision whose pulse
  it has applied. The session keeps, for its last 32 answered revisions, the
  live items each answer delivered in full. An item unchanged since after is
  listed without text. Without applied=1, an unknown after, or another epoch,
  every item with a body carries text. Two answers at one revision keep only
  the items both delivered, so the claim never exceeds what the phone holds.

  The listener reports each answered pulse here, with its size and client, for
  the Remote Monitor dialog's link figures (plan item 6.1 of
  Documents/Plan-20261211-202317.md). }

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
{ Applied is the phone's applied=1: after names the pulse it has applied, not only received. }
Procedure ServeMonitorPulse(Const Token, ClientEpoch: String; AfterRev: Int64; IntervalMs: Integer;
  Const HeldId: String; HeldBytes: Integer; Const HeldCheck: String; Applied: Boolean; Out Status: Integer;
  Out Body: String);

Type
  { Link totals for the Remote Monitor dialog, which samples them once a second and turns two samples into rates. }
  TMonitorLinkCounters = Record
    { GetTickCount64 when the sample was taken. }
    Tick: QWord;
    Pulses: Int64;
    PulseBytes: Int64;
    LiveCopies: Int64;
    ClientAddress: String;
    ClientAgent: String;
    { GetTickCount64 of the last answered pulse. Zero before the first. }
    LastPulseTick: QWord;
  End;

  TMonitorLinkRates = Record
    PulsesPerSecond: Double;
    { Over the pulses between the two samples. Zero when there were none. }
    AveragePulseBytes: Double;
    LiveCopiesPerSecond: Double;
  End;

{ The listener calls this for each pulse it answers with 200. }
Procedure NoteMonitorPulseAnswered(Const ClientAddress, ClientAgent: String; Bytes: Integer);
Function MonitorLinkCounters: TMonitorLinkCounters;
Function MonitorLinkRates(Const Earlier, Later: TMonitorLinkCounters): TMonitorLinkRates;
{ Two lines for the dialog. A client silent for SilenceMs or longer is shown as not connected. }
Function MonitorLinkCaption(Const Counters: TMonitorLinkCounters; Const Rates: TMonitorLinkRates; SilenceMs: QWord): String;

Implementation

Uses
  DateUtils, SyncObjs, fpjson, AssistantMonitorSnapshot, AssistantMonitorCommands, AssistantMonitorCodec,
  AssistantMonitorPair;

Const
  PulseAckRing = 32;

Type
  { Items one answered revision delivered in full. Rev 0 is an empty slot. }
  TPulseAck = Record
    Rev: Int64;
    Items: TMonitorPulseHeldArray;
  End;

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
    Acks: Array[0..PulseAckRing - 1] Of TPulseAck;
  End;

Var
  PulseLock: TRTLCriticalSection;
  PulseEpoch: String;
  PulseStopping: Boolean;
  PulseInFlight: Integer;
  HeldWaiter: TPulseWaiter;
  SessionClient: TPulseClient;
  { Under PulseLock. Tick and LiveCopies are filled only in the copy MonitorLinkCounters returns. }
  LinkTotals: TMonitorLinkCounters;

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

Procedure ClearClientAcks;
Var
  Index: Integer;
Begin
  If Not Assigned(SessionClient) Then
    Exit;
  For Index := 0 To PulseAckRing - 1 Do
    Begin
      SessionClient.Acks[Index].Rev := 0;
      SessionClient.Acks[Index].Items := Nil;
    End;
End;

Procedure ClearClientTail;
Begin
  If Not Assigned(SessionClient) Then
    Exit;
  SessionClient.LastLiveTurnId := '';
  SessionClient.ClosedTold := False;
  ClearClientAcks;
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

{ Items the answer at AfterRev delivered in full. Empty when that revision is not in the ring. }
Function AckedAt(AfterRev: Int64): TMonitorPulseHeldArray;
Var
  Slot: Integer;
Begin
  Result := Nil;
  If (Not Assigned(SessionClient)) Or (AfterRev <= 0) Then
    Exit;
  Slot := Integer(AfterRev Mod PulseAckRing);
  If SessionClient.Acks[Slot].Rev = AfterRev Then
    Result := Copy(SessionClient.Acks[Slot].Items, 0, MaxInt);
End;

Function HeldIn(Const Items: TMonitorPulseHeldArray; Const Item: TMonitorPulseHeld): Boolean;
Var
  Index: Integer;
Begin
  Result := False;
  For Index := 0 To High(Items) Do
    If (Items[Index].Id = Item.Id) And (Items[Index].Revision = Item.Revision) And (Items[Index].Bytes = Item.Bytes) Then
      Exit(True);
End;

{ A second answer at one revision keeps only what both delivered. The phone may have applied either. }
Procedure RememberDelivered(Rev: Int64; Const Delivered: TMonitorPulseHeldArray);
Var
  Slot, Index, Count: Integer;
  Kept: TMonitorPulseHeldArray;
Begin
  If (Not Assigned(SessionClient)) Or (Rev <= 0) Then
    Exit;
  Slot := Integer(Rev Mod PulseAckRing);
  If SessionClient.Acks[Slot].Rev <> Rev Then
    Begin
      SessionClient.Acks[Slot].Rev := Rev;
      SessionClient.Acks[Slot].Items := Copy(Delivered, 0, MaxInt);
      Exit;
    End;
  Kept := Nil;
  Count := 0;
  For Index := 0 To High(SessionClient.Acks[Slot].Items) Do
    If HeldIn(Delivered, SessionClient.Acks[Slot].Items[Index]) Then
      Begin
        SetLength(Kept, Count + 1);
        Kept[Count] := SessionClient.Acks[Slot].Items[Index];
        Inc(Count);
      End;
  SessionClient.Acks[Slot].Items := Kept;
End;

Function BuildPulseBody(Const Epoch, ClientEpoch, HeldId, HeldCheck: String; HeldBytes: Integer; AfterRev: Int64;
  Applied, Commit: Boolean): String;
Var
  Snap: TMonitorSnapshot;
  Closed: String;
  Acked, Delivered: TMonitorPulseHeldArray;
Begin
  Snap := PublishedMonitorSnapshot;
  Closed := '';
  Acked := Nil;
  Delivered := Nil;
  EnterCriticalSection(PulseLock);
  Try
    If Applied And (ClientEpoch = Epoch) And (PulseEpoch = Epoch) Then
      Acked := AckedAt(AfterRev);
    If Commit Then
      Closed := TakeClosedTurn(Snap);
  Finally
    LeaveCriticalSection(PulseLock);
  End;
  Result := MonitorPulseJson(Snap, Epoch, PulseServerTime, MonitorCommandStopPending, HeldId, HeldBytes, HeldCheck,
    Closed, Acked, Delivered);
  { A replaced answer is not read, and an answer from a retired epoch is not this ring's. }
  If Commit And Assigned(Snap) Then
    Begin
      EnterCriticalSection(PulseLock);
      Try
        If PulseEpoch = Epoch Then
          RememberDelivered(Snap.Rev, Delivered);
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
  ServeMonitorPulse(Token, ClientEpoch, AfterRev, IntervalMs, '', 0, '', False, Status, Body);
End;

Procedure ServeMonitorPulse(Const Token, ClientEpoch: String; AfterRev: Int64; IntervalMs: Integer;
  Const HeldId: String; HeldBytes: Integer; Const HeldCheck: String; Out Status: Integer; Out Body: String);
Begin
  ServeMonitorPulse(Token, ClientEpoch, AfterRev, IntervalMs, HeldId, HeldBytes, HeldCheck, False, Status, Body);
End;

Procedure ServeMonitorPulse(Const Token, ClientEpoch: String; AfterRev: Int64; IntervalMs: Integer;
  Const HeldId: String; HeldBytes: Integer; Const HeldCheck: String; Applied: Boolean; Out Status: Integer;
  Out Body: String);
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
      Body := BuildPulseBody(MonitorPulseEpoch, ClientEpoch, HeldId, HeldCheck, HeldBytes, AfterRev, Applied,
        Not Waiter.Replaced);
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

Procedure NoteMonitorPulseAnswered(Const ClientAddress, ClientAgent: String; Bytes: Integer);
Begin
  EnterCriticalSection(PulseLock);
  Try
    Inc(LinkTotals.Pulses);
    Inc(LinkTotals.PulseBytes, Bytes);
    LinkTotals.ClientAddress := ClientAddress;
    LinkTotals.ClientAgent := ClientAgent;
    LinkTotals.LastPulseTick := GetTickCount64;
  Finally
    LeaveCriticalSection(PulseLock);
  End;
End;

Function MonitorLinkCounters: TMonitorLinkCounters;
Begin
  EnterCriticalSection(PulseLock);
  Try
    Result := LinkTotals;
    { The caller keeps its own buffers. The listener thread replaces these strings on the next pulse. }
    UniqueString(Result.ClientAddress);
    UniqueString(Result.ClientAgent);
  Finally
    LeaveCriticalSection(PulseLock);
  End;
  Result.LiveCopies := MonitorSnapshotLiveCopies;
  Result.Tick := GetTickCount64;
End;

Function MonitorLinkRates(Const Earlier, Later: TMonitorLinkCounters): TMonitorLinkRates;
Var
  Seconds: Double;
  Pulses: Int64;
Begin
  Result := Default(TMonitorLinkRates);
  If Later.Tick <= Earlier.Tick Then
    Exit;
  Pulses := Later.Pulses - Earlier.Pulses;
  { Samples taken out of order give negative counts. Show nothing rather than a negative rate. }
  If (Pulses < 0) Or (Later.LiveCopies < Earlier.LiveCopies) Then
    Exit;
  Seconds := (Later.Tick - Earlier.Tick) / 1000;
  Result.PulsesPerSecond := Pulses / Seconds;
  If Pulses > 0 Then
    Result.AveragePulseBytes := (Later.PulseBytes - Earlier.PulseBytes) / Pulses;
  Result.LiveCopiesPerSecond := (Later.LiveCopies - Earlier.LiveCopies) / Seconds;
End;

Function LinkByteCaption(Bytes: Double): String;
Begin
  If Bytes < 1024 Then
    Result := Format('%.0f B', [Bytes])
  Else
    Result := Format('%.1f KiB', [Bytes / 1024]);
End;

Function MonitorLinkCaption(Const Counters: TMonitorLinkCounters; Const Rates: TMonitorLinkRates; SilenceMs: QWord): String;
Var
  QuietMs: QWord;
Begin
  If (Counters.LastPulseTick = 0) Or (Counters.Tick < Counters.LastPulseTick) Then
    QuietMs := High(QWord)
  Else
    QuietMs := Counters.Tick - Counters.LastPulseTick;
  If QuietMs >= SilenceMs Then
    Result := 'Client  none connected'
  Else
    Begin
      Result := 'Client  ' + Counters.ClientAddress;
      If Counters.ClientAgent <> '' Then
        Result := Result + ' (' + Counters.ClientAgent + ')';
      Result := Result + Format(', last pulse %.1f s ago', [QuietMs / 1000]);
    End;
  Result := Result + LineEnding + Format('Pulses  %.1f/s, average ', [Rates.PulsesPerSecond]);
  If Rates.AveragePulseBytes > 0 Then
    Result := Result + LinkByteCaption(Rates.AveragePulseBytes)
  Else
    Result := Result + 'none';
  Result := Result + Format('.  Live copies  %.1f/s', [Rates.LiveCopiesPerSecond]);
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
