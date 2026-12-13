Unit AssistantMonitorPair;

{ One in-memory session token. Codes and tokens are never logged.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils;

Const
  MonitorPairCodeLength = 10;
  MonitorPairLifetimeMs = 120000;
  MonitorPairLockoutAttempts = 3;
  MonitorSlotSilenceMs = 20000;

Type
  TMonitorAuth = (maAccepted, maUnknown);

Function IssueMonitorPairCode(Out Code: String): Boolean;
Function MonitorPairCodeText: String;
Function RequirePairCode: Boolean;
Procedure RestrictMonitorPairing(Required: Boolean);
Procedure ExpireMonitorPairCode;
Function ServeMonitorPair(Const RequestBody: String; Out Status: Integer; Out Answer: String): Boolean;
Function MonitorAuthorize(Const Token: String; Out Status: Integer; Out Body: String): TMonitorAuth;
Procedure SetMonitorSlotNow(Tick: QWord);
Procedure ReleaseMonitorSlot;
Procedure NoteMonitorSlotPulse(Const Token: String; Starting: Boolean);
Procedure NoteMonitorSlotAnswered(Const Token: String);
Procedure BeginMonitorPairFixture(RequireCode: Boolean = False);
Procedure EndMonitorPairFixture;

Implementation

Uses
  Classes, SyncObjs, fpjson, jsonparser, fpsha256, fphashutils, GrokOAuth, AssistantMonitorSettings, AssistantMonitorTls,
  AssistantMonitorCodec;

Const
  PairAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

Var
  PairLock: TRTLCriticalSection;
  ForcePairCode: LongInt;
  PairCode: String;
  PairIssuedAt: QWord;
  PairUsed: Boolean;
  PairFailures: Integer;
  PairLocked: Boolean;
  HeldHash: String;
  LastActivity: QWord;
  SlotPulses: Integer;
  ClockOverride: Boolean;
  ClockTick: QWord;
  FixtureActive: Boolean;
  FixtureRequireCode: Boolean;

Function SlotNow: QWord;
Begin
  If ClockOverride Then
    Result := ClockTick
  Else
    Result := GetTickCount64;
End;

{ The lock is already held. A pulse in flight keeps the slot. Silence starts at the last answer or drop. }
Procedure ExpireSlotIfSilent;
Var
  NowTick: QWord;
Begin
  If (HeldHash = '') Or (SlotPulses > 0) Then
    Exit;
  NowTick := SlotNow;
  If NowTick < LastActivity Then
    Exit;
  If NowTick - LastActivity < MonitorSlotSilenceMs Then
    Exit;
  HeldHash := '';
  SlotPulses := 0;
End;

Function ErrorJson(Const Reason, MessageText: String): String;
Begin
  Result := '{"reason":"' + Reason + '","message":"' + MessageText + '"}';
End;

Function HashToken(Const Token: String): String;
Var
  Raw, Digest: TBytes;
  Hex: AnsiString;
Begin
  Result := '';
  Raw := Nil;
  Digest := Nil;
  SetLength(Raw, Length(Token));
  If Length(Raw) > 0 Then
    Move(Token[1], Raw[0], Length(Raw));
  TSHA256.DigestBytes(Raw, Digest);
  Hex := BytesToHexStr(Digest);
  Result := LowerCase(String(Hex));
End;

Function RandomHex(ByteCount: Integer): String;
Var
  Bytes: TBytes;
  Hex: AnsiString;
Begin
  Result := '';
  Bytes := Nil;
  SetLength(Bytes, ByteCount);
  If Not CryptoGetRandomBytes(@Bytes[0], ByteCount) Then
    Exit;
  Hex := BytesToHexStr(Bytes);
  Result := LowerCase(String(Hex));
End;

Function NewPairCode: String;
Var
  Bytes: TBytes;
  Index: Integer;
Begin
  Result := '';
  Bytes := Nil;
  SetLength(Bytes, MonitorPairCodeLength);
  If Not CryptoGetRandomBytes(@Bytes[0], MonitorPairCodeLength) Then
    Exit;
  SetLength(Result, MonitorPairCodeLength);
  For Index := 1 To MonitorPairCodeLength Do
    Result[Index] := PairAlphabet[(Bytes[Index - 1] Mod Length(PairAlphabet)) + 1];
End;

Function HostName: String;
Begin
  Result := GetEnvironmentVariable('COMPUTERNAME');
  If Result = '' Then
    Result := GetEnvironmentVariable('HOSTNAME');
  If Result = '' Then
    Result := 'desktop';
End;

Function HostFingerprint: String;
Var
  ErrorText: String;
Begin
  Result := '';
  If Not MonitorHostFingerprint(Result, ErrorText) Then
    Result := '';
End;

Procedure RestrictMonitorPairing(Required: Boolean);
Begin
  InterlockedExchange(ForcePairCode, Ord(Required));
End;

Function RequirePairCode: Boolean;
Var
  Settings: TMonitorSettings;
  ErrorText: String;
Begin
  If FixtureActive Then
    Exit(FixtureRequireCode);
  If InterlockedCompareExchange(ForcePairCode, 0, 0) <> 0 Then
    Exit(True);
  If Not LoadMonitorSettings(Settings, ErrorText) Then
    Exit(True);
  Result := Settings.RequirePairCode;
End;

Function MonitorPairCodeText: String;
Begin
  Result := '';
  EnterCriticalSection(PairLock);
  Try
    If (PairCode <> '') And (Not PairUsed) And (GetTickCount64 - PairIssuedAt < MonitorPairLifetimeMs) And (Not PairLocked) Then
      Result := PairCode;
  Finally
    LeaveCriticalSection(PairLock);
  End;
End;

Function IssueMonitorPairCode(Out Code: String): Boolean;
Begin
  Code := NewPairCode;
  Result := Code <> '';
  If Not Result Then
    Exit;
  EnterCriticalSection(PairLock);
  Try
    PairCode := Code;
    PairIssuedAt := GetTickCount64;
    PairUsed := False;
    PairFailures := 0;
    PairLocked := False;
  Finally
    LeaveCriticalSection(PairLock);
  End;
End;

Procedure ExpireMonitorPairCode;
Begin
  EnterCriticalSection(PairLock);
  Try
    If PairIssuedAt > MonitorPairLifetimeMs Then
      PairIssuedAt := PairIssuedAt - MonitorPairLifetimeMs - 1
    Else
      PairIssuedAt := 1;
  Finally
    LeaveCriticalSection(PairLock);
  End;
End;

Function CodeRejected(Const Code: String; Out Reason, MessageText: String): Boolean;
Var
  NowTick: QWord;
Begin
  Reason := 'pair_wrong';
  MessageText := 'Check the pairing code displayed on the desktop.';
  Result := True;
  EnterCriticalSection(PairLock);
  Try
    If PairLocked Or (PairFailures >= MonitorPairLockoutAttempts) Then
      Begin
        PairLocked := True;
        Reason := 'pair_locked';
        MessageText := 'Pairing is locked. Generate a new code.';
        Exit;
      End;
    NowTick := GetTickCount64;
    If (PairCode = '') Or (Code = '') Then
      Begin
        Reason := 'pair_required';
        MessageText := 'Generate a pairing code on the desktop.';
        Exit;
      End;
    If Not SameText(Code, PairCode) Then
      Begin
        Inc(PairFailures);
        If PairFailures >= MonitorPairLockoutAttempts Then
          Begin
            PairLocked := True;
            Reason := 'pair_locked';
            MessageText := 'Pairing is locked. Generate a new code.';
          End;
        Exit;
      End;
    If PairUsed Then
      Begin
        Reason := 'pair_used';
        MessageText := 'This pairing code was already used. Generate a new code.';
        Exit;
      End;
    If NowTick - PairIssuedAt >= MonitorPairLifetimeMs Then
      Begin
        Reason := 'pair_expired';
        MessageText := 'This pairing code expired. Generate a new code.';
        Exit;
      End;
    Result := False;
  Finally
    LeaveCriticalSection(PairLock);
  End;
End;

Procedure MarkCodeUsed;
Begin
  EnterCriticalSection(PairLock);
  Try
    PairUsed := True;
  Finally
    LeaveCriticalSection(PairLock);
  End;
End;

Function ServeMonitorPair(Const RequestBody: String; Out Status: Integer; Out Answer: String): Boolean;
Var
  Data: TJSONData;
  Root: TJSONObject;
  Code, Token, ErrorText, Reason: String;
Begin
  Result := True;
  Status := 400;
  Answer := ErrorJson('protocol', 'The pairing request was not understood.');
  Data := Nil;
  Try
    Data := GetJSON(RequestBody);
  Except
    Data := Nil;
  End;
  If Not (Data Is TJSONObject) Then
    Begin
      Data.Free;
      Exit;
    End;
  Root := TJSONObject(Data);
  Try
    Code := Trim(Root.Get('code', ''));
    If RequirePairCode And CodeRejected(Code, Reason, ErrorText) Then
      Begin
        Status := 401;
        Answer := ErrorJson(Reason, ErrorText);
        Exit;
      End;
    EnterCriticalSection(PairLock);
    Try
      ExpireSlotIfSilent;
      If HeldHash <> '' Then
        Begin
          Status := 409;
          Answer := ErrorJson('occupied', 'Another client holds the link.');
          Exit;
        End;
    Finally
      LeaveCriticalSection(PairLock);
    End;
    Token := RandomHex(32);
    If Length(Token) <> 64 Then
      Begin
        Status := 503;
        Answer := ErrorJson('no_session', 'Could not issue a token.');
        Exit;
      End;
    EnterCriticalSection(PairLock);
    Try
      ExpireSlotIfSilent;
      If HeldHash <> '' Then
        Begin
          Status := 409;
          Answer := ErrorJson('occupied', 'Another client holds the link.');
          Exit;
        End;
      HeldHash := HashToken(Token);
      LastActivity := SlotNow;
      SlotPulses := 0;
    Finally
      LeaveCriticalSection(PairLock);
    End;
    { The code is consumed only after the pair response is ready to send. }
    Answer := MonitorPairJson(Token, HostName, HostFingerprint);
    If RequirePairCode Then
      MarkCodeUsed;
    Status := 200;
  Finally
    Root.Free;
  End;
End;

Function MonitorAuthorize(Const Token: String; Out Status: Integer; Out Body: String): TMonitorAuth;
Var
  TokenHash: String;
Begin
  Status := 401;
  Body := ErrorJson('auth', 'The token was not accepted.');
  Result := maUnknown;
  If Token = '' Then
    Exit;
  TokenHash := HashToken(Token);
  EnterCriticalSection(PairLock);
  Try
    ExpireSlotIfSilent;
    If (HeldHash <> '') And (TokenHash = HeldHash) Then
      Begin
        Status := 200;
        Body := '';
        Result := maAccepted;
      End;
  Finally
    LeaveCriticalSection(PairLock);
  End;
End;

Procedure SetMonitorSlotNow(Tick: QWord);
Begin
  EnterCriticalSection(PairLock);
  Try
    ClockOverride := True;
    ClockTick := Tick;
  Finally
    LeaveCriticalSection(PairLock);
  End;
End;

Procedure ReleaseMonitorSlot;
Begin
  EnterCriticalSection(PairLock);
  Try
    HeldHash := '';
    LastActivity := 0;
    SlotPulses := 0;
  Finally
    LeaveCriticalSection(PairLock);
  End;
End;

Procedure NoteMonitorSlotPulse(Const Token: String; Starting: Boolean);
Var
  TokenHash: String;
Begin
  If Token = '' Then
    Exit;
  TokenHash := HashToken(Token);
  EnterCriticalSection(PairLock);
  Try
    If (HeldHash = '') Or (TokenHash <> HeldHash) Then
      Exit;
    If Starting Then
      Inc(SlotPulses)
    Else
      Begin
        If SlotPulses > 0 Then
          Dec(SlotPulses);
        LastActivity := SlotNow;
      End;
  Finally
    LeaveCriticalSection(PairLock);
  End;
End;

Procedure NoteMonitorSlotAnswered(Const Token: String);
Var
  TokenHash: String;
Begin
  If Token = '' Then
    Exit;
  TokenHash := HashToken(Token);
  EnterCriticalSection(PairLock);
  Try
    If (HeldHash <> '') And (TokenHash = HeldHash) Then
      LastActivity := SlotNow;
  Finally
    LeaveCriticalSection(PairLock);
  End;
End;

Procedure BeginMonitorPairFixture(RequireCode: Boolean);
Begin
  EnterCriticalSection(PairLock);
  Try
    FixtureActive := True;
    FixtureRequireCode := RequireCode;
    HeldHash := '';
    LastActivity := 0;
    SlotPulses := 0;
    ClockOverride := False;
    ClockTick := 0;
    PairCode := '';
    PairUsed := False;
    PairFailures := 0;
    PairLocked := False;
  Finally
    LeaveCriticalSection(PairLock);
  End;
End;

Procedure EndMonitorPairFixture;
Begin
  EnterCriticalSection(PairLock);
  Try
    FixtureActive := False;
    FixtureRequireCode := False;
    HeldHash := '';
    LastActivity := 0;
    SlotPulses := 0;
    ClockOverride := False;
    ClockTick := 0;
    PairCode := '';
    PairUsed := False;
    PairFailures := 0;
    PairLocked := False;
  Finally
    LeaveCriticalSection(PairLock);
  End;
End;

Initialization
  InitCriticalSection(PairLock);

Finalization
  DoneCriticalSection(PairLock);

End.
