Program SpeechCaptureTest;

{ Library search and microphone capture checks with a fake PortAudio. Opens no microphone and needs no speech library.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Classes, SysUtils, ctypes, SpeechEngine, SpeechLibrary, SpeechPermission, SpeechCapture, SpeechSession;

Type
  { The real capture code on the fake functions below. }
  TFakeCapture = Class(TSpeechCapture)
  Protected
    Function BindFunctions(Out Reason: String): Boolean; Override;
    Function Permission: TMicrophonePermission; Override;
    Function CurrentTime: QWord; Override;
  End;

  { The real search and binding code on chosen files. }
  TFileCapture = Class(TSpeechCapture)
  Protected
    Function FindLibrary: TSpeechLibrary; Override;
  Public
    Function Binds(Out Reason: String): Boolean;
    /// For the real library, once it is bound. Opens no device.
    Function ListsDevices: Boolean;
  End;

  { Reports how much audio it was sent. }
  TListeningEngine = Class(TSpeechEngine)
  Private
    Rate, SamplesHeard: Integer;
  Protected
    Procedure StartSession(SampleRate: Integer); Override;
    Procedure AcceptSamples(Samples: PSmallInt; SampleCount: Integer); Override;
    Procedure FinishSession; Override;
    Procedure CancelSession; Override;
  Public
    Class Function Kind: TSpeechEngineKind; Override;
    Class Function CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
  End;

  TRecorder = Class
    Speech: TSpeechSession;
    Events: String;
    OverflowsAtEnd: Integer;
    Constructor Create;
    Destructor Destroy; Override;
    Procedure Ready(Sender: TObject; ResultSession: Integer);
    Procedure Partial(Sender: TObject; ResultSession: Integer; Const ResultText: String);
    Procedure SegmentFinal(Sender: TObject; ResultSession: Integer; Const ResultText: String);
    Procedure SessionEnded(Sender: TObject; ResultSession: Integer);
    Procedure Failure(Sender: TObject; ResultSession: Integer; Const Reason: String);
  End;

  { What the fake device does, then what was done to it. Set between sessions, while no worker uses it. }
  TFakeDevice = Record
    Permission: TMicrophonePermission;
    InitializeResult, DeviceCount, DefaultDevice, RefusalCode, StartResult: cint;
    RefuseSampleRate, RefuseOwnRate: Boolean;
    FramesLeft, AvailableLimit, AvailableError: clong;
    ReadResult: cint;
    Clock, ClockStep: QWord;
    Initialized, Opened: LongInt;
    OpenedDevice, NextSample, BlockingReads: Integer;
    OpenedLatency: Double;
  End;

Const
  WaitLimitMs = 10000;
  OwnRate = 48000;

Var
  Failures: Integer;
  Fake: TFakeDevice;
  FakeDevices: Array[0..2] Of TPortAudioDeviceInfo;
  HostError: TPortAudioHostError;
  CaptureFiles: TStringArray;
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

Function CountOf(Var Counter: LongInt): LongInt;
Begin
  Result := InterlockedExchangeAdd(Counter, 0);
End;

Function FakeInitialize: cint; CDecl;
Begin
  Result := Fake.InitializeResult;
  If Result = 0 Then
    InterlockedIncrement(Fake.Initialized);
End;

Function FakeTerminate: cint; CDecl;
Begin
  InterlockedDecrement(Fake.Initialized);
  Result := 0;
End;

Function FakeGetErrorText(ErrorCode: cint): PAnsiChar; CDecl;
Begin
  Case ErrorCode Of
    -9997: Result := 'Invalid sample rate';
    -9985: Result := 'Device unavailable';
  Else
    Result := 'Some other error';
  End;
End;

Function FakeGetLastHostErrorInfo: TPortAudioHostErrorPointer; CDecl;
Begin
  Result := @HostError;
End;

Function FakeGetDeviceCount: cint; CDecl;
Begin
  Result := Fake.DeviceCount;
End;

Function FakeGetDefaultInputDevice: cint; CDecl;
Begin
  Result := Fake.DefaultDevice;
End;

Function FakeGetDeviceInfo(Device: cint): TPortAudioDeviceInfoPointer; CDecl;
Begin
  Result := Nil;
  If (Device >= 0) And (Device < Fake.DeviceCount) Then
    Result := @FakeDevices[Device];
End;

Function FakeOpenStream(Var Stream: Pointer; InputParameters, OutputParameters: TPortAudioStreamParametersPointer; SampleRate: cdouble;
  FramesPerBuffer, StreamFlags: culong; Callback, UserData: Pointer): cint; CDecl;
Begin
  If ((SampleRate = SpeechSampleRate) And Fake.RefuseSampleRate) Or ((SampleRate = OwnRate) And Fake.RefuseOwnRate) Then
    Exit(Fake.RefusalCode);
  { Anything but one input of 16-bit mono, read without a callback, is a mistake in the caller. }
  If (InputParameters^.ChannelCount <> 1) Or (InputParameters^.SampleFormat <> 8) Or Assigned(OutputParameters) Or Assigned(Callback) Then
    Exit(-9998);
  Fake.OpenedDevice := InputParameters^.Device;
  Fake.OpenedLatency := InputParameters^.SuggestedLatency;
  Stream := @Fake;
  InterlockedIncrement(Fake.Opened);
  Result := 0;
End;

Function FakeStartStream(Stream: Pointer): cint; CDecl;
Begin
  Result := Fake.StartResult;
End;

Function FakeCloseStream(Stream: Pointer): cint; CDecl;
Begin
  InterlockedDecrement(Fake.Opened);
  Result := 0;
End;

Function FakeReadAvailable(Stream: Pointer): clong; CDecl;
Begin
  Result := Fake.AvailableError;
  If Result <> 0 Then
    Exit;
  Result := Fake.FramesLeft;
  If Result > Fake.AvailableLimit Then
    Result := Fake.AvailableLimit;
End;

Function FakeReadStream(Stream, Buffer: Pointer; Frames: culong): cint; CDecl;
Var
  Index: Integer;
Begin
  { The real function would wait here. }
  If clong(Frames) > FakeReadAvailable(Stream) Then
    Inc(Fake.BlockingReads);
  For Index := 0 To Integer(Frames) - 1 Do
    Begin
      PSmallInt(Buffer)[Index] := Fake.NextSample And $7FFF;
      Inc(Fake.NextSample);
    End;
  Dec(Fake.FramesLeft, clong(Frames));
  Result := Fake.ReadResult;
End;

Function TFakeCapture.BindFunctions(Out Reason: String): Boolean;
Begin
  Reason := '';
  Functions.Initialize := @FakeInitialize;
  Functions.Terminate := @FakeTerminate;
  Functions.GetErrorText := @FakeGetErrorText;
  Functions.GetLastHostErrorInfo := @FakeGetLastHostErrorInfo;
  Functions.GetDeviceCount := @FakeGetDeviceCount;
  Functions.GetDefaultInputDevice := @FakeGetDefaultInputDevice;
  Functions.GetDeviceInfo := @FakeGetDeviceInfo;
  Functions.OpenStream := @FakeOpenStream;
  Functions.StartStream := @FakeStartStream;
  Functions.CloseStream := @FakeCloseStream;
  Functions.GetStreamReadAvailable := @FakeReadAvailable;
  Functions.ReadStream := @FakeReadStream;
  Result := True;
End;

Function TFakeCapture.Permission: TMicrophonePermission;
Begin
  Result := Fake.Permission;
End;

Function TFakeCapture.CurrentTime: QWord;
Begin
  Inc(Fake.Clock, Fake.ClockStep);
  Result := Fake.Clock;
End;

Function TFileCapture.FindLibrary: TSpeechLibrary;
Begin
  Result := LoadSpeechLibraryFrom(slkPortAudio, CaptureFiles);
End;

Function TFileCapture.ListsDevices: Boolean;
Var
  Code: cint;
Begin
  Code := Functions.Initialize();
  Result := Code = 0;
  If Not Result Then
    Exit;
  Result := Functions.GetDeviceCount() >= 0;
  WriteLn('     ', Functions.GetDeviceCount(), ' devices; default input: ', Functions.GetDefaultInputDevice());
  Functions.Terminate();
End;

Function TFileCapture.Binds(Out Reason: String): Boolean;
Begin
  Result := BindFunctions(Reason);
End;

Procedure ResetFake;
Begin
  Fake := Default(TFakeDevice);
  Fake.DeviceCount := 3;
  Fake.DefaultDevice := 1;
  Fake.RefusalCode := -9997;
  Fake.AvailableLimit := 100000;
  FakeDevices[0] := Default(TPortAudioDeviceInfo);
  FakeDevices[0].DeviceName := 'Speakers';
  FakeDevices[0].MaxOutputChannels := 2;
  FakeDevices[1] := Default(TPortAudioDeviceInfo);
  FakeDevices[1].DeviceName := 'Built-in microphone';
  FakeDevices[1].MaxInputChannels := 2;
  FakeDevices[1].DefaultSampleRate := OwnRate;
  FakeDevices[2] := FakeDevices[1];
  FakeDevices[2].DeviceName := 'Headset';
  HostError := Default(TPortAudioHostError);
  HostError.ErrorText := 'ALSA says no';
End;

Function DeviceOptions(Const DeviceName: String): TSpeechEngineOptions;
Begin
  Result := EmptySpeechEngineOptions;
  Result.InputDevice := DeviceName;
End;

{ Opens the fake as it is now set, which must fail, and gives the reason. }
Function OpenFailure(Const Name, DeviceName: String): String;
Var
  Capture: TFakeCapture;
Begin
  Capture := TFakeCapture.Create(DeviceOptions(DeviceName));
  Try
    Check(Name + ': does not open', (Not Capture.Open) And Not Capture.IsOpen);
    Check(Name + ': nothing is left open', (Fake.Opened = 0) And (Fake.Initialized = 0));
    Result := Capture.LastError;
  Finally
    Capture.Free;
  End;
  Check(Name + ': is terminated only once', Fake.Initialized = 0);
End;

Function WriteFile(Const Name: String; Const Contents: TBytes): String;
Var
  Stream: TFileStream;
Begin
  Result := Scratch + Name;
  Stream := TFileStream.Create(Result, fmCreate);
  Try
    Stream.WriteBuffer(Contents[0], Length(Contents));
  Finally
    Stream.Free;
  End;
End;

Function ElfHeader(Processor: Byte): TBytes;
Begin
  Result := Nil;
  SetLength(Result, 64);
  Result[0] := $7F;
  Result[1] := Ord('E');
  Result[2] := Ord('L');
  Result[3] := Ord('F');
  Result[4] := 2;
  Result[5] := 1;
  Result[18] := Processor;
End;

Procedure TestLibrarySearch;
Var
  Names: TStringArray;
  Loaded: TSpeechLibrary;
  OtherFile, DamagedFile, MissingFile: String;
  Contents: TBytes;
  Address: Pointer;
Begin
  Names := SpeechLibraryCandidates(slkVosk, Scratch + 'saved.so', Scratch + 'speech');
  Check('the saved path is tried first', (Length(Names) >= 3) And (Names[0] = Scratch + 'saved.so'));
  Check('then the speech folder', ExtractFilePath(Names[1]) = Scratch + 'speech' + PathDelim);
  Check('then the system', ExtractFilePath(Names[High(Names)]) = '');
  Names := SpeechLibraryCandidates(slkPortAudio, ' ', '');
  Check('without settings only the system is tried', ExtractFilePath(Names[0]) = '');
  {$IFDEF LINUX}
  Check('the Linux PortAudio name', (Length(Names) = 1) And (Names[0] = 'libportaudio.so.2'));
  {$ENDIF}

  MissingFile := Scratch + 'absent.so';
  OtherFile := WriteFile('other.so', ElfHeader(8)); { MIPS }
  Contents := Nil;
  SetLength(Contents, 5);
  DamagedFile := WriteFile('damaged.so', Contents);

  Check('another processor is recognised', Not LibraryFitsProcessor(OtherFile));
  Check('this program fits its own processor', LibraryFitsProcessor(ParamStr(0)));
  Check('an unknown file is left to the loader', LibraryFitsProcessor(DamagedFile));

  Loaded := LoadSpeechLibraryFrom(slkVosk, [MissingFile, 'libnosuchspeechlibrary.so']);
  Check('a missing library is missing', Loaded.State = slsMissing);
  CheckReason('a missing library names every place', Loaded.Reason, ['Vosk was not found', MissingFile, 'libnosuchspeechlibrary.so', 'Settings']);
  Check('nothing is bound from it', (Not BindSpeechFunction(Loaded, 'vosk_model_new', Address)) And Not Assigned(Address));

  Loaded := LoadSpeechLibraryFrom(slkVosk, [MissingFile, OtherFile, DamagedFile]);
  Check('another processor is reported before other faults', (Loaded.State = slsOtherProcessor) And (Loaded.FileName = OtherFile));
  CheckReason('another processor is not called missing', Loaded.Reason, ['another processor', OtherFile]);

  Loaded := LoadSpeechLibraryFrom(slkVosk, [MissingFile, DamagedFile]);
  Check('a damaged library is not missing', Loaded.State = slsUnusable);
  CheckReason('a damaged library is named', Loaded.Reason, ['could not be loaded', DamagedFile]);
End;

Procedure TestCaptureLibrary;
Var
  Capture: TFileCapture;
  Loaded: TSpeechLibrary;
  Reason: String;
Begin
  Capture := TFileCapture.Create(EmptySpeechEngineOptions);
  Try
    CaptureFiles := [Scratch + 'absent.so'];
    Check('capture without PortAudio does not open', Not Capture.Open);
    CheckReason('and says what is missing', Capture.LastError, ['The microphone could not be used.', 'PortAudio was not found', 'absent.so']);
    {$IFDEF LINUX}
    CaptureFiles := ['libc.so.6'];
    Check('a library without the functions does not open', Not Capture.Open);
    CheckReason('and says which function is missing', Capture.LastError, ['libc.so.6', 'Pa_Initialize']);
    {$ENDIF}
  Finally
    Capture.Free;
  End;

  { Loads the real library, but starts nothing in it. }
  Loaded := LoadSpeechLibrary(slkPortAudio, '', ParamStr(1));
  If Loaded.State = slsMissing Then
    WriteLn('skip the installed PortAudio: it is not installed')
  Else
    Begin
      CaptureFiles := [Loaded.FileName];
      Capture := TFileCapture.Create(EmptySpeechEngineOptions);
      Try
        Check('the installed PortAudio has every function', Capture.Binds(Reason));
        If ParamStr(1) <> '' Then
          Check('it starts and lists the sound devices', (Reason = '') And Capture.ListsDevices);
        If Reason <> '' Then
          WriteLn('     got ', Reason);
      Finally
        Capture.Free;
      End;
    End;
End;

Procedure TestOpenFailures;
Var
  Reason: String;
Begin
  ResetFake;
  Fake.InitializeResult := -9999;
  Reason := OpenFailure('audio system', '');
  CheckReason('audio system: gives the system''s own reason', Reason, ['could not be started', 'ALSA says no']);

  ResetFake;
  Fake.Permission := mpDenied;
  { Fails if the audio system is started at all. }
  Fake.InitializeResult := -9999;
  CheckReason('denied: reason', OpenFailure('denied', ''), ['The microphone could not be used.', 'System Settings']);

  ResetFake;
  Fake.DefaultDevice := -1;
  CheckReason('no device: reason', OpenFailure('no device', ''), ['No microphone was found']);

  ResetFake;
  CheckReason('unknown device: reason', OpenFailure('unknown device', 'Desk microphone'), ['"Desk microphone"', 'was not found', 'Settings']);
  CheckReason('an output is not a microphone', OpenFailure('output device', 'Speakers'), ['"Speakers"', 'was not found']);

  ResetFake;
  Fake.RefuseSampleRate := True;
  Fake.RefuseOwnRate := True;
  CheckReason('refused rates: reason', OpenFailure('refused rates', ''),
    ['Built-in microphone', '16000 Hz', '48000 Hz', 'Invalid sample rate']);

  ResetFake;
  Fake.RefuseSampleRate := True;
  Fake.RefusalCode := -9985;
  CheckReason('busy device: reason', OpenFailure('busy device', ''), ['Built-in microphone', 'Device unavailable']);

  ResetFake;
  Fake.StartResult := -9999;
  CheckReason('failed start: reason', OpenFailure('failed start', ''), ['could not start recording', 'ALSA says no']);
End;

Procedure TestReading;
Var
  Capture: TFakeCapture;
  Samples: PSmallInt;
  SampleCount: Integer;
Begin
  ResetFake;
  Capture := TFakeCapture.Create(DeviceOptions('Headset'));
  Try
    Check('a closed microphone gives nothing', Capture.ReadBlock(Samples, SampleCount) = scsWaiting);
    Check('opens the named device at 16 kHz', Capture.Open And (Fake.OpenedDevice = 2) And (Capture.SampleRate = 16000));
    Check('asks for room for late reads', Abs(Fake.OpenedLatency - 0.3) < 0.001);
    Check('waits for sound', Capture.ReadBlock(Samples, SampleCount) = scsWaiting);

    Fake.FramesLeft := 319;
    Check('does not read part of a chunk', (Capture.ReadBlock(Samples, SampleCount) = scsWaiting) And (Fake.NextSample = 0));
    Fake.FramesLeft := 700;
    Check('keeps the start of a block', (Capture.ReadBlock(Samples, SampleCount) = scsWaiting) And (Fake.NextSample = 640));
    Fake.FramesLeft := 2000;
    Check('gives 100 ms', (Capture.ReadBlock(Samples, SampleCount) = scsBlock) And (SampleCount = 1600));
    Check('in order', (Samples[0] = 0) And (Samples[1599] = 1599));
    Check('then waits again', Capture.ReadBlock(Samples, SampleCount) = scsWaiting);
    Check('the rest is available at the end', Capture.TakeRest(Samples, SampleCount) And (SampleCount = 960) And (Samples[0] = 1600));
    Check('once', Not Capture.TakeRest(Samples, SampleCount));

    { A device buffer smaller than a block must still fill one. }
    Fake.AvailableLimit := 400;
    Fake.FramesLeft := 1600;
    Check('a small device buffer fills a block', (Capture.ReadBlock(Samples, SampleCount) = scsBlock) And (SampleCount = 1600));
    Check('no read could wait', Fake.BlockingReads = 0);

    Fake.AvailableLimit := 100000;
    Fake.FramesLeft := 1600;
    Fake.ReadResult := -9981;
    Check('sound survives an overflow', (Capture.ReadBlock(Samples, SampleCount) = scsBlock) And (SampleCount = 1600));
    Check('and the overflow is counted', Capture.OverflowCount = 1);
    Fake.ReadResult := 0;

    Check('opening again starts afresh', Capture.Open And (Capture.OverflowCount = 0) And (Fake.Opened = 1) And (Fake.Initialized = 1));
    Capture.Close;
    Capture.Close;
    Check('closing twice closes once', (Fake.Opened = 0) And (Fake.Initialized = 0));
  Finally
    Capture.Free;
  End;

  ResetFake;
  Fake.RefuseSampleRate := True;
  Capture := TFakeCapture.Create(EmptySpeechEngineOptions);
  Try
    Check('a refused rate falls back to the device''s own', Capture.Open And (Capture.SampleRate = OwnRate));
    Fake.FramesLeft := 4800;
    Check('and still gives 100 ms', (Capture.ReadBlock(Samples, SampleCount) = scsBlock) And (SampleCount = 4800));
    Capture.Close;
    Fake.RefusalCode := -9999;
    Check('also when the system reports it as its own error', Capture.Open And (Capture.SampleRate = OwnRate));
  Finally
    Capture.Free;
  End;
  Check('freeing closes the microphone', (Fake.Opened = 0) And (Fake.Initialized = 0));
End;

Procedure TestReadFailures;
Var
  Capture: TFakeCapture;
  Samples: PSmallInt;
  SampleCount: Integer;
Begin
  ResetFake;
  Capture := TFakeCapture.Create(EmptySpeechEngineOptions);
  Try
    Capture.Open;
    Fake.Clock := CaptureStallMs - 1;
    Check('a short silence is not a stall', Capture.ReadBlock(Samples, SampleCount) = scsWaiting);
    Fake.FramesLeft := 320;
    Capture.ReadBlock(Samples, SampleCount);
    Fake.Clock := CaptureStallMs + 1;
    Check('any sound restarts the wait', Capture.ReadBlock(Samples, SampleCount) = scsWaiting);
    Fake.Clock := 2 * CaptureStallMs;
    Check('a stalled device fails', Capture.ReadBlock(Samples, SampleCount) = scsFailed);
    CheckReason('a stalled device: reason', Capture.LastError, ['Built-in microphone', 'no sound for 3 seconds', 'still connected']);

    Fake.AvailableError := -9981;
    Capture.Open;
    Check('an overflow without sound is not a failure', (Capture.ReadBlock(Samples, SampleCount) = scsWaiting) And (Capture.OverflowCount = 1));
    Fake.Clock := Fake.Clock + CaptureStallMs;
    Check('but it can still stall', Capture.ReadBlock(Samples, SampleCount) = scsFailed);

    Fake.AvailableError := -9985;
    Capture.Open;
    Check('a removed device fails', Capture.ReadBlock(Samples, SampleCount) = scsFailed);
    CheckReason('a removed device: reason', Capture.LastError, ['stopped working', 'Device unavailable']);

    Fake.AvailableError := 0;
    Fake.FramesLeft := 1600;
    Fake.ReadResult := -9999;
    Capture.Open;
    Check('a failed read fails', Capture.ReadBlock(Samples, SampleCount) = scsFailed);
    CheckReason('a failed read: reason', Capture.LastError, ['stopped working', 'ALSA says no']);
  Finally
    Capture.Free;
  End;
End;

Procedure TListeningEngine.StartSession(SampleRate: Integer);
Begin
  Rate := SampleRate;
  SamplesHeard := 0;
End;

Procedure TListeningEngine.AcceptSamples(Samples: PSmallInt; SampleCount: Integer);
Begin
  { The samples count upwards, so a lost or repeated one shows. }
  If Samples[0] <> SamplesHeard And $7FFF Then
    DoFailure('samples out of order')
  Else
    Begin
      Inc(SamplesHeard, SampleCount);
      DoPartial('heard ' + IntToStr(SamplesHeard));
    End;
End;

Procedure TListeningEngine.FinishSession;
Begin
  DoSegmentFinal(IntToStr(SamplesHeard) + ' at ' + IntToStr(Rate));
  DoSessionEnded;
End;

Procedure TListeningEngine.CancelSession;
Begin
End;

Class Function TListeningEngine.Kind: TSpeechEngineKind;
Begin
  Result := spkVosk;
End;

Class Function TListeningEngine.CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Begin
  Reason := '';
  Result := True;
End;

Function TListeningEngine.Load: Boolean;
Begin
  Result := True;
End;

Constructor TRecorder.Create;
Begin
  Inherited Create;
  Speech := TSpeechSession.Create;
  Speech.OnReady := @Ready;
  Speech.OnPartial := @Partial;
  Speech.OnSegmentFinal := @SegmentFinal;
  Speech.OnSessionEnded := @SessionEnded;
  Speech.OnFailure := @Failure;
End;

Destructor TRecorder.Destroy;
Begin
  FreeAndNil(Speech);
  Inherited Destroy;
End;

Procedure TRecorder.Ready(Sender: TObject; ResultSession: Integer);
Begin
  Events := Events + 'ready;';
End;

Procedure TRecorder.Partial(Sender: TObject; ResultSession: Integer; Const ResultText: String);
Begin
  Events := Events + ResultText + ';';
End;

Procedure TRecorder.SegmentFinal(Sender: TObject; ResultSession: Integer; Const ResultText: String);
Begin
  Events := Events + 'final ' + ResultText + ';';
End;

Procedure TRecorder.SessionEnded(Sender: TObject; ResultSession: Integer);
Begin
  Events := Events + 'ended;';
  OverflowsAtEnd := Speech.InputOverflows;
End;

Procedure TRecorder.Failure(Sender: TObject; ResultSession: Integer; Const Reason: String);
Begin
  Events := Events + 'failed ' + Reason + ';';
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

Function MicrophoneCloses: Boolean;
Var
  GiveUp: QWord;
Begin
  GiveUp := GetTickCount64 + WaitLimitMs;
  While (CountOf(Fake.Initialized) <> 0) And (GetTickCount64 < GiveUp) Do
    Sleep(1);
  Result := (CountOf(Fake.Initialized) = 0) And (CountOf(Fake.Opened) = 0);
End;

Procedure TestSession;
Var
  Recorder: TRecorder;
Begin
  RegisterSpeechEngine(TListeningEngine);
  SpeechCaptureClass := TFakeCapture;
  Recorder := TRecorder.Create;
  Try
    ResetFake;
    Fake.FramesLeft := 3600;
    Fake.ReadResult := -9981;
    Recorder.Speech.Start(1, spkVosk, EmptySpeechEngineOptions);
    Check('the engine hears whole blocks', PumpUntil(Recorder, 'heard 3200;'));
    Check('the microphone is on', CountOf(Fake.Opened) = 1);
    Recorder.Speech.Stop;
    Check('stopping sends the last part block', PumpUntil(Recorder, 'final 3520 at 16000;ended;'));
    Check('overflows are reported and do not end the session', Recorder.OverflowsAtEnd > 0);
    Check('the microphone is off after a stop', MicrophoneCloses);

    ResetFake;
    Fake.RefuseSampleRate := True;
    Fake.FramesLeft := 4800;
    Recorder.Events := '';
    Recorder.Speech.Start(2, spkVosk, EmptySpeechEngineOptions);
    PumpUntil(Recorder, 'heard 4800;');
    Recorder.Speech.Stop;
    Check('the engine is told the device''s own rate', PumpUntil(Recorder, 'final 4800 at 48000;ended;'));
    Check('the overflow count starts again', Recorder.OverflowsAtEnd = 0);
    MicrophoneCloses;

    ResetFake;
    Fake.DefaultDevice := -1;
    Recorder.Events := '';
    Recorder.Speech.Start(3, spkVosk, EmptySpeechEngineOptions);
    Check('no microphone is a failure', PumpUntil(Recorder, 'No microphone was found'));
    Check('and the session was never ready', (Pos('ready', Recorder.Events) = 0) And Not Recorder.Speech.Active);
    MicrophoneCloses;

    ResetFake;
    Fake.ClockStep := 500;
    Recorder.Events := '';
    Recorder.Speech.Start(4, spkVosk, EmptySpeechEngineOptions);
    Check('the next start uses the microphone again, and a stall ends it', PumpUntil(Recorder, 'no sound for 3 seconds'));
    Check('it was ready before the stall', Pos('ready;', Recorder.Events) = 1);
    Check('the microphone is off after a failure', MicrophoneCloses);

    ResetFake;
    Recorder.Events := '';
    Recorder.Speech.Start(5, spkVosk, EmptySpeechEngineOptions);
    PumpUntil(Recorder, 'ready;');
    Recorder.Speech.Cancel;
    Check('the microphone is off after a cancel', MicrophoneCloses);

    Recorder.Speech.Start(6, spkVosk, EmptySpeechEngineOptions);
    Recorder.Events := '';
    PumpUntil(Recorder, 'ready;');
  Finally
    Recorder.Free;
  End;
  Check('the microphone is off after the session is freed', (Fake.Opened = 0) And (Fake.Initialized = 0));
End;

Begin
  Failures := 0;
  Scratch := IncludeTrailingPathDelimiter(GetTempFileName(GetTempDir, 'speech'));
  ForceDirectories(Scratch);
  Try
    TestLibrarySearch;
    TestCaptureLibrary;
    TestOpenFailures;
    TestReading;
    TestReadFailures;
    TestSession;
  Finally
    DeleteFile(Scratch + 'other.so');
    DeleteFile(Scratch + 'damaged.so');
    RemoveDir(Scratch);
  End;
  WriteLn(Failures, ' failure(s).');
  If Failures <> 0 Then
    Halt(1);
End.
