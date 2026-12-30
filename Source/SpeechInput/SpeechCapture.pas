Unit SpeechCapture;

{ Reads the microphone through PortAudio (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils, ctypes, SpeechEngine, SpeechLibrary, SpeechPermission;

Type
  { These records match portaudio.h, version 19. }
  {$PUSH}{$PACKRECORDS C}
  TPortAudioDeviceInfo = Record
    StructVersion: cint;
    DeviceName: PAnsiChar;
    HostAPI: cint;
    MaxInputChannels: cint;
    MaxOutputChannels: cint;
    DefaultLowInputLatency: cdouble;
    DefaultLowOutputLatency: cdouble;
    DefaultHighInputLatency: cdouble;
    DefaultHighOutputLatency: cdouble;
    DefaultSampleRate: cdouble;
  End;
  TPortAudioDeviceInfoPointer = ^TPortAudioDeviceInfo;

  TPortAudioStreamParameters = Record
    Device: cint;
    ChannelCount: cint;
    SampleFormat: culong;
    SuggestedLatency: cdouble;
    HostSpecificInfo: Pointer;
  End;
  TPortAudioStreamParametersPointer = ^TPortAudioStreamParameters;

  TPortAudioHostError = Record
    HostAPIType: cint;
    ErrorCode: clong;
    ErrorText: PAnsiChar;
  End;
  TPortAudioHostErrorPointer = ^TPortAudioHostError;
  {$POP}

  TPortAudioSimpleFunction = Function: cint; CDecl;
  TPortAudioStreamFunction = Function(Stream: Pointer): cint; CDecl;

  { The PortAudio functions used here. A test supplies its own. }
  TPortAudioFunctions = Record
    Initialize: TPortAudioSimpleFunction;
    Terminate: TPortAudioSimpleFunction;
    GetErrorText: Function(ErrorCode: cint): PAnsiChar; CDecl;
    GetLastHostErrorInfo: Function: TPortAudioHostErrorPointer; CDecl;
    GetDeviceCount: TPortAudioSimpleFunction;
    GetDefaultInputDevice: TPortAudioSimpleFunction;
    GetDeviceInfo: Function(Device: cint): TPortAudioDeviceInfoPointer; CDecl;
    OpenStream: Function(Var Stream: Pointer; InputParameters, OutputParameters: TPortAudioStreamParametersPointer; SampleRate: cdouble;
      FramesPerBuffer, StreamFlags: culong; Callback, UserData: Pointer): cint; CDecl;
    StartStream: TPortAudioStreamFunction;
    CloseStream: TPortAudioStreamFunction;
    GetStreamReadAvailable: Function(Stream: Pointer): clong; CDecl;
    ReadStream: Function(Stream, Buffer: Pointer; Frames: culong): cint; CDecl;
  End;

  TSpeechCaptureState = (scsWaiting, scsBlock, scsFailed);

  { One microphone, used by one thread. No call waits for sound, so a device that stops answering cannot hold up the thread.
    Nothing is written to disk. }
  TSpeechCapture = Class
  Private
    FOptions: TSpeechEngineOptions;
    FLastError: String;
    FSampleRate: Integer;
    FOverflowCount: Integer;
    DeviceName: String;
    FunctionsBound: Boolean;
    Initialized: Boolean;
    Stream: Pointer;
    ChunkFrames: Integer;
    FilledFrames: Integer;
    Block: Array Of SmallInt;
    LastSoundTime: QWord;
    Function Fail(Const Reason: String): Boolean;
    Function ErrorText(ErrorCode: cint): String;
    Function FindDevice(Out Device: cint; Out DeviceInfo: TPortAudioDeviceInfo): Boolean;
    Function OpenAtRate(Device: cint; Const DeviceInfo: TPortAudioDeviceInfo; Rate: Integer): cint;
    Function OpenDevice: Boolean;
    Function GetIsOpen: Boolean;
  Protected
    Functions: TPortAudioFunctions;
    Function FindLibrary: TSpeechLibrary; Virtual;
    /// Fills in Functions. Called until it succeeds.
    Function BindFunctions(Out Reason: String): Boolean; Virtual;
    Function Permission: TMicrophonePermission; Virtual;
    Function CurrentTime: QWord; Virtual;
  Public
    Constructor Create(Const NewOptions: TSpeechEngineOptions); Virtual;
    Destructor Destroy; Override;
    /// Loads PortAudio if necessary and starts recording. False leaves the reason in LastError and nothing open.
    Function Open: Boolean;
    Procedure Close;
    /// Never waits. For scsBlock, Samples stays valid until the next call. For scsFailed, the reason is in LastError.
    Function ReadBlock(Out Samples: PSmallInt; Out SampleCount: Integer): TSpeechCaptureState;
    /// The start of a block that ReadBlock has not completed. For use when recording stops.
    Function TakeRest(Out Samples: PSmallInt; Out SampleCount: Integer): Boolean;
    Property IsOpen: Boolean Read GetIsOpen;
    /// The rate of the samples: SpeechSampleRate, or the device's own rate if it refused that.
    Property SampleRate: Integer Read FSampleRate;
    /// How many times sound was lost since Open because it was not read soon enough. Recording goes on.
    Property OverflowCount: Integer Read FOverflowCount;
    Property LastError: String Read FLastError;
  End;

  TSpeechCaptureClass = Class Of TSpeechCapture;

Const
  { A block is about 100 ms. PortAudio delivers, and is read in, chunks of a fifth of that. }
  CaptureChunksPerSecond = 50;
  CaptureChunksPerBlock = 5;
  { A working microphone delivers samples even in a silent room. }
  CaptureStallMs = 3000;

Var
  { What SpeechSession creates. A test replaces it, so that no test opens a microphone. }
  SpeechCaptureClass: TSpeechCaptureClass = TSpeechCapture;

Implementation

Uses
  Math, SpeechDictation;

Const
  NoError = 0;
  UnanticipatedHostError = -9999;
  InvalidSampleRate = -9997;
  InputOverflowed = -9981;
  SampleFormatInt16 = 8;
  { Room for sound that arrives while the engine works on a block. }
  MinimumLatencySeconds = 0.3;

Var
  { PortAudio does not lock its own start, stop, open and close. A retired worker can be closing while the next one opens. }
  PortAudioLock: TRTLCriticalSection;

Constructor TSpeechCapture.Create(Const NewOptions: TSpeechEngineOptions);
Begin
  Inherited Create;
  FOptions := NewOptions;
End;

Destructor TSpeechCapture.Destroy;
Begin
  Close;
  Inherited Destroy;
End;

Function TSpeechCapture.GetIsOpen: Boolean;
Begin
  Result := Assigned(Stream);
End;

Function TSpeechCapture.Permission: TMicrophonePermission;
Begin
  Result := MicrophonePermission;
End;

Function TSpeechCapture.CurrentTime: QWord;
Begin
  Result := GetTickCount64;
End;

Function TSpeechCapture.Fail(Const Reason: String): Boolean;
Begin
  FLastError := DictationMicrophoneMessage + ' ' + Reason;
  Result := False;
End;

Function TSpeechCapture.ErrorText(ErrorCode: cint): String;
Var
  HostError: TPortAudioHostErrorPointer;
Begin
  Result := '';
  If ErrorCode = UnanticipatedHostError Then
    Begin
      HostError := Functions.GetLastHostErrorInfo();
      If Assigned(HostError) Then
        Result := Trim(String(HostError^.ErrorText));
    End;
  If Result = '' Then
    Result := Trim(String(Functions.GetErrorText(ErrorCode)));
  Result := Result + ' (PortAudio error ' + IntToStr(ErrorCode) + ')';
End;

Function TSpeechCapture.FindLibrary: TSpeechLibrary;
Begin
  Result := LoadSpeechLibrary(slkPortAudio, FOptions.CaptureLibrary, FOptions.SpeechFolder);
End;

Function TSpeechCapture.BindFunctions(Out Reason: String): Boolean;
Var
  Loaded: TSpeechLibrary;
  Missing: String;

  Function Bind(Const FunctionName: String): Pointer;
  Begin
    If (Not BindSpeechFunction(Loaded, FunctionName, Result)) And (Missing = '') Then
      Missing := FunctionName;
  End;

Begin
  Loaded := FindLibrary;
  Reason := Loaded.Reason;
  Result := Loaded.State = slsLoaded;
  If Not Result Then
    Exit;
  Missing := '';
  Pointer(Functions.Initialize) := Bind('Pa_Initialize');
  Pointer(Functions.Terminate) := Bind('Pa_Terminate');
  Pointer(Functions.GetErrorText) := Bind('Pa_GetErrorText');
  Pointer(Functions.GetLastHostErrorInfo) := Bind('Pa_GetLastHostErrorInfo');
  Pointer(Functions.GetDeviceCount) := Bind('Pa_GetDeviceCount');
  Pointer(Functions.GetDefaultInputDevice) := Bind('Pa_GetDefaultInputDevice');
  Pointer(Functions.GetDeviceInfo) := Bind('Pa_GetDeviceInfo');
  Pointer(Functions.OpenStream) := Bind('Pa_OpenStream');
  Pointer(Functions.StartStream) := Bind('Pa_StartStream');
  Pointer(Functions.CloseStream) := Bind('Pa_CloseStream');
  Pointer(Functions.GetStreamReadAvailable) := Bind('Pa_GetStreamReadAvailable');
  Pointer(Functions.ReadStream) := Bind('Pa_ReadStream');
  Result := Missing = '';
  If Not Result Then
    Reason := 'The file ' + Loaded.FileName + ' is not a usable PortAudio library: it has no function ' + Missing + '.';
End;

Function TSpeechCapture.FindDevice(Out Device: cint; Out DeviceInfo: TPortAudioDeviceInfo): Boolean;
Var
  WantedName: String;
  DeviceCount, Candidate: cint;
  Info: TPortAudioDeviceInfoPointer;
Begin
  Result := False;
  Device := -1;
  DeviceInfo := Default(TPortAudioDeviceInfo);
  DeviceCount := Functions.GetDeviceCount();
  If DeviceCount < 0 Then
    Exit(Fail('The audio devices could not be listed: ' + ErrorText(DeviceCount)));
  WantedName := Trim(FOptions.InputDevice);
  If WantedName = '' Then
    Device := Functions.GetDefaultInputDevice()
  Else
    For Candidate := 0 To DeviceCount - 1 Do
      Begin
        Info := Functions.GetDeviceInfo(Candidate);
        If Assigned(Info) And (Info^.MaxInputChannels > 0) And (Trim(String(Info^.DeviceName)) = WantedName) Then
          Begin
            Device := Candidate;
            Break;
          End;
      End;
  Info := Nil;
  If Device >= 0 Then
    Info := Functions.GetDeviceInfo(Device);
  If Assigned(Info) Then
    Begin
      DeviceInfo := Info^;
      DeviceName := Trim(String(Info^.DeviceName));
      Result := True;
    End
  Else If WantedName = '' Then
    Fail('No microphone was found. Connect one and try again.')
  Else
    Fail('The chosen microphone, "' + WantedName + '", was not found. Connect it, or choose another in Settings.');
End;

Function TSpeechCapture.OpenAtRate(Device: cint; Const DeviceInfo: TPortAudioDeviceInfo; Rate: Integer): cint;
Var
  Parameters: TPortAudioStreamParameters;
  NewStream: Pointer;
Begin
  Parameters := Default(TPortAudioStreamParameters);
  Parameters.Device := Device;
  Parameters.ChannelCount := 1;
  Parameters.SampleFormat := SampleFormatInt16;
  Parameters.SuggestedLatency := Max(DeviceInfo.DefaultHighInputLatency, MinimumLatencySeconds);
  ChunkFrames := Rate Div CaptureChunksPerSecond;
  NewStream := Nil;
  Result := Functions.OpenStream(NewStream, @Parameters, Nil, Rate, ChunkFrames, 0, Nil, Nil);
  If Result <> NoError Then
    Exit;
  Stream := NewStream;
  FSampleRate := Rate;
  SetLength(Block, ChunkFrames * CaptureChunksPerBlock);
End;

Function TSpeechCapture.OpenDevice: Boolean;
Var
  Device, Code: cint;
  DeviceInfo: TPortAudioDeviceInfo;
  DefaultRate: Integer;
  RatesTried: String;
Begin
  Code := Functions.Initialize();
  If Code <> NoError Then
    Exit(Fail('The audio system could not be started: ' + ErrorText(Code)));
  Initialized := True;
  Result := FindDevice(Device, DeviceInfo);
  If Not Result Then
    Exit;
  RatesTried := IntToStr(SpeechSampleRate) + ' Hz';
  Code := OpenAtRate(Device, DeviceInfo, SpeechSampleRate);
  DefaultRate := Round(DeviceInfo.DefaultSampleRate);
  { Some systems report a refused rate only as an error of their own. }
  If ((Code = InvalidSampleRate) Or (Code = UnanticipatedHostError)) And (DefaultRate >= CaptureChunksPerSecond) And
     (DefaultRate <> SpeechSampleRate) Then
    Begin
      RatesTried := RatesTried + ' or at its own rate of ' + IntToStr(DefaultRate) + ' Hz';
      Code := OpenAtRate(Device, DeviceInfo, DefaultRate);
    End;
  If Code <> NoError Then
    Exit(Fail('"' + DeviceName + '" could not be opened at ' + RatesTried + ': ' + ErrorText(Code)));
  Code := Functions.StartStream(Stream);
  If Code <> NoError Then
    Exit(Fail('"' + DeviceName + '" could not start recording: ' + ErrorText(Code)));
End;

Function TSpeechCapture.Open: Boolean;
Var
  Reason: String;
Begin
  Close;
  FLastError := '';
  FOverflowCount := 0;
  FilledFrames := 0;
  EnterCriticalSection(PortAudioLock);
  Try
    If Not FunctionsBound Then
      FunctionsBound := BindFunctions(Reason);
    If FunctionsBound Then
      Reason := MicrophoneRefusal(Permission);
    If FunctionsBound And (Reason = '') Then
      Result := OpenDevice
    Else
      Result := Fail(Reason);
  Finally
    LeaveCriticalSection(PortAudioLock);
  End;
  If Result Then
    LastSoundTime := CurrentTime
  Else
    Close;
End;

Procedure TSpeechCapture.Close;
Begin
  If Not Initialized Then
    Exit;
  EnterCriticalSection(PortAudioLock);
  Try
    { Closing also stops the stream and discards what was not read. Nothing can be done about an error here. }
    If Assigned(Stream) Then
      Functions.CloseStream(Stream);
    Stream := Nil;
    Functions.Terminate();
    Initialized := False;
  Finally
    LeaveCriticalSection(PortAudioLock);
  End;
End;

Function TSpeechCapture.ReadBlock(Out Samples: PSmallInt; Out SampleCount: Integer): TSpeechCaptureState;
Var
  Available: clong;
  Wanted: Integer;
  Code: cint;
Begin
  Samples := Nil;
  SampleCount := 0;
  Result := scsWaiting;
  If Not IsOpen Then
    Exit;
  Result := scsFailed;
  While FilledFrames < Length(Block) Do
    Begin
      Available := Functions.GetStreamReadAvailable(Stream);
      If Available = InputOverflowed Then
        Begin
          Inc(FOverflowCount);
          Available := 0;
        End;
      If Available < 0 Then
        Begin
          Fail('"' + DeviceName + '" stopped working: ' + ErrorText(Available));
          Exit;
        End;
      { Whole chunks only: some systems wait for the rest of a chunk when asked for part of one. }
      Wanted := Min(Length(Block) - FilledFrames, Available - Available Mod ChunkFrames);
      If Wanted = 0 Then
        Begin
          If CurrentTime >= LastSoundTime + CaptureStallMs Then
            Fail('"' + DeviceName + '" has sent no sound for ' + IntToStr(CaptureStallMs Div 1000) + ' seconds. Check that it is still connected.')
          Else
            Result := scsWaiting;
          Exit;
        End;
      Code := Functions.ReadStream(Stream, @Block[FilledFrames], Wanted);
      { The samples are good. Some earlier ones were lost. }
      If Code = InputOverflowed Then
        Inc(FOverflowCount)
      Else If Code <> NoError Then
        Begin
          Fail('"' + DeviceName + '" stopped working: ' + ErrorText(Code));
          Exit;
        End;
      Inc(FilledFrames, Wanted);
      LastSoundTime := CurrentTime;
    End;
  Result := scsBlock;
  TakeRest(Samples, SampleCount);
End;

Function TSpeechCapture.TakeRest(Out Samples: PSmallInt; Out SampleCount: Integer): Boolean;
Begin
  Samples := Nil;
  SampleCount := FilledFrames;
  FilledFrames := 0;
  Result := SampleCount > 0;
  If Result Then
    Samples := @Block[0];
End;

Initialization

InitCriticalSection(PortAudioLock);

Finalization

DoneCriticalSection(PortAudioLock);

End.
