Program AssistantMonitorPulseTest;

{ Pulse long poll: one session waiter, one delivery, and a Stop transition.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, fpjson, jsonparser, AssistantSessionObserve, AssistantMonitorSnapshot,
  AssistantMonitorCommands, AssistantMonitorPulse, AssistantMonitorCodec;

Var
  FailCount: Integer;

Type
  TFakeSource = Class(TMonitorSnapshotSource)
    Text, LiveId: String;
    Function Fill(Snap: TMonitorSnapshot): Boolean; Override;
  End;

  TPulseThread = Class(TThread)
    Token, Epoch: String;
    AfterRev: Int64;
    IntervalMs, Status: Integer;
    Body: String;
    FinishedTick: QWord;
    Procedure Execute; Override;
  End;

  TChangeThread = Class(TThread)
    Source: TFakeSource;
    StopChanging: Boolean;
    Procedure Execute; Override;
  End;

  TIntervalThread = Class(TThread)
    AfterRev: Int64;
    SecondTick, ThirdTick: QWord;
    SecondBody, ThirdBody: String;
    FirstDone: Boolean;
    Procedure Execute; Override;
  End;

Function RevOf(Const Body: String): Int64; Forward;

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
  Snap.StatusText := Text;
  Snap.Sending := LiveId <> '';
  Snap.HasLive := LiveId <> '';
  Snap.LiveTurnId := LiveId;
  If LiveId <> '' Then
    Begin
      SetLength(Snap.Items, 1);
      Snap.Items[0].Id := 'item';
      Snap.Items[0].Kind := 'answer';
      Snap.Items[0].State := 'running';
      Snap.Items[0].Body := Text;
    End;
  Result := True;
End;

Procedure TPulseThread.Execute;
Begin
  ServeMonitorPulse(Token, Epoch, AfterRev, IntervalMs, Status, Body);
  FinishedTick := GetTickCount64;
End;

Procedure TChangeThread.Execute;
Var
  N: Integer;
Begin
  N := 0;
  While Not StopChanging Do
    Begin
      Inc(N);
      Source.Text := 'change-' + IntToStr(N);
      TouchAssistantMirror;
      Sleep(100);
    End;
End;

Procedure TIntervalThread.Execute;
Var
  Status: Integer;
  Body: String;
Begin
  ServeMonitorPulse('interval', 'epoch-a', AfterRev, 1000, Status, Body);
  SecondTick := GetTickCount64;
  SecondBody := Body;
  FirstDone := True;
  ServeMonitorPulse('interval', 'epoch-a', RevOf(Body), 1000, Status, ThirdBody);
  ThirdTick := GetTickCount64;
End;

Procedure Pump(Ms: Integer);
Var
  Start: QWord;
Begin
  Start := GetTickCount64;
  While GetTickCount64 - Start < QWord(Ms) Do
    CheckSynchronize(20);
End;

Function RevOf(Const Body: String): Int64;
Var
  Data: TJSONData;
Begin
  Result := -1;
  If Body = '' Then
    Exit;
  Data := GetJSON(Body);
  Try
    If Data Is TJSONObject Then
      Result := TJSONObject(Data).Get('rev', 0);
  Finally
    Data.Free;
  End;
End;

Function EpochOf(Const Body: String): String;
Var
  Data: TJSONData;
Begin
  Result := '';
  If Body = '' Then
    Exit;
  Data := GetJSON(Body);
  Try
    If Data Is TJSONObject Then
      Result := TJSONObject(Data).Get('epoch', '');
  Finally
    Data.Free;
  End;
End;

Procedure WaitUntil(Const Token: String; Count: Integer);
Var
  Start: QWord;
Begin
  Start := GetTickCount64;
  While (MonitorPulseWaiting(Token) < Count) And (GetTickCount64 - Start < 2000) Do
    CheckSynchronize(10);
End;

Function Publish(Source: TFakeSource; Const Text: String; Previous: Int64): Int64;
Var
  Start: QWord;
Begin
  Source.Text := Text;
  TouchAssistantMirror;
  Start := GetTickCount64;
  Result := Previous;
  While (Result = Previous) And (GetTickCount64 - Start < 2000) Do
    Begin
      CheckSynchronize(10);
      Result := MonitorSnapshotRev;
    End;
End;

Function TailHash(Const Body: AnsiString): String;
Var
  Hash: UInt64;
  Index: Integer;
Begin
  Hash := UInt64(14695981039346656037);
  {$PUSH}{$Q-}{$R-}
  For Index := Length(Body) - 63 To Length(Body) Do
    Hash := (Hash Xor Ord(Body[Index])) * UInt64(1099511628211);
  {$POP}
  Result := LowerCase(IntToHex(Hash, 16));
End;

Procedure CheckPulseCut(Const Suffix: AnsiString; Budget, ExpectedBytes: Integer);
Var
  Snap: TMonitorSnapshot;
  Acked, Delivered: TMonitorPulseHeldArray;
  Received, Original, Piece: AnsiString;
  Response: TJSONData;
  Item: TJSONObject;
  Step: Integer;
  Title: String;
Begin
  Title := Format('suffix %d budget %d ', [Length(Suffix), Budget]);
  Received := StringOfChar('h', 64);
  Original := Received + Suffix;
  Snap := TMonitorSnapshot.Create;
  Try
    Snap.HasLive := True;
    Snap.Sending := True;
    Snap.LiveTurnId := 'turn';
    SetLength(Snap.Items, 2);
    Snap.Items[0].Id := 'first';
    Snap.Items[0].State := 'running';
    Snap.Items[0].Body := StringOfChar('x', MonitorPulseTextCap - Budget);
    Snap.Items[1].Id := 'target';
    Snap.Items[1].Revision := 7;
    Snap.Items[1].Body := Original;
    Acked := Nil;
    For Step := 1 To 2 Do
      Begin
        Response := GetJSON(MonitorPulseJson(Snap, 'epoch', '', False, 'target', Length(Received), TailHash(Received), '', Acked, Delivered));
        Try
          Item := Response.FindPath('live.items[1]') As TJSONObject;
          Check(Title + 'cursor', (Item.Integers['start'] = Length(Received)) And Not Item.Booleans['gap']);
          Piece := Item.Strings['text'];
          If Step = 1 Then
            Check(Title + 'complete prefix', Piece = Copy(Suffix, 1, ExpectedBytes));
          Received := Received + Piece;
          Check(Title + 'more', Item.Booleans['more'] = ((Step = 1) And (ExpectedBytes < Length(Suffix))));
          If Item.Booleans['more'] Then
            Check(Title + 'only first acknowledged', (Length(Delivered) = 1) And (Delivered[0].Id = 'first'))
          Else
            Begin
              Check(Title + 'target acknowledged', (Length(Delivered) = 2) And (Delivered[1].Id = 'target') And
                (Delivered[1].Revision = 7) And (Delivered[1].Bytes = Length(Original)));
              Break;
            End;
          Acked := Delivered;
        Finally
          Response.Free;
        End;
      End;
    Check(Title + 'reassembled bytes', Received = Original);
  Finally
    Snap.Free;
  End;
End;

{ Run each tail size in a fresh process so earlier peaks do not affect the measurement. }
Procedure MeasurePulseTail(TailBytes: Integer);
Const
  HeldBytes = 64;
  Repetitions = 1000;
Var
  Snap: TMonitorSnapshot;
  Response, HeldCheck: String;
  Parsed: TJSONData;
  Item: TJSONObject;
  Index: Integer;
  Started, Elapsed, HeapBefore, Peak, Checksum: QWord;
Begin
  If (TailBytes <= MonitorPulseTextCap) Or (TailBytes > High(Integer) - HeldBytes) Then
    Raise ERangeError.Create('Tail must exceed the pulse budget and fit the item');
  Snap := TMonitorSnapshot.Create;
  Try
    Snap.Sending := True;
    Snap.HasLive := True;
    Snap.LiveTurnId := 'turn';
    SetLength(Snap.Items, 1);
    Snap.Items[0].Id := 'answer';
    Snap.Items[0].State := 'running';
    With Snap.Items[0] Do
      Begin
        SetLength(Body, HeldBytes + TailBytes);
        FillChar(Body[1], Length(Body), Ord('x'));
        Body[HeldBytes + MonitorPulseTextCap] := #$C3;
        Body[HeldBytes + MonitorPulseTextCap + 1] := #$A9;
      End;
    HeldCheck := TailHash(StringOfChar('x', HeldBytes));
    HeapBefore := GetFPCHeapStatus.CurrHeapUsed;
    Started := GetTickCount64;
    For Index := 1 To Repetitions Do
      Begin
        Response := '';
        Response := MonitorPulseJson(Snap, 'epoch', '', False, 'answer', HeldBytes, HeldCheck, '');
      End;
    Elapsed := GetTickCount64 - Started;
    Peak := GetFPCHeapStatus.MaxHeapUsed;
    Parsed := GetJSON(Response);
    Try
      Item := Parsed.FindPath('live.items[0]') As TJSONObject;
      Check('bounded UTF-8 suffix', (Item.Integers['start'] = HeldBytes) And (Item.Integers['bytes'] = HeldBytes + TailBytes) And
        Item.Booleans['more'] And Not Item.Booleans['gap'] And (Item.Strings['text'] = StringOfChar('x', MonitorPulseTextCap - 1)));
    Finally
      Parsed.Free;
    End;
    Checksum := 0;
    For Index := 1 To Length(Response) Do
      Checksum := (Checksum * 257 + Ord(Response[Index])) Mod 4294967291;
    WriteLn('tail=', TailBytes, ' pulses=', Repetitions, ' ms=', Elapsed, ' peak_above_input=', Peak - HeapBefore, ' checksum=', Checksum);
  Finally
    Snap.Free;
  End;
End;

{ Freeze the corrected wire format for direct comparison with the production encoder. }
Function ReferenceQuote(Const Value: String): String;
Var
  Index: Integer;
  C: Char;
Begin
  Result := '"';
  For Index := 1 To Length(Value) Do
    Begin
      C := Value[Index];
      Case C Of
        '"', '\': Result := Result + '\' + C;
        #8: Result := Result + '\b';
        #9: Result := Result + '\t';
        #10: Result := Result + '\n';
        #13: Result := Result + '\r';
        #0..#7, #11, #12, #14..#31: Result := Result + '\u00' + IntToHex(Ord(C), 2);
      Else
        Result := Result + C;
      End;
    End;
  Result := Result + '"';
End;

Procedure MeasureQuotes(Const LabelText, Pattern: String; ByteCount: Integer);
Var
  Sample, Encoded, Expected: String;
  Index, Repetitions: Integer;
  Started, ReferenceTime, CodecTime: QWord;
Begin
  SetLength(Sample, ByteCount);
  For Index := 1 To ByteCount Do
    Sample[Index] := Pattern[1 + (Index - 1) Mod Length(Pattern)];
  Repetitions := (64 * 1024 * 1024) Div ByteCount;
  Started := GetTickCount64;
  For Index := 1 To Repetitions Do
    Expected := ReferenceQuote(Sample);
  ReferenceTime := GetTickCount64 - Started;
  Started := GetTickCount64;
  For Index := 1 To Repetitions Do
    Encoded := MonitorJsonQuote(Sample);
  CodecTime := GetTickCount64 - Started;
  Check(LabelText + ' wire parity ' + IntToStr(ByteCount), Encoded = Expected);
  WriteLn('repetitions=', Repetitions, ' reference_ms=', ReferenceTime, ' codec_ms=', CodecTime);
End;

Procedure MeasureQuoteSize(ByteCount: Integer);
Begin
  MeasureQuotes('plain', 'Monitor response', ByteCount);
  MeasureQuotes('multilingual', 'A'#$C3#$A9#$E4#$B8#$AD#$CE#$A9, ByteCount);
  MeasureQuotes('escaped', '"\'#8#9#10#13#0#27, ByteCount);
End;

Procedure TestQuoteParity;
Var
  Bytes: String;
  Index: Integer;
Begin
  Check('empty quote parity', MonitorJsonQuote('') = ReferenceQuote(''));
  SetLength(Bytes, 256);
  For Index := 0 To 255 Do
    Bytes[Index + 1] := Chr(Index);
  Check('all byte values retain wire encoding', MonitorJsonQuote(Bytes) = ReferenceQuote(Bytes));
End;

Procedure TestPulseCuts;
Const
  Characters: Array[1..4] Of AnsiString = ('X', #$C3#$A9, #$E2#$82#$AC, #$F0#$9F#$98#$80);
Var
  Index, Cut: Integer;
  Suffix: AnsiString;
Begin
  CheckPulseCut('AB', 0, 0);
  For Index := Low(Characters) To High(Characters) Do
    Begin
      Suffix := 'A' + Characters[Index];
      For Cut := 1 To Length(Characters[Index]) - 1 Do
        CheckPulseCut(Suffix + 'B', 1 + Cut, 1);
      CheckPulseCut(Suffix + 'B', Length(Suffix), Length(Suffix));
      CheckPulseCut(Suffix, Length(Suffix), Length(Suffix));
    End;
End;

Procedure TestHeldRequestWakes;
Var
  Source: TFakeSource;
  Pulse: TPulseThread;
  Rev: Int64;
  NoticedTick: QWord;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'one';
  StartMonitorSnapshot(Source);
  SetMonitorPulseEpoch('epoch-a');
  Rev := Publish(Source, 'one', 0);
  Pulse := TPulseThread.Create(True);
  Pulse.FreeOnTerminate := False;
  Pulse.Token := 'held';
  Pulse.Epoch := 'epoch-a';
  Pulse.AfterRev := Rev;
  Pulse.IntervalMs := 150;
  Pulse.Start;
  WaitUntil('held', 1);
  Check('request is held', MonitorPulseWaiting('held') = 1);
  Rev := Publish(Source, 'two', Rev);
  NoticedTick := GetTickCount64;
  While (Pulse.FinishedTick = 0) And (GetTickCount64 - NoticedTick < 50) Do
    CheckSynchronize(1);
  Check('held request answered within 50 ms', (Pulse.FinishedTick <> 0) And (Pulse.FinishedTick <= NoticedTick + 50));
  Pulse.WaitFor;
  Check('held request has the new rev', RevOf(Pulse.Body) = Rev);
  Pulse.Free;
  StopMonitorSnapshot;
  ResetMonitorPulseClients;
End;

Procedure TestEpochAtOnce;
Var
  Source: TFakeSource;
  Pulse: TPulseThread;
  Rev: Int64;
  Started: QWord;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'epoch';
  StartMonitorSnapshot(Source);
  SetMonitorPulseEpoch('epoch-a');
  Rev := Publish(Source, 'epoch', 0);
  Pulse := TPulseThread.Create(True);
  Pulse.FreeOnTerminate := False;
  Pulse.Token := 'epoch';
  Pulse.Epoch := 'epoch-a';
  Pulse.AfterRev := Rev;
  Pulse.IntervalMs := 1000;
  Pulse.Start;
  WaitUntil('epoch', 1);
  Started := GetTickCount64;
  SetMonitorPulseEpoch('epoch-b');
  While (Pulse.FinishedTick = 0) And (GetTickCount64 - Started < 50) Do
    CheckSynchronize(1);
  Check('changed epoch answered within 50 ms', (Pulse.FinishedTick <> 0) And (Pulse.FinishedTick <= Started + 50));
  Pulse.WaitFor;
  Check('answer carries the new epoch', EpochOf(Pulse.Body) = 'epoch-b');
  Pulse.Free;
  StopMonitorSnapshot;
  ResetMonitorPulseClients;
End;

Procedure TestInterval;
Var
  Source: TFakeSource;
  Changer: TChangeThread;
  Job: TIntervalThread;
  FirstTick: QWord;
  Status: Integer;
  Body: String;
  FirstRev, SecondRev, ThirdRev: Int64;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'interval';
  StartMonitorSnapshot(Source);
  SetMonitorPulseEpoch('epoch-a');
  Publish(Source, 'interval', 0);
  ServeMonitorPulse('interval', 'epoch-a', 0, 1000, Status, Body);
  FirstTick := GetTickCount64;
  FirstRev := RevOf(Body);
  Changer := TChangeThread.Create(True);
  Changer.FreeOnTerminate := False;
  Changer.Source := Source;
  Job := TIntervalThread.Create(True);
  Job.FreeOnTerminate := False;
  Job.AfterRev := FirstRev;
  Changer.Start;
  Job.Start;
  While (Not Job.FirstDone) And (GetTickCount64 - FirstTick < 3000) Do
    CheckSynchronize(20);
  Changer.StopChanging := True;
  While (Job.ThirdTick = 0) And (GetTickCount64 - FirstTick < 5000) Do
    CheckSynchronize(20);
  Job.WaitFor;
  Changer.WaitFor;
  SecondRev := RevOf(Job.SecondBody);
  ThirdRev := RevOf(Job.ThirdBody);
  Check('interval answers about one second apart', (Job.SecondTick > FirstTick) And (Job.SecondTick - FirstTick >= 900) And
    (Job.SecondTick - FirstTick <= 1500) And (Job.ThirdTick - Job.SecondTick >= 900) And (Job.ThirdTick - Job.SecondTick <= 1500));
  Check('each interval answer has a newer rev', (SecondRev > FirstRev) And (ThirdRev >= SecondRev));
  Check('last interval answer has the latest rev', ThirdRev = MonitorSnapshotRev);
  Job.Free;
  Changer.Free;
  StopMonitorSnapshot;
  ResetMonitorPulseClients;
End;

Procedure TestQuietTimeout;
Var
  Source: TFakeSource;
  Pulse: TPulseThread;
  Rev: Int64;
  Started: QWord;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'quiet';
  StartMonitorSnapshot(Source);
  SetMonitorPulseEpoch('epoch-a');
  Rev := Publish(Source, 'quiet', 0);
  Pulse := TPulseThread.Create(True);
  Pulse.FreeOnTerminate := False;
  Pulse.Token := 'quiet';
  Pulse.Epoch := 'epoch-a';
  Pulse.AfterRev := Rev;
  Pulse.IntervalMs := 1000;
  Started := GetTickCount64;
  Pulse.Start;
  While (Pulse.FinishedTick = 0) And (GetTickCount64 - Started < 12000) Do
    CheckSynchronize(50);
  Pulse.WaitFor;
  Check('quiet pulse answers after 10 seconds', (Pulse.FinishedTick - Started >= 9500) And (Pulse.FinishedTick - Started <= 11500));
  Check('quiet pulse keeps the same rev', RevOf(Pulse.Body) = Rev);
  Pulse.Free;
  StopMonitorSnapshot;
  ResetMonitorPulseClients;
End;

Procedure TestStopPendingDoesNotStorm;
Var
  Source: TFakeSource;
  First, Again: TPulseThread;
  Rev: Int64;
  Started: QWord;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'stop';
  StartMonitorSnapshot(Source);
  SetMonitorPulseEpoch('epoch-a');
  SetMonitorCommandStopPending(False);
  Rev := Publish(Source, 'stop', 0);
  First := TPulseThread.Create(True);
  First.FreeOnTerminate := False;
  First.Token := 'stop-flag';
  First.Epoch := 'epoch-a';
  First.AfterRev := Rev;
  First.IntervalMs := 1000;
  First.Start;
  WaitUntil('stop-flag', 1);
  Started := GetTickCount64;
  SetMonitorCommandStopPending(True);
  While (First.FinishedTick = 0) And (GetTickCount64 - Started < 50) Do
    CheckSynchronize(1);
  Check('stop transition answered within 50 ms', (First.FinishedTick <> 0) And (First.FinishedTick <= Started + 50));
  First.WaitFor;
  Rev := RevOf(First.Body);
  First.Free;
  Again := TPulseThread.Create(True);
  Again.FreeOnTerminate := False;
  Again.Token := 'stop-flag';
  Again.Epoch := 'epoch-a';
  Again.AfterRev := Rev;
  Again.IntervalMs := 1000;
  Again.Start;
  WaitUntil('stop-flag', 1);
  Started := GetTickCount64;
  While (Again.FinishedTick = 0) And (GetTickCount64 - Started < 300) Do
    CheckSynchronize(20);
  Check('sustained stop does not answer at once', Again.FinishedTick = 0);
  SetMonitorPulseEpoch('epoch-b');
  Again.WaitFor;
  Again.Free;
  SetMonitorCommandStopPending(False);
  StopMonitorSnapshot;
  ResetMonitorPulseClients;
End;

Function ReasonOf(Const Body: String): String;
Var
  Data: TJSONData;
Begin
  Result := '';
  If Body = '' Then
    Exit;
  Data := GetJSON(Body);
  Try
    If Data Is TJSONObject Then
      Result := TJSONObject(Data).Get('reason', '');
  Finally
    Data.Free;
  End;
End;

Procedure TestOneChangeDeliveredOnce;
Var
  Source: TFakeSource;
  Pulse, Again: TPulseThread;
  Rev: Int64;
  NoticedTick: QWord;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'once';
  StartMonitorSnapshot(Source);
  SetMonitorPulseEpoch('epoch-a');
  Rev := Publish(Source, 'once', 0);
  Pulse := TPulseThread.Create(True);
  Pulse.FreeOnTerminate := False;
  Pulse.Token := 'once';
  Pulse.Epoch := 'epoch-a';
  Pulse.AfterRev := Rev;
  Pulse.IntervalMs := 1000;
  Pulse.Start;
  WaitUntil('once', 1);
  Rev := Publish(Source, 'once-next', Rev);
  NoticedTick := GetTickCount64;
  While (Pulse.FinishedTick = 0) And (GetTickCount64 - NoticedTick < 50) Do
    CheckSynchronize(1);
  Check('one change is delivered within 50 ms', (Pulse.FinishedTick <> 0) And (Pulse.FinishedTick <= NoticedTick + 50));
  Pulse.WaitFor;
  Check('one change is delivered once', (RevOf(Pulse.Body) = Rev) And (Pulse.Status = 200));
  Pulse.Free;
  Again := TPulseThread.Create(True);
  Again.FreeOnTerminate := False;
  Again.Token := 'once';
  Again.Epoch := 'epoch-a';
  Again.AfterRev := Rev;
  Again.IntervalMs := 1000;
  Again.Start;
  WaitUntil('once', 1);
  NoticedTick := GetTickCount64;
  While (Again.FinishedTick = 0) And (GetTickCount64 - NoticedTick < 300) Do
    CheckSynchronize(20);
  Check('the same change does not answer the next poll', Again.FinishedTick = 0);
  SetMonitorPulseEpoch('epoch-b');
  Again.WaitFor;
  Again.Free;
  StopMonitorSnapshot;
  ResetMonitorPulseClients;
End;

Procedure TestSecondWaitReplacesFirst;
Var
  Source: TFakeSource;
  First, Second: TPulseThread;
  Rev, Delivered: Int64;
  Started: QWord;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'replace';
  StartMonitorSnapshot(Source);
  SetMonitorPulseEpoch('epoch-a');
  Rev := Publish(Source, 'replace', 0);
  First := TPulseThread.Create(True);
  First.FreeOnTerminate := False;
  First.Token := 'replace';
  First.Epoch := 'epoch-a';
  First.AfterRev := Rev;
  First.IntervalMs := 10000;
  Second := TPulseThread.Create(True);
  Second.FreeOnTerminate := False;
  Second.Token := 'replace';
  Second.Epoch := 'epoch-a';
  Second.AfterRev := Rev;
  Second.IntervalMs := 10000;
  First.Start;
  WaitUntil('replace', 1);
  Started := GetTickCount64;
  Second.Start;
  While (First.FinishedTick = 0) And (GetTickCount64 - Started < 50) Do
    CheckSynchronize(1);
  Check('second wait replaces the first within 50 ms', (First.FinishedTick <> 0) And (First.FinishedTick <= Started + 50));
  First.WaitFor;
  Check('replaced wait is not a new change', RevOf(First.Body) = Rev);
  Check('one wait stays held', (MonitorPulseWaiting('replace') = 1) And (Second.FinishedTick = 0));
  Delivered := Publish(Source, 'replace-next', Rev);
  Started := GetTickCount64;
  While (Second.FinishedTick = 0) And (GetTickCount64 - Started < 50) Do
    CheckSynchronize(1);
  Check('the replacement receives the change once', (Second.FinishedTick <> 0) And (Second.FinishedTick <= Started + 50) And
    (RevOf(Second.Body) = Delivered));
  Second.WaitFor;
  First.Free;
  Second.Free;
  StopMonitorSnapshot;
  ResetMonitorPulseClients;
End;

Procedure TestThirdPhoneIsNotAnswered;
Var
  Source: TFakeSource;
  Held, Other: TPulseThread;
  Rev: Int64;
  Started: QWord;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'other';
  StartMonitorSnapshot(Source);
  SetMonitorPulseEpoch('epoch-a');
  Rev := Publish(Source, 'other', 0);
  Held := TPulseThread.Create(True);
  Held.FreeOnTerminate := False;
  Held.Token := 'session';
  Held.Epoch := 'epoch-a';
  Held.AfterRev := Rev;
  Held.IntervalMs := 10000;
  Other := TPulseThread.Create(True);
  Other.FreeOnTerminate := False;
  Other.Token := 'other-phone';
  Other.Epoch := 'epoch-a';
  Other.AfterRev := Rev;
  Other.IntervalMs := 10000;
  Held.Start;
  WaitUntil('session', 1);
  Started := GetTickCount64;
  Other.Start;
  While (Other.FinishedTick = 0) And (GetTickCount64 - Started < 50) Do
    CheckSynchronize(1);
  Check('a third phone is not held', (Other.FinishedTick <> 0) And (Other.FinishedTick <= Started + 50) And
    (MonitorPulseWaiting('other-phone') = 0));
  Other.WaitFor;
  Check('a third phone is not answered with a pulse', (Other.Status = 409) And (ReasonOf(Other.Body) = 'occupied'));
  Check('the session wait stays held', (MonitorPulseWaiting('session') = 1) And (Held.FinishedTick = 0));
  Rev := Publish(Source, 'other-next', Rev);
  Started := GetTickCount64;
  While (Held.FinishedTick = 0) And (GetTickCount64 - Started < 50) Do
    CheckSynchronize(1);
  Check('the change is delivered to the session only', (Held.FinishedTick <> 0) And (RevOf(Held.Body) = Rev) And
    (ReasonOf(Other.Body) = 'occupied'));
  Held.WaitFor;
  Held.Free;
  Other.Free;
  StopMonitorSnapshot;
  ResetMonitorPulseClients;
End;

Procedure TestClosedTurnOnce;
Var
  Source: TFakeSource;
  Status: Integer;
  First, Second, Third: String;
Begin
  ResetMonitorPulseClients;
  Source := TFakeSource.Create;
  Source.Text := 'hello';
  Source.LiveId := 'turn-a';
  StartMonitorSnapshot(Source);
  SetMonitorPulseEpoch('epoch-a');
  ServeMonitorPulse('close', 'epoch-a', 0, 50, Status, First);
  Check('a live pulse has no closed turn', (Status = 200) And (Pos('"closed_turn":null', First) > 0) And
    (Pos('"turn_id":"turn-a"', First) > 0));
  Source.LiveId := '';
  Publish(Source, 'done', MonitorSnapshotRev);
  ServeMonitorPulse('close', 'epoch-a', 0, 50, Status, Second);
  Check('the transition names the closed turn once', (Status = 200) And (Pos('"closed_turn":"turn-a"', Second) > 0) And
    (Pos('"live":null', Second) > 0));
  ServeMonitorPulse('close', 'epoch-a', 0, 50, Status, Third);
  Check('a later pulse does not repeat the closed turn', (Status = 200) And (Pos('"closed_turn":null', Third) > 0));
  StopMonitorSnapshot;
  ResetMonitorPulseClients;
End;

Begin
  FailCount := 0;
  If (ParamCount = 2) And (ParamStr(1) = '--measure-tail') Then
    Begin
      MeasurePulseTail(StrToInt(ParamStr(2)));
      ExitCode := Ord(FailCount <> 0);
      Exit;
    End;
  TestQuoteParity;
  If (ParamCount = 1) And (ParamStr(1) = '--measure-quotes') Then
    Begin
      MeasureQuoteSize(1024);
      MeasureQuoteSize(MonitorPulseTextCap);
      ExitCode := Ord(FailCount <> 0);
      Exit;
    End;
  TestPulseCuts;
  TestHeldRequestWakes;
  TestEpochAtOnce;
  TestInterval;
  TestStopPendingDoesNotStorm;
  TestOneChangeDeliveredOnce;
  TestSecondWaitReplacesFirst;
  TestThirdPhoneIsNotAnswered;
  TestQuietTimeout;
  TestClosedTurnOnce;
  If FailCount = 0 Then
    WriteLn('AssistantMonitorPulseTest passed')
  Else
    Begin
      WriteLn(FailCount, ' check(s) failed');
      Halt(1);
    End;
End.
