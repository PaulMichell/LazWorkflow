Program SpeechCorrectionTest;

{ The second pass over dictated speech (c) 2026 Michell Computing.

  Uses a fake live engine and a fake corrector. It also recognises the speech fixture with each model of sherpa-onnx and whisper.cpp
  that is in the speech folder. The first argument or LAZ_TEST_SPEECH_FOLDER names that folder. The default is .lazarus/speech in the
  home folder. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Classes, SysUtils, Math, SpeechEngine, SpeechLibrary, SpeechCorrection, SpeechCorrectorSherpa, SpeechCorrectorWhisper;

Const
  FixtureName = 'Tests/Fixtures/Speech/open-the-window.wav';
  WaveHeaderSize = 44;
  FixtureRate = 16000;
  WaitLimitMs = 10000;

Type
  { Says what the test tells it to. }
  TFakeLive = Class(TSpeechEngine)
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
    Procedure Partial(Const SpokenText: String);
    Procedure Final(Const SpokenText: String);
    Procedure Break(Const Reason: String);
  End;

  TFakeCorrector = Class(TSpeechCorrector)
  Public
    Destructor Destroy; Override;
    Class Function Kind: TSpeechCorrectorKind; Override;
    Class Function IsModel(Const ModelPath: String): Boolean; Override;
    Class Function CheckAvailable(Const NewOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
    Function Recognise(Const Samples: TSpeechSamples; SampleRate: Integer; Out SpokenText: String): Boolean; Override;
    Procedure Abort; Override;
    Procedure Resume; Override;
  End;

  TRecorder = Class
    Events: String;
    Procedure Partial(Sender: TObject; Const SpokenText: String);
    Procedure SegmentFinal(Sender: TObject; Const SpokenText: String);
    Procedure SessionEnded(Sender: TObject);
    Procedure Failure(Sender: TObject; Const Reason: String);
    Procedure Watch(Engine: TSpeechEngine);
  End;

Var
  FailureCount: Integer;
  Live: TFakeLive; { the newest }
  FinishText: String;
  LiveCapturesOwn, LiveLoadFails, CorrectorLoadFails: Boolean;
  { Shared with the corrector's thread. }
  Held: LongInt;
  Aborted: LongInt;
  Started: LongInt;
  Alive: LongInt;
  LastCount, LastRate: Integer;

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

Procedure CheckText(Const Note, Got, Expected: String);
Begin
  Check(Note, Got = Expected);
  If Got <> Expected Then
    WriteLn('     got ', Got);
End;

Procedure TFakeLive.StartSession(SampleRate: Integer);
Begin
  Live := Self;
  LastRate := SampleRate;
End;

{$PUSH}{$HINTS OFF}
Procedure TFakeLive.AcceptSamples(Samples: PSmallInt; SampleCount: Integer);
Begin
End;
{$POP}

Procedure TFakeLive.FinishSession;
Begin
  DoSegmentFinal(FinishText);
  DoSessionEnded;
End;

Procedure TFakeLive.CancelSession;
Begin
End;

Class Function TFakeLive.Kind: TSpeechEngineKind;
Begin
  Result := spkWindows;
End;

Class Function TFakeLive.CapturesOwnAudio: Boolean;
Begin
  Result := LiveCapturesOwn;
End;

Class Function TFakeLive.CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Begin
  Reason := '';
  Result := EngineOptions.EngineLibrary = '';
End;

Function TFakeLive.Load: Boolean;
Begin
  Result := Not LiveLoadFails;
  If Not Result Then
    SetLastError('live reason');
End;

Procedure TFakeLive.Partial(Const SpokenText: String);
Begin
  DoPartial(SpokenText);
End;

Procedure TFakeLive.Final(Const SpokenText: String);
Begin
  DoSegmentFinal(SpokenText);
End;

Procedure TFakeLive.Break(Const Reason: String);
Begin
  DoFailure(Reason);
End;

Destructor TFakeCorrector.Destroy;
Begin
  InterlockedDecrement(Alive);
  Inherited Destroy;
End;

Class Function TFakeCorrector.Kind: TSpeechCorrectorKind;
Begin
  Result := scoSherpa;
End;

Class Function TFakeCorrector.IsModel(Const ModelPath: String): Boolean;
Begin
  Result := ModelPath <> '';
End;

Class Function TFakeCorrector.CheckAvailable(Const NewOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Begin
  Reason := '';
  Result := NewOptions.CorrectorModel <> '';
End;

Function TFakeCorrector.Load: Boolean;
Begin
  InterlockedIncrement(Alive);
  Result := Not CorrectorLoadFails;
  If Not Result Then
    SetLastError('corrector reason');
End;

{ The first sample tells it what to do: 1 finds nothing, 2 fails, 3 raises. Otherwise the text names the number of samples. }
Function TFakeCorrector.Recognise(Const Samples: TSpeechSamples; SampleRate: Integer; Out SpokenText: String): Boolean;
Begin
  LastCount := Length(Samples);
  LastRate := SampleRate;
  InterlockedIncrement(Started);
  While (InterlockedCompareExchange(Held, 0, 0) <> 0) And (InterlockedCompareExchange(Aborted, 0, 0) = 0) Do
    Sleep(1);
  SpokenText := 'better ' + IntToStr(Length(Samples));
  Result := True;
  { Quiet samples are made louder, by the same factor each time. }
  Case Round(Samples[0] * 32768 / 12) Of
    1: SpokenText := '';
    2:
      Begin
        Result := False;
        SetLastError('it failed');
      End;
    3: Raise Exception.Create('it raised');
  Else
    { An ordinary result. }
  End;
End;

Procedure TFakeCorrector.Abort;
Begin
  InterlockedExchange(Aborted, 1);
End;

Procedure TFakeCorrector.Resume;
Begin
  InterlockedExchange(Aborted, 0);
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

Procedure TRecorder.Watch(Engine: TSpeechEngine);
Begin
  Engine.OnPartial := @Partial;
  Engine.OnSegmentFinal := @SegmentFinal;
  Engine.OnSessionEnded := @SessionEnded;
  Engine.OnFailure := @Failure;
End;

Function CorrectedOptions: TSpeechEngineOptions;
Begin
  Result := EmptySpeechEngineOptions;
  Result.Corrector := scoSherpa;
  Result.CorrectorModel := 'fake';
End;

Function NewEngine(Recorder: TRecorder): TSpeechEngine;
Var
  Reason: String;
Begin
  Result := CreateCorrectedEngine(spkWindows, CorrectedOptions, Reason);
  Recorder.Watch(Result);
End;

Procedure Speak(Engine: TSpeechEngine; Count: Integer; FirstSample: SmallInt = 0);
Var
  Samples: Array Of SmallInt;
Begin
  Samples := Nil;
  SetLength(Samples, Count);
  Samples[0] := FirstSample;
  Engine.AcceptAudio(@Samples[0], Count);
End;

{ The recorded events, once they contain Expected or time runs out. }
Function TakeEvents(Engine: TSpeechEngine; Recorder: TRecorder; Const Expected: String): String;
Var
  GiveUp: QWord;
Begin
  GiveUp := GetTickCount64 + WaitLimitMs;
  While (Pos(Expected, Recorder.Events) = 0) And (GetTickCount64 < GiveUp) Do
    Begin
      Engine.Poll;
      Sleep(1);
    End;
  Result := Recorder.Events;
  Recorder.Events := '';
End;

Procedure WaitForStarted(Count: Integer);
Var
  GiveUp: QWord;
Begin
  GiveUp := GetTickCount64 + WaitLimitMs;
  While (InterlockedCompareExchange(Started, 0, 0) < Count) And (GetTickCount64 < GiveUp) Do
    Sleep(1);
End;

Procedure TestSegments;
Var
  Engine: TSpeechEngine;
  Recorder: TRecorder;
Begin
  Recorder := TRecorder.Create;
  Engine := NewEngine(Recorder);
  Try
    Check('both load', Engine.Load);
    Engine.Start(48000);
    Speak(Engine, 100);
    Live.Partial('open');
    Speak(Engine, 50);
    Live.Partial('open a');
    Live.Final('open a');
    CheckText('the corrected text follows the live text', TakeEvents(Engine, Recorder, 'final'),
      'partial open;partial open a;final better 150;');
    Check('the corrector gets the whole segment at its rate', (LastCount = 150) And (LastRate = 48000));

    Held := 1;
    Speak(Engine, 10);
    Live.Final('one');
    Speak(Engine, 20);
    Live.Final('two');
    Speak(Engine, 5);
    Live.Partial('three');
    CheckText('segments that wait are shown together', TakeEvents(Engine, Recorder, 'three'),
      'partial one;partial one two;partial one two three;');
    InterlockedExchange(Held, 0);
    CheckText('and are corrected in order', TakeEvents(Engine, Recorder, 'final better 20;partial three'),
      'final better 10;partial two three;final better 20;partial three;');
    Live.Final('');
    CheckText('an empty final withdraws the live text', TakeEvents(Engine, Recorder, 'final'), 'final ;');
    Speak(Engine, 7);
    Live.Final('four');
    CheckText('sound before an empty final is not kept', TakeEvents(Engine, Recorder, 'final'), 'partial four;final better 7;');

    Speak(Engine, 10, 1);
    Live.Final('heard');
    CheckText('the live text is kept when the corrector hears nothing', TakeEvents(Engine, Recorder, 'final'), 'partial heard;final heard;');

    FinishText := 'the end';
    Speak(Engine, 30);
    Engine.Finish;
    Check('the session stays open for the last correction', Engine.SessionActive);
    CheckText('then it ends', TakeEvents(Engine, Recorder, 'ended'), 'partial the end;final better 30;ended;');
    Check('and is closed', Not Engine.SessionActive);

    FinishText := '';
    Engine.Start(16000);
    Engine.Finish;
    CheckText('nothing said ends at once', TakeEvents(Engine, Recorder, 'ended'), 'ended;');
  Finally
    Engine.Free;
    Recorder.Free;
  End;
End;

Procedure TestFailures;
Var
  Engine: TSpeechEngine;
  Recorder: TRecorder;
Begin
  Recorder := TRecorder.Create;
  Engine := NewEngine(Recorder);
  Try
    Engine.Load;
    Engine.Start(16000);
    Speak(Engine, 10, 2);
    Live.Final('one');
    Speak(Engine, 10);
    Live.Final('two');
    Live.Partial('three');
    CheckText('a failure keeps every word and gives its reason', TakeEvents(Engine, Recorder, 'failed'),
      'partial one;partial one two;partial one two three;final one;final two;partial three;failed it failed;');
    Check('it ends the session', Not Engine.SessionActive);

    Engine.Start(16000);
    Speak(Engine, 10, 3);
    Live.Final('one');
    CheckText('an exception is a failure', TakeEvents(Engine, Recorder, 'failed'), 'partial one;final one;failed it raised;');

    Engine.Start(16000);
    Held := 1;
    Started := 0;
    Speak(Engine, 10);
    Live.Final('one');
    WaitForStarted(1);
    Live.Break('live broke');
    CheckText('a failure of the live engine keeps the words too', TakeEvents(Engine, Recorder, 'failed'),
      'partial one;final one;failed live broke;');

    Engine.Start(16000);
    Started := 0;
    Speak(Engine, 10);
    Live.Final('old');
    WaitForStarted(1);
    Engine.Cancel;
    Recorder.Events := '';
    InterlockedExchange(Held, 0);
    Engine.Start(16000);
    Speak(Engine, 20);
    Live.Final('new');
    CheckText('a cancelled segment does not reach the next session', TakeEvents(Engine, Recorder, 'final'), 'partial new;final better 20;');

    Held := 1;
    Started := 0;
    Speak(Engine, 10);
    Live.Final('one');
    WaitForStarted(1);
  Finally
    { The corrector is still held. Freeing must stop it. }
    Engine.Free;
    Recorder.Free;
    Held := 0;
  End;
  Check('no corrector is left', Alive = 0);
End;

Procedure TestLoading;
Var
  Engine: TSpeechEngine;
  Recorder: TRecorder;
  Options: TSpeechEngineOptions;
  Reason: String;
  Kind: TSpeechCorrectorKind;
Begin
  Recorder := TRecorder.Create;
  Try
    CorrectorLoadFails := True;
    Engine := NewEngine(Recorder);
    Check('a corrector that does not load is not left out', (Not Engine.Load) And (Engine.LastError = 'corrector reason'));
    Engine.Free;
    CorrectorLoadFails := False;
    LiveLoadFails := True;
    Engine := NewEngine(Recorder);
    Check('a live engine that does not load gives its reason', (Not Engine.Load) And (Engine.LastError = 'live reason'));
    Engine.Free;
    LiveLoadFails := False;

    Options := CorrectedOptions;
    Options.Corrector := scoNone;
    Engine := CreateCorrectedEngine(spkWindows, Options, Reason);
    Check('without a corrector the live engine is used as it is', Engine Is TFakeLive);
    Engine.Free;
    LiveCapturesOwn := True;
    Engine := CreateCorrectedEngine(spkWindows, CorrectedOptions, Reason);
    Check('an engine with its own microphone gets no corrector', Engine Is TFakeLive);
    Engine.Free;
    LiveCapturesOwn := False;
  Finally
    Recorder.Free;
  End;
  Check('the kinds are read back', TextToSpeechCorrectorKind('sherpa-onnx', Kind, Reason) And (Kind = scoSherpa) And
    TextToSpeechCorrectorKind(' Whisper.cpp', Kind, Reason) And (Kind = scoWhisper) And TextToSpeechCorrectorKind('', Kind, Reason) And
    (Kind = scoNone));
  Check('an unknown kind is refused', (Not TextToSpeechCorrectorKind('future', Kind, Reason)) And (Kind = scoNone) And
    (Pos('"future"', Reason) > 0));
End;

Function RootMeanSquare(Const Samples: TSpeechSamples): Double;
Var
  Index: Integer;
Begin
  Result := 0;
  { Without the ends, where the filter has no neighbours. }
  For Index := 100 To High(Samples) - 100 Do
    Result := Result + Sqr(Samples[Index]);
  Result := Sqrt(Result / (Length(Samples) - 200));
End;

Procedure TestSamples;
Var
  Quiet: TSmallIntArray;
  Prepared, Tone: TSpeechSamples;

  Procedure MakeTone(Frequency: Double);
  Var
    Index: Integer;
  Begin
    For Index := 0 To High(Tone) Do
      Tone[Index] := Sin(2 * Pi * Frequency * Index / 48000);
  End;

Begin
  Quiet := Nil;
  SetLength(Quiet, 2);
  Quiet[0] := -100;
  Prepared := PrepareSamples(Quiet);
  Check('quiet speech is made louder, but not without limit', SameValue(Prepared[0], -100 * 12 / 32768, 1E-6) And (Prepared[1] = 0));
  Quiet[0] := -32768;
  Check('loud speech is left alone', SameValue(PrepareSamples(Quiet)[0], -1, 1E-6));
  Tone := Nil;
  SetLength(Tone, 48000);
  MakeTone(1000);
  Prepared := ResampleSpeech(Tone, 48000, 16000);
  Check('a tone in the voice range is kept', (Length(Prepared) = 16000) And SameValue(RootMeanSquare(Prepared), Sqrt(0.5), 0.01));
  MakeTone(15000);
  Check('a tone that is too high is removed', RootMeanSquare(ResampleSpeech(Tone, 48000, 16000)) < 0.01);
End;

Procedure TestRecords;
Begin
  { As the C compiler lays them out from the headers of these versions, on 64-bit systems. }
  Check('the sherpa-onnx record', SizeOf(TSherpaRecognizerConfig) = 640);
  Check('its parts', (PtrUInt(@TSherpaRecognizerConfig(Nil^).Model) = 8) And (PtrUInt(@TSherpaModelConfig(Nil^).Tokens) = 96) And
    (PtrUInt(@TSherpaRecognizerConfig(Nil^).DecodingMethod) = 544) And (PtrUInt(@TSherpaRecognizerConfig(Nil^).BlankPenalty) = 592));
  Check('the whisper.cpp records', (SizeOf(TWhisperContextParams) = 48) And (SizeOf(TWhisperFullParams) = 304));
  Check('their parts', (PtrUInt(@TWhisperFullParams(Nil^).AudioContext) = 56) And (PtrUInt(@TWhisperFullParams(Nil^).InitialPrompt) = 72) And
    (PtrUInt(@TWhisperFullParams(Nil^).Language) = 104) And (PtrUInt(@TWhisperFullParams(Nil^).AbortCheck) = 208) And
    (PtrUInt(@TWhisperFullParams(Nil^).VadParams) = 280));
  CheckText('a note of a sound is dropped', StripSoundNotes(' [BLANK_AUDIO] (door closes)'), '');
  CheckText('brackets in speech are kept', StripSoundNotes(' Call Free(Self).'), 'Call Free(Self).');
End;

Procedure TestMissing;
Var
  Options: TSpeechEngineOptions;
  Folder, Reason: String;
Begin
  Folder := GetTempDir + 'laz-speech-absent' + PathDelim;
  Check('a missing sherpa-onnx model is named', (Not CheckSherpaModel(Folder, Reason)) And (Pos(Folder, Reason) > 0));
  Check('no model gives a reason', (Not CheckSherpaModel('', Reason)) And (Pos('No model is chosen', Reason) = 1));
  Options := EmptySpeechEngineOptions;
  Options.SpeechFolder := Folder;
  Check('each library has its own folder', (Pos(Folder + 'sherpa-onnx' + PathDelim, SpeechLibraryCandidates(slkSherpa, '', Folder)[0]) = 1) And
    (Pos(Folder + 'whisper.cpp' + PathDelim, SpeechLibraryCandidates(slkWhisper, '', Folder)[0]) = 1));
  Options.CorrectorLibrary := Folder + 'absent.so';
  Check('a missing library gives a reason', (Not TSpeechCorrectorWhisper.CheckAvailable(Options, Reason)) And (Reason <> ''));
  Check('model names', TSpeechCorrectorWhisper.IsModel('ggml-base.en.bin') And Not TSpeechCorrectorWhisper.IsModel('base.bin') And
    Not TSpeechCorrectorSherpa.IsModel(Folder));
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

Procedure RunInstalled(CorrectorClass: TSpeechCorrectorClass; Const Folder, ModelName: String; Const Samples: TSmallIntArray);
Var
  Options: TSpeechEngineOptions;
  Corrector: TSpeechCorrector;
  Heard: String;
  LoadTicks, Ticks: QWord;
  Repeated: TSpeechSamples;
  Index: Integer;
Begin
  Options := EmptySpeechEngineOptions;
  Options.Language := 'en-GB';
  Options.SpeechFolder := Folder;
  Options.CorrectorModel := Folder + PathDelim + ModelName;
  Options.ExpectedWords := 'Lazarus, Free Pascal';
  Corrector := CorrectorClass.Create(Options);
  Try
    LoadTicks := GetTickCount64;
    Check(ModelName + ' loads', Corrector.Load);
    If Corrector.LastError <> '' Then
      Begin
        WriteLn('     got ', Corrector.LastError);
        Exit;
      End;
    Ticks := GetTickCount64;
    LoadTicks := Ticks - LoadTicks;
    Check(ModelName + ' recognises', Corrector.Recognise(PrepareSamples(Samples), FixtureRate, Heard));
    WriteLn('     load ', LoadTicks, ' ms, recognise ', GetTickCount64 - Ticks, ' ms: ', Heard);
    Check(ModelName + ' gives the expected words', (Pos('open the window', LowerCase(Heard)) > 0) And (Pos('close the door', LowerCase(Heard)) > 0));
    { As if from a 48 kHz microphone. }
    Repeated := Nil;
    SetLength(Repeated, Length(Samples) * 3);
    For Index := 0 To High(Repeated) Do
      Repeated[Index] := Samples[Index Div 3] / 32768;
    Check(ModelName + ' recognises another sample rate', Corrector.Recognise(Repeated, 48000, Heard) And
      (Pos('open the window', LowerCase(Heard)) > 0));
    Check(ModelName + ' accepts a very short sound', Corrector.Recognise(Copy(Repeated, 0, 1600), FixtureRate, Heard));
    If CorrectorClass.Kind = scoWhisper Then
      Begin
        Corrector.Abort;
        Check(ModelName + ' can be stopped', Not Corrector.Recognise(Repeated, 48000, Heard));
        Corrector.Resume;
        Check(ModelName + ' works again after that', Corrector.Recognise(PrepareSamples(Samples), FixtureRate, Heard) And (Heard <> ''));
      End;
  Finally
    Corrector.Free;
  End;
End;

Procedure TestInstalled;
Var
  Folder, ModelName: String;
  Samples: TSmallIntArray;
  CorrectorClass: TSpeechCorrectorClass;
  Loaded: TSpeechLibrary;
Const
  LibraryKinds: Array[scoSherpa..scoWhisper] Of TSpeechLibraryKind = (slkSherpa, slkWhisper);
Begin
  Check('the speech fixture is there', ReadFixture(Samples));
  Folder := ParamStr(1);
  If Folder = '' Then
    Folder := GetEnvironmentVariable('LAZ_TEST_SPEECH_FOLDER');
  If Folder = '' Then
    Folder := GetUserDir + SetDirSeparators('.lazarus/speech');
  Folder := ExcludeTrailingPathDelimiter(ExpandFileName(Folder));
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  RegisterSpeechCorrector(TSpeechCorrectorSherpa);
  For CorrectorClass In [TSpeechCorrectorSherpa, TSpeechCorrectorWhisper] Do
    Begin
      Loaded := LoadSpeechLibrary(LibraryKinds[CorrectorClass.Kind], '', Folder);
      If Loaded.State <> slsLoaded Then
        Begin
          WriteLn('skip recognising the fixture: ', Loaded.Reason);
          Continue;
        End;
      For ModelName In ListCorrectorModels(CorrectorClass.Kind, Folder) Do
        RunInstalled(CorrectorClass, Folder, ModelName, Samples);
    End;
End;

Begin
  {$IFDEF WINDOWS}
  { As in the IDE, where the LCL does this. }
  SetMultiByteConversionCodePage(CP_UTF8);
  SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  {$ENDIF}
  RegisterSpeechEngine(TFakeLive);
  RegisterSpeechCorrector(TFakeCorrector);
  TestRecords;
  TestSamples;
  TestLoading;
  TestSegments;
  TestFailures;
  TestMissing;
  TestInstalled;
  If FailureCount > 0 Then
    Begin
      WriteLn(FailureCount, ' failures');
      Halt(1);
    End;
  WriteLn('ok   speech correction');
End.
