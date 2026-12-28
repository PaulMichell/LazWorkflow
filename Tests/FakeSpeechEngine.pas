Unit FakeSpeechEngine;

{ A speech engine for form tests that says what the test tells it to, with no library or microphone (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, SpeechEngine;

Type
  { Takes the place of Vosk, so the default settings select it. }
  TFakeSpeechEngine = Class(TSpeechEngine)
  Protected
    Procedure StartSession(SampleRate: Integer); Override;
    Procedure AcceptSamples(Samples: PSmallInt; SampleCount: Integer); Override;
    Procedure FinishSession; Override;
    Procedure CancelSession; Override;
  Public
    Class Function Kind: TSpeechEngineKind; Override;
    Class Function CapturesOwnAudio: Boolean; Override;
    Class Function CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
    Procedure Poll; Override;
  End;

/// The engine reports this as partial text.
Procedure SayPartial(Const SpokenText: String);
/// Why the engine cannot be used. Empty, the default, makes it available again.
Procedure SetFakeUnavailable(Const Reason: String);
/// The worker has posted this as a final when the call returns, but the main thread has not received it.
Procedure SayUndeliveredFinal(Const SpokenText: String);

Implementation

Var
  SpokenLock: TRTLCriticalSection;
  { Guarded by SpokenLock. One text at a time is enough. }
  SpokenText: String;
  UnavailableText: String;
  SpokenWaiting, SpokenIsFinal: Boolean;

Procedure Say(Const NewText: String; IsFinal: Boolean);
Begin
  EnterCriticalSection(SpokenLock);
  Try
    SpokenText := NewText;
    SpokenIsFinal := IsFinal;
    SpokenWaiting := True;
  Finally
    LeaveCriticalSection(SpokenLock);
  End;
End;

Function TakeSpoken(Out TakenText: String; Out IsFinal: Boolean): Boolean;
Begin
  EnterCriticalSection(SpokenLock);
  Try
    Result := SpokenWaiting;
    TakenText := SpokenText;
    IsFinal := SpokenIsFinal;
    SpokenWaiting := False;
  Finally
    LeaveCriticalSection(SpokenLock);
  End;
End;

Procedure SayPartial(Const SpokenText: String);
Begin
  Say(SpokenText, False);
End;

Procedure SayUndeliveredFinal(Const SpokenText: String);
Var
  Taken: Boolean;
  Deadline: QWord;
Begin
  Say(SpokenText, True);
  Deadline := GetTickCount64 + 2000;
  Repeat
    Sleep(20);
    EnterCriticalSection(SpokenLock);
    Taken := Not SpokenWaiting;
    LeaveCriticalSection(SpokenLock);
  Until Taken Or (GetTickCount64 > Deadline);
  If Not Taken Then
    Raise Exception.Create('The fake engine is not listening');
  Sleep(20);
End;

Procedure SetFakeUnavailable(Const Reason: String);
Begin
  EnterCriticalSection(SpokenLock);
  UnavailableText := Reason;
  LeaveCriticalSection(SpokenLock);
End;

{$PUSH}{$HINTS OFF}
Procedure TFakeSpeechEngine.StartSession(SampleRate: Integer);
Begin
End;

Procedure TFakeSpeechEngine.AcceptSamples(Samples: PSmallInt; SampleCount: Integer);
Begin
End;

Class Function TFakeSpeechEngine.CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Begin
  EnterCriticalSection(SpokenLock);
  Reason := UnavailableText;
  LeaveCriticalSection(SpokenLock);
  If Reason <> '' Then
    Exit(False);
  Result := True;
End;
{$POP}

Procedure TFakeSpeechEngine.FinishSession;
Begin
  DoSessionEnded;
End;

Procedure TFakeSpeechEngine.CancelSession;
Begin
End;

Class Function TFakeSpeechEngine.Kind: TSpeechEngineKind;
Begin
  Result := spkVosk;
End;

Class Function TFakeSpeechEngine.CapturesOwnAudio: Boolean;
Begin
  Result := True;
End;

Function TFakeSpeechEngine.Load: Boolean;
Begin
  Result := True;
End;

Procedure TFakeSpeechEngine.Poll;
Var
  TakenText: String;
  IsFinal: Boolean;
Begin
  If Not (SessionActive And TakeSpoken(TakenText, IsFinal)) Then
    Exit;
  If IsFinal Then
    DoSegmentFinal(TakenText)
  Else
    DoPartial(TakenText);
End;

Initialization

{ Never released: the shared speech session ends its worker in a finalization, which may be later than this unit's. }
InitCriticalSection(SpokenLock);

End.
