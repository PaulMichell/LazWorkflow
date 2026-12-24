Program SpeechSettingsFrameTest;

{ The speech settings page with fake engines (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, Classes, SysUtils, WorkflowSettings, SpeechEngine, SpeechCapture, SpeechDictation, SpeechConfig,
  SpeechSettingsFrame;

Type
  TFakeEngine = Class(TSpeechEngine)
  Protected
    Procedure StartSession(SampleRate: Integer); Override;
    Procedure AcceptSamples(Samples: PSmallInt; SampleCount: Integer); Override;
    Procedure FinishSession; Override;
    Procedure CancelSession; Override;
  Public
    Class Function Kind: TSpeechEngineKind; Override;
    Class Function CapturesOwnAudio: Boolean; Override;
    Class Function CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
  End;

  TFakeWindowsEngine = Class(TFakeEngine)
  Public
    Class Function Kind: TSpeechEngineKind; Override;
  End;

  TCountedCapture = Class(TSpeechCapture)
  Public
    Constructor Create(Const NewOptions: TSpeechEngineOptions); Override;
  End;

  TLoadResult = (lrLoads, lrFails, lrRaises);

Var
  FailureCount: Integer;
  Checks, Loads, Captures: Integer;
  WorkedOnMainThread: Boolean;
  LoadResult: TLoadResult;
  HoldLoad: Boolean;
  LoadStarted, ReleaseLoad: PRTLEvent;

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

{$PUSH}{$HINTS OFF}
Procedure TFakeEngine.StartSession(SampleRate: Integer);
Begin
End;

Procedure TFakeEngine.AcceptSamples(Samples: PSmallInt; SampleCount: Integer);
Begin
End;

Procedure TFakeEngine.FinishSession;
Begin
End;

Procedure TFakeEngine.CancelSession;
Begin
End;
{$POP}

Class Function TFakeEngine.Kind: TSpeechEngineKind;
Begin
  Result := spkVosk;
End;

Class Function TFakeEngine.CapturesOwnAudio: Boolean;
Begin
  { So that the result does not depend on whether PortAudio is installed. }
  Result := True;
End;

Class Function TFakeEngine.CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Begin
  InterlockedIncrement(Checks);
  If GetCurrentThreadId = MainThreadID Then
    WorkedOnMainThread := True;
  Result := EngineOptions.EngineLibrary <> 'missing';
  Reason := '';
  If Not Result Then
    Reason := 'The fake library is missing.';
End;

Function TFakeEngine.Load: Boolean;
Begin
  InterlockedIncrement(Loads);
  If GetCurrentThreadId = MainThreadID Then
    WorkedOnMainThread := True;
  If HoldLoad Then
    Begin
      RTLEventSetEvent(LoadStarted);
      RTLEventWaitFor(ReleaseLoad);
    End;
  If LoadResult = lrRaises Then
    Raise Exception.Create('The fake load raised.');
  Result := LoadResult = lrLoads;
  If Not Result Then
    SetLastError('The fake model is damaged.');
End;

Class Function TFakeWindowsEngine.Kind: TSpeechEngineKind;
Begin
  Result := spkWindows;
End;

Constructor TCountedCapture.Create(Const NewOptions: TSpeechEngineOptions);
Begin
  InterlockedIncrement(Captures);
  Inherited Create(NewOptions);
End;

{ Runs queued results until the state is final. }
Function FinalState(Frame: TSpeechSettingsFrame): String;
Var
  Deadline: QWord;
Begin
  Deadline := GetTickCount64 + 5000;
  Repeat
    Application.ProcessMessages;
    CheckSynchronize(5);
    Result := Frame.StatusLabel.Caption;
  Until ((Result <> 'Checking…') And (Result <> DictationLoadingMessage)) Or (GetTickCount64 > Deadline);
End;

Function NewFrame(Host: TForm): TSpeechSettingsFrame;
Begin
  Result := TSpeechSettingsFrame.Create(Nil);
  Result.Parent := Host;
  Result.LoadFromConfig;
End;

Procedure CheckOpening(Host: TForm);
Var
  Frame: TSpeechSettingsFrame;
  FirstChecks: Integer;
Begin
  Frame := NewFrame(Host);
  Try
    Check('opening shows that the engine was found', Pos('Vosk was found', FinalState(Frame)) = 1);
    Check('opening loads no model and creates no capture', (Loads = 0) And (Captures = 0));
    Check('Vosk is first, then the native engine', (Frame.EngineCombo.Items.Count = 2) And (Frame.EngineCombo.Items[0] = 'Vosk') And
      (Frame.EngineCombo.ItemIndex = 0));
    Check('the defaults are shown', (Frame.LanguageCombo.Text = 'en-GB') And (Frame.ModelFolderEdit.TextHint = DefaultSpeechFolder));
    Check('Vosk fields are enabled', Frame.EngineLibraryEdit.Enabled And Frame.CaptureLibraryEdit.Enabled And Frame.ModelFolderEdit.Enabled);
    FirstChecks := Checks;
    Frame.LoadFromConfig;
    Frame.OptionEditingDone(Nil);
    FinalState(Frame);
    Check('unchanged settings are not checked again', Checks = FirstChecks);
    Frame.EngineLibraryEdit.Text := 'missing';
    Frame.OptionEditingDone(Nil);
    Check('a missing file gives its reason', FinalState(Frame) = 'The fake library is missing.');
    Frame.EngineCombo.ItemIndex := 1;
    Frame.EngineComboChange(Nil);
    Check('library and model fields are for Vosk only', Not (Frame.EngineLibraryEdit.Enabled Or Frame.CaptureLibraryEdit.Enabled Or
      Frame.ModelFolderEdit.Enabled));
    FinalState(Frame);
  Finally
    Frame.Free;
  End;
End;

Procedure CheckSaving(Host: TForm);
Var
  Frame: TSpeechSettingsFrame;
  Settings: TSpeechSettings;
  ErrorText: String;
Begin
  Frame := NewFrame(Host);
  Try
    Frame.EngineCombo.ItemIndex := 1;
    Frame.LanguageCombo.Text := 'en-US';
    Frame.EngineLibraryEdit.Text := ' /a/libvosk.so ';
    Frame.CaptureLibraryEdit.Text := '/a/libportaudio.so.2';
    Frame.ModelFolderEdit.Text := '/a/model';
    Frame.InputDeviceEdit.Text := 'USB Mic';
    Check('save', Frame.SaveToConfig(ErrorText) And (ErrorText = ''));
  Finally
    Frame.Free;
  End;
  Frame := NewFrame(Host);
  Try
    Settings := Frame.SettingsFromControls;
    Check('a new page shows the saved settings', (Settings.EngineText = 'windows') And (Settings.Language = 'en-US') And
      (Settings.EngineLibrary = '/a/libvosk.so') And (Settings.CaptureLibrary = '/a/libportaudio.so.2') And
      (Settings.ModelFolder = '/a/model') And (Settings.InputDevice = 'USB Mic'));
    Settings.EngineText := 'macos';
    Frame.SettingsToControls(Settings);
    Check('an engine of another platform is shown and explained', (Frame.EngineCombo.Items.Count = 3) And
      (Pos('not available on this platform', FinalState(Frame)) > 0));
    Settings.EngineText := 'future';
    Frame.SettingsToControls(Settings);
    Check('an unknown engine is explained and kept', (Pos('"future"', FinalState(Frame)) > 0) And
      (Frame.SettingsFromControls.EngineText = 'future'));
    Frame.SettingsToControls(DefaultSpeechSettings);
    Check('save the defaults again', Frame.SaveToConfig(ErrorText));
  Finally
    Frame.Free;
  End;
End;

Procedure CheckTesting(Host: TForm);
Var
  Frame: TSpeechSettingsFrame;
  Started: QWord;
Begin
  Loads := 0;
  Frame := NewFrame(Host);
  Try
    FinalState(Frame);
    Frame.TestAction.Execute;
    Check('Test is disabled while it runs', (Not Frame.TestAction.Enabled) And (Frame.StatusLabel.Caption = DictationLoadingMessage));
    Check('Test loads the engine once', (FinalState(Frame) = 'Vosk loaded correctly.') And (Loads = 1) And Frame.TestAction.Enabled);
    LoadResult := lrFails;
    Frame.TestAction.Execute;
    Check('a failed load gives its reason', FinalState(Frame) = 'The fake model is damaged.');
    LoadResult := lrRaises;
    Frame.TestAction.Execute;
    Check('an exception gives its message', FinalState(Frame) = 'The fake load raised.');
    LoadResult := lrLoads;
    HoldLoad := True;
    Frame.TestAction.Execute;
    RTLEventWaitFor(LoadStarted);
  Finally
    Started := GetTickCount64;
    Frame.Free;
  End;
  Check('closing does not wait for a load', GetTickCount64 - Started < 1000);
  { The result of the abandoned load arrives while there is no frame. }
  HoldLoad := False;
  RTLEventSetEvent(ReleaseLoad);
  For Started := 1 To 20 Do
    Begin
      Application.ProcessMessages;
      CheckSynchronize(5);
    End;
  Check('no engine work ran on the main thread', Not WorkedOnMainThread);
  Check('no microphone was opened', Captures = 0);
End;

Var
  Root: String;
  Guid: TGuid;
  Host: TForm;
Begin
  Application.Initialize;
  CreateGUID(Guid);
  Root := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-speech-frame-' + GUIDToString(Guid);
  ForceDirectories(Root);
  SetWorkflowSettingsDirectory(Root);
  LoadStarted := RTLEventCreate;
  ReleaseLoad := RTLEventCreate;
  SpeechCaptureClass := TCountedCapture;
  RegisterSpeechEngine(TFakeWindowsEngine);
  RegisterSpeechEngine(TFakeEngine);
  Host := TForm.CreateNew(Nil);
  Try
    CheckOpening(Host);
    CheckSaving(Host);
    CheckTesting(Host);
  Finally
    Host.Free;
    DeleteFile(WorkflowSettingsPath);
    DeleteFile(WorkflowSettingsPath + '.lock');
    SetWorkflowSettingsDirectory('');
    RemoveDir(Root);
    RTLEventDestroy(LoadStarted);
    RTLEventDestroy(ReleaseLoad);
  End;
  If FailureCount > 0 Then
    Begin
      WriteLn(FailureCount, ' failures');
      Halt(1);
    End;
  WriteLn('ok   speech settings frame');
End.
