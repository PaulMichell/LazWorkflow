Unit SpeechEngineWindows;

{ Speech recognition on this computer with the recogniser built into Windows (c) 2026 Michell Computing.

  Empty on other platforms, where the engine is then not registered. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

{$IFDEF WINDOWS}

Uses
  SysUtils, ActiveX, SpeechEngine, WindowsSpeechAPI;

Type
  { Passes on another stream until it is told to end. Stopping the recogniser itself can wait for almost a minute if nobody is
    speaking, but it finishes at once when its sound ends. }
  IStoppableStream = Interface(IStream)
    ['{6C0B1C0E-3B0B-4E0C-9D0B-7B4F0E6A5D21}']
    /// Lets through what was said just before, which is still on its way from the device. Then the stream ends.
    Procedure EndSoon;
    /// The next read gives nothing.
    Procedure EndNow;
  End;

  { Windows records the microphone and recognises on threads of its own, and queues what it hears until Poll. The library,
    model and folder options are not used.

    Load, every session and Destroy must be on one thread, because COM is started and stopped for that thread. The thread
    must have masked floating point exceptions, as the session's worker does. }
  TSpeechEngineWindows = Class(TSpeechEngine)
  Private
    ComStarted: Boolean;
    Recognizer: ISpRecognizer; { kept, with its model, until the engine is freed }
    { New for each session, so that a late event of the session before it cannot reach this one. }
    Context: ISpRecoContext;
    Grammar: ISpRecoGrammar;
    Microphone: ISpAudio; { Nil when a test supplies the sound }
    Input: IStoppableStream; { what the recogniser reads }
    StreamStarted: Boolean;
    Finishing: Boolean;
    LastPartial: String;
    Function ChooseProfile: HRESULT;
    Function OpenRecognizer(Out Reason: String): Boolean;
    Function OpenContext(Out Reason: String): Boolean;
    Function StartListening(Out Reason: String): Boolean;
    Procedure CloseContext;
    Procedure ReleaseRecognizer;
    Procedure FailSession(Const Reason: String);
    Procedure HandleRecognition(Const Recognised: IUnknown; IsFinal: Boolean);
    Procedure HandleStreamEnd(Code: HRESULT);
    Procedure HandleEvent(Const Event: TSpeechAPIEvent);
  Protected
    /// Starts the microphone and gives its sound, 16-bit mono at SpeechSampleRate. A test gives a recording instead.
    Function OpenSound(Out Sound: IStream; Out Reason: String): Boolean; Virtual;
    Procedure StartSession(SampleRate: Integer); Override;
    Procedure AcceptSamples(Samples: PSmallInt; SampleCount: Integer); Override;
    Procedure FinishSession; Override;
    Procedure CancelSession; Override;
  Public
    Destructor Destroy; Override;
    Class Function Kind: TSpeechEngineKind; Override;
    Class Function CapturesOwnAudio: Boolean; Override;
    /// Looks for a recogniser of the chosen language. Loads nothing and opens no microphone.
    Class Function CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
    Procedure Poll; Override;
  End;

/// The microphones that the InputDevice option can name.
Function WindowsMicrophones: TStringArray;

{$ENDIF}

Implementation

{$IFDEF WINDOWS}

Uses
  Windows, SpeechDictation;

Type
  { Read on a thread of the recogniser, told to end on the engine's. An exception must not reach that thread, so nothing here
    can raise one. }
  TStoppableStream = Class(TInterfacedObject, IStream, IStoppableStream)
  Private
    Source: IStream;
    Position: Int64;
    IsEnding: Boolean;
    BytesLeft: LongInt; { once IsEnding is set }
  Public
    Constructor Create(Const NewSource: IStream);
    Procedure EndSoon;
    Procedure EndNow;
    Function Read(Data: Pointer; Count: DWORD; ReadCount: PDWORD): HRESULT; StdCall;
    Function Write(Data: Pointer; Count: DWORD; WrittenCount: PDWORD): HRESULT; StdCall;
    Function Seek(Move: LargeInt; Origin: DWORD; Out NewPosition: LargeUInt): HRESULT; StdCall;
    Function SetSize(NewSize: LargeUInt): HRESULT; StdCall;
    Function CopyTo(Target: IStream; Count: LargeUInt; Out ReadCount: LargeUInt; Out WrittenCount: LargeUInt): HRESULT; StdCall;
    Function Commit(Flags: DWORD): HRESULT; StdCall;
    Function Revert: HRESULT; StdCall;
    Function LockRegion(Offset: LargeUInt; Count: LargeUInt; LockType: DWORD): HRESULT; StdCall;
    Function UnlockRegion(Offset: LargeUInt; Count: LargeUInt; LockType: DWORD): HRESULT; StdCall;
    Function Stat(Out Information: TStatStg; Flags: DWORD): HRESULT; StdCall;
    Function Clone(Out Copied: IStream): HRESULT; StdCall;
  End;

Const
  BytesPerSample = SizeOf(SmallInt);
  SoundFormat: TWaveFormat = (FormatTag: 1; Channels: 1; SampleRate: SpeechSampleRate; BytesPerSecond: SpeechSampleRate * BytesPerSample;
    BlockSize: BytesPerSample; BitsPerSample: 8 * BytesPerSample; ExtraSize: 0);
  { A fifth of a second. The device holds back less than that. }
  EndingBytes = SpeechSampleRate * BytesPerSample Div 5;

  { A profile of its own, so that the settings below are not made in the profile that the user's other programs share. }
  ProfileId: UnicodeString = 'HKEY_CURRENT_USER\SOFTWARE\Microsoft\Speech\RecoProfiles\Tokens\MichellComputingSpeechInput';
  ProfileName: UnicodeString = 'SpeechInput dictation';

  ComChangedMode = HRESULT($80010106);
  UnknownLocale = $1000; { a well-formed language name that Windows has no number for }
  MaxLocaleName = 85;
  { The older Windows sound interface cuts a device name here, and the user may have copied either form. }
  ShortDeviceNameLength = 31;
  MicrophoneAdvice = 'Check that it is connected, and that the Windows privacy settings let desktop apps use the microphone.';

  { The recogniser would otherwise learn from what is dictated and keep that in the user's Windows profile. }
  LearningProperties: Array[0..2] Of UnicodeString = ('AdaptationOn', 'PersistedBackgroundAdaptation', 'PersistedLanguageModelAdaptation');

Function LocaleNameToLCID(LocaleName: PWideChar; Flags: LongWord): LongWord; StdCall; External 'kernel32';
Function LCIDToLocaleName(Locale: LongWord; LocaleName: PWideChar; NameSize: LongInt; Flags: LongWord): LongInt; StdCall; External 'kernel32';

Function Succeeded(Code: HRESULT): Boolean;
Begin
  Result := Code >= 0;
End;

Function CodeText(Code: HRESULT): String;
Begin
  Result := '(Windows error ' + IntToHex(LongWord(Code), 8) + ')';
End;

Constructor TStoppableStream.Create(Const NewSource: IStream);
Begin
  Inherited Create;
  Source := NewSource;
End;

Procedure TStoppableStream.EndSoon;
Begin
  If IsEnding Then
    Exit;
  BytesLeft := EndingBytes;
  IsEnding := True;
End;

Procedure TStoppableStream.EndNow;
Begin
  BytesLeft := 0;
  IsEnding := True;
End;

Function TStoppableStream.Read(Data: Pointer; Count: DWORD; ReadCount: PDWORD): HRESULT; StdCall;
Var
  Allowed, Given: DWORD;
Begin
  Result := S_OK;
  Given := 0;
  Allowed := Count;
  If IsEnding And (BytesLeft <= 0) Then
    Allowed := 0
  Else If IsEnding And (DWORD(BytesLeft) < Count) Then
    Allowed := BytesLeft;
  If Allowed > 0 Then
    Result := Source.Read(Data, Allowed, @Given);
  Position := Position + Given;
  If IsEnding Then
    BytesLeft := BytesLeft - LongInt(Given);
  If Assigned(ReadCount) Then
    ReadCount^ := Given;
End;

Function TStoppableStream.Seek(Move: LargeInt; Origin: DWORD; Out NewPosition: LargeUInt): HRESULT; StdCall;
Begin
  { Sound can only go on. A question about the present position is answered. }
  NewPosition := LargeUInt(Position);
  If ((Origin = STREAM_SEEK_CUR) And (Move = 0)) Or ((Origin = STREAM_SEEK_SET) And (Move = Position)) Then
    Result := S_OK
  Else
    Result := E_NOTIMPL;
End;

{$PUSH}{$HINTS OFF}
Function TStoppableStream.Write(Data: Pointer; Count: DWORD; WrittenCount: PDWORD): HRESULT; StdCall;
Begin
  Result := E_NOTIMPL;
End;

Function TStoppableStream.SetSize(NewSize: LargeUInt): HRESULT; StdCall;
Begin
  Result := E_NOTIMPL;
End;

Function TStoppableStream.CopyTo(Target: IStream; Count: LargeUInt; Out ReadCount: LargeUInt; Out WrittenCount: LargeUInt): HRESULT; StdCall;
Begin
  ReadCount := 0;
  WrittenCount := 0;
  Result := E_NOTIMPL;
End;

Function TStoppableStream.Commit(Flags: DWORD): HRESULT; StdCall;
Begin
  Result := S_OK;
End;

Function TStoppableStream.Revert: HRESULT; StdCall;
Begin
  Result := S_OK;
End;

Function TStoppableStream.LockRegion(Offset: LargeUInt; Count: LargeUInt; LockType: DWORD): HRESULT; StdCall;
Begin
  Result := E_NOTIMPL;
End;

Function TStoppableStream.UnlockRegion(Offset: LargeUInt; Count: LargeUInt; LockType: DWORD): HRESULT; StdCall;
Begin
  Result := E_NOTIMPL;
End;

Function TStoppableStream.Stat(Out Information: TStatStg; Flags: DWORD): HRESULT; StdCall;
Begin
  FillChar(Information, SizeOf(Information), 0);
  Information.dwType := STGTY_STREAM;
  Result := S_OK;
End;

Function TStoppableStream.Clone(Out Copied: IStream): HRESULT; StdCall;
Begin
  Copied := Nil;
  Result := E_NOTIMPL;
End;
{$POP}

{ WasStarted tells whether CoUninitialize is owed. A thread that already uses COM in the other way can still be used. }
Function StartCom(Out WasStarted: Boolean): Boolean;
Var
  Code: HRESULT;
Begin
  { Not an apartment, because the worker has no message loop. }
  Code := CoInitializeEx(Nil, COINIT_MULTITHREADED);
  WasStarted := Succeeded(Code);
  Result := WasStarted Or (Code = ComChangedMode);
End;

{ Copies text that a SAPI call has given, and frees it. }
Function TakeText(Var GivenText: PWideChar): String;
Begin
  Result := '';
  If Not Assigned(GivenText) Then
    Exit;
  Result := UTF8Encode(UnicodeString(GivenText));
  CoTaskMemFree(GivenText);
  GivenText := Nil;
End;

Function ListTokens(Const CategoryId, Attributes: UnicodeString; Out Tokens: IEnumSpObjectTokens): HRESULT;
Var
  Category: ISpObjectTokenCategory;
Begin
  Tokens := Nil;
  Result := CoCreateInstance(TokenCategoryClassId, Nil, CLSCTX_INPROC_SERVER, ISpObjectTokenCategory, Category);
  If Succeeded(Result) Then
    Result := Category.SetId(PWideChar(CategoryId), False);
  If Succeeded(Result) And (Attributes = '') Then
    Result := Category.EnumTokens(Nil, Nil, Tokens)
  Else If Succeeded(Result) Then
    Result := Category.EnumTokens(PWideChar(Attributes), Nil, Tokens);
End;

Function NextToken(Const Tokens: IEnumSpObjectTokens; Out Token: ISpObjectToken): Boolean;
Begin
  Token := Nil;
  Result := Assigned(Tokens) And (Tokens.Next(1, Token, Nil) = S_OK) And Assigned(Token);
End;

{ The name of the first language that a recogniser lists, such as en-US. Empty if it cannot be read. }
Function TokenLanguage(Const Token: ISpObjectToken): String;
Var
  Attributes: ISpDataKey;
  GivenText: PWideChar;
  LanguageCodes: String;
  LanguageNumber: LongInt;
  LocaleName: Array[0..MaxLocaleName - 1] Of WideChar;
Begin
  Result := '';
  If Not Succeeded(Token.OpenKey('Attributes', Attributes)) Then
    Exit;
  GivenText := Nil;
  If Not Succeeded(Attributes.GetStringValue('Language', GivenText)) Then
    Exit;
  LanguageCodes := TakeText(GivenText) + ';';
  LanguageNumber := StrToIntDef('$' + Trim(Copy(LanguageCodes, 1, Pos(';', LanguageCodes) - 1)), 0);
  LocaleName[0] := #0;
  If (LanguageNumber > 0) And (LCIDToLocaleName(LanguageNumber, @LocaleName[0], MaxLocaleName, 0) > 0) Then
    Result := UTF8Encode(UnicodeString(PWideChar(@LocaleName[0])));
End;

Function InstalledLanguages: String;
Var
  Tokens: IEnumSpObjectTokens;
  Token: ISpObjectToken;
  LanguageName: String;
Begin
  Result := '';
  ListTokens(RecognizersCategory, 'Dictation', Tokens);
  While NextToken(Tokens, Token) Do
    Begin
      LanguageName := TokenLanguage(Token);
      If LanguageName = '' Then
        Continue;
      If Result <> '' Then
        Result := Result + ', ';
      Result := Result + LanguageName;
    End;
End;

{ No other language is used in place of the chosen one. }
Function FindRecognizer(Const Language: String; Out Token: ISpObjectToken; Out Reason: String): Boolean;
Var
  LanguageName, Installed: String;
  LanguageNumber: LongWord;
  Tokens: IEnumSpObjectTokens;
Begin
  Token := Nil;
  Reason := '';
  LanguageName := StringReplace(Trim(Language), '_', '-', [rfReplaceAll]);
  LanguageNumber := 0;
  If LanguageName <> '' Then
    LanguageNumber := LocaleNameToLCID(PWideChar(UTF8Decode(LanguageName)), 0);
  Result := (LanguageNumber <> 0) And (LanguageNumber <> UnknownLocale);
  If Result Then
    Begin
      ListTokens(RecognizersCategory, UnicodeString('Dictation;Language=' + Format('%x', [LanguageNumber And $FFFF])), Tokens);
      Result := NextToken(Tokens, Token);
    End;
  If Result Then
    Exit;
  Installed := InstalledLanguages;
  If Installed = '' Then
    Reason := 'Windows has no speech recogniser for dictation. Add speech recognition in the Windows language settings, or choose ' +
      'another engine in Settings.'
  Else
    Reason := 'Windows has no speech recogniser for the language "' + LanguageName + '". It has: ' + Installed + '. Choose one of these ' +
      'languages in Settings, or add speech recognition for yours in the Windows language settings.';
End;

Function TokenDescription(Const Token: ISpObjectToken): String;
Var
  GivenText: PWideChar;
Begin
  Result := '';
  GivenText := Nil;
  If Succeeded(Token.GetStringValue(Nil, GivenText)) Then
    Result := Trim(TakeText(GivenText));
End;

Function IsShortFormOf(Const ShortName, FullName: String): Boolean;
Var
  WideShort: UnicodeString;
Begin
  WideShort := UTF8Decode(ShortName);
  Result := (Length(WideShort) >= ShortDeviceNameLength) And (Pos(WideShort, UTF8Decode(FullName)) = 1);
End;

{ A name that is the same comes before one that was only cut short. }
Function FindMicrophone(Const DeviceName: String; Out Token: ISpObjectToken): Boolean;
Var
  Tokens: IEnumSpObjectTokens;
  Candidate, ShortMatch: ISpObjectToken;
  CandidateName: String;
Begin
  Token := Nil;
  ShortMatch := Nil;
  ListTokens(AudioInputCategory, '', Tokens);
  While Not Assigned(Token) And NextToken(Tokens, Candidate) Do
    Begin
      CandidateName := TokenDescription(Candidate);
      If CandidateName = DeviceName Then
        Token := Candidate
      Else If Not Assigned(ShortMatch) And (IsShortFormOf(DeviceName, CandidateName) Or IsShortFormOf(CandidateName, DeviceName)) Then
        ShortMatch := Candidate;
    End;
  If Not Assigned(Token) Then
    Token := ShortMatch;
  Result := Assigned(Token);
End;

Function ListMicrophones: TStringArray;
Var
  Tokens: IEnumSpObjectTokens;
  Token: ISpObjectToken;
Begin
  Result := Nil;
  ListTokens(AudioInputCategory, '', Tokens);
  While NextToken(Tokens, Token) Do
    Begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := TokenDescription(Token);
    End;
End;

{ Here and in CheckAvailable, the work is in a routine of its own, so that every interface is released before COM stops. }
Function WindowsMicrophones: TStringArray;
Var
  WasStarted: Boolean;
Begin
  Result := Nil;
  If Not StartCom(WasStarted) Then
    Exit;
  Try
    Result := ListMicrophones;
  Finally
    If WasStarted Then
      CoUninitialize;
  End;
End;

Function HasRecognizer(Const Language: String; Out Reason: String): Boolean;
Var
  Token: ISpObjectToken;
Begin
  Result := FindRecognizer(Language, Token, Reason);
End;

Class Function TSpeechEngineWindows.CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Var
  WasStarted: Boolean;
Begin
  Result := StartCom(WasStarted);
  Reason := 'Windows speech recognition could not be started.';
  If Not Result Then
    Exit;
  Try
    Result := HasRecognizer(EngineOptions.Language, Reason);
  Finally
    If WasStarted Then
      CoUninitialize;
  End;
End;

Class Function TSpeechEngineWindows.Kind: TSpeechEngineKind;
Begin
  Result := spkWindows;
End;

Class Function TSpeechEngineWindows.CapturesOwnAudio: Boolean;
Begin
  Result := True;
End;

Destructor TSpeechEngineWindows.Destroy;
Begin
  ReleaseRecognizer;
  If ComStarted Then
    CoUninitialize;
  ComStarted := False;
  Inherited Destroy;
End;

Procedure TSpeechEngineWindows.ReleaseRecognizer;
Begin
  CloseContext;
  Recognizer := Nil;
End;

{ Windows keeps some settings in the profile that is in use, so they are made after the profile is chosen. }
Function TSpeechEngineWindows.ChooseProfile: HRESULT;
Var
  Profile: ISpObjectToken;
  PropertyName: UnicodeString;
Begin
  Result := CoCreateInstance(ObjectTokenClassId, Nil, CLSCTX_INPROC_SERVER, ISpObjectToken, Profile);
  If Succeeded(Result) Then
    Result := Profile.SetId(Nil, PWideChar(ProfileId), True);
  If Succeeded(Result) Then
    Result := Profile.SetStringValue(Nil, PWideChar(ProfileName));
  If Succeeded(Result) Then
    Result := Recognizer.SetRecoProfile(Profile);
  For PropertyName In LearningProperties Do
    If Succeeded(Result) Then
      Result := Recognizer.SetPropertyNum(PWideChar(PropertyName), 0);
End;

Function TSpeechEngineWindows.OpenRecognizer(Out Reason: String): Boolean;
Var
  Token: ISpObjectToken;
  Code: HRESULT;
Begin
  Result := FindRecognizer(Options.Language, Token, Reason);
  If Not Result Then
    Exit;
  Code := CoCreateInstance(InprocRecognizerClassId, Nil, CLSCTX_INPROC_SERVER, ISpRecognizer, Recognizer);
  If Succeeded(Code) Then
    Code := Recognizer.SetRecognizer(Token);
  { It would otherwise start as soon as it has an input. }
  If Succeeded(Code) Then
    Code := Recognizer.SetRecoState(RecognizerInactive);
  { Without these settings it would not be private, so it is then not used at all. }
  If Succeeded(Code) Then
    Code := ChooseProfile;
  Result := Succeeded(Code);
  If Not Result Then
    Reason := 'The Windows speech recogniser could not be loaded. ' + CodeText(Code);
End;

Function TSpeechEngineWindows.OpenContext(Out Reason: String): Boolean;
Const
  Interest = InterestCheckBits Or (QWord(1) Shl StartStreamEvent) Or (QWord(1) Shl EndStreamEvent) Or (QWord(1) Shl HypothesisEvent) Or
    (QWord(1) Shl RecognitionEvent) Or (QWord(1) Shl FalseRecognitionEvent);
Var
  Code: HRESULT;
Begin
  Reason := '';
  Code := Recognizer.CreateRecoContext(Context);
  If Succeeded(Code) Then
    Code := Context.SetInterest(Interest, Interest);
  If Succeeded(Code) Then
    Code := Context.CreateGrammar(0, Grammar);
  If Succeeded(Code) Then
    Code := Grammar.LoadDictation(Nil, StaticLoad);
  Result := Succeeded(Code);
  If Result Then
    Exit;
  CloseContext;
  Reason := 'The Windows speech recogniser could not load its dictation model. ' + CodeText(Code);
End;

Function TSpeechEngineWindows.Load: Boolean;
Var
  Reason: String;
Begin
  Result := Assigned(Recognizer);
  If Result Then
    Exit;
  SetLastError('');
  Result := ComStarted Or StartCom(ComStarted);
  Reason := 'Windows speech recognition could not be started.';
  { The first context stays for the first session. Making it here loads the model now, not when the user begins to speak. }
  If Result Then
    Result := OpenRecognizer(Reason) And OpenContext(Reason);
  If Result Then
    Exit;
  ReleaseRecognizer;
  SetLastError(Reason);
End;

Procedure TSpeechEngineWindows.CloseContext;
Begin
  { The sound ends first, because the recogniser waits for its last read. Closing the microphone ends a read that is waiting. }
  If Assigned(Input) Then
    Input.EndNow;
  If Assigned(Microphone) Then
    Microphone.SetState(AudioClosed, 0);
  If Assigned(Recognizer) Then
    Recognizer.SetRecoState(RecognizerInactiveWithPurge);
  If Assigned(Grammar) Then
    Grammar.SetDictationState(RuleInactive);
  Grammar := Nil;
  Context := Nil;
  If Assigned(Recognizer) Then
    Recognizer.SetInput(Nil, False);
  Input := Nil;
  Microphone := Nil;
  StreamStarted := False;
  Finishing := False;
  LastPartial := '';
End;

Procedure TSpeechEngineWindows.FailSession(Const Reason: String);
Begin
  CloseContext;
  DoFailure(Reason);
End;

Function TSpeechEngineWindows.OpenSound(Out Sound: IStream; Out Reason: String): Boolean;
Var
  DeviceName: String;
  Token: ISpObjectToken;
  Code: HRESULT;
Begin
  Result := False;
  Sound := Nil;
  Reason := '';
  DeviceName := Trim(Options.InputDevice);
  If DeviceName = '' Then
    Code := CoCreateInstance(AudioInputClassId, Nil, CLSCTX_INPROC_SERVER, ISpAudio, Microphone)
  Else If FindMicrophone(DeviceName, Token) Then
    Code := Token.CreateInstance(Nil, CLSCTX_INPROC_SERVER, ISpAudio, Microphone)
  Else
    Begin
      Reason := DictationMicrophoneMessage + ' The chosen microphone, "' + DeviceName + '", was not found. Connect it, or choose another in Settings.';
      Exit;
    End;
  If Succeeded(Code) Then
    Code := Microphone.SetFormat(WaveFormatId, @SoundFormat);
  If Succeeded(Code) Then
    Code := Microphone.SetState(AudioRunning, 0);
  Result := Succeeded(Code);
  If Result Then
    Sound := Microphone
  Else
    Reason := DictationMicrophoneMessage + ' ' + MicrophoneAdvice + ' ' + CodeText(Code);
End;

Function TSpeechEngineWindows.StartListening(Out Reason: String): Boolean;
Var
  Sound: IStream;
  FormatStream: ISpStream;
  Code: HRESULT;
Begin
  Result := (Assigned(Context) Or OpenContext(Reason)) And OpenSound(Sound, Reason);
  If Not Result Then
    Exit;
  Input := TStoppableStream.Create(Sound);
  Code := CoCreateInstance(FormatStreamClassId, Nil, CLSCTX_INPROC_SERVER, ISpStream, FormatStream);
  If Succeeded(Code) Then
    Code := FormatStream.SetBaseStream(Input, WaveFormatId, @SoundFormat);
  If Succeeded(Code) Then
    Code := Recognizer.SetInput(FormatStream, True);
  If Succeeded(Code) Then
    Code := Grammar.SetDictationState(RuleActive);
  If Succeeded(Code) Then
    Code := Recognizer.SetRecoState(RecognizerActive);
  Result := Succeeded(Code);
  If Not Result Then
    Reason := DictationMicrophoneMessage + ' ' + MicrophoneAdvice + ' ' + CodeText(Code);
End;

{$PUSH}{$HINTS OFF}
Procedure TSpeechEngineWindows.StartSession(SampleRate: Integer);
Var
  Reason: String;
Begin
  If Not Assigned(Recognizer) Then
    FailSession(DictationFailedMessage + ' The Windows speech recogniser is not loaded.')
  Else If Not StartListening(Reason) Then
    FailSession(Reason);
End;

Procedure TSpeechEngineWindows.AcceptSamples(Samples: PSmallInt; SampleCount: Integer);
Begin
  { Windows records the sound itself. }
End;
{$POP}

Procedure TSpeechEngineWindows.FinishSession;
Begin
  { What was said before the end is still recognised, and then the end of the stream is reported. }
  Finishing := True;
  Input.EndSoon;
End;

Procedure TSpeechEngineWindows.CancelSession;
Begin
  CloseContext;
End;

Procedure TSpeechEngineWindows.HandleRecognition(Const Recognised: IUnknown; IsFinal: Boolean);
Var
  Phrase: ISpPhrase;
  GivenText: PWideChar;
  SpokenText: String;
  Code: HRESULT;
Begin
  GivenText := Nil;
  Code := E_NOINTERFACE;
  If Assigned(Recognised) Then
    Code := Recognised.QueryInterface(ISpPhrase, Phrase);
  If Succeeded(Code) Then
    Code := Phrase.GetText(WholePhrase, WholePhrase, True, GivenText, Nil);
  SpokenText := Trim(TakeText(GivenText));
  If IsFinal And Not Succeeded(Code) Then
    FailSession(DictationFailedMessage + ' Windows gave a result that could not be read. ' + CodeText(Code))
  Else If IsFinal Then
    Begin
      LastPartial := '';
      DoSegmentFinal(SpokenText);
    End
  Else If Succeeded(Code) And (SpokenText <> LastPartial) Then
    Begin
      LastPartial := SpokenText;
      DoPartial(SpokenText);
    End;
End;

Procedure TSpeechEngineWindows.HandleStreamEnd(Code: HRESULT);
Var
  WasFinishing: Boolean;
Begin
  { The end of a purged stream can be reported to a context made after it. }
  If Succeeded(Code) And Not StreamStarted Then
    Exit;
  WasFinishing := Finishing;
  CloseContext;
  If Succeeded(Code) Or WasFinishing Then
    DoSessionEnded
  Else
    DoFailure(DictationMicrophoneMessage + ' ' + MicrophoneAdvice + ' ' + CodeText(Code));
End;

Procedure TSpeechEngineWindows.HandleEvent(Const Event: TSpeechAPIEvent);
Var
  Given: IUnknown;
Begin
  { What the event carries is ours to free. The variable takes over the reference and releases it. }
  Given := Nil;
  Case Event.ParameterType Of
    TokenParameter, ObjectParameter: Pointer(Given) := Pointer(Event.LParam);
    PointerParameter, StringParameter: CoTaskMemFree(Pointer(Event.LParam));
  Else
    { A number. }
  End;
  Case Event.EventId Of
    StartStreamEvent: StreamStarted := True;
    HypothesisEvent: HandleRecognition(Given, False);
    RecognitionEvent: HandleRecognition(Given, True);
    FalseRecognitionEvent:
      Begin
        { Windows has withdrawn what it showed. }
        LastPartial := '';
        DoSegmentFinal('');
      End;
    EndStreamEvent: HandleStreamEnd(HRESULT(Event.LParam));
  Else
    { Not asked for. }
  End;
End;

Procedure TSpeechEngineWindows.Poll;
Var
  Event: TSpeechAPIEvent;
  FetchedCount: LongWord;
Begin
  { An event can end the session, and so close the context. }
  While SessionActive And Assigned(Context) Do
    Begin
      Event := Default(TSpeechAPIEvent);
      FetchedCount := 0;
      If (Context.GetEvents(1, @Event, FetchedCount) <> S_OK) Or (FetchedCount = 0) Then
        Break;
      HandleEvent(Event);
    End;
End;

Initialization

RegisterSpeechEngine(TSpeechEngineWindows);

{$ENDIF}

End.
