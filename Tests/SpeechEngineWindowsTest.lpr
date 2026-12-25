Program SpeechEngineWindowsTest;

{ Checks of the Windows engine with the recogniser that is installed. A recording takes the place of the microphone, which is
  never opened. Recognition is skipped without an en-US recogniser, and everything is skipped on other platforms.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

{$IFDEF WINDOWS}

Uses
  Windows, ActiveX, Classes, SysUtils, Math, SpeechEngine, SpeechDictation, SpeechSession, WindowsSpeechAPI, SpeechEngineWindows;

Type
  TEnding = (enEnds, enSilence, enFails);

  { The fixture at the speed of speech, then its end, endless silence as from a real microphone, or a failure. }
  TPacedRecording = Class(TStream)
  Private
    Offset: Int64;
    StartTime: QWord;
  Public
    Constructor Create;
    Destructor Destroy; Override;
    Function Read(Var Buffer; Count: LongInt): LongInt; Override;
    Function Seek(Const NewOffset: Int64; Origin: TSeekOrigin): Int64; Override;
  End;

  { Fails with a code, as a device does. An exception must not reach the thread of Windows that reads. }
  TRecordingAdapter = Class(TStreamAdapter)
  Public
    Function Read(Data: Pointer; Count: DWORD; ReadCount: PDWORD): HRESULT; Override; StdCall;
  End;

  TRecordingEngine = Class(TSpeechEngineWindows)
  Protected
    Function OpenSound(Out Sound: IStream; Out Reason: String): Boolean; Override;
  End;

  TRecorder = Class
    Events: String;
    Procedure Watch(Engine: TSpeechEngine);
    Procedure Partial(Sender: TObject; Const SpokenText: String);
    Procedure SegmentFinal(Sender: TObject; Const SpokenText: String);
    Procedure SessionEnded(Sender: TObject);
    Procedure Failure(Sender: TObject; Const Reason: String);
    Procedure SpeechReady(Sender: TObject; ResultSession: Integer);
    Procedure SpeechText(Sender: TObject; ResultSession: Integer; Const ResultText: String);
    Procedure SpeechEnded(Sender: TObject; ResultSession: Integer);
    Procedure SpeechFailure(Sender: TObject; ResultSession: Integer; Const ResultText: String);
  End;

Const
  FixtureName = 'Tests/Fixtures/Speech/open-the-window.wav';
  WaveHeaderSize = 44;
  BytesPerMs = 32; { 16-bit mono at 16 kHz }
  WaitLimitMs = 20000;
  TestLanguage = 'en-US';

Var
  Failures: Integer;
  Wave: TBytes;
  Ending: TEnding;
  RecordingsOpen: LongInt;

Procedure Check(Const Name: String; Condition: Boolean);
Begin
  If Condition Then
    WriteLn('ok   ', Name)
  Else
    Begin
      Inc(Failures);
      WriteLn('FAIL ', Name);
    End;
End;

Procedure CheckReason(Const Name, Reason: String; Const Parts: Array Of String);
Var
  Part: String;
  Complete: Boolean;
Begin
  Complete := Reason <> '';
  For Part In Parts Do
    Complete := Complete And (Pos(Part, LowerCase(Reason)) > 0);
  Check(Name, Complete);
  If Not Complete Then
    WriteLn('     got ', Reason);
End;

Constructor TPacedRecording.Create;
Begin
  Inherited Create;
  Offset := 0;
  StartTime := GetTickCount64;
  InterlockedIncrement(RecordingsOpen);
End;

Destructor TPacedRecording.Destroy;
Begin
  InterlockedDecrement(RecordingsOpen);
  Inherited Destroy;
End;

Function TPacedRecording.Read(Var Buffer; Count: LongInt): LongInt;
Var
  Available: Int64;
  ReadyTime, Now: QWord;
Begin
  Available := Max(0, Length(Wave) - WaveHeaderSize - Offset);
  Result := Count;
  If Ending <> enSilence Then
    Result := Min(Available, Count);
  If Result = 0 Then
    Exit;
  FillChar(Buffer, Result, 0);
  If Available > 0 Then
    Move(Wave[WaveHeaderSize + Offset], Buffer, Min(Available, Result));
  Inc(Offset, Result);
  ReadyTime := StartTime + QWord(Offset Div BytesPerMs);
  Now := GetTickCount64;
  If ReadyTime > Now Then
    Sleep(ReadyTime - Now);
End;

Function TPacedRecording.Seek(Const NewOffset: Int64; Origin: TSeekOrigin): Int64;
Begin
  Case Origin Of
    soBeginning: Offset := NewOffset;
    soCurrent: Offset := Offset + NewOffset;
  Else
    Offset := Length(Wave) - WaveHeaderSize + NewOffset;
  End;
  Result := Offset;
End;

Function TRecordingAdapter.Read(Data: Pointer; Count: DWORD; ReadCount: PDWORD): HRESULT; StdCall;
Begin
  If (Ending = enFails) And (Stream.Position >= Length(Wave) - WaveHeaderSize) Then
    Result := STG_E_READFAULT
  Else
    Result := Inherited Read(Data, Count, ReadCount);
End;

Function TRecordingEngine.OpenSound(Out Sound: IStream; Out Reason: String): Boolean;
Begin
  Reason := '';
  Sound := TRecordingAdapter.Create(TPacedRecording.Create, soOwned);
  Result := True;
End;

Procedure TRecorder.Watch(Engine: TSpeechEngine);
Begin
  Engine.OnPartial := @Partial;
  Engine.OnSegmentFinal := @SegmentFinal;
  Engine.OnSessionEnded := @SessionEnded;
  Engine.OnFailure := @Failure;
End;

Procedure TRecorder.Partial(Sender: TObject; Const SpokenText: String);
Begin
  Events := Events + 'partial ' + SpokenText + ';';
End;

Procedure TRecorder.SegmentFinal(Sender: TObject; Const SpokenText: String);
Begin
  Events := Events + 'final ' + SpokenText + ';';
End;

Procedure TRecorder.SessionEnded(Sender: TObject);
Begin
  Events := Events + 'ended;';
End;

Procedure TRecorder.Failure(Sender: TObject; Const Reason: String);
Begin
  Events := Events + 'failed ' + Reason + ';';
End;

Procedure TRecorder.SpeechReady(Sender: TObject; ResultSession: Integer);
Begin
  Events := Events + 'ready;';
End;

Procedure TRecorder.SpeechText(Sender: TObject; ResultSession: Integer; Const ResultText: String);
Begin
  SegmentFinal(Sender, ResultText);
End;

Procedure TRecorder.SpeechEnded(Sender: TObject; ResultSession: Integer);
Begin
  SessionEnded(Sender);
End;

Procedure TRecorder.SpeechFailure(Sender: TObject; ResultSession: Integer; Const ResultText: String);
Begin
  Failure(Sender, ResultText);
End;

Function ReadFixture: Boolean;
Var
  Candidate: String;
  Stream: TFileStream;
Begin
  Result := False;
  For Candidate In [ExpandFileName(FixtureName), ExpandFileName('../' + FixtureName),
    ExpandFileName(ExtractFilePath(ParamStr(0)) + '../../' + FixtureName)] Do
    If FileExists(Candidate) Then
      Begin
        Stream := TFileStream.Create(Candidate, fmOpenRead Or fmShareDenyWrite);
        Try
          SetLength(Wave, Stream.Size);
          Stream.ReadBuffer(Wave[0], Length(Wave));
        Finally
          Stream.Free;
        End;
        Exit(Length(Wave) > WaveHeaderSize);
      End;
End;

Function OptionsFor(Const Language: String): TSpeechEngineOptions;
Begin
  Result := EmptySpeechEngineOptions;
  Result.Language := Language;
End;

{ Fails if this thread has been left with COM started, because it could then not be started in the other way. }
Procedure CheckComStopped(Const Name: String);
Var
  Code: HRESULT;
Begin
  Code := CoInitializeEx(Nil, COINIT_APARTMENTTHREADED);
  Check(Name, Code = S_OK);
  If Code >= 0 Then
    CoUninitialize;
End;

Procedure TestAvailability;
Var
  EngineClass: TSpeechEngineClass;
  Engine: TSpeechEngineWindows;
  Reason, DeviceName: String;
Begin
  EngineClass := FindSpeechEngine(spkWindows, Reason);
  Check('the unit registers the Windows engine', EngineClass = TSpeechEngineWindows);
  Check('it records for itself', TSpeechEngineWindows.CapturesOwnAudio);

  Check('a language that does not exist is refused', Not TSpeechEngineWindows.CheckAvailable(OptionsFor('no-such'), Reason));
  CheckReason('and is named', Reason, ['no speech recogniser']);
  Check('no language is refused', Not TSpeechEngineWindows.CheckAvailable(OptionsFor(''), Reason));
  { Welsh has never had one. }
  Check('a language without a recogniser is refused', Not TSpeechEngineWindows.CheckAvailable(OptionsFor('cy-GB'), Reason));
  WriteLn('     ', Reason);
  Engine := TSpeechEngineWindows.Create(OptionsFor('cy-GB'));
  Try
    Check('and does not load', Not Engine.Load);
    Check('for the same reason', Engine.LastError = Reason);
  Finally
    Engine.Free;
  End;
  CheckComStopped('nothing is left started');

  Check('it can be checked on a thread with a message loop', CoInitializeEx(Nil, COINIT_APARTMENTTHREADED) = S_OK);
  Check('with the same result', Not TSpeechEngineWindows.CheckAvailable(OptionsFor('cy-GB'), Reason) And (Pos('cy-GB', Reason) > 0));
  CoUninitialize;
  For DeviceName In WindowsMicrophones Do
    WriteLn('     microphone: ', DeviceName);
End;

Function PollUntil(Engine: TSpeechEngine; Recorder: TRecorder; Const EventText: String; LimitMs: Integer): Boolean;
Var
  GiveUp: QWord;
Begin
  GiveUp := GetTickCount64 + QWord(LimitMs);
  Repeat
    Engine.Poll;
    Result := Pos(EventText, Recorder.Events) > 0;
    If Not Result Then
      Sleep(5);
  Until Result Or (GetTickCount64 >= GiveUp);
  If Not Result Then
    WriteLn('     waited for "', EventText, '", got ', Recorder.Events);
End;

Procedure TestRecognition;
Const
  PausesMs: Array[0..2] Of Integer = (0, 200, 1500);
Var
  Engine: TRecordingEngine;
  Recorder: TRecorder;
  Heard: String;
  Started: QWord;
  PauseMs: Integer;

  Procedure StartWith(NewEnding: TEnding);
  Begin
    Ending := NewEnding;
    Recorder.Events := '';
    Started := GetTickCount64;
    Engine.Start(SpeechSampleRate);
    WriteLn('     started in ', GetTickCount64 - Started, ' ms');
  End;

  Procedure Keep(TimeMs: Integer);
  Var
    EndTime: QWord;
  Begin
    EndTime := GetTickCount64 + QWord(TimeMs);
    While GetTickCount64 < EndTime Do
      Begin
        Engine.Poll;
        Sleep(5);
      End;
  End;

Begin
  Recorder := TRecorder.Create;
  Engine := TRecordingEngine.Create(OptionsFor(TestLanguage));
  Try
    Recorder.Watch(Engine);
    Started := GetTickCount64;
    Check('the recogniser loads', Engine.Load);
    WriteLn('     loaded in ', GetTickCount64 - Started, ' ms ', Engine.LastError);

    StartWith(enEnds);
    Check('a recording is recognised to its end', PollUntil(Engine, Recorder, 'ended;', WaitLimitMs));
    Heard := Recorder.Events;
    WriteLn('     ', Heard);
    Check('partial text comes before the final', (Pos('partial ', Heard) > 0) And (Pos('partial ', Heard) < Pos('final ', Heard)));
    CheckReason('it hears the expected words', Copy(Heard, Pos('final ', Heard), Length(Heard)), ['window', 'door']);
    Check('the end closes the session and lets go of the input', (Not Engine.SessionActive) And (RecordingsOpen = 0));

    { Stopped while the last word may still be on its way, as a user does. }
    StartWith(enSilence);
    PollUntil(Engine, Recorder, 'partial ', WaitLimitMs);
    While GetTickCount64 < Started + QWord((Length(Wave) - WaveHeaderSize) Div BytesPerMs) Do
      Begin
        Engine.Poll;
        Sleep(5);
      End;
    Started := GetTickCount64;
    Engine.Finish;
    WriteLn('     Finish took ', GetTickCount64 - Started, ' ms');
    Check('stopping ends the session before the dictation gives up', PollUntil(Engine, Recorder, 'ended;', DictationFinalDeadlineMs));
    WriteLn('     ended after ', GetTickCount64 - Started, ' ms: ', Recorder.Events);
    CheckReason('what was said before the stop is kept', Copy(Recorder.Events, Pos('final ', Recorder.Events), MaxInt), ['final ', 'window', 'door']);
    Check('and the input is let go', RecordingsOpen = 0);

    { Stopped in the silence after a sentence, when no more words are on their way. }
    For PauseMs In PausesMs Do
      Begin
        StartWith(enSilence);
        PollUntil(Engine, Recorder, 'final ', WaitLimitMs);
        Keep(PauseMs);
        Started := GetTickCount64;
        Engine.Cancel;
        WriteLn('     Cancel took ', GetTickCount64 - Started, ' ms');
        Check('cancelling ' + IntToStr(PauseMs) + ' ms after a sentence does not wait', GetTickCount64 - Started < 1000);

        StartWith(enSilence);
        PollUntil(Engine, Recorder, 'final ', WaitLimitMs);
        Keep(PauseMs);
        Started := GetTickCount64;
        Engine.Finish;
        WriteLn('     Finish took ', GetTickCount64 - Started, ' ms');
        Check('stopping ' + IntToStr(PauseMs) + ' ms after a sentence ends the session',
          PollUntil(Engine, Recorder, 'ended;', DictationFinalDeadlineMs));
        WriteLn('     ended after ', GetTickCount64 - Started, ' ms');
      End;

    StartWith(enSilence);
    Engine.Finish;
    Check('stopping at once also ends', PollUntil(Engine, Recorder, 'ended;', DictationFinalDeadlineMs));

    StartWith(enSilence);
    PollUntil(Engine, Recorder, 'partial ', WaitLimitMs);
    Started := GetTickCount64;
    Engine.Cancel;
    WriteLn('     Cancel took ', GetTickCount64 - Started, ' ms');
    Heard := Recorder.Events;
    Keep(500);
    Check('cancelling raises nothing more', Recorder.Events = Heard);
    Check('and lets go of the input', RecordingsOpen = 0);

    StartWith(enEnds);
    Check('the next session works', PollUntil(Engine, Recorder, 'ended;', WaitLimitMs));
    Check('and hears only its own words', (Pos('window', LowerCase(Recorder.Events)) > 0) And
      (Pos('ended;', Recorder.Events) = Length(Recorder.Events) - 5));

    StartWith(enFails);
    Check('an input that fails is reported', PollUntil(Engine, Recorder, 'failed ' + DictationMicrophoneMessage, WaitLimitMs));
    Check('and is let go', (Not Engine.SessionActive) And (RecordingsOpen = 0));

    StartWith(enSilence);
  Finally
    Engine.Free;
    Recorder.Free;
  End;
  Check('freeing the engine lets go of an open input', RecordingsOpen = 0);
  CheckComStopped('and stops COM');
End;

Procedure TestUnknownMicrophone;
Var
  Engine: TSpeechEngineWindows;
  Recorder: TRecorder;
  Options: TSpeechEngineOptions;
Begin
  Options := OptionsFor(TestLanguage);
  Options.InputDevice := 'No such microphone';
  Recorder := TRecorder.Create;
  Engine := TSpeechEngineWindows.Create(Options);
  Try
    Recorder.Watch(Engine);
    Engine.Start(SpeechSampleRate);
    CheckReason('an engine that is not loaded cannot start', Recorder.Events, ['not loaded']);
    Recorder.Events := '';
    Check('a missing microphone does not stop the load', Engine.Load);
    Engine.Start(SpeechSampleRate);
    CheckReason('but it stops the session, and is named', Recorder.Events, ['no such microphone', 'was not found', 'settings']);
    Check('no other microphone is used', Not Engine.SessionActive);
  Finally
    Engine.Free;
    Recorder.Free;
  End;
End;

{ The same through the worker thread that the IDE uses. }
Procedure TestSession;
Var
  Speech: TSpeechSession;
  Recorder: TRecorder;

  Function PumpUntil(Const EventText: String): Boolean;
  Var
    GiveUp: QWord;
  Begin
    GiveUp := GetTickCount64 + WaitLimitMs;
    While (Pos(EventText, Recorder.Events) = 0) And (GetTickCount64 < GiveUp) Do
      CheckSynchronize(5);
    Result := Pos(EventText, Recorder.Events) > 0;
    If Not Result Then
      WriteLn('     waited for "', EventText, '", got ', Recorder.Events);
  End;

Begin
  RegisterSpeechEngine(TRecordingEngine);
  Recorder := TRecorder.Create;
  Speech := TSpeechSession.Create;
  Try
    Speech.OnReady := @Recorder.SpeechReady;
    Speech.OnSegmentFinal := @Recorder.SpeechText;
    Speech.OnSessionEnded := @Recorder.SpeechEnded;
    Speech.OnFailure := @Recorder.SpeechFailure;
    Ending := enSilence;
    Speech.Start(1, spkWindows, OptionsFor(TestLanguage));
    Check('the worker recognises', PumpUntil('ready;') And PumpUntil('final '));
    Speech.Stop;
    Check('and stops', PumpUntil('ended;'));
    WriteLn('     ', Recorder.Events);
    Recorder.Events := '';
    Speech.Start(2, spkWindows, OptionsFor('cy-GB'));
    Check('a missing language fails the session', PumpUntil('failed '));
    CheckReason('and says why', Recorder.Events, ['cy-gb', 'no speech recogniser']);
    Speech.Start(3, spkWindows, OptionsFor(TestLanguage));
    Check('a new worker starts', PumpUntil('ready;'));
  Finally
    Speech.Free;
    Recorder.Free;
    RegisterSpeechEngine(TSpeechEngineWindows);
  End;
  Check('closing while listening lets go of the input', RecordingsOpen = 0);
End;

Var
  Reason: String;
Begin
  { As in the IDE, where the LCL does this. }
  SetMultiByteConversionCodePage(CP_UTF8);
  SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  { Windows reads the recording on threads that the run-time library did not make. }
  IsMultiThread := True;
  Failures := 0;
  TestAvailability;
  Check('the speech fixture is there', ReadFixture);
  If Not TSpeechEngineWindows.CheckAvailable(OptionsFor(TestLanguage), Reason) Then
    WriteLn('skip recognition: ', Reason)
  Else If Length(Wave) > WaveHeaderSize Then
    Begin
      TestUnknownMicrophone;
      TestRecognition;
      TestSession;
    End;
  WriteLn(Failures, ' failure(s).');
  If Failures <> 0 Then
    Halt(1);
{$ELSE}
Begin
  WriteLn('skip: the Windows engine is for Windows only.');
{$ENDIF}
End.
