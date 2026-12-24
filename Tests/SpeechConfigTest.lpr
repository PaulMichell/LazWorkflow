Program SpeechConfigTest;

{ Saved speech options (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Classes, SysUtils, fpjson, jsonparser, WorkflowSettings, SpeechEngine, SpeechConfig;

Const
  OtherSections = '{"assistant":{"model":"grok","count":3},"spell":{"engine":"auto","list":[1,2]},"plain":5}';

Var
  FailureCount: Integer;

Procedure Check(Const Note: String; Passed: Boolean);
Begin
  If Passed Then
    WriteLn('ok   ', Note)
  Else
    Begin
      WriteLn('FAIL ', Note);
      Inc(FailureCount);
    End;
End;

Procedure WriteDocument(Const DocumentText: String);
Var
  Lines: TStringList;
Begin
  Lines := TStringList.Create;
  Try
    Lines.Text := DocumentText;
    Lines.SaveToFile(WorkflowSettingsPath);
  Finally
    Lines.Free;
  End;
End;

Function ReadDocument: String;
Var
  Lines: TStringList;
Begin
  Lines := TStringList.Create;
  Try
    Lines.LoadFromFile(WorkflowSettingsPath);
    Result := Trim(Lines.Text);
  Finally
    Lines.Free;
  End;
End;

{ The document without its speech section, in a form that can be compared. }
Function OtherText(Const DocumentText: String): String;
Var
  Data: TJSONData;
Begin
  Data := GetJSON(DocumentText);
  Try
    If Assigned(TJSONObject(Data).Find('speech')) Then
      TJSONObject(Data).Delete('speech');
    Result := Data.AsJSON;
  Finally
    Data.Free;
  End;
End;

Function SameSettings(Const First, Second: TSpeechSettings): Boolean;
Begin
  Result := (First.EngineText = Second.EngineText) And (First.Language = Second.Language) And
    (First.EngineLibrary = Second.EngineLibrary) And (First.CaptureLibrary = Second.CaptureLibrary) And
    (First.ModelFolder = Second.ModelFolder) And (First.InputDevice = Second.InputDevice);
End;

Procedure CheckDefaults;
Var
  Settings: TSpeechSettings;
  Kind: TSpeechEngineKind;
  Options: TSpeechEngineOptions;
  Reason: String;
Begin
  Settings := ReadSpeechSettings;
  Check('defaults without a file', (Settings.EngineText = 'vosk') And (Settings.Language = 'en-GB') And (Settings.ModelFolder = '') And
    (Settings.InputDevice = '') And Not FileExists(WorkflowSettingsPath));
  Check('defaults resolve', ResolveSpeechSettings(Settings, Kind, Options, Reason) And (Kind = spkVosk) And (Reason = ''));
  Check('the default model folder is speech in the settings directory',
    (Options.ModelFolder = WorkflowSettingsDirectory + 'speech') And (Options.SpeechFolder = Options.ModelFolder));
  Check('Vosk is registered', Assigned(FindSpeechEngine(spkVosk, Reason)));
End;

Procedure CheckRoundTrip;
Var
  Settings: TSpeechSettings;
  Kind: TSpeechEngineKind;
  Options: TSpeechEngineOptions;
  ErrorText: String;
Begin
  WriteDocument(OtherSections);
  Settings.EngineText := 'windows';
  Settings.Language := 'cy-GB';
  Settings.EngineLibrary := '/opt/a folder/libvosk.so';
  Settings.CaptureLibrary := '/opt/libportaudio.so.2';
  Settings.ModelFolder := '/opt/modèle';
  Settings.InputDevice := 'USB "Mic" £1';
  Check('save', WriteSpeechSettings(Settings, ErrorText) And (ErrorText = ''));
  Check('every option is read back', SameSettings(ReadSpeechSettings, Settings));
  Check('other sections are unchanged', OtherText(ReadDocument) = OtherText(OtherSections));
  ResolveSpeechSettings(ReadSpeechSettings, Kind, Options, ErrorText);
  Check('every option reaches the engine', (Kind = spkWindows) And (Options.Language = Settings.Language) And
    (Options.EngineLibrary = Settings.EngineLibrary) And (Options.CaptureLibrary = Settings.CaptureLibrary) And
    (Options.ModelFolder = Settings.ModelFolder) And (Options.InputDevice = Settings.InputDevice) And
    (Options.SpeechFolder = DefaultSpeechFolder));
  Check('save defaults over them', WriteSpeechSettings(DefaultSpeechSettings, ErrorText) And
    SameSettings(ReadSpeechSettings, DefaultSpeechSettings));
End;

Procedure CheckOddContent;
Var
  Settings: TSpeechSettings;
  Kind: TSpeechEngineKind;
  Options: TSpeechEngineOptions;
  ErrorText: String;
Begin
  WriteDocument('{"speech":{"engine":"future","language":7,"modelFolder":null,"newer":{"kept":true}}}');
  Settings := ReadSpeechSettings;
  Check('values that are not text give defaults', (Settings.Language = 'en-GB') And (Settings.ModelFolder = ''));
  Check('an unknown engine is reported', (Not ResolveSpeechSettings(Settings, Kind, Options, ErrorText)) And (Kind = spkNone) And
    (Pos('future', ErrorText) > 0));
  Check('an unknown engine and an unknown key are kept', WriteSpeechSettings(Settings, ErrorText) And
    (ReadSpeechSettings.EngineText = 'future') And (Pos('"newer"', ReadDocument) > 0));
  WriteDocument('not json');
  Check('a damaged file gives defaults', SameSettings(ReadSpeechSettings, DefaultSpeechSettings));
  Check('a damaged file is not overwritten', (Not WriteSpeechSettings(Settings, ErrorText)) And (ErrorText <> '') And
    (ReadDocument = 'not json'));
End;

Var
  Root: String;
  Guid: TGuid;
Begin
  CreateGUID(Guid);
  Root := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-speech-config-' + GUIDToString(Guid);
  ForceDirectories(Root);
  SetWorkflowSettingsDirectory(Root);
  Try
    CheckDefaults;
    CheckRoundTrip;
    CheckOddContent;
  Finally
    DeleteFile(WorkflowSettingsPath);
    DeleteFile(WorkflowSettingsPath + '.lock');
    SetWorkflowSettingsDirectory('');
    RemoveDir(Root);
  End;
  If FailureCount > 0 Then
    Begin
      WriteLn(FailureCount, ' failures');
      Halt(1);
    End;
  WriteLn('ok   speech config');
End.
