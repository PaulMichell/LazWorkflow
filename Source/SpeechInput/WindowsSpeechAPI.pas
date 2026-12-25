Unit WindowsSpeechAPI;

{ The part of the Windows speech interfaces (SAPI 5.4) that dictation uses. Empty on other platforms (c) 2026 Michell Computing.

  Checked against the type library in sapi.dll. Every method is declared, because its place in the list is what counts. The
  parameters of the methods that are not used here are given as plain pointers and numbers of the right size. The type library
  shows GetNotifyEventHandle as giving a result code, but it gives a handle. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

{$IFDEF WINDOWS}

Uses
  Windows, ActiveX;

Type
  { 32 bytes. LParam belongs to whoever took the event, as ParameterType says. }
  TSpeechAPIEvent = Record
    EventId: Word;
    ParameterType: Word;
    StreamNumber: LongWord;
    AudioStreamOffset: QWord;
    WParam: PtrUInt;
    LParam: PtrInt;
  End;
  TSpeechAPIEventPointer = ^TSpeechAPIEvent;

  { The same as WAVEFORMATEX. }
  TWaveFormat = Packed Record
    FormatTag, Channels: Word;
    SampleRate, BytesPerSecond: LongWord;
    BlockSize, BitsPerSample, ExtraSize: Word;
  End;

  ISpDataKey = Interface(IUnknown)
    ['{14056581-E16C-11D2-BB90-00C04F8EE6C0}']
    Function SetData(ValueName: PWideChar; DataSize: LongWord; Data: Pointer): HRESULT; StdCall;
    Function GetData(ValueName: PWideChar; DataSize, Data: Pointer): HRESULT; StdCall;
    Function SetStringValue(ValueName, Value: PWideChar): HRESULT; StdCall;
    /// The caller frees the text with CoTaskMemFree. A Nil name gives the default value.
    Function GetStringValue(ValueName: PWideChar; Out Value: PWideChar): HRESULT; StdCall;
    Function SetDWORD(ValueName: PWideChar; Value: LongWord): HRESULT; StdCall;
    Function GetDWORD(ValueName: PWideChar; Value: Pointer): HRESULT; StdCall;
    Function OpenKey(SubKeyName: PWideChar; Out SubKey: ISpDataKey): HRESULT; StdCall;
    Function CreateKey(SubKeyName: PWideChar; Out SubKey: ISpDataKey): HRESULT; StdCall;
    Function DeleteKey(SubKeyName: PWideChar): HRESULT; StdCall;
    Function DeleteValue(ValueName: PWideChar): HRESULT; StdCall;
    Function EnumKeys(Index: LongWord; Out SubKeyName: PWideChar): HRESULT; StdCall;
    Function EnumValues(Index: LongWord; Out ValueName: PWideChar): HRESULT; StdCall;
  End;

  ISpObjectToken = Interface(ISpDataKey)
    ['{14056589-E16C-11D2-BB90-00C04F8EE6C0}']
    Function SetId(CategoryId, TokenId: PWideChar; CreateIfAbsent: BOOL): HRESULT; StdCall;
    Function GetId(Out TokenId: PWideChar): HRESULT; StdCall;
    Function GetCategory(Category: Pointer): HRESULT; StdCall;
    Function CreateInstance(OuterObject: IUnknown; ClassContext: LongWord; Constref InterfaceId: TGUID; Out NewObject): HRESULT; StdCall;
    Function GetStorageFileName(CallerId: Pointer; ValueName, FileNameSpecifier: PWideChar; Folder: LongWord; FilePath: Pointer): HRESULT; StdCall;
    Function RemoveStorageFileName(CallerId: Pointer; KeyName: PWideChar; DeletesFile: BOOL): HRESULT; StdCall;
    Function Remove(CallerId: Pointer): HRESULT; StdCall;
    Function IsUISupported(TypeOfUI: PWideChar; ExtraData: Pointer; ExtraDataSize: LongWord; UIObject, Supported: Pointer): HRESULT; StdCall;
    Function DisplayUI(ParentWindow: HWND; Title, TypeOfUI: PWideChar; ExtraData: Pointer; ExtraDataSize: LongWord; UIObject: Pointer): HRESULT;
      StdCall;
    Function MatchesAttributes(Attributes: PWideChar; Matches: Pointer): HRESULT; StdCall;
  End;

  IEnumSpObjectTokens = Interface(IUnknown)
    ['{06B64F9E-7FDA-11D2-B4F2-00C04F797396}']
    /// S_OK only when as many tokens were given as were asked for. Ask for one at a time.
    Function Next(Count: LongWord; Out Token: ISpObjectToken; FetchedCount: Pointer): HRESULT; StdCall;
    Function Skip(Count: LongWord): HRESULT; StdCall;
    Function Reset: HRESULT; StdCall;
    Function Clone(Copied: Pointer): HRESULT; StdCall;
    Function Item(Index: LongWord; Out Token: ISpObjectToken): HRESULT; StdCall;
    Function GetCount(Out Count: LongWord): HRESULT; StdCall;
  End;

  ISpObjectTokenCategory = Interface(ISpDataKey)
    ['{2D3D3845-39AF-4850-BBF9-40B49780011D}']
    Function SetId(CategoryId: PWideChar; CreateIfAbsent: BOOL): HRESULT; StdCall;
    Function GetId(Out CategoryId: PWideChar): HRESULT; StdCall;
    Function GetDataKey(Location: LongWord; Out DataKey: ISpDataKey): HRESULT; StdCall;
    /// Attributes are separated by semicolons, as in "Dictation;Language=809".
    Function EnumTokens(RequiredAttributes, OptionalAttributes: PWideChar; Out Tokens: IEnumSpObjectTokens): HRESULT; StdCall;
    Function SetDefaultTokenId(TokenId: PWideChar): HRESULT; StdCall;
    Function GetDefaultTokenId(Out TokenId: PWideChar): HRESULT; StdCall;
  End;

  ISpNotifySource = Interface(IUnknown)
    ['{5EFF4AEF-8487-11D2-961C-00C04F8EE628}']
    Function SetNotifySink(Sink: Pointer): HRESULT; StdCall;
    Function SetNotifyWindowMessage(Window: HWND; MessageNumber: LongWord; WParam: PtrUInt; LParam: PtrInt): HRESULT; StdCall;
    Function SetNotifyCallbackFunction(Callback: Pointer; WParam: PtrUInt; LParam: PtrInt): HRESULT; StdCall;
    Function SetNotifyCallbackInterface(Callback: Pointer; WParam: PtrUInt; LParam: PtrInt): HRESULT; StdCall;
    Function SetNotifyWin32Event: HRESULT; StdCall;
    Function WaitForNotifyEvent(Milliseconds: LongWord): HRESULT; StdCall;
    Function GetNotifyEventHandle: THandle; StdCall;
  End;

  ISpEventSource = Interface(ISpNotifySource)
    ['{BE7A9CCE-5F9E-11D2-960F-00C04F8EE628}']
    Function SetInterest(EventInterest, QueuedInterest: QWord): HRESULT; StdCall;
    /// Never waits. S_FALSE when there were fewer events than were asked for.
    Function GetEvents(Count: LongWord; Events: TSpeechAPIEventPointer; Out FetchedCount: LongWord): HRESULT; StdCall;
    Function GetInfo(Info: Pointer): HRESULT; StdCall;
  End;

  ISpStreamFormat = Interface(IStream)
    ['{BED530BE-2606-4F4D-A1C0-54C5CDA5566F}']
    Function GetFormat(FormatId, WaveFormat: Pointer): HRESULT; StdCall;
  End;

  ISpAudio = Interface(ISpStreamFormat)
    ['{C05C768F-FAE8-4EC2-8E07-338321C12452}']
    /// The device is open in every state but AudioClosed.
    Function SetState(NewState: LongWord; Reserved: QWord): HRESULT; StdCall;
    /// WaveFormat points to a WAVEFORMATEX record. Only while closed.
    Function SetFormat(Constref FormatId: TGUID; WaveFormat: Pointer): HRESULT; StdCall;
    Function GetStatus(Status: Pointer): HRESULT; StdCall;
    Function SetBufferInfo(Info: Pointer): HRESULT; StdCall;
    Function GetBufferInfo(Info: Pointer): HRESULT; StdCall;
    Function GetDefaultFormat(FormatId, WaveFormat: Pointer): HRESULT; StdCall;
    Function EventHandle: THandle; StdCall;
    Function GetVolumeLevel(Out Level: LongWord): HRESULT; StdCall;
    Function SetVolumeLevel(Level: LongWord): HRESULT; StdCall;
    Function GetBufferNotifySize(Out Size: LongWord): HRESULT; StdCall;
    Function SetBufferNotifySize(Size: LongWord): HRESULT; StdCall;
  End;

  ISpStream = Interface(ISpStreamFormat)
    ['{12E3CCA9-7518-44C5-A5E7-BA5A79CB929E}']
    /// WaveFormat points to a WAVEFORMATEX record.
    Function SetBaseStream(BaseStream: IStream; Constref FormatId: TGUID; WaveFormat: Pointer): HRESULT; StdCall;
    Function GetBaseStream(Out BaseStream: IStream): HRESULT; StdCall;
    Function BindToFile(FileName: PWideChar; Mode: LongWord; FormatId, WaveFormat: Pointer; EventInterest: QWord): HRESULT; StdCall;
    Function Close: HRESULT; StdCall;
  End;

  ISpPhrase = Interface(IUnknown)
    ['{1A5C0354-B621-4B5A-8791-D306ED379E53}']
    Function GetPhrase(Phrase: Pointer): HRESULT; StdCall;
    Function GetSerializedPhrase(Phrase: Pointer): HRESULT; StdCall;
    /// The caller frees the text with CoTaskMemFree. S_FALSE and Nil when there is none.
    Function GetText(Start, Count: LongWord; UsesReplacements: BOOL; Out PhraseText: PWideChar; DisplayAttributes: PByte): HRESULT; StdCall;
    Function Discard(ValueTypes: LongWord): HRESULT; StdCall;
  End;

  ISpGrammarBuilder = Interface(IUnknown)
    ['{8137828F-591A-4A42-BE58-49EA7EBAAC68}']
    Function ResetGrammar(NewLanguage: Word): HRESULT; StdCall;
    Function GetRule(RuleName: PWideChar; RuleId, Attributes: LongWord; CreateIfAbsent: BOOL; InitialState: Pointer): HRESULT; StdCall;
    Function ClearRule(State: Pointer): HRESULT; StdCall;
    Function CreateNewState(State, NewState: Pointer): HRESULT; StdCall;
    Function AddWordTransition(FromState, ToState: Pointer; WordText, Separators: PWideChar; WordType: LongWord; Weight: Single;
      PropertyInfo: Pointer): HRESULT; StdCall;
    Function AddRuleTransition(FromState, ToState, Rule: Pointer; Weight: Single; PropertyInfo: Pointer): HRESULT; StdCall;
    Function AddResource(RuleState: Pointer; ResourceName, ResourceValue: PWideChar): HRESULT; StdCall;
    Function Commit(Reserved: LongWord): HRESULT; StdCall;
  End;

  ISpRecoGrammar = Interface(ISpGrammarBuilder)
    ['{2177DB29-7F45-47D0-8554-067E91C80502}']
    Function GetGrammarId(GrammarId: Pointer): HRESULT; StdCall;
    Function GetRecoContext(Context: Pointer): HRESULT; StdCall;
    Function LoadCmdFromFile(FileName: PWideChar; Options: LongWord): HRESULT; StdCall;
    Function LoadCmdFromObject(ClassId: Pointer; GrammarName: PWideChar; Options: LongWord): HRESULT; StdCall;
    Function LoadCmdFromResource(Module: THandle; ResourceName, ResourceType: PWideChar; Language: Word; Options: LongWord): HRESULT; StdCall;
    Function LoadCmdFromMemory(Grammar: Pointer; Options: LongWord): HRESULT; StdCall;
    Function LoadCmdFromProprietaryGrammar(ParameterId: Pointer; ParameterText: PWideChar; Data: Pointer; DataSize, Options: LongWord): HRESULT;
      StdCall;
    Function SetRuleState(RuleName: PWideChar; Reserved: Pointer; NewState: LongWord): HRESULT; StdCall;
    Function SetRuleIdState(RuleId, NewState: LongWord): HRESULT; StdCall;
    /// A Nil topic is ordinary dictation.
    Function LoadDictation(TopicName: PWideChar; Options: LongWord): HRESULT; StdCall;
    Function UnloadDictation: HRESULT; StdCall;
    Function SetDictationState(NewState: LongWord): HRESULT; StdCall;
    Function SetWordSequenceData(WordText: PWideChar; WordTextLength: LongWord; Info: Pointer): HRESULT; StdCall;
    Function SetTextSelection(Info: Pointer): HRESULT; StdCall;
    Function IsPronounceable(WordText: PWideChar; Pronounceable: Pointer): HRESULT; StdCall;
    Function SetGrammarState(NewState: LongWord): HRESULT; StdCall;
    Function SaveCmd(Stream, ErrorText: Pointer): HRESULT; StdCall;
    Function GetGrammarState(State: Pointer): HRESULT; StdCall;
  End;

  ISpRecoContext = Interface(ISpEventSource)
    ['{F740A62F-7C15-489E-8234-940A33D9272D}']
    Function GetRecognizer(Recognizer: Pointer): HRESULT; StdCall;
    Function CreateGrammar(GrammarId: QWord; Out Grammar: ISpRecoGrammar): HRESULT; StdCall;
    Function GetStatus(Status: Pointer): HRESULT; StdCall;
    Function GetMaxAlternates(Count: Pointer): HRESULT; StdCall;
    Function SetMaxAlternates(Count: LongWord): HRESULT; StdCall;
    Function SetAudioOptions(Options: LongWord; FormatId, WaveFormat: Pointer): HRESULT; StdCall;
    Function GetAudioOptions(Options, FormatId, WaveFormat: Pointer): HRESULT; StdCall;
    Function DeserializeResult(SerializedResult, RecognitionResult: Pointer): HRESULT; StdCall;
    Function Bookmark(Options: LongWord; StreamPosition: QWord; EventParameter: PtrInt): HRESULT; StdCall;
    Function SetAdaptationData(AdaptationText: PWideChar; AdaptationTextLength: LongWord): HRESULT; StdCall;
    Function Pause(Reserved: LongWord): HRESULT; StdCall;
    Function Resume(Reserved: LongWord): HRESULT; StdCall;
    Function SetVoice(Voice: Pointer; AllowsFormatChanges: BOOL): HRESULT; StdCall;
    Function GetVoice(Voice: Pointer): HRESULT; StdCall;
    Function SetVoicePurgeEvent(EventInterest: QWord): HRESULT; StdCall;
    Function GetVoicePurgeEvent(EventInterest: Pointer): HRESULT; StdCall;
    Function SetContextState(NewState: LongWord): HRESULT; StdCall;
    Function GetContextState(State: Pointer): HRESULT; StdCall;
  End;

  ISpProperties = Interface(IUnknown)
    ['{5B4FB971-B115-4DE1-AD97-E482E3BF6EE4}']
    /// S_FALSE when the engine does not know the property.
    Function SetPropertyNum(PropertyName: PWideChar; Value: LongInt): HRESULT; StdCall;
    Function GetPropertyNum(PropertyName: PWideChar; Out Value: LongInt): HRESULT; StdCall;
    Function SetPropertyString(PropertyName, Value: PWideChar): HRESULT; StdCall;
    Function GetPropertyString(PropertyName: PWideChar; Out Value: PWideChar): HRESULT; StdCall;
  End;

  ISpRecognizer = Interface(ISpProperties)
    ['{C2B5F241-DAA0-4507-9E16-5A1EAA2B7A5C}']
    Function SetRecognizer(Token: ISpObjectToken): HRESULT; StdCall;
    Function GetRecognizer(Out Token: ISpObjectToken): HRESULT; StdCall;
    /// Takes an audio object, a stream with a format, or a token of either. Nil lets go of the present one.
    Function SetInput(AudioInput: IUnknown; AllowsFormatChanges: BOOL): HRESULT; StdCall;
    Function GetInputObjectToken(Out Token: ISpObjectToken): HRESULT; StdCall;
    Function GetInputStream(Out InputStream: ISpStreamFormat): HRESULT; StdCall;
    Function CreateRecoContext(Out Context: ISpRecoContext): HRESULT; StdCall;
    Function GetRecoProfile(Out Token: ISpObjectToken): HRESULT; StdCall;
    Function SetRecoProfile(Token: ISpObjectToken): HRESULT; StdCall;
    Function IsSharedInstance: HRESULT; StdCall;
    Function GetRecoState(Out State: LongWord): HRESULT; StdCall;
    Function SetRecoState(NewState: LongWord): HRESULT; StdCall;
    Function GetStatus(Status: Pointer): HRESULT; StdCall;
    Function GetFormat(FormatType: LongWord; FormatId, WaveFormat: Pointer): HRESULT; StdCall;
    Function IsUISupported(TypeOfUI: PWideChar; ExtraData: Pointer; ExtraDataSize: LongWord; Supported: Pointer): HRESULT; StdCall;
    Function DisplayUI(ParentWindow: HWND; Title, TypeOfUI: PWideChar; ExtraData: Pointer; ExtraDataSize: LongWord): HRESULT; StdCall;
    Function EmulateRecognition(Phrase: ISpPhrase): HRESULT; StdCall;
  End;

Const
  TokenCategoryClassId: TGUID = '{A910187F-0C7A-45AC-92CC-59EDAFB77B53}';
  InprocRecognizerClassId: TGUID = '{41B89B6B-9399-11D2-9623-00C04F8EE628}';
  { The system's default recording device, until it is told another. }
  AudioInputClassId: TGUID = '{CF3D2E50-53F2-11D2-960C-00C04F8EE628}';
  ObjectTokenClassId: TGUID = '{EF411752-3736-4CB4-9C8C-8EF4CCB58EFE}';
  FormatStreamClassId: TGUID = '{715D9C59-4442-11D2-9605-00C04F8EE628}';
  WaveFormatId: TGUID = '{C31ADBAE-527F-4FF5-A230-F62BB61FF70C}';

  RecognizersCategory: UnicodeString = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Speech\Recognizers';
  AudioInputCategory: UnicodeString = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Speech\AudioInput';

  { TSpeechAPIEvent.EventId }
  EndStreamEvent = 34;
  RecognitionEvent = 38;
  HypothesisEvent = 39;
  FalseRecognitionEvent = 43;
  StartStreamEvent = 48;
  { SetInterest refuses a mask without these two bits. }
  InterestCheckBits = (QWord(1) Shl 30) Or (QWord(1) Shl 33);

  { TSpeechAPIEvent.ParameterType }
  TokenParameter = 1;
  ObjectParameter = 2;
  PointerParameter = 3;
  StringParameter = 4;

  { ISpAudio.SetState }
  AudioClosed = 0;
  AudioRunning = 3;
  { SetRecoState }
  RecognizerInactive = 0;
  RecognizerActive = 1;
  RecognizerInactiveWithPurge = 3;
  { SetDictationState }
  RuleInactive = 0;
  RuleActive = 1;

  StaticLoad = 0;
  { Start and Count of ISpPhrase.GetText }
  WholePhrase = LongWord($FFFFFFFF);

{$ENDIF}

Implementation

End.
