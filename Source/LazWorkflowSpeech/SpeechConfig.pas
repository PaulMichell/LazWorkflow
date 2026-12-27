Unit SpeechConfig;

{ Saved speech input options, kept in the speech section of LazWorkflow.json (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SpeechEngine;

Type
  { For one second-pass recogniser. Each keeps its own, so that changing between them loses nothing. }
  TSpeechCorrectorSettings = Record
    LibraryPath: String;
    ModelName: String; { in the speech folder }
    ModelPath: String; { replaces the name when it is given }
  End;

  { As saved. An empty path or device means the default. }
  TSpeechSettings = Record
    { Text, not a kind: an engine saved on another platform, or by a newer version, is kept and reported. }
    EngineText: String;
    Language: String;
    EngineLibrary: String;
    CaptureLibrary: String;
    ModelName: String; { of the Vosk model in the speech folder; empty means the only one there }
    ModelFolder: String; { replaces the name when it is given }
    InputDevice: String;
    CorrectorText: String;
    Correctors: Array[scoSherpa..scoWhisper] Of TSpeechCorrectorSettings;
    ExpectedWords: String;
  End;

Const
  DefaultSpeechLanguage = 'en-GB';
  { Used when no name is saved and there are several models. Before the name could be saved, this was the one installed. }
  DefaultVoskModel = 'vosk-model-small-en-us-0.15';

Function DefaultSpeechSettings: TSpeechSettings;
/// Where libraries and models are looked for, and the default model folder. Empty until the settings directory is set.
Function DefaultSpeechFolder: String;
/// Gives the default for anything that is missing or is not text.
Function ReadSpeechSettings: TSpeechSettings;
Function WriteSpeechSettings(Const Settings: TSpeechSettings; Out ErrorText: String): Boolean;
/// What a speech session needs. False and a reason when the saved engine or second pass is not known. No other is substituted.
Function ResolveSpeechSettings(Const Settings: TSpeechSettings; Out Kind: TSpeechEngineKind; Out Options: TSpeechEngineOptions;
  Out Reason: String): Boolean;

Implementation

{ SpeechEngineVosk also registers itself. }
Uses
  SysUtils, fpjson, WorkflowSettings, SpeechEngineVosk, SpeechCorrection;

Const
  SpeechSection = 'speech';
  EngineKey = 'engine';
  LanguageKey = 'language';
  EngineLibraryKey = 'engineLibrary';
  CaptureLibraryKey = 'captureLibrary';
  ModelNameKey = 'model';
  ModelFolderKey = 'modelFolder';
  InputDeviceKey = 'inputDevice';
  CorrectorKey = 'secondPass';
  ExpectedWordsKey = 'expectedWords';
  { Each is followed by one of the three below it. }
  CorrectorKeys: Array[scoSherpa..scoWhisper] Of String = ('sherpa', 'whisper');
  LibraryKeyEnd = 'Library';
  ModelNameKeyEnd = 'Model';
  ModelPathKeyEnd = 'ModelPath';

Function DefaultSpeechSettings: TSpeechSettings;
Begin
  Result := Default(TSpeechSettings);
  Result.EngineText := SpeechEngineKindToText(DefaultSpeechEngineKind);
  Result.Language := DefaultSpeechLanguage;
  Result.CorrectorText := SpeechCorrectorKindToText(scoNone);
End;

Function DefaultSpeechFolder: String;
Begin
  Result := WorkflowSettingsDirectory;
  If Result <> '' Then
    Result := Result + 'speech';
End;

Function ReadSpeechSettings: TSpeechSettings;
Var
  Section: TJSONObject;
  Corrector: TSpeechCorrectorKind;

  Function ReadText(Const Key, DefaultText: String): String;
  Var
    Field: TJSONData;
  Begin
    Result := '';
    Field := Section.Find(Key);
    If Field Is TJSONString Then
      Result := Trim(Field.AsString);
    If Result = '' Then
      Result := DefaultText;
  End;

Begin
  Result := DefaultSpeechSettings;
  Section := ReadWorkflowSection(SpeechSection);
  If Not Assigned(Section) Then
    Exit;
  Try
    Result.EngineText := ReadText(EngineKey, Result.EngineText);
    Result.Language := ReadText(LanguageKey, Result.Language);
    Result.EngineLibrary := ReadText(EngineLibraryKey, '');
    Result.CaptureLibrary := ReadText(CaptureLibraryKey, '');
    Result.ModelName := ReadText(ModelNameKey, '');
    Result.ModelFolder := ReadText(ModelFolderKey, '');
    Result.InputDevice := ReadText(InputDeviceKey, '');
    Result.CorrectorText := ReadText(CorrectorKey, Result.CorrectorText);
    For Corrector := Low(Result.Correctors) To High(Result.Correctors) Do
      Begin
        Result.Correctors[Corrector].LibraryPath := ReadText(CorrectorKeys[Corrector] + LibraryKeyEnd, '');
        Result.Correctors[Corrector].ModelName := ReadText(CorrectorKeys[Corrector] + ModelNameKeyEnd, '');
        Result.Correctors[Corrector].ModelPath := ReadText(CorrectorKeys[Corrector] + ModelPathKeyEnd, '');
      End;
    Result.ExpectedWords := ReadText(ExpectedWordsKey, '');
  Finally
    Section.Free;
  End;
End;

Function WriteSpeechSettings(Const Settings: TSpeechSettings; Out ErrorText: String): Boolean;
Var
  Section: TJSONObject;
  Corrector: TSpeechCorrectorKind;
Begin
  { Start from what is there, so that a key of a newer version is kept. }
  Section := ReadWorkflowSection(SpeechSection);
  If Not Assigned(Section) Then
    Section := TJSONObject.Create;
  Try
    Section.Strings[EngineKey] := Trim(Settings.EngineText);
    Section.Strings[LanguageKey] := Trim(Settings.Language);
    Section.Strings[EngineLibraryKey] := Trim(Settings.EngineLibrary);
    Section.Strings[CaptureLibraryKey] := Trim(Settings.CaptureLibrary);
    Section.Strings[ModelNameKey] := Trim(Settings.ModelName);
    Section.Strings[ModelFolderKey] := Trim(Settings.ModelFolder);
    Section.Strings[InputDeviceKey] := Trim(Settings.InputDevice);
    Section.Strings[CorrectorKey] := Trim(Settings.CorrectorText);
    For Corrector := Low(Settings.Correctors) To High(Settings.Correctors) Do
      Begin
        Section.Strings[CorrectorKeys[Corrector] + LibraryKeyEnd] := Trim(Settings.Correctors[Corrector].LibraryPath);
        Section.Strings[CorrectorKeys[Corrector] + ModelNameKeyEnd] := Trim(Settings.Correctors[Corrector].ModelName);
        Section.Strings[CorrectorKeys[Corrector] + ModelPathKeyEnd] := Trim(Settings.Correctors[Corrector].ModelPath);
      End;
    Section.Strings[ExpectedWordsKey] := Trim(Settings.ExpectedWords);
    Result := WriteWorkflowSection(SpeechSection, Section, ErrorText);
  Finally
    Section.Free;
  End;
End;

{ The chosen path, or the chosen name in the speech folder. }
Function ModelLocation(Const ModelPath, ModelName, SpeechFolder: String): String;
Begin
  Result := ModelPath;
  If (Result = '') And (ModelName <> '') And (SpeechFolder <> '') Then
    Result := IncludeTrailingPathDelimiter(SpeechFolder) + ModelName;
End;

Function ResolveSpeechSettings(Const Settings: TSpeechSettings; Out Kind: TSpeechEngineKind; Out Options: TSpeechEngineOptions;
  Out Reason: String): Boolean;
Var
  ModelName, LastFound: String;
Begin
  Options := EmptySpeechEngineOptions;
  Options.Language := Settings.Language;
  If Options.Language = '' Then
    Options.Language := DefaultSpeechLanguage;
  Options.EngineLibrary := Settings.EngineLibrary;
  Options.CaptureLibrary := Settings.CaptureLibrary;
  Options.InputDevice := Settings.InputDevice;
  Options.SpeechFolder := DefaultSpeechFolder;
  Result := TextToSpeechEngineKind(Settings.EngineText, Kind, Reason);
  If Kind = spkSherpa Then
    Begin
      { The library and model of the second pass with sherpa-onnx, so that neither is installed or chosen twice. This engine has no
        second pass, whatever is saved for Vosk. }
      Options.EngineLibrary := Settings.Correctors[scoSherpa].LibraryPath;
      Options.ModelFolder := ModelLocation(Settings.Correctors[scoSherpa].ModelPath, Settings.Correctors[scoSherpa].ModelName,
        Options.SpeechFolder);
      Exit;
    End;
  ModelName := Settings.ModelName;
  If (ModelName = '') And (Options.SpeechFolder <> '') And (CountVoskModels(Options.SpeechFolder, LastFound) > 1) And
    DirectoryExists(ModelLocation('', DefaultVoskModel, Options.SpeechFolder)) Then
    ModelName := DefaultVoskModel;
  Options.ModelFolder := ModelLocation(Settings.ModelFolder, ModelName, Options.SpeechFolder);
  If Options.ModelFolder = '' Then
    Options.ModelFolder := Options.SpeechFolder;
  Result := Result And TextToSpeechCorrectorKind(Settings.CorrectorText, Options.Corrector, Reason);
  If Not Result Or (Options.Corrector = scoNone) Then
    Exit;
  Options.CorrectorLibrary := Settings.Correctors[Options.Corrector].LibraryPath;
  Options.CorrectorModel := ModelLocation(Settings.Correctors[Options.Corrector].ModelPath,
    Settings.Correctors[Options.Corrector].ModelName, Options.SpeechFolder);
  Options.ExpectedWords := Settings.ExpectedWords;
End;

End.
