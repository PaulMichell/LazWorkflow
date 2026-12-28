Program SpeechSettingsFrameTest;

{ The speech settings page with fake engines (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, Classes, SysUtils, Contnrs, zipper, fpsha256, fphashutils, WorkflowSettings, SpeechEngine, SpeechLibrary, SpeechCapture,
  SpeechDictation, SpeechCorrection, SpeechConfig, SpeechDownloads, SpeechInstaller, SpeechSettingsFrame;

Type
  { Its models are folders with a folder named am, like those of Vosk. }
  TFakeCorrector = Class(TSpeechCorrector)
  Public
    Class Function Kind: TSpeechCorrectorKind; Override;
    Class Function IsModel(Const ModelPath: String): Boolean; Override;
    Class Function CheckAvailable(Const NewOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
    Function Recognise(Const Samples: TSpeechSamples; SampleRate: Integer; Out SpokenText: String): Boolean; Override;
  End;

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
  TDownloadFault = (dfNone, dfDamage, dfHold, dfStall);

Const
  { The items of the engine list. }
  VoskItem = 0;
  SherpaItem = 1;
  WindowsItem = 2;
  LibraryAddress = 'https://example.invalid/library.zip';
  ModelAddress = 'https://example.invalid/model.zip';

Var
  FailureCount: Integer;
  Checks, Loads, Captures: Integer;
  WorkedOnMainThread: Boolean;
  LoadResult: TLoadResult;
  FakeReason: String;
  HoldLoad: Boolean;
  LoadStarted, ReleaseLoad: PRTLEvent;
  { The installation. The faults are set only while no installer reads them, except to end a hold. }
  LibraryArchive, ModelArchive: TBytes;
  DownloadFault: TDownloadFault;
  DownloadStalled, ReleaseDownload: PRTLEvent;
  Fetches, Questions: Integer;
  LastQuestion: String;
  Answer: Boolean;
  VoskInSystem, CaptureIsMissing: Boolean;
  { So that the result does not depend on whether PortAudio is installed. }
  CapturesOwn: Boolean = True;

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

Class Function TFakeCorrector.Kind: TSpeechCorrectorKind;
Begin
  Result := scoSherpa;
End;

Class Function TFakeCorrector.IsModel(Const ModelPath: String): Boolean;
Begin
  Result := DirectoryExists(ModelPath + PathDelim + 'am');
End;

Class Function TFakeCorrector.CheckAvailable(Const NewOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Begin
  If GetCurrentThreadId = MainThreadID Then
    WorkedOnMainThread := True;
  Reason := '';
  Result := IsModel(NewOptions.CorrectorModel);
  If Not Result Then
    Reason := 'The fake second pass has no model.';
End;

Function TFakeCorrector.Load: Boolean;
Begin
  Result := CheckAvailable(Options, FakeReason);
  If Not Result Then
    SetLastError(FakeReason);
End;

{$PUSH}{$HINTS OFF}
Function TFakeCorrector.Recognise(Const Samples: TSpeechSamples; SampleRate: Integer; Out SpokenText: String): Boolean;
Begin
  SpokenText := '';
  Result := True;
End;
{$POP}

Class Function TFakeEngine.Kind: TSpeechEngineKind;
Begin
  Result := spkVosk;
End;

Class Function TFakeEngine.CapturesOwnAudio: Boolean;
Begin
  Result := CapturesOwn;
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
    Check('Vosk is first, then sherpa-onnx, then the native engine', (Frame.EngineCombo.Items.Count = 3) And
      (Frame.EngineCombo.Items[0] = 'Vosk') And (Frame.EngineCombo.Items[1] = 'sherpa-onnx') And (Frame.EngineCombo.ItemIndex = 0));
    Check('the defaults are shown', (Frame.LanguageCombo.Text = 'en-GB') And (Frame.CorrectorCombo.Text = 'None') And
      Not (Frame.CorrectorModelCombo.Enabled Or Frame.ExpectedWordsEdit.Enabled));
    { This program was built for a platform that has downloads, or the list would be empty. }
    If Frame.ModelCombo.Items.Count > 0 Then
      Check('both Vosk models are offered, and the small one is suggested', (Frame.ModelCombo.Items.Count = 2) And
        (Frame.SettingsFromControls.ModelName = DefaultVoskModel) And (Pos('not installed', Frame.ModelCombo.Text) > 0));
    Check('Vosk fields are enabled', Frame.EngineLibraryEdit.Enabled And Frame.CaptureLibraryEdit.Enabled And Frame.ModelFolderEdit.Enabled);
    FirstChecks := Checks;
    Frame.LoadFromConfig;
    Frame.OptionEditingDone(Nil);
    FinalState(Frame);
    Check('unchanged settings are not checked again', Checks = FirstChecks);
    Frame.EngineLibraryEdit.Text := 'missing';
    Frame.OptionEditingDone(Nil);
    Check('a missing file gives its reason', FinalState(Frame) = 'The fake library is missing.');
    Frame.EngineCombo.ItemIndex := WindowsItem;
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
    Frame.EngineCombo.ItemIndex := WindowsItem;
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
    Check('an engine of another platform is shown and explained', (Frame.EngineCombo.Items.Count = 4) And
      (Pos('not available on this platform', FinalState(Frame)) > 0));
    Settings.EngineText := 'future';
    Frame.SettingsToControls(Settings);
    Check('an unknown engine is explained and kept', (Pos('"future"', FinalState(Frame)) > 0) And
      (Frame.SettingsFromControls.EngineText = 'future'));
    Frame.SettingsToControls(DefaultSpeechSettings);
    { Not from the page, which would save the name of the model that it suggests. }
    Check('save the defaults again', WriteSpeechSettings(DefaultSpeechSettings, ErrorText));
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

{ Names and contents in pairs. }
Function MakeArchive(Const Items: Array Of String): TBytes;
Var
  Archive: TZipper;
  Sources: TFPObjectList;
  Source: TStringStream;
  Output: TMemoryStream;
  Index: Integer;
Begin
  Result := Nil;
  Archive := TZipper.Create;
  Sources := TFPObjectList.Create(True);
  Output := TMemoryStream.Create;
  Try
    For Index := 0 To Length(Items) Div 2 - 1 Do
      Begin
        Source := TStringStream.Create(Items[Index * 2 + 1]);
        Sources.Add(Source);
        Archive.Entries.AddFileEntry(Source, Items[Index * 2]);
      End;
    Archive.SaveToStream(Output);
    SetLength(Result, Output.Size);
    Move(Output.Memory^, Result[0], Output.Size);
  Finally
    Output.Free;
    Sources.Free;
    Archive.Free;
  End;
End;

Function DownloadRow(Kind: TSpeechPartKind; Const Archive: TBytes): TSpeechDownload;
Var
  Digest: TBytes;
Begin
  Result := Default(TSpeechDownload);
  Result.Kind := Kind;
  Digest := Nil;
  TSHA256.DigestBytes(Archive, Digest);
  Result.SHA256 := LowerCase(BytesToHexStr(Digest));
  Result.Size := Length(Archive);
  If Kind = sptLibrary Then
    Begin
      Result.Title := 'Test library';
      Result.WebAddress := LibraryAddress;
      Result.Licence := 'Library licence';
      Result.KeepPath := 'vosk-test/libvosk.so';
    End
  Else
    Begin
      Result.Title := 'Test model';
      Result.WebAddress := ModelAddress;
      Result.Licence := 'Model licence';
      Result.KeepPath := 'model-test/';
    End;
End;

Function BothRows: TSpeechDownloadArray;
Begin
  Result := Nil;
  SetLength(Result, 2);
  Result[0] := DownloadRow(sptLibrary, LibraryArchive);
  Result[1] := DownloadRow(sptModel, ModelArchive);
End;

{ Runs on the installer's thread, and needs no network. }
Procedure FakeDownload(Const WebAddress: String; Target: TStream);
Var
  Data: TBytes;
  Half: Integer;
Begin
  InterlockedIncrement(Fetches);
  If WebAddress = LibraryAddress Then
    Data := Copy(LibraryArchive)
  Else If WebAddress = ModelAddress Then
    Data := Copy(ModelArchive)
  Else
    Raise Exception.Create('unknown address');
  Half := Length(Data) Div 2;
  If DownloadFault = dfDamage Then
    Data[Half] := Data[Half] Xor $FF;
  Target.WriteBuffer(Data[0], Half);
  { A slow server: an empty write reports the progress and notices a cancel. }
  While DownloadFault = dfHold Do
    Begin
      Target.Write(Data[0], 0);
      Sleep(5);
    End;
  { A stalled one: a cancel is not noticed until it goes on. }
  If DownloadFault = dfStall Then
    Begin
      RTLEventSetEvent(DownloadStalled);
      RTLEventWaitFor(ReleaseDownload);
    End;
  Target.WriteBuffer(Data[Half], Length(Data) - Half);
End;

Function FakeQuestion(Const QuestionText: String): Boolean;
Begin
  Inc(Questions);
  LastQuestion := QuestionText;
  Result := Answer;
End;

{ Vosk is where the installer puts it, or in the system. PortAudio is as the test says. }
Function FakeLibrary(Kind: TSpeechLibraryKind; Const SavedPath, SpeechFolder: String): TSpeechLibrary;
Begin
  Result := Default(TSpeechLibrary);
  Result.State := slsMissing;
  Result.Reason := 'The fake ' + SavedPath + ' library was not found.';
  If ((Kind = slkVosk) And (VoskInSystem Or FileExists(SpeechFolder + PathDelim + 'libvosk.so'))) Or
    ((Kind = slkSherpa) And FileExists(SpeechFolder + PathDelim + 'sherpa.so')) Or
    ((Kind = slkPortAudio) And Not CaptureIsMissing) Then
    Begin
      Result.State := slsLoaded;
      Result.Reason := '';
    End;
End;

Function WaitForStatus(Frame: TSpeechSettingsFrame; Const Part: String): Boolean;
Var
  Deadline: QWord;
Begin
  Deadline := GetTickCount64 + 10000;
  Repeat
    Application.ProcessMessages;
    CheckSynchronize(5);
    Result := Pos(Part, Frame.StatusLabel.Caption) > 0;
  Until Result Or (GetTickCount64 > Deadline);
  If Not Result Then
    WriteLn('     status: ', Frame.StatusLabel.Caption);
End;

Function WaitForNoFolder: Boolean;
Var
  Deadline: QWord;
Begin
  Deadline := GetTickCount64 + 10000;
  While DirectoryExists(DefaultSpeechFolder) And (GetTickCount64 < Deadline) Do
    CheckSynchronize(5);
  Result := Not DirectoryExists(DefaultSpeechFolder);
End;

Procedure RemoveFolder(Const Folder: String);
Var
  Search: TSearchRec;
Begin
  If FindFirst(Folder + PathDelim + AllFilesMask, faAnyFile, Search) = 0 Then
    Begin
      Repeat
        If (Search.Name = '.') Or (Search.Name = '..') Then
          Continue;
        If (Search.Attr And faDirectory) <> 0 Then
          RemoveFolder(Folder + PathDelim + Search.Name)
        Else
          DeleteFile(Folder + PathDelim + Search.Name);
      Until FindNext(Search) <> 0;
      FindClose(Search);
    End;
  RemoveDir(Folder);
End;

Function NewInstallFrame(Host: TForm): TSpeechSettingsFrame;
Begin
  Result := NewFrame(Host);
  Result.SetDownloads(BothRows, '');
  FinalState(Result);
End;

Procedure CheckInstallRefused(Host: TForm);
Var
  Frame: TSpeechSettingsFrame;
Begin
  Frame := NewFrame(Host);
  Try
    Frame.SetDownloads(BothRows, '');
    Check('Install waits for the check', (Not Frame.InstallAction.Enabled) And (Pos('Wait', Frame.InstallAction.Hint) = 1));
    FinalState(Frame);
    Check('Install is offered when both parts are missing', Frame.InstallAction.Enabled And (Frame.InstallButton.Caption = 'Install…'));
    Answer := False;
    Frame.InstallAction.Execute;
    Check('the question names each file, its address and its licence', (Questions = 1) And (Pos('Test library', LastQuestion) > 0) And
      (Pos(LibraryAddress, LastQuestion) > 0) And (Pos('Library licence', LastQuestion) > 0) And (Pos('Test model', LastQuestion) > 0) And
      (Pos(ModelAddress, LastQuestion) > 0) And (Pos('Model licence', LastQuestion) > 0));
    Check('and the sizes and the folder', (Pos(' MB', LastQuestion) > 0) And (Pos(DefaultSpeechFolder, LastQuestion) > 0));
    Check('a refusal downloads nothing', (Fetches = 0) And Not DirectoryExists(DefaultSpeechFolder));
    Check('and Install can be chosen again', Frame.InstallAction.Enabled And Frame.TestAction.Enabled And
      (Frame.InstallButton.Caption = 'Install…'));
  Finally
    Frame.Free;
  End;
End;

Procedure CheckInstallCancelled(Host: TForm);
Var
  Frame: TSpeechSettingsFrame;
Begin
  Answer := True;
  Loads := 0;
  Frame := NewInstallFrame(Host);
  Try
    DownloadFault := dfHold;
    Frame.InstallAction.Execute;
    Check('the button becomes Cancel', (Frame.InstallButton.Caption = 'Cancel') And Frame.InstallButton.Enabled);
    Check('Test and what is being installed cannot be changed', Not (Frame.TestAction.Enabled Or Frame.EngineCombo.Enabled Or
      Frame.EngineLibraryEdit.Enabled Or Frame.ModelFolderEdit.Enabled));
    Check('progress is shown', WaitForStatus(Frame, 'Downloading Test library: ') And
      (WaitForStatus(Frame, ': 49%') Or (Pos(': 50%', Frame.StatusLabel.Caption) > 0)));
    Frame.LanguageCombo.Text := 'en-US';
    Frame.OptionEditingDone(Nil);
    Check('a changed option does not hide the progress', Pos('Downloading', Frame.StatusLabel.Caption) = 1);
    Frame.InstallAction.Execute;
    Check('a cancel is shown and cannot be repeated', (Frame.StatusLabel.Caption = 'Cancelling…') And Not Frame.InstallAction.Enabled);
    Check('a cancel ends it', WaitForStatus(Frame, 'was cancelled'));
    Check('a cancel leaves nothing and tests nothing', (Not DirectoryExists(DefaultSpeechFolder)) And (Loads = 0));
    Check('the page can be used again', Frame.InstallAction.Enabled And (Frame.InstallButton.Caption = 'Install…') And
      Frame.TestAction.Enabled And Frame.EngineCombo.Enabled And Frame.EngineLibraryEdit.Enabled And Frame.ModelFolderEdit.Enabled);
    DownloadFault := dfDamage;
    Frame.InstallAction.Execute;
    Check('a failure gives its reason', WaitForStatus(Frame, 'SHA-256'));
    Check('and Install can be tried again', Frame.InstallAction.Enabled And (Frame.InstallButton.Caption = 'Install…') And (Loads = 0));
  Finally
    DownloadFault := dfNone;
    Frame.Free;
  End;
End;

Procedure CheckInstallClosed(Host: TForm);
Var
  Frame: TSpeechSettingsFrame;
  Started: QWord;
Begin
  Frame := NewInstallFrame(Host);
  Try
    DownloadFault := dfStall;
    Frame.InstallAction.Execute;
    RTLEventWaitFor(DownloadStalled);
  Finally
    Started := GetTickCount64;
    Frame.Free;
  End;
  Check('closing does not wait for the network', GetTickCount64 - Started < 1000);
  DownloadFault := dfNone;
  RTLEventSetEvent(ReleaseDownload);
  Check('closing cancels the installation', WaitForNoFolder);
End;

Procedure CheckInstalled(Host: TForm);
Var
  Frame: TSpeechSettingsFrame;
  LibraryName: String;
Begin
  LibraryName := DefaultSpeechFolder + PathDelim + 'libvosk.so';
  Loads := 0;
  Fetches := 0;
  Frame := NewInstallFrame(Host);
  Try
    Check('the real search does not find the library yet', LoadSpeechLibraryFrom(slkVosk, [LibraryName]).State = slsMissing);
    Frame.InstallAction.Execute;
    Check('the test follows the installation', WaitForStatus(Frame, 'Vosk loaded correctly.') And (Loads = 1) And (Fetches = 2));
    Check('both parts are installed', FileExists(LibraryName) And DirectoryExists(DefaultSpeechFolder + PathDelim + 'model-test'));
    { It is not a real library, so the search can say only that it is there. }
    Check('the failed search is not remembered', LoadSpeechLibraryFrom(slkVosk, [LibraryName]).State > slsMissing);
    Check('the paths are left alone', (Frame.EngineLibraryEdit.Text = '') And (Frame.ModelFolderEdit.Text = ''));
    Check('nothing more is offered', (Not Frame.InstallAction.Enabled) And (Pos('Nothing to install', Frame.InstallButton.Hint) = 1));
  Finally
    Frame.Free;
  End;
  RemoveFolder(DefaultSpeechFolder);
End;

Procedure CheckInstallOffers(Host: TForm);
Var
  Frame: TSpeechSettingsFrame;
Begin
  Answer := False;
  Frame := NewInstallFrame(Host);
  Try
    Frame.EngineLibraryEdit.Text := '/a/libvosk.so';
    Frame.OptionEditingDone(Nil);
    FinalState(Frame);
    Frame.InstallAction.Execute;
    Check('a chosen library is not offered', (Pos(LibraryAddress, LastQuestion) = 0) And (Pos(ModelAddress, LastQuestion) > 0));
    Frame.ModelFolderEdit.Text := '/a/model';
    Frame.OptionEditingDone(Nil);
    FinalState(Frame);
    Check('Install is disabled when both paths are chosen', (Not Frame.InstallAction.Enabled) And
      (Pos('chosen their paths', Frame.InstallAction.Hint) > 0));
    Frame.EngineLibraryEdit.Text := '';
    Frame.OptionEditingDone(Nil);
    FinalState(Frame);
    Frame.InstallAction.Execute;
    Check('a chosen model is not offered', (Pos(LibraryAddress, LastQuestion) > 0) And (Pos(ModelAddress, LastQuestion) = 0));
    VoskInSystem := True;
    Frame.ModelFolderEdit.Text := '';
    Frame.OptionEditingDone(Nil);
    FinalState(Frame);
    Frame.InstallAction.Execute;
    Check('a library of the system is not installed again', (Pos(LibraryAddress, LastQuestion) = 0) And (Pos(ModelAddress, LastQuestion) > 0));
    VoskInSystem := False;
    Frame.EngineCombo.ItemIndex := WindowsItem;
    Frame.EngineComboChange(Nil);
    FinalState(Frame);
    Check('Install is disabled for another engine', (Not Frame.InstallAction.Enabled) And (Pos('Only Vosk', Frame.InstallAction.Hint) = 1));
    Frame.EngineCombo.ItemIndex := 0;
    Frame.EngineComboChange(Nil);
    FinalState(Frame);
    Frame.SetDownloads(Nil, 'No download for this platform.');
    Check('Install is disabled without a download', (Not Frame.InstallAction.Enabled) And
      (Frame.InstallButton.Hint = 'No download for this platform.'));
  Finally
    VoskInSystem := False;
    Frame.Free;
  End;
End;

{ The rows for Vosk, a library for the second pass, and two models for it. }
Function SecondPassRows: TSpeechDownloadArray;
Begin
  Result := BothRows;
  SetLength(Result, 5);
  Result[2] := Result[0];
  Result[2].Corrector := scoSherpa;
  Result[2].Title := 'Second library';
  Result[2].InstallName := 'sherpa.so';
  Result[3] := Result[1];
  Result[3].Corrector := scoSherpa;
  Result[3].Title := 'First second-pass model';
  Result[3].Choice := 'First choice';
  Result[3].InstallName := 'second-one';
  Result[4] := Result[3];
  Result[4].Title := 'Other second-pass model';
  Result[4].Choice := 'Other choice';
  Result[4].InstallName := 'second-two';
End;

Procedure Choose(Frame: TSpeechSettingsFrame; Kind: TSpeechCorrectorKind);
Begin
  Frame.CorrectorCombo.ItemIndex := Ord(Kind);
  Frame.CorrectorComboChange(Nil);
End;

Procedure CheckSecondPass(Host: TForm);
Var
  Frame: TSpeechSettingsFrame;
  Settings: TSpeechSettings;
  ErrorText: String;
Begin
  CapturesOwn := False;
  Answer := False;
  Frame := NewFrame(Host);
  Try
    Frame.SetDownloads(SecondPassRows, '');
    FinalState(Frame);
    Frame.InstallAction.Execute;
    Check('without a second pass only Vosk is installed', (Pos('Test model', LastQuestion) > 0) And (Pos('Second library', LastQuestion) = 0));
    Choose(Frame, scoSherpa);
    Check('a missing second-pass model gives its reason', FinalState(Frame) = 'The fake second pass has no model.');
    Check('its models are listed', Frame.CorrectorModelCombo.Enabled And (Frame.CorrectorModelCombo.Items.Count = 2) And
      (Pos('First choice', Frame.CorrectorModelCombo.Text) = 1) And (Pos('not installed', Frame.CorrectorModelCombo.Text) > 0));
    Check('expected words are for whisper.cpp only', Not Frame.ExpectedWordsEdit.Enabled);
    Frame.InstallAction.Execute;
    Check('its library and the chosen model are offered', (Pos('Second library', LastQuestion) > 0) And
      (Pos('First second-pass model', LastQuestion) > 0) And (Pos('Other second-pass model', LastQuestion) = 0));
    Frame.CorrectorModelCombo.ItemIndex := 1;
    Frame.OptionEditingDone(Nil);
    FinalState(Frame);
    Frame.InstallAction.Execute;
    Check('another choice offers the other model', (Pos('First second-pass model', LastQuestion) = 0) And
      (Pos('Other second-pass model', LastQuestion) > 0));
    Frame.CorrectorLibraryEdit.Text := '/a/sherpa.so';
    Frame.CorrectorModelPathEdit.Text := '/a/model';
    Frame.OptionEditingDone(Nil);
    Check('a model path replaces the list', Not Frame.CorrectorModelCombo.Enabled);

    Choose(Frame, scoWhisper);
    Check('the other recogniser has its own fields', (Frame.CorrectorLibraryEdit.Text = '') And (Frame.CorrectorModelPathEdit.Text = '') And
      Frame.ExpectedWordsEdit.Enabled);
    Frame.CorrectorLibraryEdit.Text := '/a/whisper.so';
    Frame.ExpectedWordsEdit.Text := 'Lazarus';
    Choose(Frame, scoNone);
    Check('none has no fields', (Frame.CorrectorLibraryEdit.Text = '') And Not Frame.CorrectorLibraryEdit.Enabled);
    Choose(Frame, scoSherpa);
    Check('save the second pass', Frame.SaveToConfig(ErrorText));
  Finally
    Frame.Free;
  End;

  Frame := TSpeechSettingsFrame.Create(Nil);
  Try
    Frame.Parent := Host;
    Frame.SetDownloads(SecondPassRows, '');
    Frame.LoadFromConfig;
    Settings := Frame.SettingsFromControls;
    Check('both recognisers keep their options', (Settings.CorrectorText = 'sherpa-onnx') And (Settings.ExpectedWords = 'Lazarus') And
      (Settings.Correctors[scoSherpa].LibraryPath = '/a/sherpa.so') And (Settings.Correctors[scoSherpa].ModelPath = '/a/model') And
      (Settings.Correctors[scoSherpa].ModelName = 'second-two') And (Settings.Correctors[scoWhisper].LibraryPath = '/a/whisper.so'));
    Frame.CorrectorLibraryEdit.Text := '';
    Frame.CorrectorModelPathEdit.Text := '';
    Frame.OptionEditingDone(Nil);
    FinalState(Frame);
    Answer := True;
    Frame.InstallAction.Execute;
    Check('everything chosen is installed and tested', WaitForStatus(Frame, 'Vosk and sherpa-onnx loaded correctly.'));
    Check('the lists show it', (Pos('(installed)', Frame.ModelCombo.Text) > 0) And (Frame.CorrectorModelCombo.Text = 'Other choice (installed)') And
      (Pos('not installed', Frame.CorrectorModelCombo.Items[0]) > 0));
    Check('and nothing more is offered', Not Frame.InstallAction.Enabled);
    Frame.EngineCombo.ItemIndex := WindowsItem;
    Frame.EngineComboChange(Nil);
    Check('another engine has no second pass', Not (Frame.CorrectorCombo.Enabled Or Frame.CorrectorModelCombo.Enabled));
    Settings.CorrectorText := 'future';
    Settings.EngineText := 'vosk';
    Frame.SettingsToControls(Settings);
    Check('an unknown second pass is explained and kept', (Pos('"future"', FinalState(Frame)) > 0) And
      (Frame.SettingsFromControls.CorrectorText = 'future'));
    Frame.SettingsToControls(DefaultSpeechSettings);
    FinalState(Frame);
    { Not from the page, which would save the name of the model that it suggests. }
    Check('save the defaults again', WriteSpeechSettings(DefaultSpeechSettings, ErrorText));
  Finally
    CapturesOwn := True;
    Answer := False;
    Frame.Free;
  End;
  RemoveFolder(DefaultSpeechFolder);
End;

Procedure ChooseEngine(Frame: TSpeechSettingsFrame; ItemIndex: Integer);
Begin
  Frame.EngineCombo.ItemIndex := ItemIndex;
  Frame.EngineComboChange(Nil);
End;

{ sherpa-onnx as the engine shares its library and models with the second pass. }
Procedure CheckSherpaEngine(Host: TForm);
Var
  Frame: TSpeechSettingsFrame;
  Settings: TSpeechSettings;
  ErrorText: String;
Begin
  CapturesOwn := False;
  Answer := False;
  Frame := NewFrame(Host);
  Try
    Frame.SetDownloads(SecondPassRows, '');
    Choose(Frame, scoSherpa);
    Frame.EngineLibraryEdit.Text := '/a/libvosk.so';
    ChooseEngine(Frame, SherpaItem);
    Check('a missing sherpa-onnx model gives its reason', FinalState(Frame) = 'The fake second pass has no model.');
    Check('the engine fields are those of sherpa-onnx', (Frame.ModelLabel.Caption = 'Model:') And (Frame.EngineLibraryEdit.Text = '') And
      (Frame.ModelCombo.Items.Count = 2) And (Pos('First choice', Frame.ModelCombo.Text) = 1) And Frame.ModelCombo.Enabled And
      Frame.EngineLibraryEdit.Enabled And Frame.CaptureLibraryEdit.Enabled);
    Check('the language and a second pass are not for it', Not (Frame.LanguageCombo.Enabled Or Frame.CorrectorCombo.Enabled Or
      Frame.CorrectorModelCombo.Enabled Or Frame.CorrectorLibraryEdit.Enabled));
    Frame.InstallAction.Execute;
    Check('only its own parts are offered', (Pos('Second library', LastQuestion) > 0) And (Pos('First second-pass model', LastQuestion) > 0) And
      (Pos('Test library', LastQuestion) = 0) And (Pos('Test model', LastQuestion) = 0));
    Frame.ModelCombo.ItemIndex := 1;
    Frame.EngineLibraryEdit.Text := '/a/sherpa.so';
    Frame.OptionEditingDone(Nil);
    ChooseEngine(Frame, VoskItem);
    Check('Vosk gets its own fields back', (Frame.ModelLabel.Caption = 'Vosk model:') And (Frame.EngineLibraryEdit.Text = '/a/libvosk.so') And
      Frame.LanguageCombo.Enabled);
    Check('and its second pass has the same library and model', (Frame.CorrectorCombo.Text = 'sherpa-onnx') And
      (Frame.CorrectorLibraryEdit.Text = '/a/sherpa.so') And (Pos('Other choice', Frame.CorrectorModelCombo.Text) = 1));
    ChooseEngine(Frame, SherpaItem);
    Check('save sherpa-onnx as the engine', Frame.SaveToConfig(ErrorText));
  Finally
    Frame.Free;
  End;

  Frame := TSpeechSettingsFrame.Create(Nil);
  Try
    Frame.Parent := Host;
    Frame.SetDownloads(SecondPassRows, '');
    Frame.LoadFromConfig;
    Settings := Frame.SettingsFromControls;
    Check('both engines keep their options', (Settings.EngineText = 'sherpa-onnx') And (Settings.EngineLibrary = '/a/libvosk.so') And
      (Settings.CorrectorText = 'sherpa-onnx') And (Settings.Correctors[scoSherpa].LibraryPath = '/a/sherpa.so') And
      (Settings.Correctors[scoSherpa].ModelName = 'second-two'));
    Frame.EngineLibraryEdit.Text := '';
    Frame.OptionEditingDone(Nil);
    FinalState(Frame);
    Answer := True;
    Frame.InstallAction.Execute;
    Check('its parts are installed and tested', WaitForStatus(Frame, 'sherpa-onnx loaded correctly.') And
      (Frame.ModelCombo.Text = 'Other choice (installed)'));
    Check('without Vosk', Not FileExists(DefaultSpeechFolder + PathDelim + 'libvosk.so'));
    Check('and nothing more is needed', Not Frame.InstallAction.Enabled);
    Frame.SettingsToControls(DefaultSpeechSettings);
    FinalState(Frame);
    Check('save the defaults again', WriteSpeechSettings(DefaultSpeechSettings, ErrorText));
  Finally
    CapturesOwn := True;
    Answer := False;
    Frame.Free;
  End;
  RemoveFolder(DefaultSpeechFolder);
End;

Procedure WriteReleaseFile(Const Content: String);
Var
  Lines: TStringList;
Begin
  Lines := TStringList.Create;
  Try
    Lines.Text := Content;
    Lines.SaveToFile(SystemReleaseFile);
  Finally
    Lines.Free;
  End;
End;

Procedure CheckCaptureAdvice(Host: TForm; Rows: TSpeechDownloadArray);
Var
  Frame: TSpeechSettingsFrame;
Begin
  CapturesOwn := False;
  CaptureIsMissing := True;
  Frame := NewInstallFrame(Host);
  Try
    WriteReleaseFile('NAME="Linux Mint"' + LineEnding + 'ID=linuxmint' + LineEnding + 'ID_LIKE="ubuntu debian"');
    Frame.TestAction.Execute;
    FinalState(Frame);
    Check('missing PortAudio is reported', Pos('was not found', Frame.StatusLabel.Caption) > 0);
    Check('a system based on Debian gets the command', Frame.CaptureAdviceLabel.Visible And Frame.CaptureCommandEdit.Visible And
      Frame.CopyButton.Visible And (Frame.CaptureCommandEdit.Text = 'sudo apt install libportaudio2'));
    { Copy itself is not run, because it would replace what the user has on the clipboard. }
    Check('Copy is ready', Frame.CopyButton.Enabled And (Frame.CopyButton.Action = Frame.CopyAction) And Assigned(Frame.CopyAction.OnExecute));
    WriteReleaseFile('ID=debian');
    Frame.TestAction.Execute;
    FinalState(Frame);
    Check('Debian gets the command', Frame.CaptureCommandEdit.Visible);
    WriteReleaseFile('ID=fedora' + LineEnding + 'VARIANT="not debian"');
    Frame.TestAction.Execute;
    FinalState(Frame);
    Check('another system is sent to its package manager', Frame.CaptureAdviceLabel.Visible And
      (Pos('package manager', Frame.CaptureAdviceLabel.Caption) > 0) And Not (Frame.CaptureCommandEdit.Visible Or Frame.CopyButton.Visible));
    { Where PortAudio can be downloaded, as on Windows. It is not fetched here. }
    { Its archive is a copy of the library's, because it is never opened. }
    SetLength(Rows, 3);
    Rows[2] := DownloadRow(sptLibrary, LibraryArchive);
    Rows[2].Kind := sptCapture;
    Rows[2].Title := 'Test PortAudio';
    Rows[2].KeepPath := 'capture-test/portaudio.dll';
    Frame.SetDownloads(Rows, '');
    Frame.TestAction.Execute;
    FinalState(Frame);
    Answer := False;
    Frame.InstallAction.Execute;
    Check('PortAudio is offered with the rest', Pos('Test PortAudio', LastQuestion) > 0);
    Check('and needs no advice', Not Frame.CaptureAdviceLabel.Visible);
    Frame.CaptureLibraryEdit.Text := '/a/portaudio.dll';
    Frame.TestAction.Execute;
    FinalState(Frame);
    Check('a chosen PortAudio that is missing is explained', Frame.CaptureAdviceLabel.Visible And
      (Pos('Clear the PortAudio', Frame.CaptureAdviceLabel.Caption) > 0));
    Frame.InstallAction.Execute;
    Check('and is not offered', Pos('Test PortAudio', LastQuestion) = 0);
    Frame.CaptureLibraryEdit.Text := '';
    Frame.SetDownloads(Nil, 'No download for this platform.');
    Frame.TestAction.Execute;
    Check('without a download the status says so', Pos('No download for this platform.', FinalState(Frame)) > 0);
    CaptureIsMissing := False;
    Frame.TestAction.Execute;
    Check('the advice goes when PortAudio is there', (FinalState(Frame) = 'Vosk loaded correctly.') And Not (Frame.CaptureAdviceLabel.Visible Or
      Frame.CaptureCommandEdit.Visible Or Frame.CopyButton.Visible));
  Finally
    CapturesOwn := True;
    DeleteFile(SystemReleaseFile);
    Frame.Free;
  End;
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
  DownloadStalled := RTLEventCreate;
  ReleaseDownload := RTLEventCreate;
  SpeechCaptureClass := TCountedCapture;
  LibraryArchive := MakeArchive(['vosk-test/libvosk.so', 'library']);
  ModelArchive := MakeArchive(['model-test/am/final.mdl', 'model']);
  SpeechDownloadRoutine := @FakeDownload;
  SpeechQuestionRoutine := @FakeQuestion;
  SpeechLibraryRoutine := @FakeLibrary;
  SystemReleaseFile := Root + PathDelim + 'os-release';
  RegisterSpeechEngine(TFakeWindowsEngine);
  RegisterSpeechEngine(TFakeEngine);
  RegisterSpeechCorrector(TFakeCorrector);
  Host := TForm.CreateNew(Nil);
  Try
    CheckOpening(Host);
    CheckSaving(Host);
    CheckTesting(Host);
    CheckInstallRefused(Host);
    CheckInstallCancelled(Host);
    CheckInstallClosed(Host);
    CheckInstalled(Host);
    CheckInstallOffers(Host);
    CheckSecondPass(Host);
    CheckSherpaEngine(Host);
    CheckCaptureAdvice(Host, BothRows);
    Check('installing did no engine work on the main thread', Not WorkedOnMainThread);
  Finally
    Host.Free;
    RemoveFolder(DefaultSpeechFolder);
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
