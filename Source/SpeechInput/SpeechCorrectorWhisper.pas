Unit SpeechCorrectorWhisper;

{ Second recognition with whisper.cpp on this computer (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  ctypes, SpeechEngine, SpeechLibrary, SpeechCorrection;

Type
  { A C bool is one byte, unlike cbool. }
  TWhisperBool = Boolean8;

  TWhisperCallback = Record
    Routine, UserData: Pointer;
  End;

  {$PUSH}
  {$PACKRECORDS C}
  { As in whisper.h of whisper.cpp 1.9.6, in its order. }
  TWhisperContextParams = Record
    UseGpu, FlashAttention: TWhisperBool;
    GpuDevice: cint;
    DtwTokenTimestamps: TWhisperBool;
    DtwHeadsPreset, DtwTopCount: cint;
    DtwHeadCount: csize_t;
    DtwHeads: Pointer;
    DtwMemorySize: csize_t;
  End;
  PWhisperContextParams = ^TWhisperContextParams;

  TWhisperVadParams = Record
    Threshold: cfloat;
    MinSpeechMs, MinSilenceMs: cint;
    MaxSpeechSeconds: cfloat;
    SpeechPadMs: cint;
    SamplesOverlap: cfloat;
  End;

  TWhisperFullParams = Record
    Strategy, ThreadCount, MaxTextContext, OffsetMs, DurationMs: cint;
    Translate, NoContext, NoTimestamps, SingleSegment: TWhisperBool;
    PrintSpecial, PrintProgress, PrintRealtime, PrintTimestamps: TWhisperBool;
    TokenTimestamps: TWhisperBool;
    TokenThreshold, TokenSumThreshold: cfloat;
    MaxLength: cint;
    SplitOnWord: TWhisperBool;
    MaxTokens: cint;
    DebugMode: TWhisperBool;
    AudioContext: cint;
    TinyDiarize: TWhisperBool;
    SuppressRegex, InitialPrompt: PAnsiChar;
    CarryInitialPrompt: TWhisperBool;
    PromptTokens: Pointer;
    PromptTokenCount: cint;
    Language: PAnsiChar;
    DetectLanguage, SuppressBlank, SuppressNonSpeech: TWhisperBool;
    Temperature, MaxInitialTimestamp, LengthPenalty, TemperatureStep, EntropyThreshold, LogProbThreshold, NoSpeechThreshold: cfloat;
    GreedyBestOf, BeamSize: cint;
    BeamPatience: cfloat;
    NewSegment, Progress, EncoderBegin, AbortCheck, LogitsFilter: TWhisperCallback;
    GrammarRules: Pointer;
    GrammarRuleCount, GrammarStartRule: csize_t;
    GrammarPenalty: cfloat;
    Vad: TWhisperBool;
    VadModelPath: PAnsiChar;
    VadParams: TWhisperVadParams;
  End;
  PWhisperFullParams = ^TWhisperFullParams;
  {$POP}

  TWhisperFreeProcedure = Procedure(Handle: Pointer); CDecl;
  TWhisperLogSetter = Procedure(Callback, UserData: Pointer); CDecl;

  { The functions used here. A test supplies its own. }
  TWhisperFunctions = Record
    GetVersion: Function: PAnsiChar; CDecl;
    SetLog, SetBackendLog: TWhisperLogSetter;
    LoadBackends: Procedure; CDecl;
    LoadBackendsFrom: Procedure(Folder: PAnsiChar); CDecl;
    LanguageId: Function(Language: PAnsiChar): cint; CDecl;
    DefaultContextParams: Function: PWhisperContextParams; CDecl;
    FreeContextParams: TWhisperFreeProcedure;
    NewContext: Function(FileName: PAnsiChar; Params: TWhisperContextParams): Pointer; CDecl;
    FreeContext: TWhisperFreeProcedure;
    DefaultFullParams: Function(Strategy: cint): PWhisperFullParams; CDecl;
    FreeFullParams: TWhisperFreeProcedure;
    Run: Function(Context: Pointer; Params: TWhisperFullParams; Samples: pcfloat; SampleCount: cint): cint; CDecl;
    SegmentCount: Function(Context: Pointer): cint; CDecl;
    GetSegmentText: Function(Context: Pointer; Index: cint): PAnsiChar; CDecl;
  End;

  TSpeechCorrectorWhisper = Class(TSpeechCorrector)
  Private
    Context: Pointer;
    Aborted: LongInt; { written by any thread, read inside a recognition }
    Procedure LoadBackends(Const LibraryName: String);
  Protected
    Functions: TWhisperFunctions;
    Function BindFunctions(Out Reason: String): Boolean; Virtual;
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

Const
  { The records above belong to this version. Another one may read other fields from them and crash. }
  WhisperVersion = '1.9.6';
  { The library for macOS in the same release calls itself this. Its header has the same records. }
  MacWhisperVersion = WhisperVersion + '-dev';

/// Drops what Whisper writes for sounds that are not speech, such as [BLANK_AUDIO] or (music).
Function StripSoundNotes(Const Recognised: String): String;

Implementation

Uses
  SysUtils, Math;

Const
  GreedyStrategy = 0;
  WhisperSampleRate = 16000;
  { Whisper always listens to 30 seconds, which it divides into 1500 steps. A shorter window makes a short sentence several times
    faster. Below this many steps it becomes unreliable. }
  StepsPerSecond = 50;
  FullWindow = 1500;
  SmallestWindow = 512;
  SpareSteps = 100;
  { It repeats itself when the sound is shorter than one second. }
  ShortestSamples = WhisperSampleRate + WhisperSampleRate Div 10;

Var
  BackendLock: TRTLCriticalSection;
  BackendsLoaded: Boolean; { for the whole process, because a library is never unloaded }

Function StripSoundNotes(Const Recognised: String): String;
Var
  Index, Depth: Integer;
Begin
  Result := '';
  Depth := 0;
  For Index := 1 To Length(Recognised) Do
    Case Recognised[Index] Of
      '[', '(': Inc(Depth);
      ']', ')': Depth := Max(0, Depth - 1);
    Else
      If (Depth = 0) And (Recognised[Index] > ' ') Then
        { There is something besides notes, so brackets are part of what was said. }
        Exit(Trim(Recognised));
    End;
End;

{$PUSH}{$HINTS OFF}
{ It must not write to the console, and must not log what was said. }
Procedure IgnoreLog(Level: cint; LogText: PAnsiChar; UserData: Pointer); CDecl;
Begin
End;
{$POP}

Function IsAborted(UserData: Pointer): TWhisperBool; CDecl;
Begin
  Result := InterlockedCompareExchange(TSpeechCorrectorWhisper(UserData).Aborted, 0, 0) <> 0;
End;

Function CheckModelFile(Const ModelName: String; Out Reason: String): Boolean;
Begin
  Result := False;
  Reason := '';
  If Trim(ModelName) = '' Then
    Reason := 'No model is chosen for the second pass. Choose one in Settings.'
  Else If DirectoryExists(Trim(ModelName)) Then
    Reason := 'The second-pass model for whisper.cpp must be a file, but this is a folder: ' + Trim(ModelName) + '. Choose another in Settings.'
  Else If Not FileExists(Trim(ModelName)) Then
    Reason := 'The second-pass model was not found: ' + Trim(ModelName) + '. Install it, or choose another in Settings.'
  Else
    Result := True;
End;

Class Function TSpeechCorrectorWhisper.Kind: TSpeechCorrectorKind;
Begin
  Result := scoWhisper;
End;

Class Function TSpeechCorrectorWhisper.IsModel(Const ModelPath: String): Boolean;
Var
  ModelName: String;
Begin
  ModelName := LowerCase(ExtractFileName(ModelPath));
  Result := (Pos('ggml-', ModelName) = 1) And (ExtractFileExt(ModelName) = '.bin') And Not DirectoryExists(ModelPath);
End;

Class Function TSpeechCorrectorWhisper.CheckAvailable(Const NewOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Var
  Loaded: TSpeechLibrary;
Begin
  Loaded := LoadSpeechLibrary(slkWhisper, NewOptions.CorrectorLibrary, NewOptions.SpeechFolder);
  Reason := Loaded.Reason;
  Result := Loaded.State = slsLoaded;
  If Result Then
    Result := CheckModelFile(NewOptions.CorrectorModel, Reason);
End;

Destructor TSpeechCorrectorWhisper.Destroy;
Begin
  If Assigned(Context) Then
    Functions.FreeContext(Context);
  Context := Nil;
  Inherited Destroy;
End;

Procedure TSpeechCorrectorWhisper.Abort;
Begin
  InterlockedExchange(Aborted, 1);
End;

Procedure TSpeechCorrectorWhisper.Resume;
Begin
  InterlockedExchange(Aborted, 0);
End;

{ The code for each processor type is in a library of its own, and the best one is chosen here. }
Procedure TSpeechCorrectorWhisper.LoadBackends(Const LibraryName: String);
Begin
  EnterCriticalSection(BackendLock);
  Try
    If BackendsLoaded Then
      Exit;
    Functions.SetBackendLog(@IgnoreLog, Nil);
    If ExtractFilePath(LibraryName) <> '' Then
      Functions.LoadBackendsFrom(PAnsiChar(ExcludeTrailingPathDelimiter(ExtractFilePath(LibraryName))))
    Else
      Functions.LoadBackends();
    BackendsLoaded := True;
  Finally
    LeaveCriticalSection(BackendLock);
  End;
End;

Function TSpeechCorrectorWhisper.BindFunctions(Out Reason: String): Boolean;
Var
  Loaded: TSpeechLibrary;
  Missing, FoundVersion: String;

  Function Bind(Const FunctionName: String): Pointer;
  Begin
    If (Not BindSpeechFunction(Loaded, FunctionName, Result)) And (Missing = '') Then
      Missing := FunctionName;
  End;

  Function BindBeside(Const CompanionName, FunctionName: String): Pointer;
  Begin
    If (Not BindCompanionFunction(Loaded, CompanionName, FunctionName, Result)) And (Missing = '') Then
      Missing := FunctionName;
  End;

Begin
  Loaded := LoadSpeechLibrary(slkWhisper, Options.CorrectorLibrary, Options.SpeechFolder);
  Reason := Loaded.Reason;
  Result := Loaded.State = slsLoaded;
  If Not Result Then
    Exit;
  Missing := '';
  Pointer(Functions.GetVersion) := Bind('whisper_version');
  Pointer(Functions.SetLog) := Bind('whisper_log_set');
  Pointer(Functions.LanguageId) := Bind('whisper_lang_id');
  Pointer(Functions.DefaultContextParams) := Bind('whisper_context_default_params_by_ref');
  Pointer(Functions.FreeContextParams) := Bind('whisper_free_context_params');
  Pointer(Functions.NewContext) := Bind('whisper_init_from_file_with_params');
  Pointer(Functions.FreeContext) := Bind('whisper_free');
  Pointer(Functions.DefaultFullParams) := Bind('whisper_full_default_params_by_ref');
  Pointer(Functions.FreeFullParams) := Bind('whisper_free_params');
  Pointer(Functions.Run) := Bind('whisper_full');
  Pointer(Functions.SegmentCount) := Bind('whisper_full_n_segments');
  Pointer(Functions.GetSegmentText) := Bind('whisper_full_get_segment_text');
  { These are in the ggml libraries beside it. }
  Pointer(Functions.SetBackendLog) := BindBeside('ggml-base.dll', 'ggml_log_set');
  Pointer(Functions.LoadBackends) := BindBeside('ggml.dll', 'ggml_backend_load_all');
  Pointer(Functions.LoadBackendsFrom) := BindBeside('ggml.dll', 'ggml_backend_load_all_from_path');
  Result := Missing = '';
  If Not Result Then
    Begin
      Reason := 'The file ' + Loaded.FileName + ' is not a usable whisper.cpp library: it has no function ' + Missing + '.';
      Exit;
    End;
  FoundVersion := Functions.GetVersion();
  Result := FoundVersion = WhisperVersion;
  {$IFDEF DARWIN}
  Result := Result Or (FoundVersion = MacWhisperVersion);
  {$ENDIF}
  If Result Then
    LoadBackends(Loaded.FileName)
  Else
    Reason := 'This version of whisper.cpp cannot be used: ' + FoundVersion + '. Version ' + WhisperVersion + ' is needed.';
End;

Function TSpeechCorrectorWhisper.Load: Boolean;
Var
  Params: PWhisperContextParams;
  Reason, ModelName: String;
Begin
  Result := Assigned(Context);
  If Result Then
    Exit;
  SetLastError('');
  If BindFunctions(Reason) And CheckModelFile(Options.CorrectorModel, Reason) Then
    Begin
      Functions.SetLog(@IgnoreLog, Nil);
      ModelName := ExpandFileName(Trim(Options.CorrectorModel));
      Reason := 'whisper.cpp could not load the model ' + ModelName + '. It may be damaged.';
      Params := Functions.DefaultContextParams();
      If Assigned(Params) Then
        Try
          { macOS compiles whisper.cpp's code for the graphics card by the rules of the SDK named in this program. Free Pascal names an
            old one on Intel, and then it does not compile. So the processor is used there, and wherever the graphics card fails. }
          {$IF DEFINED(DARWIN) AND DEFINED(CPUX86_64)}
          Params^.UseGpu := False;
          {$ENDIF}
          Context := Functions.NewContext(PAnsiChar(ModelName), Params^);
          If (Not Assigned(Context)) And Params^.UseGpu Then
            Begin
              Params^.UseGpu := False;
              Context := Functions.NewContext(PAnsiChar(ModelName), Params^);
            End;
        Finally
          Functions.FreeContextParams(Params);
        End;
    End;
  Result := Assigned(Context);
  If Not Result Then
    SetLastError(Reason);
End;

Function TSpeechCorrectorWhisper.Recognise(Const Samples: TSpeechSamples; SampleRate: Integer; Out SpokenText: String): Boolean;
Var
  Params: PWhisperFullParams;
  Converted: TSpeechSamples;
  Language, Prompt: String;
  Index: Integer;
Begin
  SpokenText := '';
  Result := Length(Samples) = 0;
  If Result Then
    Exit;
  Converted := Copy(ResampleSpeech(Samples, SampleRate, WhisperSampleRate));
  { Dynamic arrays are filled with zeros, which is silence. }
  If Length(Converted) < ShortestSamples Then
    SetLength(Converted, ShortestSamples);
  { Whisper knows en, but not en-GB. }
  Language := LowerCase(Options.Language.Split(['-', '_'])[0]);
  If Functions.LanguageId(PAnsiChar(Language)) < 0 Then
    Language := 'auto';
  Prompt := Trim(Options.ExpectedWords);
  Params := Functions.DefaultFullParams(GreedyStrategy);
  If Assigned(Params) Then
    Try
      Params^.ThreadCount := CorrectionThreadCount;
      Params^.NoContext := True;
      Params^.NoTimestamps := True;
      Params^.SuppressNonSpeech := True;
      Params^.PrintProgress := False;
      Params^.PrintRealtime := False;
      Params^.PrintTimestamps := False;
      Params^.PrintSpecial := False;
      Params^.Language := PAnsiChar(Language);
      If Prompt <> '' Then
        Params^.InitialPrompt := PAnsiChar(Prompt);
      Index := Ceil(Length(Converted) / WhisperSampleRate * StepsPerSecond) + SpareSteps;
      If Index < FullWindow Then
        Params^.AudioContext := Max(SmallestWindow, Index);
      Params^.AbortCheck.Routine := @IsAborted;
      Params^.AbortCheck.UserData := Self;
      Result := Functions.Run(Context, Params^, @Converted[0], Length(Converted)) = 0;
    Finally
      Functions.FreeFullParams(Params);
    End;
  If Not Result Then
    Begin
      SetLastError('The second pass failed. whisper.cpp reported an error.');
      Exit;
    End;
  For Index := 0 To Functions.SegmentCount(Context) - 1 Do
    SpokenText := SpokenText + Functions.GetSegmentText(Context, Index);
  SpokenText := StripSoundNotes(SpokenText);
End;

Initialization

InitCriticalSection(BackendLock);
RegisterSpeechCorrector(TSpeechCorrectorWhisper);

Finalization

DoneCriticalSection(BackendLock);

End.
