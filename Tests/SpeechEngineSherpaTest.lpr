Program SpeechEngineSherpaTest;

{ Speech recognition with sherpa-onnx alone (c) 2026 Michell Computing.

  Uses a fake recogniser, which answers with the length of the sound. It also gives the speech fixture, at the speed of speech, to
  each sherpa-onnx model that is in the speech folder. The first argument or LAZ_TEST_SPEECH_FOLDER names it. The default is .lazarus/speech in
  the home folder. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Classes, SysUtils, Math, SpeechEngine, SpeechLibrary, SpeechCorrection, SpeechCorrectorSherpa, SpeechEngineSherpa;

Const
  FixtureName = 'Tests/Fixtures/Speech/open-the-window.wav';
  WaveHeaderSize = 44;
  TestRate = 16000;
  { As the microphone gives it. }
  BlockLength = 1600;
  WaitLimitMs = 10000;

Type
  TFakeRecogniser = Class(TSpeechCorrector)
  Public
    Class Function Kind: TSpeechCorrectorKind; Override;
    Class Function IsModel(Const ModelPath: String): Boolean; Override;
    Class Function CheckAvailable(Const NewOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
    Function Recognise(Const Samples: TSpeechSamples; SampleRate: Integer; Out SpokenText: String): Boolean; Override;
    Procedure Abort; Override;
    Procedure Resume; Override;
  End;

  TRecorder = Class
    Finals: Array Of String;
    Partials: Integer;
    LastPartial: String;
    Ended: Boolean;
    FailureReason: String;
    Procedure Partial(Sender: TObject; Const SpokenText: String);
    Procedure SegmentFinal(Sender: TObject; Const SpokenText: String);
    Procedure SessionEnded(Sender: TObject);
    Procedure Failure(Sender: TObject; Const Reason: String);
    Procedure Clear;
  End;

Var
  FailureCount: Integer;
  Recorder: TRecorder;
  Engine: TSpeechEngine;
  LoadFails: Boolean;
  { Shared with the recogniser's thread. }
  Held, Aborted, Started, Mode: LongInt; { the mode: 1 hears nothing, 2 fails }

Procedure Check(Const Note: String; Passed: Boolean);
Begin
  If Passed Then
    WriteLn('ok   ', Note)
  Else
    Begin
      WriteLn('FAIL ', Note);
      Inc(FailureCount);
    End;
End;

Class Function TFakeRecogniser.Kind: TSpeechCorrectorKind;
Begin
  Result := scoSherpa;
End;

Class Function TFakeRecogniser.IsModel(Const ModelPath: String): Boolean;
Begin
  Result := ModelPath <> '';
End;

Class Function TFakeRecogniser.CheckAvailable(Const NewOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Begin
  Reason := NewOptions.CorrectorLibrary + '|' + NewOptions.CorrectorModel;
  Result := NewOptions.CorrectorModel = 'model';
End;

Function TFakeRecogniser.Load: Boolean;
Begin
  Result := (Not LoadFails) And (Options.CorrectorModel = 'model');
  If Not Result Then
    SetLastError('load reason');
End;

{ The text is the length in tenths of a second. }
Function TFakeRecogniser.Recognise(Const Samples: TSpeechSamples; SampleRate: Integer; Out SpokenText: String): Boolean;
Begin
  InterlockedIncrement(Started);
  While (InterlockedCompareExchange(Held, 0, 0) <> 0) And (InterlockedCompareExchange(Aborted, 0, 0) = 0) Do
    Sleep(1);
  SpokenText := IntToStr(Round(Length(Samples) * 10 / SampleRate));
  Result := InterlockedCompareExchange(Mode, 0, 0) <> 2;
  If Not Result Then
    SetLastError('it failed')
  Else If InterlockedCompareExchange(Mode, 0, 0) = 1 Then
    SpokenText := '';
End;

Procedure TFakeRecogniser.Abort;
Begin
  InterlockedExchange(Aborted, 1);
End;

Procedure TFakeRecogniser.Resume;
Begin
  InterlockedExchange(Aborted, 0);
End;

Procedure TRecorder.Partial(Sender: TObject; Const SpokenText: String);
Begin
  Inc(Partials);
  LastPartial := SpokenText;
End;

Procedure TRecorder.SegmentFinal(Sender: TObject; Const SpokenText: String);
Begin
  SetLength(Finals, Length(Finals) + 1);
  Finals[High(Finals)] := SpokenText;
  LastPartial := '';
End;

Procedure TRecorder.SessionEnded(Sender: TObject);
Begin
  Ended := True;
End;

Procedure TRecorder.Failure(Sender: TObject; Const Reason: String);
Begin
  FailureReason := Reason;
End;

Procedure TRecorder.Clear;
Begin
  Finals := Nil;
  Partials := 0;
  LastPartial := '';
  Ended := False;
  FailureReason := '';
End;

Function NewEngine(Const LibraryPath, ModelPath: String): TSpeechEngine;
Var
  Options: TSpeechEngineOptions;
  Reason: String;
Begin
  Options := EmptySpeechEngineOptions;
  Options.EngineLibrary := LibraryPath;
  Options.ModelFolder := ModelPath;
  { Not used: this engine has no second pass. }
  Options.Corrector := scoWhisper;
  Result := CreateCorrectedEngine(spkSherpa, Options, Reason);
  Result.OnPartial := @Recorder.Partial;
  Result.OnSegmentFinal := @Recorder.SegmentFinal;
  Result.OnSessionEnded := @Recorder.SessionEnded;
  Result.OnFailure := @Recorder.Failure;
End;

{ A tone of this loudness, or silence. }
Procedure Speak(Seconds: Double; Loudness: Integer; Rate: Integer = TestRate);
Var
  Samples: Array Of SmallInt;
  Index, Position: Integer;
Begin
  Samples := Nil;
  SetLength(Samples, Round(Seconds * Rate));
  For Index := 0 To High(Samples) Do
    Samples[Index] := Round(Loudness * Sqrt(2) * Sin(2 * Pi * 200 * Index / Rate));
  Position := 0;
  While Position < Length(Samples) Do
    Begin
      Engine.AcceptAudio(@Samples[Position], Min(BlockLength, Length(Samples) - Position));
      Engine.Poll;
      Inc(Position, BlockLength);
    End;
End;

Function WaitForFinals(Count: Integer): Boolean;
Var
  GiveUp: QWord;
Begin
  GiveUp := GetTickCount64 + WaitLimitMs;
  While (Length(Recorder.Finals) < Count) And (GetTickCount64 < GiveUp) Do
    Begin
      Engine.Poll;
      Sleep(1);
    End;
  Result := Length(Recorder.Finals) = Count;
End;

Function WaitForEnd: Boolean;
Var
  GiveUp: QWord;
Begin
  GiveUp := GetTickCount64 + WaitLimitMs;
  While Engine.SessionActive And (GetTickCount64 < GiveUp) Do
    Begin
      Engine.Poll;
      Sleep(1);
    End;
  Result := Recorder.Ended;
End;

Procedure WaitForStarted;
Var
  GiveUp: QWord;
Begin
  GiveUp := GetTickCount64 + WaitLimitMs;
  While (InterlockedCompareExchange(Started, 0, 0) = 0) And (GetTickCount64 < GiveUp) Do
    Sleep(1);
End;

Function FinalIsBetween(Index, Low, High: Integer): Boolean;
Begin
  Result := (Index < Length(Recorder.Finals)) And InRange(StrToIntDef(Recorder.Finals[Index], -1), Low, High);
  If Not Result And (Index < Length(Recorder.Finals)) Then
    WriteLn('     got ', Recorder.Finals[Index]);
End;

Procedure Restart(Rate: Integer = TestRate);
Begin
  Engine.Cancel;
  Recorder.Clear;
  Started := 0;
  Engine.Start(Rate);
End;

Procedure TestSegments;
Begin
  Restart;
  Speak(5, 0);
  Speak(2, 12);
  Check('silence is not recognised', InterlockedCompareExchange(Started, 0, 0) = 0);
  Engine.Finish;
  Check('and a session of silence ends at once', Recorder.Ended And (Recorder.Finals = Nil));

  Restart;
  Speak(3, 0);
  Speak(0.02, 5000);
  Speak(1, 0);
  Check('a click is not speech', InterlockedCompareExchange(Started, 0, 0) = 0);
  Speak(2, 3000);
  Speak(1, 0);
  { Half a second before it, and the pause after it. }
  Check('a pause ends the segment', WaitForFinals(1) And FinalIsBetween(0, 30, 34));
  Speak(1, 3000);
  Speak(0.4, 0);
  Speak(1, 3000);
  Speak(1, 0);
  Check('a short gap does not', WaitForFinals(2) And FinalIsBetween(1, 33, 38));

  Restart;
  Speak(1.5, 3000);
  WaitForStarted;
  Sleep(50);
  Engine.Poll;
  Check('live text comes before the pause', (Recorder.Partials > 0) And (Recorder.Finals = Nil));
  Speak(1, 3000);
  Engine.Finish;
  Check('the session stays open for the last words', Engine.SessionActive);
  Check('which come before its end', WaitForEnd And (Length(Recorder.Finals) = 1) And FinalIsBetween(0, 25, 25));

  Restart(48000);
  Speak(1, 0, 48000);
  Speak(2, 3000, 48000);
  Speak(1, 0, 48000);
  Check('another sample rate gives the same segment', WaitForFinals(1) And FinalIsBetween(0, 30, 34));
End;

{ Each word takes 0.6 seconds and ends with a short gap, as in real speech. A tone without gaps would become noise. }
Procedure SpeakWords(Count: Integer);
Var
  Index: Integer;
Begin
  For Index := 1 To Count Do
    Begin
      Speak(0.5, 3000);
      Speak(0.1, 100);
    End;
End;

Procedure TestLongSpeech;
Begin
  Restart;
  SpeakWords(28);
  Speak(0.2, 50);
  SpeakWords(10);
  Check('long speech is divided at its quietest place', WaitForFinals(1) And FinalIsBetween(0, 168, 170));
  Engine.Finish;
  Check('and nothing between the parts is lost', WaitForEnd And (Length(Recorder.Finals) = 2) And
    InRange(StrToIntDef(Recorder.Finals[0], 0) + StrToIntDef(Recorder.Finals[1], 0), 229, 231));

  Restart;
  Speak(10, 300);
  Check('steady noise is tried once', WaitForFinals(1));
  Started := 0;
  Speak(5, 300);
  Check('steady noise is soon not taken for speech', InterlockedCompareExchange(Started, 0, 0) = 0);
  Recorder.Clear;
  Speak(2, 3000);
  Speak(1, 300);
  Check('and speech is heard above it', WaitForFinals(1) And FinalIsBetween(0, 30, 34));
End;

Procedure TestFailures;
Begin
  Restart;
  Mode := 1;
  Speak(1, 3000);
  Speak(1, 0);
  Check('a sound without words gives an empty final', WaitForFinals(1) And (Recorder.Finals[0] = '') And (Recorder.Partials = 0));
  Mode := 2;
  Speak(2, 3000);
  { All of that takes no time here, so live text may not be due yet. This sends what was said in any case. }
  Engine.Finish;
  WaitForEnd;
  Check('a failure gives its reason and ends the session', (Recorder.FailureReason = 'it failed') And Not Engine.SessionActive);
  Mode := 0;

  Restart;
  InterlockedExchange(Held, 1);
  Speak(2, 3000);
  WaitForStarted;
  Speak(1, 0);
  Speak(3, 3000);
  Speak(1, 0);
  Check('a slow recogniser does not hold up the sound', Recorder.Finals = Nil);
  InterlockedExchange(Held, 0);
  Check('and its results come in order', WaitForFinals(2) And FinalIsBetween(0, 27, 28) And FinalIsBetween(1, 38, 42));

  Restart;
  InterlockedExchange(Held, 1);
  Speak(2, 3000);
  WaitForStarted;
  Restart;
  InterlockedExchange(Held, 0);
  Speak(1, 3000);
  Speak(1, 0);
  Check('a cancelled session leaves nothing behind', WaitForFinals(1) And FinalIsBetween(0, 17, 18));

  Restart;
  InterlockedExchange(Held, 1);
  Speak(2, 3000);
  WaitForStarted;
  { Freeing must stop the recogniser, which is still held. }
  FreeAndNil(Engine);
  InterlockedExchange(Held, 0);
End;

Procedure TestLoading;
Var
  Options: TSpeechEngineOptions;
  Reason: String;
Begin
  Check('it feeds on the microphone of the program', Not TSpeechEngineSherpa.CapturesOwnAudio);
  Options := EmptySpeechEngineOptions;
  Options.EngineLibrary := 'library';
  Options.ModelFolder := 'folder';
  Check('the check uses the library and model of the engine', (Not SpeechEngineAvailable(spkSherpa, Options, Reason)) And
    (Reason = 'library|folder'));
  LoadFails := True;
  Engine := NewEngine('', 'model');
  Check('a failed load gives its reason', (Not Engine.Load) And (Engine.LastError = 'load reason'));
  LoadFails := False;
  Check('and can be tried again', Engine.Load And (Engine.LastError = ''));
  Check('it gets no second pass', Engine Is TSpeechEngineSherpa);
End;

Function ReadFixture(Out Samples: TSmallIntArray): Boolean;
Var
  Candidate: String;
  Stream: TFileStream;
Begin
  Result := False;
  Samples := Nil;
  For Candidate In [ExpandFileName(FixtureName), ExpandFileName('../' + FixtureName),
    ExpandFileName(ExtractFilePath(ParamStr(0)) + '../../' + FixtureName)] Do
    If FileExists(Candidate) Then
      Begin
        Stream := TFileStream.Create(Candidate, fmOpenRead Or fmShareDenyWrite);
        Try
          SetLength(Samples, (Stream.Size - WaveHeaderSize) Div SizeOf(SmallInt));
          Stream.Position := WaveHeaderSize;
          Stream.ReadBuffer(Samples[0], Length(Samples) * SizeOf(SmallInt));
        Finally
          Stream.Free;
        End;
        Exit(True);
      End;
End;

Procedure RunInstalled(Const Folder, ModelName: String; Const Samples: TSmallIntArray);
Var
  Heard: String;
  Position, BlockIndex: Integer;
  Silence: TSmallIntArray;
  Ticks: QWord;
Begin
  Recorder.Clear;
  Engine := NewEngine(LoadSpeechLibrary(slkSherpa, '', Folder).FileName, Folder + PathDelim + ModelName);
  Try
    Check(ModelName + ' loads', Engine.Load);
    Engine.Start(TestRate);
    Position := 0;
    While Position < Length(Samples) Do
      Begin
        Engine.AcceptAudio(@Samples[Position], Min(BlockLength, Length(Samples) - Position));
        Inc(Position, BlockLength);
        For BlockIndex := 1 To 5 Do
          Begin
            Engine.Poll;
            Sleep(20);
          End;
      End;
    Silence := Nil;
    SetLength(Silence, TestRate);
    Engine.AcceptAudio(@Silence[0], Length(Silence));
    Ticks := GetTickCount64;
    Engine.Finish;
    Check(ModelName + ' ends the session', WaitForEnd);
    Heard := String.Join(' | ', Recorder.Finals);
    WriteLn('     ', Recorder.Partials, ' live texts, ', GetTickCount64 - Ticks, ' ms after the end: ', Heard);
    Check(ModelName + ' gives live text', Recorder.Partials > 0);
    Check(ModelName + ' gives the expected words', (Pos('open the window', LowerCase(Heard)) > 0) And (Pos('close the door', LowerCase(Heard)) > 0));
  Finally
    FreeAndNil(Engine);
  End;
End;

{ How long the longest segment takes, for the measurements in the plan. }
Procedure TimeLongest(Const Folder, ModelName: String; Const Samples: TSmallIntArray);
Var
  Options: TSpeechEngineOptions;
  Recogniser: TSpeechCorrector;
  Repeated: TSmallIntArray;
  Index: Integer;
  Heard: String;
  Ticks: QWord;
Begin
  Repeated := Nil;
  SetLength(Repeated, 20 * TestRate);
  For Index := 0 To High(Repeated) Do
    Repeated[Index] := Samples[Index Mod Length(Samples)];
  Options := EmptySpeechEngineOptions;
  Options.SpeechFolder := Folder;
  Options.CorrectorModel := Folder + PathDelim + ModelName;
  Recogniser := TSpeechCorrectorSherpa.Create(Options);
  Try
    If Not Recogniser.Load Then
      Exit;
    Ticks := GetTickCount64;
    Check(ModelName + ' recognises the longest segment', Recogniser.Recognise(PrepareSamples(Repeated), TestRate, Heard) And (Heard <> ''));
    WriteLn('     20 seconds took ', GetTickCount64 - Ticks, ' ms');
  Finally
    Recogniser.Free;
  End;
End;

Procedure TestInstalled;
Var
  Folder, ModelName: String;
  Samples: TSmallIntArray;
  Loaded: TSpeechLibrary;
Begin
  Check('the speech fixture is there', ReadFixture(Samples));
  Folder := ParamStr(1);
  If Folder = '' Then
    Folder := GetEnvironmentVariable('LAZ_TEST_SPEECH_FOLDER');
  If Folder = '' Then
    Folder := GetUserDir + SetDirSeparators('.lazarus/speech');
  Folder := ExcludeTrailingPathDelimiter(ExpandFileName(Folder));
  RegisterSpeechCorrector(TSpeechCorrectorSherpa);
  Loaded := LoadSpeechLibrary(slkSherpa, '', Folder);
  If Loaded.State <> slsLoaded Then
    Begin
      WriteLn('skip recognising the fixture: ', Loaded.Reason);
      Exit;
    End;
  For ModelName In ListCorrectorModels(scoSherpa, Folder) Do
    Begin
      RunInstalled(Folder, ModelName, Samples);
      TimeLongest(Folder, ModelName, Samples);
    End;
End;

Begin
  {$IFDEF WINDOWS}
  { As in the IDE, where the LCL does this. }
  SetMultiByteConversionCodePage(CP_UTF8);
  SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  {$ENDIF}
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  RegisterSpeechCorrector(TFakeRecogniser);
  Recorder := TRecorder.Create;
  Try
    TestLoading;
    TestSegments;
    TestLongSpeech;
    TestFailures;
    TestInstalled;
  Finally
    Engine.Free;
    Recorder.Free;
  End;
  If FailureCount > 0 Then
    Begin
      WriteLn(FailureCount, ' failures');
      Halt(1);
    End;
  WriteLn('ok   sherpa-onnx speech engine');
End.
