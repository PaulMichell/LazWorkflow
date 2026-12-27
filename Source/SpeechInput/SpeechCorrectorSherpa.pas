Unit SpeechCorrectorSherpa;

{ Second recognition with sherpa-onnx on this computer (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  ctypes, SpeechEngine, SpeechLibrary, SpeechCorrection;

Type
  {$PUSH}
  {$PACKRECORDS C}
  { As in c-api.h of sherpa-onnx 2.0.4, whose fields these are, in its order. Models that are not used here keep a place only,
    because the library reads the whole record. }
  TSherpaTransducerConfig = Record
    Encoder, Decoder, Joiner: PAnsiChar;
  End;

  TSherpaWhisperConfig = Record
    Encoder, Decoder, Language, Task: PAnsiChar;
    TailPaddings, EnableTokenTimestamps, EnableSegmentTimestamps: cint32;
  End;

  TSherpaSenseVoiceConfig = Record
    Model, Language: PAnsiChar;
    UseItn: cint32;
  End;

  TSherpaMoonshineConfig = Record
    Preprocessor, Encoder, UncachedDecoder, CachedDecoder, MergedDecoder: PAnsiChar;
  End;

  TSherpaCanaryConfig = Record
    Encoder, Decoder, SourceLanguage, TargetLanguage: PAnsiChar;
    UsePnc: cint32;
  End;

  TSherpaFunAsrNanoConfig = Record
    EncoderAdaptor, Llm, Embedding, Tokenizer, SystemPrompt, UserPrompt: PAnsiChar;
    MaxNewTokens: cint32;
    Temperature, TopP: cfloat;
    Seed: cint32;
    Language: PAnsiChar;
    Itn: cint32;
    Hotwords: PAnsiChar;
  End;

  TSherpaQwenConfig = Record
    Frontend, Encoder, Decoder, Tokenizer: PAnsiChar;
    MaxTotalLength, MaxNewTokens: cint32;
    Temperature, TopP: cfloat;
    Seed: cint32;
    Hotwords: PAnsiChar;
  End;

  TSherpaCohereConfig = Record
    Encoder, Decoder, Language: PAnsiChar;
    UsePunctuation, UseItn: cint32;
  End;

  TSherpaModelConfig = Record
    Transducer: TSherpaTransducerConfig;
    Paraformer, NemoCtc: PAnsiChar;
    Whisper: TSherpaWhisperConfig;
    Tdnn, Tokens: PAnsiChar;
    NumThreads, Debug: cint32;
    Provider, ModelType, ModelingUnit, BpeVocabulary, TelespeechCtc: PAnsiChar;
    SenseVoice: TSherpaSenseVoiceConfig;
    Moonshine: TSherpaMoonshineConfig;
    FireRedEncoder, FireRedDecoder, Dolphin, ZipformerCtc: PAnsiChar;
    Canary: TSherpaCanaryConfig;
    WenetCtc, Omnilingual, MedAsr: PAnsiChar;
    FunAsrNano: TSherpaFunAsrNanoConfig;
    FireRedCtc: PAnsiChar;
    Qwen: TSherpaQwenConfig;
    Cohere: TSherpaCohereConfig;
    W2vBertCtc, Kaldi: PAnsiChar;
  End;

  TSherpaRecognizerConfig = Record
    FeatureSampleRate, FeatureDimension: cint32;
    Model: TSherpaModelConfig;
    LanguageModel: PAnsiChar;
    LanguageModelScale: cfloat;
    DecodingMethod: PAnsiChar;
    MaxActivePaths: cint32;
    HotwordsFile: PAnsiChar;
    HotwordsScore: cfloat;
    RuleFsts, RuleFars: PAnsiChar;
    BlankPenalty: cfloat;
    HomophoneFolder, HomophoneLexicon, HomophoneRules: PAnsiChar;
    CtcGraph: PAnsiChar;
    CtcMaxActive: cint32;
  End;
  PSherpaRecognizerConfig = ^TSherpaRecognizerConfig;

  { Only the first field is used. The library makes and frees it. }
  TSherpaResult = Record
    SpokenText: PAnsiChar;
  End;
  PSherpaResult = ^TSherpaResult;
  {$POP}

  TSherpaFreeProcedure = Procedure(Handle: Pointer); CDecl;

  { The functions used here. A test supplies its own. }
  TSherpaFunctions = Record
    GetVersion: Function: PAnsiChar; CDecl;
    NewRecognizer: Function(Config: PSherpaRecognizerConfig): Pointer; CDecl;
    FreeRecognizer: TSherpaFreeProcedure;
    NewStream: Function(Recognizer: Pointer): Pointer; CDecl;
    FreeStream: TSherpaFreeProcedure;
    AcceptWaveform: Procedure(Stream: Pointer; SampleRate: cint32; Samples: pcfloat; SampleCount: cint32); CDecl;
    Decode: Procedure(Recognizer, Stream: Pointer); CDecl;
    GetResult: Function(Stream: Pointer): PSherpaResult; CDecl;
    FreeResult: TSherpaFreeProcedure;
  End;

  { Uses two of the many model types: a transducer such as Parakeet, and Moonshine. A running recognition cannot be stopped. }
  TSpeechCorrectorSherpa = Class(TSpeechCorrector)
  Private
    Recognizer: Pointer;
  Protected
    Functions: TSherpaFunctions;
    Function BindFunctions(Out Reason: String): Boolean; Virtual;
  Public
    Destructor Destroy; Override;
    Class Function Kind: TSpeechCorrectorKind; Override;
    Class Function IsModel(Const ModelPath: String): Boolean; Override;
    Class Function CheckAvailable(Const NewOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
    Function Recognise(Const Samples: TSpeechSamples; SampleRate: Integer; Out SpokenText: String): Boolean; Override;
  End;

Const
  { The record above belongs to this version. Another one may read other fields from it and crash. }
  SherpaVersion = '2.0.4';

/// False and a reason that names the first missing file.
Function CheckSherpaModel(Const ModelFolder: String; Out Reason: String): Boolean;

Implementation

Uses
  SysUtils;

Const
  TokensFile = 'tokens.txt';
  TransducerFiles: Array[0..3] Of String = ('encoder.int8.onnx', 'decoder.int8.onnx', 'joiner.int8.onnx', TokensFile);
  MoonshineFiles: Array[0..4] Of String = ('preprocess.onnx', 'encode.int8.onnx', 'uncached_decode.int8.onnx', 'cached_decode.int8.onnx',
    TokensFile);
  RecognizerSampleRate = 16000;
  FeatureCount = 80;

Function IsMoonshine(Const Folder: String): Boolean;
Begin
  Result := FileExists(Folder + MoonshineFiles[0]);
End;

Function CheckSherpaModel(Const ModelFolder: String; Out Reason: String): Boolean;
Var
  Folder: String;

  Function HasAll(Const FileNames: Array Of String): Boolean;
  Var
    FileName: String;
  Begin
    Result := True;
    For FileName In FileNames Do
      If Not FileExists(Folder + FileName) Then
        Begin
          Reason := 'The second-pass model is not complete. This file is missing: ' + Folder + FileName + '. Install the model again, or ' +
            'choose another in Settings.';
          Exit(False);
        End;
  End;

Begin
  Result := False;
  Reason := '';
  If Trim(ModelFolder) = '' Then
    Reason := 'No model is chosen for the second pass. Choose one in Settings.'
  Else
    Begin
      Folder := IncludeTrailingPathDelimiter(ExpandFileName(Trim(ModelFolder)));
      If Not DirectoryExists(Folder) Then
        Reason := 'The second-pass model was not found: ' + Folder + '. Install it, or choose another in Settings.'
      Else If IsMoonshine(Folder) Then
        Result := HasAll(MoonshineFiles)
      Else
        Result := HasAll(TransducerFiles);
    End;
End;

Class Function TSpeechCorrectorSherpa.Kind: TSpeechCorrectorKind;
Begin
  Result := scoSherpa;
End;

Class Function TSpeechCorrectorSherpa.IsModel(Const ModelPath: String): Boolean;
Var
  Reason: String;
Begin
  Result := CheckSherpaModel(ModelPath, Reason);
End;

Class Function TSpeechCorrectorSherpa.CheckAvailable(Const NewOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Var
  Loaded: TSpeechLibrary;
Begin
  Loaded := LoadSpeechLibrary(slkSherpa, NewOptions.CorrectorLibrary, NewOptions.SpeechFolder);
  Reason := Loaded.Reason;
  Result := Loaded.State = slsLoaded;
  If Result Then
    Result := CheckSherpaModel(NewOptions.CorrectorModel, Reason);
End;

Destructor TSpeechCorrectorSherpa.Destroy;
Begin
  If Assigned(Recognizer) Then
    Functions.FreeRecognizer(Recognizer);
  Recognizer := Nil;
  Inherited Destroy;
End;

Function TSpeechCorrectorSherpa.BindFunctions(Out Reason: String): Boolean;
Var
  Loaded: TSpeechLibrary;
  Missing: String;

  Function Bind(Const FunctionName: String): Pointer;
  Begin
    If (Not BindSpeechFunction(Loaded, FunctionName, Result)) And (Missing = '') Then
      Missing := FunctionName;
  End;

Begin
  Loaded := LoadSpeechLibrary(slkSherpa, Options.CorrectorLibrary, Options.SpeechFolder);
  Reason := Loaded.Reason;
  Result := Loaded.State = slsLoaded;
  If Not Result Then
    Exit;
  Missing := '';
  Pointer(Functions.GetVersion) := Bind('SherpaOnnxGetVersionStr');
  Pointer(Functions.NewRecognizer) := Bind('SherpaOnnxCreateOfflineRecognizer');
  Pointer(Functions.FreeRecognizer) := Bind('SherpaOnnxDestroyOfflineRecognizer');
  Pointer(Functions.NewStream) := Bind('SherpaOnnxCreateOfflineStream');
  Pointer(Functions.FreeStream) := Bind('SherpaOnnxDestroyOfflineStream');
  Pointer(Functions.AcceptWaveform) := Bind('SherpaOnnxAcceptWaveformOffline');
  Pointer(Functions.Decode) := Bind('SherpaOnnxDecodeOfflineStream');
  Pointer(Functions.GetResult) := Bind('SherpaOnnxGetOfflineStreamResult');
  Pointer(Functions.FreeResult) := Bind('SherpaOnnxDestroyOfflineRecognizerResult');
  Result := Missing = '';
  If Not Result Then
    Reason := 'The file ' + Loaded.FileName + ' is not a usable sherpa-onnx library: it has no function ' + Missing + '.';
End;

Function TSpeechCorrectorSherpa.Load: Boolean;
Var
  Config: TSherpaRecognizerConfig;
  Paths: Array[0..4] Of String;
  Folder, Reason, FoundVersion: String;
  Index: Integer;
Begin
  Result := Assigned(Recognizer);
  If Result Then
    Exit;
  SetLastError('');
  If BindFunctions(Reason) Then
    Begin
      FoundVersion := Functions.GetVersion();
      If FoundVersion <> SherpaVersion Then
        Reason := 'This version of sherpa-onnx cannot be used: ' + FoundVersion + '. Version ' + SherpaVersion + ' is needed.'
      Else If CheckSherpaModel(Options.CorrectorModel, Reason) Then
        Begin
          Folder := IncludeTrailingPathDelimiter(ExpandFileName(Trim(Options.CorrectorModel)));
          Config := Default(TSherpaRecognizerConfig);
          Config.FeatureSampleRate := RecognizerSampleRate;
          Config.FeatureDimension := FeatureCount;
          Config.DecodingMethod := 'greedy_search';
          Config.Model.NumThreads := CorrectionThreadCount;
          Config.Model.Provider := 'cpu';
          { These strings must live until the recogniser is made. }
          If IsMoonshine(Folder) Then
            Begin
              For Index := 0 To High(MoonshineFiles) Do
                Paths[Index] := Folder + MoonshineFiles[Index];
              Config.Model.Moonshine.Preprocessor := PAnsiChar(Paths[0]);
              Config.Model.Moonshine.Encoder := PAnsiChar(Paths[1]);
              Config.Model.Moonshine.UncachedDecoder := PAnsiChar(Paths[2]);
              Config.Model.Moonshine.CachedDecoder := PAnsiChar(Paths[3]);
              Config.Model.Tokens := PAnsiChar(Paths[4]);
            End
          Else
            Begin
              For Index := 0 To High(TransducerFiles) Do
                Paths[Index] := Folder + TransducerFiles[Index];
              Config.Model.Transducer.Encoder := PAnsiChar(Paths[0]);
              Config.Model.Transducer.Decoder := PAnsiChar(Paths[1]);
              Config.Model.Transducer.Joiner := PAnsiChar(Paths[2]);
              Config.Model.Tokens := PAnsiChar(Paths[3]);
              Config.Model.ModelType := 'nemo_transducer';
            End;
          Recognizer := Functions.NewRecognizer(@Config);
          Reason := 'sherpa-onnx could not load the model in ' + Folder + '. It may be damaged, or of a type that is not supported here.';
        End;
    End;
  Result := Assigned(Recognizer);
  If Not Result Then
    SetLastError(Reason);
End;

Function TSpeechCorrectorSherpa.Recognise(Const Samples: TSpeechSamples; SampleRate: Integer; Out SpokenText: String): Boolean;
Var
  Stream: Pointer;
  Recognised: PSherpaResult;
  Converted: TSpeechSamples;
Begin
  SpokenText := '';
  { The library could convert the rate too, but it writes to the console each time. }
  Converted := ResampleSpeech(Samples, SampleRate, RecognizerSampleRate);
  Result := Length(Converted) = 0;
  If Result Then
    Exit;
  Stream := Functions.NewStream(Recognizer);
  If Assigned(Stream) Then
    Try
      Functions.AcceptWaveform(Stream, RecognizerSampleRate, @Converted[0], Length(Converted));
      Functions.Decode(Recognizer, Stream);
      Recognised := Functions.GetResult(Stream);
      Result := Assigned(Recognised);
      If Result Then
        Begin
          SpokenText := Recognised^.SpokenText;
          Functions.FreeResult(Recognised);
        End;
    Finally
      Functions.FreeStream(Stream);
    End;
  If Not Result Then
    SetLastError('The second pass failed. sherpa-onnx gave no result.');
End;

Initialization

RegisterSpeechCorrector(TSpeechCorrectorSherpa);

End.
