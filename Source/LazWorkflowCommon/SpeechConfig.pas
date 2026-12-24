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
  { As saved. An empty path or device means the default. }
  TSpeechSettings = Record
    { Text, not a kind: an engine saved on another platform, or by a newer version, is kept and reported. }
    EngineText: String;
    Language: String;
    EngineLibrary: String;
    CaptureLibrary: String;
    ModelFolder: String;
    InputDevice: String;
  End;

Const
  DefaultSpeechLanguage = 'en-GB';

Function DefaultSpeechSettings: TSpeechSettings;
/// Where libraries and models are looked for, and the default model folder. Empty until the settings directory is set.
Function DefaultSpeechFolder: String;
/// Gives the default for anything that is missing or is not text.
Function ReadSpeechSettings: TSpeechSettings;
Function WriteSpeechSettings(Const Settings: TSpeechSettings; Out ErrorText: String): Boolean;
/// What a speech session needs. False and a reason when the saved engine is not known. No other engine is substituted.
Function ResolveSpeechSettings(Const Settings: TSpeechSettings; Out Kind: TSpeechEngineKind; Out Options: TSpeechEngineOptions;
  Out Reason: String): Boolean;

Implementation

{ SpeechEngineVosk is used only so that it registers itself. }
Uses
  SysUtils, fpjson, WorkflowSettings, SpeechEngineVosk;

Const
  SpeechSection = 'speech';
  EngineKey = 'engine';
  LanguageKey = 'language';
  EngineLibraryKey = 'engineLibrary';
  CaptureLibraryKey = 'captureLibrary';
  ModelFolderKey = 'modelFolder';
  InputDeviceKey = 'inputDevice';

Function DefaultSpeechSettings: TSpeechSettings;
Begin
  Result := Default(TSpeechSettings);
  Result.EngineText := SpeechEngineKindToText(DefaultSpeechEngineKind);
  Result.Language := DefaultSpeechLanguage;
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
    Result.ModelFolder := ReadText(ModelFolderKey, '');
    Result.InputDevice := ReadText(InputDeviceKey, '');
  Finally
    Section.Free;
  End;
End;

Function WriteSpeechSettings(Const Settings: TSpeechSettings; Out ErrorText: String): Boolean;
Var
  Section: TJSONObject;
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
    Section.Strings[ModelFolderKey] := Trim(Settings.ModelFolder);
    Section.Strings[InputDeviceKey] := Trim(Settings.InputDevice);
    Result := WriteWorkflowSection(SpeechSection, Section, ErrorText);
  Finally
    Section.Free;
  End;
End;

Function ResolveSpeechSettings(Const Settings: TSpeechSettings; Out Kind: TSpeechEngineKind; Out Options: TSpeechEngineOptions;
  Out Reason: String): Boolean;
Begin
  Options := EmptySpeechEngineOptions;
  Options.Language := Settings.Language;
  If Options.Language = '' Then
    Options.Language := DefaultSpeechLanguage;
  Options.EngineLibrary := Settings.EngineLibrary;
  Options.CaptureLibrary := Settings.CaptureLibrary;
  Options.InputDevice := Settings.InputDevice;
  Options.SpeechFolder := DefaultSpeechFolder;
  Options.ModelFolder := Settings.ModelFolder;
  If Options.ModelFolder = '' Then
    Options.ModelFolder := Options.SpeechFolder;
  Result := TextToSpeechEngineKind(Settings.EngineText, Kind, Reason);
End;

End.
