Unit SpeechEngineVosk;

{ Speech recognition on this computer with Vosk (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils, ctypes, SpeechEngine, SpeechLibrary;

Type
  TVoskTextFunction = Function(Recognizer: Pointer): PAnsiChar; CDecl;
  TVoskFreeProcedure = Procedure(Handle: Pointer); CDecl;

  { The Vosk functions used here, as in vosk_api.h. A test supplies its own. }
  TVoskFunctions = Record
    SetLogLevel: Procedure(LogLevel: cint); CDecl;
    NewModel: Function(ModelPath: PAnsiChar): Pointer; CDecl;
    FreeModel: TVoskFreeProcedure;
    NewRecognizer: Function(Model: Pointer; SampleRate: cfloat): Pointer; CDecl;
    FreeRecognizer: TVoskFreeProcedure;
    { The length is in bytes. }
    AcceptWaveform: Function(Recognizer, Data: Pointer; DataLength: cint): cint; CDecl;
    GetResult: TVoskTextFunction;
    GetPartialResult: TVoskTextFunction;
    GetFinalResult: TVoskTextFunction;
  End;

  { The model decides the language, so the language option is not used. The thread that uses this engine must have masked
    floating point exceptions, as the session's worker does. }
  TSpeechEngineVosk = Class(TSpeechEngine)
  Private
    FunctionsBound: Boolean;
    Model: Pointer; { kept until the engine is freed }
    Recognizer: Pointer; { one for each session }
    LastPartial: String;
    Procedure ReleaseRecognizer;
    Function ReadText(TextFunction: TVoskTextFunction; Const FieldName: String; Out SpokenText: String): Boolean;
  Protected
    Functions: TVoskFunctions;
    Function FindLibrary: TSpeechLibrary; Virtual;
    /// Fills in Functions. Called until it succeeds.
    Function BindFunctions(Out Reason: String): Boolean; Virtual;
    Procedure StartSession(SampleRate: Integer); Override;
    Procedure AcceptSamples(Samples: PSmallInt; SampleCount: Integer); Override;
    Procedure FinishSession; Override;
    Procedure CancelSession; Override;
  Public
    Destructor Destroy; Override;
    Class Function Kind: TSpeechEngineKind; Override;
    /// Loads the library, but no model.
    Class Function CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
  End;

/// The folder to give to Vosk: the chosen folder, or the only model inside it. The speech folder is used when none is chosen.
Function FindVoskModel(Const ModelFolder, SpeechFolder: String; Out FoundFolder, Reason: String): Boolean;

/// One when the folder itself is a model, otherwise the number of models inside it. They need not be complete. LastFound ends with a
/// path delimiter, and is empty when there are none.
Function CountVoskModels(Const Folder: String; Out LastFound: String): Integer;

/// The names of the models inside a folder, sorted.
Function ListVoskModels(Const Folder: String): TStringArray;

/// Reads one text field of a Vosk result. False when it is not a JSON object with that field as text.
Function ParseVoskText(Const ResultText, FieldName: String; Out SpokenText: String): Boolean;

Implementation

Uses
  Classes, Math, fpjson, jsonparser, jsonscanner, SpeechDictation;

Const
  { Vosk writes its progress to the console unless told not to. }
  NoLogging = -1;

Function ParseVoskText(Const ResultText, FieldName: String; Out SpokenText: String): Boolean;
Var
  Parser: TJSONParser;
  Data, Field: TJSONData;
Begin
  Result := False;
  SpokenText := '';
  Data := Nil;
  Try
    Parser := TJSONParser.Create(ResultText, [joUTF8, joStrict]);
    Try
      Data := Parser.Parse;
    Finally
      Parser.Free;
    End;
    If Data Is TJSONObject Then
      Begin
        Field := TJSONObject(Data).Find(FieldName);
        Result := Field Is TJSONString;
        If Result Then
          SpokenText := Field.AsString;
      End;
  Except
    On Exception Do
      Result := False;
  End;
  Data.Free;
End;

{ Older models have every file in one folder. Newer ones have subfolders. }
Function IsFlatModel(Const Folder: String): Boolean;
Begin
  Result := FileExists(Folder + 'final.mdl');
End;

Function IsModel(Const Folder: String): Boolean;
Begin
  Result := IsFlatModel(Folder) Or DirectoryExists(Folder + 'am');
End;

{ The first required file that a model lacks, or empty. These are the files that Vosk itself insists on. }
Function MissingModelFile(Const Folder: String): String;
Var
  GraphFolder: String;

  Function Lacks(Const FileName: String): Boolean;
  Begin
    Result := Not FileExists(Folder + SetDirSeparators(FileName));
    If Result Then
      MissingModelFile := Folder + SetDirSeparators(FileName);
  End;

Begin
  Result := '';
  If IsFlatModel(Folder) Then
    Begin
      GraphFolder := '';
      If Lacks('mfcc.conf') Then
        Exit;
    End
  Else
    Begin
      GraphFolder := 'graph/';
      If Lacks('am/final.mdl') Or Lacks('conf/mfcc.conf') Or Lacks('conf/model.conf') Then
        Exit;
    End;
  { A large model has one whole graph. A small one has it in two parts. }
  If Not FileExists(Folder + SetDirSeparators(GraphFolder + 'HCLG.fst')) Then
    If Not Lacks(GraphFolder + 'HCLr.fst') Then
      Lacks(GraphFolder + 'Gr.fst');
End;

Function CountVoskModels(Const Folder: String; Out LastFound: String): Integer;
Var
  Parent: String;
  Search: TSearchRec;
Begin
  Result := 0;
  LastFound := '';
  Parent := IncludeTrailingPathDelimiter(Folder);
  If IsModel(Parent) Then
    Begin
      LastFound := Parent;
      Result := 1;
    End
  Else If FindFirst(Parent + AllFilesMask, faDirectory, Search) = 0 Then
    Try
      Repeat
        If (Search.Name <> '.') And (Search.Name <> '..') And IsModel(Parent + Search.Name + PathDelim) Then
          Begin
            Inc(Result);
            LastFound := Parent + Search.Name + PathDelim;
          End;
      Until FindNext(Search) <> 0;
    Finally
      FindClose(Search);
    End;
End;

Function ListVoskModels(Const Folder: String): TStringArray;
Var
  Parent: String;
  Search: TSearchRec;
  Names: TStringList;
Begin
  Result := Nil;
  Parent := IncludeTrailingPathDelimiter(Folder);
  If FindFirst(Parent + AllFilesMask, faDirectory, Search) <> 0 Then
    Exit;
  Names := TStringList.Create;
  Try
    Repeat
      If (Search.Name <> '.') And (Search.Name <> '..') And IsModel(Parent + Search.Name + PathDelim) Then
        Names.Add(Search.Name);
    Until FindNext(Search) <> 0;
    Names.Sort;
    Result := Names.ToStringArray;
  Finally
    FindClose(Search);
    Names.Free;
  End;
End;

Function FindVoskModel(Const ModelFolder, SpeechFolder: String; Out FoundFolder, Reason: String): Boolean;
Var
  Folder, Candidate, MissingFile: String;
  ModelCount: Integer;
Begin
  Result := False;
  FoundFolder := '';
  Reason := '';
  Folder := Trim(ModelFolder);
  If Folder = '' Then
    Folder := Trim(SpeechFolder);
  If Folder = '' Then
    Begin
      Reason := 'No speech model is chosen. Choose the model folder in Settings.';
      Exit;
    End;
  Folder := IncludeTrailingPathDelimiter(ExpandFileName(Folder));
  If Not DirectoryExists(Folder) Then
    Begin
      Reason := 'The speech model folder was not found: ' + Folder + '. Install a Vosk model there, or choose another folder in Settings.';
      Exit;
    End;
  ModelCount := CountVoskModels(Folder, Candidate);
  If ModelCount > 1 Then
    Begin
      Reason := 'There are several speech models in ' + Folder + '. Choose the folder of one of them in Settings.';
      Exit;
    End;
  { Without a model, the reason names the first file that is missing from the folder itself. }
  If ModelCount = 0 Then
    Candidate := Folder;
  MissingFile := MissingModelFile(Candidate);
  Result := MissingFile = '';
  If Result Then
    FoundFolder := ExcludeTrailingPathDelimiter(Candidate)
  Else
    Reason := 'The speech model is not complete. This file is missing: ' + MissingFile + '. Install the Vosk model again, or choose ' +
      'another folder in Settings.';
End;

Class Function TSpeechEngineVosk.Kind: TSpeechEngineKind;
Begin
  Result := spkVosk;
End;

Class Function TSpeechEngineVosk.CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Var
  Loaded: TSpeechLibrary;
  OldMask: TFPUExceptionMask;
  FoundFolder: String;
Begin
  { The library runs code of its own as it loads. This may be the main thread, where the traps must come back afterwards. }
  OldMask := GetExceptionMask;
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  Try
    Loaded := LoadSpeechLibrary(slkVosk, EngineOptions.EngineLibrary, EngineOptions.SpeechFolder);
  Finally
    ClearExceptions(False);
    SetExceptionMask(OldMask);
  End;
  Reason := Loaded.Reason;
  Result := Loaded.State = slsLoaded;
  If Result Then
    Result := FindVoskModel(EngineOptions.ModelFolder, EngineOptions.SpeechFolder, FoundFolder, Reason);
End;

Destructor TSpeechEngineVosk.Destroy;
Begin
  ReleaseRecognizer;
  If Assigned(Model) Then
    Functions.FreeModel(Model);
  Model := Nil;
  Inherited Destroy;
End;

Function TSpeechEngineVosk.FindLibrary: TSpeechLibrary;
Begin
  Result := LoadSpeechLibrary(slkVosk, Options.EngineLibrary, Options.SpeechFolder);
End;

Function TSpeechEngineVosk.BindFunctions(Out Reason: String): Boolean;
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
  Pointer(Functions.SetLogLevel) := Bind('vosk_set_log_level');
  Pointer(Functions.NewModel) := Bind('vosk_model_new');
  Pointer(Functions.FreeModel) := Bind('vosk_model_free');
  Pointer(Functions.NewRecognizer) := Bind('vosk_recognizer_new');
  Pointer(Functions.FreeRecognizer) := Bind('vosk_recognizer_free');
  Pointer(Functions.AcceptWaveform) := Bind('vosk_recognizer_accept_waveform');
  Pointer(Functions.GetResult) := Bind('vosk_recognizer_result');
  Pointer(Functions.GetPartialResult) := Bind('vosk_recognizer_partial_result');
  Pointer(Functions.GetFinalResult) := Bind('vosk_recognizer_final_result');
  Result := Missing = '';
  If Not Result Then
    Reason := 'The file ' + Loaded.FileName + ' is not a usable Vosk library: it has no function ' + Missing + '.';
End;

Function TSpeechEngineVosk.Load: Boolean;
Var
  FoundFolder, Reason: String;
  PathBytes: RawByteString;
  PathIsUsable: Boolean;
Begin
  Result := Assigned(Model);
  If Result Then
    Exit;
  SetLastError('');
  If Not FunctionsBound Then
    FunctionsBound := BindFunctions(Reason);
  If FunctionsBound And FindVoskModel(Options.ModelFolder, Options.SpeechFolder, FoundFolder, Reason) Then
    Begin
      Functions.SetLogLevel(NoLogging);
      PathIsUsable := NativePathBytes(FoundFolder, PathBytes);
      If PathIsUsable Then
        Model := Functions.NewModel(PAnsiChar(PathBytes));
      Result := Assigned(Model);
      If PathIsUsable Then
        Reason := 'Vosk could not load the speech model in ' + FoundFolder + '. It may be damaged, or made for another version of Vosk.'
      Else
        Reason := 'Vosk cannot open the speech model in ' + FoundFolder + ', because of the letters in that path. Move the model to a ' +
          'folder with a plain English path, and choose that folder in Settings.';
    End;
  If Not Result Then
    SetLastError(Reason);
End;

Procedure TSpeechEngineVosk.ReleaseRecognizer;
Begin
  If Assigned(Recognizer) Then
    Functions.FreeRecognizer(Recognizer);
  Recognizer := Nil;
  LastPartial := '';
End;

Function TSpeechEngineVosk.ReadText(TextFunction: TVoskTextFunction; Const FieldName: String; Out SpokenText: String): Boolean;
Var
  ResultText: String;
Begin
  { Vosk owns the characters, and only until its next call. The assignment copies them. }
  ResultText := TextFunction(Recognizer);
  Result := ParseVoskText(ResultText, FieldName, SpokenText);
  If Result Then
    Exit;
  { The reason must not quote the result, because it may hold what was said. }
  ReleaseRecognizer;
  DoFailure(DictationFailedMessage + ' Vosk gave a result that could not be read.');
End;

Procedure TSpeechEngineVosk.StartSession(SampleRate: Integer);
Begin
  ReleaseRecognizer;
  If Assigned(Model) Then
    Recognizer := Functions.NewRecognizer(Model, SampleRate);
  If Not Assigned(Recognizer) Then
    DoFailure(DictationFailedMessage + ' Vosk could not start at ' + IntToStr(SampleRate) + ' Hz.');
End;

Procedure TSpeechEngineVosk.AcceptSamples(Samples: PSmallInt; SampleCount: Integer);
Var
  Code: cint;
  SpokenText: String;
Begin
  Code := Functions.AcceptWaveform(Recognizer, Samples, SampleCount * SizeOf(SmallInt));
  If Code < 0 Then
    Begin
      ReleaseRecognizer;
      DoFailure(DictationFailedMessage + ' Vosk reported an error.');
    End
  Else If Code > 0 Then
    Begin
      { An empty final is passed on, because it withdraws the partial text before it. }
      If Not ReadText(Functions.GetResult, 'text', SpokenText) Then
        Exit;
      LastPartial := '';
      DoSegmentFinal(SpokenText);
    End
  Else If ReadText(Functions.GetPartialResult, 'partial', SpokenText) And (SpokenText <> LastPartial) Then
    Begin
      LastPartial := SpokenText;
      DoPartial(SpokenText);
    End;
End;

Procedure TSpeechEngineVosk.FinishSession;
Var
  SpokenText: String;
Begin
  If Not ReadText(Functions.GetFinalResult, 'text', SpokenText) Then
    Exit;
  ReleaseRecognizer;
  DoSegmentFinal(SpokenText);
  DoSessionEnded;
End;

Procedure TSpeechEngineVosk.CancelSession;
Begin
  ReleaseRecognizer;
End;

Initialization

RegisterSpeechEngine(TSpeechEngineVosk);

End.
