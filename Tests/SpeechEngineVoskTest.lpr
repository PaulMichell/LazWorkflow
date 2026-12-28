Program SpeechEngineVoskTest;

{ Vosk engine checks with a fake library, then with the installed one if there is one. Opens no microphone.
  The first argument or LAZ_TEST_SPEECH_FOLDER names the folder with the library and model. The default is .lazarus/speech in the
  home folder.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Classes, SysUtils, Math, ctypes, SpeechEngine, SpeechLibrary, SpeechEngineVosk, SpeechSession;

Type
  { The real engine on the fake functions below. It claims to record for itself, so that a session opens no microphone. }
  TFakeVosk = Class(TSpeechEngineVosk)
  Protected
    Function BindFunctions(Out Reason: String): Boolean; Override;
  Public
    Class Function CapturesOwnAudio: Boolean; Override;
  End;

  { The real binding code on a chosen library. }
  TFileVosk = Class(TSpeechEngineVosk)
  Protected
    Function FindLibrary: TSpeechLibrary; Override;
  End;

  TRecorder = Class
    Events: String;
    Procedure Watch(Engine: TSpeechEngine);
    Procedure Partial(Sender: TObject; Const SpokenText: String);
    Procedure SegmentFinal(Sender: TObject; Const SpokenText: String);
    Procedure SessionEnded(Sender: TObject);
    Procedure Failure(Sender: TObject; Const Reason: String);
    Procedure SessionReady(Sender: TObject; ResultSession: Integer);
    Procedure SessionFailure(Sender: TObject; ResultSession: Integer; Const Reason: String);
  End;

  { What the fake library does, then what was done to it. }
  TFakeLibrary = Record
    RefuseModel, RefuseRecognizer: Boolean;
    AcceptCode: cint;
    ResultText: String;
    ModelPath: String;
    LogLevel, DataLength: cint;
    SampleRate: Single;
    ModelsMade, ModelsFreed, RecognizersMade, RecognizersFreed: LongInt;
  End;

Const
  WaitLimitMs = 10000;
  FixtureName = 'Tests/Fixtures/Speech/open-the-window.wav';
  FixtureRate = 16000;
  BlockSamples = 1600;
  WaveHeaderSize = 44;

Var
  Failures: Integer;
  Fake: TFakeLibrary;
  { Every fake result is given in this one buffer, so text that was not copied in time shows. }
  Shared: Array[0..255] Of AnsiChar;
  LibraryFiles: TStringArray;
  Scratch: String;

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

Procedure CheckText(Const Name, Actual, Expected: String);
Begin
  Check(Name, Actual = Expected);
  If Actual <> Expected Then
    WriteLn('     got ', Actual);
End;

Procedure CheckReason(Const Name, Reason: String; Const Parts: Array Of String);
Var
  Part: String;
  Complete: Boolean;
Begin
  Complete := Reason <> '';
  For Part In Parts Do
    Complete := Complete And (Pos(Part, Reason) > 0);
  Check(Name, Complete);
  If Not Complete Then
    WriteLn('     got ', Reason);
End;

Procedure FakeSetLogLevel(LogLevel: cint); CDecl;
Begin
  Fake.LogLevel := LogLevel;
End;

Function FakeNewModel(ModelPath: PAnsiChar): Pointer; CDecl;
Begin
  Result := Nil;
  If Fake.RefuseModel Then
    Exit;
  Fake.ModelPath := ModelPath;
  InterlockedIncrement(Fake.ModelsMade);
  Result := @Fake;
End;

Procedure FakeFreeModel(Handle: Pointer); CDecl;
Begin
  InterlockedIncrement(Fake.ModelsFreed);
End;

Function FakeNewRecognizer(Model: Pointer; SampleRate: cfloat): Pointer; CDecl;
Begin
  Result := Nil;
  If Fake.RefuseRecognizer Or (Model <> @Fake) Then
    Exit;
  Fake.SampleRate := SampleRate;
  InterlockedIncrement(Fake.RecognizersMade);
  Result := @Shared;
End;

Procedure FakeFreeRecognizer(Handle: Pointer); CDecl;
Begin
  FillChar(Shared, SizeOf(Shared), 'x');
  InterlockedIncrement(Fake.RecognizersFreed);
End;

Function FakeAcceptWaveform(Recognizer, Data: Pointer; DataLength: cint): cint; CDecl;
Begin
  FillChar(Shared, SizeOf(Shared), 'x');
  Fake.DataLength := DataLength;
  Result := Fake.AcceptCode;
End;

Function GiveText(Const Text: String): PAnsiChar;
Begin
  StrPLCopy(@Shared[0], Text, High(Shared));
  Result := @Shared[0];
End;

Function FakeResult(Recognizer: Pointer): PAnsiChar; CDecl;
Begin
  Result := GiveText(Fake.ResultText);
End;

Function FakeFinalResult(Recognizer: Pointer): PAnsiChar; CDecl;
Begin
  Result := GiveText('{"text" : "the end"}');
End;

Function TFakeVosk.BindFunctions(Out Reason: String): Boolean;
Begin
  Reason := '';
  Functions.SetLogLevel := @FakeSetLogLevel;
  Functions.NewModel := @FakeNewModel;
  Functions.FreeModel := @FakeFreeModel;
  Functions.NewRecognizer := @FakeNewRecognizer;
  Functions.FreeRecognizer := @FakeFreeRecognizer;
  Functions.AcceptWaveform := @FakeAcceptWaveform;
  Functions.GetResult := @FakeResult;
  Functions.GetPartialResult := @FakeResult;
  Functions.GetFinalResult := @FakeFinalResult;
  Result := True;
End;

Class Function TFakeVosk.CapturesOwnAudio: Boolean;
Begin
  Result := True;
End;

Function TFileVosk.FindLibrary: TSpeechLibrary;
Begin
  Result := LoadSpeechLibraryFrom(slkVosk, LibraryFiles);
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

Procedure TRecorder.SessionReady(Sender: TObject; ResultSession: Integer);
Begin
  Events := Events + 'ready ' + IntToStr(ResultSession) + ';';
End;

Procedure TRecorder.SessionFailure(Sender: TObject; ResultSession: Integer; Const Reason: String);
Begin
  Failure(Sender, Reason);
End;

Procedure MakeFile(Const FileName: String);
Var
  FullName: String;
  Stream: TFileStream;
Begin
  FullName := Scratch + SetDirSeparators(FileName);
  ForceDirectories(ExtractFilePath(FullName));
  Stream := TFileStream.Create(FullName, fmCreate);
  Stream.Free;
End;

Procedure MakeModel(Const Folder: String);
Begin
  MakeFile(Folder + '/am/final.mdl');
  MakeFile(Folder + '/conf/mfcc.conf');
  MakeFile(Folder + '/conf/model.conf');
  MakeFile(Folder + '/graph/HCLr.fst');
  MakeFile(Folder + '/graph/Gr.fst');
End;

Procedure RemoveFolder(Const Folder: String);
Var
  Search: TSearchRec;
Begin
  If FindFirst(Folder + AllFilesMask, faAnyFile, Search) = 0 Then
    Try
      Repeat
        If (Search.Name = '.') Or (Search.Name = '..') Then
          Continue;
        If (Search.Attr And faDirectory) <> 0 Then
          RemoveFolder(Folder + Search.Name + PathDelim)
        Else
          DeleteFile(Folder + Search.Name);
      Until FindNext(Search) <> 0;
    Finally
      FindClose(Search);
    End;
  RemoveDir(Folder);
End;

Procedure TestParsing;
Var
  SpokenText: String;
Begin
  Check('a final result', ParseVoskText('{'#10'  "text" : "open the window"'#10'}', 'text', SpokenText) And (SpokenText = 'open the window'));
  Check('a partial result', ParseVoskText('{"partial" : "open the"}', 'partial', SpokenText) And (SpokenText = 'open the'));
  Check('silence', ParseVoskText('{"text" : ""}', 'text', SpokenText) And (SpokenText = ''));
  Check('other fields are ignored', ParseVoskText('{"result" : [{"conf" : 1.0, "word" : "open"}], "text" : "open"}', 'text', SpokenText) And
    (SpokenText = 'open'));
  Check('accented letters', ParseVoskText('{"text" : "caf'#$C3#$A9'"}', 'text', SpokenText) And (SpokenText = 'caf'#$C3#$A9));
  Check('escaped letters', ParseVoskText('{"text" : "caf\u00e9 \"x\""}', 'text', SpokenText) And (SpokenText = 'caf'#$C3#$A9' "x"'));
  Check('a missing field is refused', Not ParseVoskText('{"partial" : "open"}', 'text', SpokenText));
  Check('a field that is not text is refused', Not ParseVoskText('{"text" : 5}', 'text', SpokenText));
  Check('a list is refused', Not ParseVoskText('["text"]', 'text', SpokenText));
  Check('damaged JSON is refused', Not ParseVoskText('{"text" : "op', 'text', SpokenText));
  Check('nothing is refused', (Not ParseVoskText('', 'text', SpokenText)) And (SpokenText = ''));
End;

Procedure TestModelFolder;
Var
  Found, Reason: String;

  Procedure CheckMissing(Const FileName: String);
  Var
    FullName: String;
  Begin
    FullName := Scratch + SetDirSeparators('one/small/' + FileName);
    DeleteFile(FullName);
    Check('without ' + FileName + ' a model is refused', (Not FindVoskModel(Scratch + 'one', '', Found, Reason)) And (Found = ''));
    CheckReason('and the file is named', Reason, [FullName]);
    MakeFile('one/small/' + FileName);
  End;

Begin
  Check('no folder is refused', Not FindVoskModel(' ', '', Found, Reason));
  CheckReason('and says what to do', Reason, ['No speech model is chosen', 'Settings']);
  Check('a missing folder is refused', Not FindVoskModel(Scratch + 'absent', '', Found, Reason));
  CheckReason('and is named', Reason, ['not found', Scratch + 'absent']);
  ForceDirectories(Scratch + 'empty');
  Check('an empty folder is refused', Not FindVoskModel(Scratch + 'empty', '', Found, Reason));
  CheckReason('and a missing file is named', Reason, [Scratch + SetDirSeparators('empty/am/final.mdl')]);

  MakeModel('one/small');
  Check('a model folder', FindVoskModel(Scratch + SetDirSeparators('one/small'), '', Found, Reason) And
    (Found = Scratch + SetDirSeparators('one/small')) And (Reason = ''));
  Check('the only model inside a folder', FindVoskModel(Scratch + 'one', '', Found, Reason) And (Found = Scratch + SetDirSeparators('one/small')));
  Check('the speech folder is the default', FindVoskModel('', Scratch + 'one', Found, Reason) And (Found = Scratch + SetDirSeparators('one/small')));
  Check('a chosen folder is not replaced by the speech folder', Not FindVoskModel(Scratch + 'empty', Scratch + 'one', Found, Reason));
  CheckMissing('am/final.mdl');
  CheckMissing('conf/mfcc.conf');
  CheckMissing('conf/model.conf');
  CheckMissing('graph/HCLr.fst');
  CheckMissing('graph/Gr.fst');

  MakeModel('large');
  DeleteFile(Scratch + SetDirSeparators('large/graph/HCLr.fst'));
  DeleteFile(Scratch + SetDirSeparators('large/graph/Gr.fst'));
  MakeFile('large/graph/HCLG.fst');
  Check('a model with one whole graph', FindVoskModel(Scratch + 'large', '', Found, Reason));

  MakeFile('flat/final.mdl');
  MakeFile('flat/HCLG.fst');
  Check('an older model without its settings is refused', Not FindVoskModel(Scratch + 'flat', '', Found, Reason));
  CheckReason('and the file is named', Reason, [Scratch + SetDirSeparators('flat/mfcc.conf')]);
  MakeFile('flat/mfcc.conf');
  Check('an older model with every file in one folder', FindVoskModel(Scratch + 'flat', '', Found, Reason));

  MakeModel('two/first');
  MakeModel('two/second');
  Check('several models are not chosen between', Not FindVoskModel(Scratch + 'two', '', Found, Reason));
  CheckReason('and the reason says so', Reason, ['several speech models', Scratch + 'two', 'Settings']);
End;

Function FakeOptions: TSpeechEngineOptions;
Begin
  Result := EmptySpeechEngineOptions;
  Result.ModelFolder := Scratch + SetDirSeparators('one/small');
End;

Procedure ResetFake;
Begin
  Fake := Default(TFakeLibrary);
End;

Procedure TestMissingLibrary;
Var
  Engine: TFileVosk;
  Options: TSpeechEngineOptions;
  OldMask: TFPUExceptionMask;
  EngineClass: TSpeechEngineClass;
  Reason: String;
Begin
  EngineClass := FindSpeechEngine(spkVosk, Reason);
  Check('the unit registers the Vosk engine', EngineClass = TSpeechEngineVosk);
  Check('it is sent audio', Not TSpeechEngineVosk.CapturesOwnAudio);

  Engine := TFileVosk.Create(FakeOptions);
  Try
    LibraryFiles := [Scratch + 'absent.so'];
    Check('without the library the engine does not load', Not Engine.Load);
    CheckReason('and says what is missing', Engine.LastError, ['Vosk was not found', Scratch + 'absent.so', 'Settings']);
    {$IFDEF LINUX}
    LibraryFiles := ['libc.so.6'];
    Check('a library without the functions does not load', Not Engine.Load);
    CheckReason('and says which function is missing', Engine.LastError, ['libc.so.6', 'vosk_set_log_level']);
    {$ENDIF}
  Finally
    Engine.Free;
  End;

  If LoadSpeechLibrary(slkVosk, '', '').State <> slsMissing Then
    WriteLn('skip the availability check without Vosk: the system has a Vosk library')
  Else
    Begin
      Options := FakeOptions;
      Options.EngineLibrary := Scratch + 'absent.so';
      OldMask := GetExceptionMask;
      SetExceptionMask([exPrecision, exUnderflow]);
      Check('without the library the engine is not available', Not SpeechEngineAvailable(spkVosk, Options, Reason));
      CheckReason('and the reason names the file', Reason, ['Vosk was not found', Scratch + 'absent.so']);
      Check('the check puts the floating point traps back', GetExceptionMask = [exPrecision, exUnderflow]);
      SetExceptionMask(OldMask);
    End;
End;

Procedure TestLoading;
Var
  Engine: TFakeVosk;
  Options: TSpeechEngineOptions;
Begin
  ResetFake;
  Options := FakeOptions;
  Options.ModelFolder := Scratch + 'empty';
  Engine := TFakeVosk.Create(Options);
  Try
    Check('an incomplete model does not load', Not Engine.Load);
    CheckReason('and the file is named', Engine.LastError, [SetDirSeparators('am/final.mdl')]);
    Check('Vosk was not asked', Fake.ModelsMade = 0);
  Finally
    Engine.Free;
  End;
  Check('and no model was freed', Fake.ModelsFreed = 0);

  Fake.RefuseModel := True;
  Engine := TFakeVosk.Create(FakeOptions);
  Try
    Check('a model that Vosk refuses does not load', Not Engine.Load);
    CheckReason('and is named', Engine.LastError, ['could not load the speech model', FakeOptions.ModelFolder]);
    Fake.RefuseModel := False;
    Check('it can be tried again', Engine.Load And (Engine.LastError = ''));
    Check('the model folder is passed on', Fake.ModelPath = FakeOptions.ModelFolder);
    Check('Vosk is told not to log', Fake.LogLevel = -1);
    Check('a second load keeps the model', Engine.Load And (Fake.ModelsMade = 1));
  Finally
    Engine.Free;
  End;
  Check('freeing the engine frees the model', Fake.ModelsFreed = 1);
End;

Procedure TestRecognition;
Var
  Engine: TFakeVosk;
  Recorder: TRecorder;
  Samples: Array[0..99] Of SmallInt;

  Procedure Send(AcceptCode: cint; Const ResultText: String);
  Begin
    Fake.AcceptCode := AcceptCode;
    Fake.ResultText := ResultText;
    Engine.AcceptAudio(@Samples[0], Length(Samples));
  End;

  { The events since the last call. }
  Function Events: String;
  Begin
    Result := Recorder.Events;
    Recorder.Events := '';
  End;

  Function RecognizersOpen: Integer;
  Begin
    Result := Fake.RecognizersMade - Fake.RecognizersFreed;
  End;

Begin
  ResetFake;
  FillChar(Samples, SizeOf(Samples), 0);
  Recorder := TRecorder.Create;
  Engine := TFakeVosk.Create(FakeOptions);
  Try
    Recorder.Watch(Engine);
    Engine.Load;
    Engine.Start(48000);
    Check('the recogniser is told the rate', Fake.SampleRate = 48000);
    Send(0, '{"partial" : ""}');
    Check('the length is given in bytes', Fake.DataLength = 200);
    CheckText('silence raises nothing', Events, '');
    Send(0, '{"partial" : "open"}');
    Send(0, '{"partial" : "open"}');
    Send(0, '{"partial" : "open the"}');
    CheckText('each new partial is raised once', Events, 'partial open;partial open the;');
    Send(1, '{"text" : "open the window"}');
    CheckText('a finished segment', Events, 'final open the window;');
    Send(0, '{"partial" : "open the"}');
    CheckText('the next segment can start with the same words', Events, 'partial open the;');
    Send(2, '{"text" : ""}');
    CheckText('any positive code ends a segment, and an empty one withdraws the partial', Events, 'final ;');
    Engine.Finish;
    CheckText('finishing gives the final result, then ends', Events, 'final the end;ended;');
    Check('and frees the recogniser', RecognizersOpen = 0);

    Engine.Start(16000);
    Send(0, '{"partial" : "close"}');
    Engine.Cancel;
    CheckText('cancelling raises nothing more', Events, 'partial close;');
    Check('cancelling frees the recogniser', RecognizersOpen = 0);

    Engine.Start(16000);
    Send(-1, '');
    CheckText('a negative code is a failure', Events, 'failed Speech recognition failed. Vosk reported an error.;');
    Check('a failure ends the session and frees the recogniser', (Not Engine.SessionActive) And (RecognizersOpen = 0));

    Engine.Start(16000);
    Send(0, 'private words');
    CheckText('an unreadable result is a failure that does not quote it', Events,
      'failed Speech recognition failed. Vosk gave a result that could not be read.;');
    Check('it also frees the recogniser', RecognizersOpen = 0);

    Fake.RefuseRecognizer := True;
    Engine.Start(16000);
    CheckText('a refused recogniser is a failure', Events, 'failed Speech recognition failed. Vosk could not start at 16000 Hz.;');
    Fake.RefuseRecognizer := False;
    Engine.Start(16000);
    Check('the next session works on the same model', Engine.SessionActive And (Fake.ModelsMade = 1));
  Finally
    Engine.Free;
    Recorder.Free;
  End;
  Check('freeing the engine frees an open recogniser', RecognizersOpen = 0);
End;

Function PumpUntil(Recorder: TRecorder; Const EventText: String): Boolean;
Var
  GiveUp: QWord;
Begin
  GiveUp := GetTickCount64 + WaitLimitMs;
  While (Pos(EventText, Recorder.Events) = 0) And (GetTickCount64 < GiveUp) Do
    CheckSynchronize(5);
  Result := Pos(EventText, Recorder.Events) > 0;
  If Not Result Then
    WriteLn('     got ', Recorder.Events);
End;

Procedure TestSession;
Var
  Speech: TSpeechSession;
  Recorder: TRecorder;
  Options: TSpeechEngineOptions;
Begin
  ResetFake;
  RegisterSpeechEngine(TFakeVosk);
  Recorder := TRecorder.Create;
  Speech := TSpeechSession.Create;
  Try
    Speech.OnReady := @Recorder.SessionReady;
    Speech.OnFailure := @Recorder.SessionFailure;
    Speech.Start(1, spkVosk, FakeOptions);
    PumpUntil(Recorder, 'ready 1;');
    Speech.Start(2, spkVosk, FakeOptions);
    Check('the next session keeps the model', PumpUntil(Recorder, 'ready 2;') And (Fake.ModelsMade = 1) And (Fake.ModelsFreed = 0));
    Options := FakeOptions;
    Options.ModelFolder := Scratch + 'large';
    Speech.Start(3, spkVosk, Options);
    Check('another model folder loads another model', PumpUntil(Recorder, 'ready 3;') And (Fake.ModelsMade = 2));
    Options.ModelFolder := Scratch + 'absent';
    Speech.Start(4, spkVosk, Options);
    Check('a missing folder fails the session', PumpUntil(Recorder, 'model folder was not found'));
  Finally
    Speech.Free;
    Recorder.Free;
    RegisterSpeechEngine(TSpeechEngineVosk);
  End;
  Check('no model or recogniser is left', (Fake.ModelsFreed = Fake.ModelsMade) And (Fake.RecognizersFreed = Fake.RecognizersMade));
End;

Function ReadFixture(Out Wave: TBytes): Boolean;
Var
  Candidates: Array[0..2] Of String;
  Candidate: String;
  Stream: TFileStream;
Begin
  Result := False;
  Wave := Nil;
  Candidates[0] := ExpandFileName(FixtureName);
  Candidates[1] := ExpandFileName('../' + FixtureName);
  Candidates[2] := ExpandFileName(ExtractFilePath(ParamStr(0)) + '../../' + FixtureName);
  For Candidate In Candidates Do
    If FileExists(Candidate) Then
      Begin
        Stream := TFileStream.Create(Candidate, fmOpenRead Or fmShareDenyWrite);
        Try
          SetLength(Wave, Stream.Size);
          Stream.ReadBuffer(Wave[0], Length(Wave));
        Finally
          Stream.Free;
        End;
        Exit(True);
      End;
End;

Procedure CopyFolder(Const Source, Target: String);
Var
  Search: TSearchRec;
  Input, Output: TFileStream;
Begin
  ForceDirectories(Target);
  If FindFirst(Source + PathDelim + AllFilesMask, faAnyFile, Search) <> 0 Then
    Exit;
  Repeat
    If (Search.Name = '.') Or (Search.Name = '..') Then
      Continue;
    If (Search.Attr And faDirectory) <> 0 Then
      CopyFolder(Source + PathDelim + Search.Name, Target + PathDelim + Search.Name)
    Else
      Begin
        Input := TFileStream.Create(Source + PathDelim + Search.Name, fmOpenRead Or fmShareDenyWrite);
        Output := TFileStream.Create(Target + PathDelim + Search.Name, fmCreate);
        Try
          Output.CopyFrom(Input, 0);
        Finally
          Output.Free;
          Input.Free;
        End;
      End;
  Until FindNext(Search) <> 0;
  FindClose(Search);
End;

{ Vosk takes a path as bytes, and on Windows not every letter has one. }
Procedure TestModelPaths(Options: TSpeechEngineOptions; Const RealModel: String);
Const
  AccentedName = 'my mod'#$C3#$A8'le';
  ForeignName = #$D0#$BC#$D0#$BE#$D0#$B4#$D0#$B5#$D0#$BB#$D1#$8C' '#$E6#$A8#$A1; { Russian and Chinese }

  Function LoadsFrom(Const FolderName: String; Out Reason: String): Boolean;
  Var
    Engine: TSpeechEngineVosk;
  Begin
    Options.ModelFolder := Scratch + FolderName;
    CopyFolder(RealModel, Options.ModelFolder);
    Engine := TSpeechEngineVosk.Create(Options);
    Try
      Result := Engine.Load;
      Reason := Engine.LastError;
    Finally
      Engine.Free;
    End;
    RemoveFolder(Options.ModelFolder + PathDelim);
  End;

Var
  Reason: String;
Begin
  Check('a model loads from a path with a space and an accent', LoadsFrom(AccentedName, Reason));
  If Reason <> '' Then
    WriteLn('     got ', Reason);
  Check('one with foreign letters loads, or the reason says why', LoadsFrom(ForeignName, Reason) Or
    (Pos('because of the letters in that path', Reason) > 0));
  WriteLn('     foreign letters: ', BoolToStr(Reason = '', 'loaded', Reason));
End;

Procedure TestInstalledVosk;
Var
  Wave: TBytes;
  Options: TSpeechEngineOptions;
  Loaded: TSpeechLibrary;
  Engine: TSpeechEngineVosk;
  Recorder: TRecorder;
  Found, Reason, Heard: String;
  Offset, SampleCount: Integer;
Begin
  Check('the speech fixture is there', ReadFixture(Wave));
  If Length(Wave) <= WaveHeaderSize Then
    Exit;
  Check('it is 16-bit mono at 16 kHz', (Copy(PAnsiChar(@Wave[0]), 1, 4) = 'RIFF') And (PWord(@Wave[22])^ = 1) And
    (PLongWord(@Wave[24])^ = FixtureRate) And (PWord(@Wave[34])^ = 16) And (Copy(PAnsiChar(@Wave[36]), 1, 4) = 'data'));

  Options := EmptySpeechEngineOptions;
  Options.SpeechFolder := ParamStr(1);
  If Options.SpeechFolder = '' Then
    Options.SpeechFolder := GetEnvironmentVariable('LAZ_TEST_SPEECH_FOLDER');
  If Options.SpeechFolder = '' Then
    Options.SpeechFolder := GetUserDir + SetDirSeparators('.lazarus/speech');
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  Loaded := LoadSpeechLibrary(slkVosk, '', Options.SpeechFolder);
  If Loaded.State = slsMissing Then
    Begin
      WriteLn('skip recognising the fixture: ', Loaded.Reason);
      Exit;
    End;
  If Not FindVoskModel('', Options.SpeechFolder, Found, Reason) Then
    Begin
      WriteLn('skip recognising the fixture: ', Reason);
      Exit;
    End;

  WriteLn('     using ', Loaded.FileName, ' and ', Found);
  Check('the installed Vosk is available', TSpeechEngineVosk.CheckAvailable(Options, Reason));
  TestModelPaths(Options, Found);
  Recorder := TRecorder.Create;
  Engine := TSpeechEngineVosk.Create(Options);
  Try
    Recorder.Watch(Engine);
    Check('the installed Vosk loads its model', Engine.Load);
    If Engine.LastError <> '' Then
      WriteLn('     got ', Engine.LastError);
    Engine.Start(FixtureRate);
    Offset := WaveHeaderSize;
    While Offset < Length(Wave) Do
      Begin
        SampleCount := Min(BlockSamples, (Length(Wave) - Offset) Div SizeOf(SmallInt));
        If SampleCount = 0 Then
          Break;
        Engine.AcceptAudio(@Wave[Offset], SampleCount);
        Inc(Offset, SampleCount * SizeOf(SmallInt));
      End;
    Engine.Finish;
    Heard := Recorder.Events;
    Check('partial text comes before the final', (Pos('partial ', Heard) > 0) And (Pos('partial ', Heard) < Pos('final ', Heard)));
    Heard := Copy(Heard, Pos('final ', Heard), Length(Heard));
    CheckReason('the fixture gives the expected words', Heard, ['open the window', 'close the door', 'ended;']);
  Finally
    Engine.Free;
    Recorder.Free;
  End;
End;

Begin
  {$IFDEF WINDOWS}
  { As in the IDE, where the LCL does this. }
  SetMultiByteConversionCodePage(CP_UTF8);
  SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  {$ENDIF}
  Failures := 0;
  Scratch := IncludeTrailingPathDelimiter(GetTempFileName(GetTempDir, 'vosk'));
  ForceDirectories(Scratch);
  Try
    TestParsing;
    TestModelFolder;
    TestMissingLibrary;
    TestLoading;
    TestRecognition;
    TestSession;
    TestInstalledVosk;
  Finally
    RemoveFolder(Scratch);
  End;
  WriteLn(Failures, ' failure(s).');
  If Failures <> 0 Then
    Halt(1);
End.
