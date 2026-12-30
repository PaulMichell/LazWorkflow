Unit SpeechSettingsFrame;

{ Speech input settings frame (c) 2026 Michell Computing.

  Size note, 28 December 2026: just over the 1000 line preference. The fields, the check and the installation share one state. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, ActnList, MemoDictation, SpeechEngine, SpeechConfig, SpeechLibrary,
  SpeechDownloads, SpeechInstaller;

Type
  { Loading the settings checks for the engine's files on a worker. Only the Test command loads a model, and nothing here
    opens the microphone. Nothing is downloaded until the user has agreed to it. }
  TSpeechSettingsFrame = Class(TFrame, IDictationSettings)
    ActionList: TActionList;
    TestAction: TAction;
    InstallAction: TAction;
    CopyAction: TAction;
    SpeechScroll: TScrollBox;
    SpeechGroup: TGroupBox;
    EngineLabel: TLabel;
    EngineCombo: TComboBox;
    LanguageLabel: TLabel;
    LanguageCombo: TComboBox;
    ModelLabel: TLabel;
    ModelCombo: TComboBox;
    ModelFolderLabel: TLabel;
    ModelFolderEdit: TEdit;
    EngineLibraryLabel: TLabel;
    EngineLibraryEdit: TEdit;
    CaptureLibraryLabel: TLabel;
    CaptureLibraryEdit: TEdit;
    InputDeviceLabel: TLabel;
    InputDeviceEdit: TEdit;
    ModelNoteLabel: TLabel;
    CorrectionGroup: TGroupBox;
    CorrectorLabel: TLabel;
    CorrectorCombo: TComboBox;
    CorrectorModelLabel: TLabel;
    CorrectorModelCombo: TComboBox;
    CorrectorModelPathLabel: TLabel;
    CorrectorModelPathEdit: TEdit;
    CorrectorLibraryLabel: TLabel;
    CorrectorLibraryEdit: TEdit;
    ExpectedWordsLabel: TLabel;
    ExpectedWordsEdit: TEdit;
    CorrectorNoteLabel: TLabel;
    CheckPanel: TPanel;
    TestButton: TButton;
    InstallButton: TButton;
    StatusLabel: TLabel;
    CaptureAdviceLabel: TLabel;
    CaptureCommandEdit: TEdit;
    CopyButton: TButton;
    Procedure EngineComboChange(Sender: TObject);
    Procedure CorrectorComboChange(Sender: TObject);
    Procedure OptionEditingDone(Sender: TObject);
    Procedure TestActionExecute(Sender: TObject);
    Procedure InstallActionExecute(Sender: TObject);
    Procedure CopyActionExecute(Sender: TObject);
  Private
    Check: TThread;
    Checking: Boolean; { Check has not reported yet }
    CheckedText: String; { the settings that the shown state belongs to }
    SavedEngineText, SavedCorrectorText: String;
    ModelNames, CorrectorModelNames: TStringList; { the name of each item of the two model lists }
    { Those of Vosk are at scoNone, as in the download table. Those that are shown are in the controls, for the engine and for the
      second pass. The two never show the same ones, because the engine sherpa-onnx has no second pass. }
    PartSettings: Array[TSpeechCorrectorKind] Of TSpeechCorrectorSettings;
    ShownEngine, ShownCorrector: TSpeechCorrectorKind;
    EngineIsShown: Boolean;
    SavedModelName: String; { of the Vosk model }
    Installer: TSpeechInstaller; { Nil unless an installation runs }
    Cancelling: Boolean;
    Downloads: TSpeechDownloadArray; { all that this platform has }
    NoDownloadsReason: String;
    LibraryFound, CorrectorLibraryFound, CaptureFound: Boolean; { by the last check, in any place }
    Procedure FillEngines;
    Procedure FillCorrectors;
    Procedure FillModels(Combo: TComboBox; Names: TStringList; Corrector: TSpeechCorrectorKind; Const SelectedName: String);
    Function ModelText(Corrector: TSpeechCorrectorKind; Const ModelName: String; IsFound: Boolean): String;
    Function ChosenCorrector: TSpeechCorrectorKind;
    Function ChosenEngine: TSpeechEngineKind;
    Procedure KeepFields;
    Procedure ShowFields;
    Procedure UpdateFields;
    Procedure UpdateInstall;
    Procedure StartCheck(LoadsModel: Boolean);
    Procedure CheckIfChanged;
    Procedure StopCheck;
    Procedure CheckDone(Sender: TObject);
    Function OfferedDownloads: TSpeechDownloadArray;
    Function InstallBlockedReason: String;
    Procedure StopInstall;
    Procedure InstallProgress(Sender: TObject);
    Procedure InstallDone(Sender: TObject);
    Procedure ShowCaptureAdvice(CaptureMissing: Boolean);
  Public
    Constructor Create(TheOwner: TComponent); Override;
    Destructor Destroy; Override;
    Procedure LoadFromConfig;
    Function SaveToConfig(Out ErrorText: String): Boolean;
    Procedure SettingsToControls(Const Settings: TSpeechSettings);
    Function SettingsFromControls: TSpeechSettings;
    /// Replaces what this platform offers. The reason is shown when there are none.
    Procedure SetDownloads(Const NewDownloads: TSpeechDownloadArray; Const NewReason: String);
  End;

  TSpeechQuestionRoutine = Function(Const QuestionText: String): Boolean;
  TSpeechLibraryRoutine = Function(Kind: TSpeechLibraryKind; Const SavedPath, SpeechFolder: String): TSpeechLibrary;

/// True when the user agrees. Cancel is the default answer.
Function AskToInstall(Const QuestionText: String): Boolean;

Var
  { What every frame uses. A test supplies its own. The library routine runs on a worker thread. }
  SpeechQuestionRoutine: TSpeechQuestionRoutine = @AskToInstall;
  SpeechLibraryRoutine: TSpeechLibraryRoutine = @LoadSpeechLibrary;
  SystemReleaseFile: String = '/etc/os-release';

Implementation

{$R *.lfm}

Uses
  Math, Dialogs, Clipbrd, SpeechEngineVosk, SpeechCorrection, SpeechDictation, SpeechMemoController;

Const
  { The combo item for a saved engine that this platform does not have. }
  SavedEngineItem = -1;

  InstallCaption = 'Install…';
  DebianCaptureCommand = 'sudo apt install libportaudio2';
  CaptureAdvice = 'PortAudio is missing. It records from the microphone. ';
  ManualCaptureAdvice = 'The button above cannot install it. ';
  VoskNote = 'With Vosk, the model decides the language, not the setting above. Vosk has no British English model. Its usual English ' +
    'models are for US English, so spellings may be American.';
  SherpaNote = 'sherpa-onnx finds the language by itself, so the setting above is not used. Parakeet Ultra knows 25 languages; the other ' +
    'models are for English only. The words appear about once a second and are settled at each pause, with punctuation.';

Type
  { Looks for one engine's files, or loads the engine and frees it again. }
  TSpeechCheck = Class(TThread)
  Private
    Kind: TSpeechEngineKind;
    Options: TSpeechEngineOptions;
    LoadsModel: Boolean;
    Passed: Boolean;
    Reason: String;
    LibraryFound: Boolean; { for Vosk only }
    HasCorrector, CorrectorLibraryFound: Boolean;
    CaptureMissing, CaptureFound: Boolean; { an unusable library is neither }
    OnDone: TNotifyEvent; { read and cleared on the main thread only }
    Procedure Deliver;
    Function CheckFiles(EngineClass: TSpeechEngineClass): Boolean;
    Function LoadModels: Boolean;
    Procedure RunCheck;
  Protected
    Procedure Execute; Override;
  Public
    Constructor Create(NewKind: TSpeechEngineKind; Const NewOptions: TSpeechEngineOptions; WithModel: Boolean; DoneHandler: TNotifyEvent);
  End;

Var
  { Checks and installers whose frame has gone or has moved on. Neither a model load nor a stalled network can be interrupted, and
    closing Settings must not wait for them. }
  RetiredThreads: TFPList;

Function AskToInstall(Const QuestionText: String): Boolean;
Begin
  Result := MessageDlg('Install speech files', QuestionText, mtConfirmation, [mbYes, mbCancel], 0, mbCancel) = mrYes;
End;

Constructor TSpeechCheck.Create(NewKind: TSpeechEngineKind; Const NewOptions: TSpeechEngineOptions; WithModel: Boolean; DoneHandler: TNotifyEvent);
Begin
  Kind := NewKind;
  Options := NewOptions;
  LoadsModel := WithModel;
  OnDone := DoneHandler;
  FreeOnTerminate := False;
  Inherited Create(False);
End;

Procedure TSpeechCheck.Deliver;
Begin
  If Assigned(OnDone) Then
    OnDone(Self);
End;

Function TSpeechCheck.CheckFiles(EngineClass: TSpeechEngineClass): Boolean;
Var
  CorrectorClass: TSpeechCorrectorClass;
Begin
  Result := EngineClass.CheckAvailable(Options, Reason);
  If Not Result Or Not HasCorrector Then
    Exit;
  CorrectorClass := FindSpeechCorrector(Options.Corrector, Reason);
  Result := Assigned(CorrectorClass) And CorrectorClass.CheckAvailable(Options, Reason);
End;

Function TSpeechCheck.LoadModels: Boolean;
Var
  Engine: TSpeechEngine;
Begin
  Engine := CreateCorrectedEngine(Kind, Options, Reason);
  Result := Assigned(Engine);
  If Not Result Then
    Exit;
  Try
    Result := Engine.Load;
    Reason := Engine.LastError;
  Finally
    Engine.Free;
  End;
End;

Procedure TSpeechCheck.RunCheck;
Const
  CorrectorLibraries: Array[scoSherpa..scoWhisper] Of TSpeechLibraryKind = (slkSherpa, slkWhisper);
Var
  EngineClass: TSpeechEngineClass;
  CaptureLibrary: TSpeechLibrary;
Begin
  EngineClass := FindSpeechEngine(Kind, Reason);
  If Not Assigned(EngineClass) Then
    Exit;
  { The libraries are looked for first, so that everything that is missing is known even when the engine fails. }
  If Kind = spkVosk Then
    LibraryFound := SpeechLibraryRoutine(slkVosk, Options.EngineLibrary, Options.SpeechFolder).State = slsLoaded
  Else If Kind = spkSherpa Then
    LibraryFound := SpeechLibraryRoutine(slkSherpa, Options.EngineLibrary, Options.SpeechFolder).State = slsLoaded;
  HasCorrector := (Options.Corrector <> scoNone) And Not EngineClass.CapturesOwnAudio;
  If HasCorrector Then
    CorrectorLibraryFound := SpeechLibraryRoutine(CorrectorLibraries[Options.Corrector], Options.CorrectorLibrary,
      Options.SpeechFolder).State = slsLoaded;
  If Not EngineClass.CapturesOwnAudio Then
    Begin
      { Loading PortAudio opens no device. }
      CaptureLibrary := SpeechLibraryRoutine(slkPortAudio, Options.CaptureLibrary, Options.SpeechFolder);
      CaptureMissing := CaptureLibrary.State = slsMissing;
      CaptureFound := CaptureLibrary.State = slsLoaded;
    End;
  If LoadsModel Then
    Passed := LoadModels
  Else
    Passed := CheckFiles(EngineClass);
  If Passed And Not EngineClass.CapturesOwnAudio Then
    Begin
      Passed := CaptureLibrary.State = slsLoaded;
      Reason := CaptureLibrary.Reason;
    End;
End;

Procedure TSpeechCheck.Execute;
Begin
  { C and C++ libraries do not expect the traps that Free Pascal enables. This is per thread. }
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  Try
    RunCheck;
  Except
    On Error: Exception Do
      Begin
        Passed := False;
        Reason := Error.Message;
      End;
  End;
  Queue(@Deliver);
End;

Function HasCapturePart(Const Parts: TSpeechDownloadArray): Boolean;
Var
  Part: TSpeechDownload;
Begin
  Result := False;
  For Part In Parts Do
    If Part.Kind = sptCapture Then
      Result := True;
End;

{ A platform need not have every library. }
Function HasLibraryPart(Const Parts: TSpeechDownloadArray; Corrector: TSpeechCorrectorKind): Boolean;
Var
  Part: TSpeechDownload;
Begin
  Result := False;
  For Part In Parts Do
    If (Part.Kind = sptLibrary) And (Part.Corrector = Corrector) Then
      Result := True;
End;

Procedure FreeRetiredThreads(WaitForAll: Boolean);
Var
  Index: Integer;
  Retired: TThread;
Begin
  For Index := RetiredThreads.Count - 1 DownTo 0 Do
    Begin
      Retired := TThread(RetiredThreads[Index]);
      If Not (WaitForAll Or Retired.Finished) Then
        Continue;
      RetiredThreads.Delete(Index);
      Retired.WaitFor;
      TThread.RemoveQueuedEvents(Retired);
      Retired.Free;
    End;
End;

{ Whether apt installs packages here. Derived systems name Debian or Ubuntu in ID_LIKE. }
Function IsDebianSystem: Boolean;
Var
  Lines: TStringList;
  FieldName, SystemName: String;
Begin
  Result := False;
  If Not FileExists(SystemReleaseFile) Then
    Exit;
  Lines := TStringList.Create;
  Try
    Try
      Lines.LoadFromFile(SystemReleaseFile);
    Except
      On EStreamError Do
        Exit;
    End;
    For FieldName In ['ID', 'ID_LIKE'] Do
      For SystemName In LowerCase(Lines.Values[FieldName]).Split([' ', '"', '''']) Do
        If (SystemName = 'debian') Or (SystemName = 'ubuntu') Then
          Exit(True);
  Finally
    Lines.Free;
  End;
End;

Constructor TSpeechSettingsFrame.Create(TheOwner: TComponent);
Begin
  Inherited Create(TheOwner);
  ModelNames := TStringList.Create;
  ModelNames.CaseSensitive := True;
  CorrectorModelNames := TStringList.Create;
  CorrectorModelNames.CaseSensitive := True;
  FindSpeechDownloads(Downloads, NoDownloadsReason);
End;

Destructor TSpeechSettingsFrame.Destroy;
Begin
  StopInstall;
  StopCheck;
  FreeAndNil(CorrectorModelNames);
  FreeAndNil(ModelNames);
  Inherited Destroy;
End;

Procedure TSpeechSettingsFrame.StopCheck;
Begin
  Checking := False;
  If Assigned(Check) Then
    Begin
      TSpeechCheck(Check).OnDone := Nil;
      RetiredThreads.Add(Check);
      Check := Nil;
    End;
  FreeRetiredThreads(False);
End;

Procedure TSpeechSettingsFrame.StopInstall;
Begin
  If Not Assigned(Installer) Then
    Exit;
  Installer.OnProgress := Nil;
  Installer.OnDone := Nil;
  Installer.Terminate;
  RetiredThreads.Add(Installer);
  Installer := Nil;
End;

Function SettingsText(Const Settings: TSpeechSettings): String;
Var
  Corrector: TSpeechCorrectorSettings;
Begin
  Result := String.Join(LineEnding, [Settings.EngineText, Settings.Language, Settings.EngineLibrary, Settings.CaptureLibrary,
    Settings.ModelName, Settings.ModelFolder, Settings.InputDevice, Settings.CorrectorText, Settings.ExpectedWords]);
  For Corrector In Settings.Correctors Do
    Result := Result + LineEnding + String.Join(LineEnding, [Corrector.LibraryPath, Corrector.ModelName, Corrector.ModelPath]);
End;

Procedure TSpeechSettingsFrame.StartCheck(LoadsModel: Boolean);
Var
  Settings: TSpeechSettings;
  Kind: TSpeechEngineKind;
  Options: TSpeechEngineOptions;
  Reason: String;
Begin
  StopCheck;
  Settings := SettingsFromControls;
  CheckedText := SettingsText(Settings);
  TestAction.Enabled := True;
  If Not ResolveSpeechSettings(Settings, Kind, Options, Reason) Then
    Begin
      StatusLabel.Caption := Reason;
      ShowCaptureAdvice(False);
      UpdateInstall;
      Exit;
    End;
  { One load at a time: a model can need several hundred megabytes. }
  TestAction.Enabled := Not LoadsModel;
  If LoadsModel Then
    StatusLabel.Caption := DictationLoadingMessage
  Else
    StatusLabel.Caption := 'Checking…';
  Checking := True;
  Check := TSpeechCheck.Create(Kind, Options, LoadsModel, @CheckDone);
  UpdateInstall;
End;

Procedure TSpeechSettingsFrame.CheckDone(Sender: TObject);
Var
  Finished: TSpeechCheck;
  EngineName: String;
Begin
  If Sender <> Check Then
    Exit;
  Finished := TSpeechCheck(Sender);
  Checking := False;
  LibraryFound := Finished.LibraryFound;
  CorrectorLibraryFound := Finished.CorrectorLibraryFound;
  CaptureFound := Finished.CaptureFound;
  TestAction.Enabled := True;
  EngineName := SpeechEngineDisplayName(Finished.Kind);
  If Finished.HasCorrector Then
    EngineName := EngineName + ' and ' + SpeechCorrectorDisplayName(Finished.Options.Corrector);
  { The button's hint has this reason too, but not every system shows the hint of a disabled button. }
  If Not Finished.Passed And (Finished.Kind In [spkVosk, spkSherpa]) And (Length(Downloads) = 0) Then
    StatusLabel.Caption := Trim(Finished.Reason + ' ' + NoDownloadsReason)
  Else If Not Finished.Passed Then
    StatusLabel.Caption := Finished.Reason
  Else If Finished.LoadsModel Then
    StatusLabel.Caption := EngineName + ' loaded correctly.'
  Else If Finished.HasCorrector Then
    StatusLabel.Caption := EngineName + ' were found. Choose Test to check that they load.'
  Else
    StatusLabel.Caption := EngineName + ' was found. Choose Test to check that it loads.';
  ShowCaptureAdvice(Finished.CaptureMissing);
  { Files may have been installed or removed by hand since the last check. }
  RefreshDictationAvailability;
  UpdateInstall;
End;

Procedure TSpeechSettingsFrame.CheckIfChanged;
Begin
  { The status belongs to the installation while it runs, and a check follows it. }
  If Assigned(Installer) Then
    Exit;
  If SettingsText(SettingsFromControls) <> CheckedText Then
    StartCheck(False);
End;

Procedure TSpeechSettingsFrame.ShowCaptureAdvice(CaptureMissing: Boolean);
Var
  HasCommand: Boolean;
Begin
  { Nothing to explain when the Install button brings it. }
  CaptureMissing := CaptureMissing And Not HasCapturePart(OfferedDownloads);
  HasCommand := CaptureMissing And IsDebianSystem;
  If HasCommand Then
    CaptureAdviceLabel.Caption := CaptureAdvice + ManualCaptureAdvice + 'Run this command in a terminal, then choose Test:'
  Else If HasCapturePart(Downloads) Then
    CaptureAdviceLabel.Caption := CaptureAdvice + 'Clear the PortAudio library field above, and the Install button can add it.'
  Else
    CaptureAdviceLabel.Caption := CaptureAdvice + ManualCaptureAdvice + 'Install it with your system''s package manager, then choose Test.';
  CaptureCommandEdit.Text := DebianCaptureCommand;
  CaptureAdviceLabel.Visible := CaptureMissing;
  CaptureCommandEdit.Visible := HasCommand;
  CopyAction.Visible := HasCommand;
End;

Procedure TSpeechSettingsFrame.FillEngines;
Var
  Kinds: TSpeechEngineKindArray;
  Kind, SavedKind: TSpeechEngineKind;
  Known: Boolean;
  Reason, ItemText: String;
Begin
  Known := TextToSpeechEngineKind(SavedEngineText, SavedKind, Reason);
  { Vosk comes first, because the registry lists engines in the order of their kinds. }
  Kinds := RegisteredSpeechEngines;
  EngineCombo.Items.BeginUpdate;
  Try
    EngineCombo.Items.Clear;
    EngineCombo.ItemIndex := -1;
    For Kind In Kinds Do
      Begin
        EngineCombo.Items.AddObject(SpeechEngineDisplayName(Kind), TObject(PtrInt(Ord(Kind))));
        If Known And (Kind = SavedKind) Then
          EngineCombo.ItemIndex := EngineCombo.Items.Count - 1;
      End;
    { Shown and kept, not replaced by an engine the user did not choose. }
    If EngineCombo.ItemIndex < 0 Then
      Begin
        If Known Then
          ItemText := SpeechEngineDisplayName(SavedKind)
        Else
          ItemText := SavedEngineText;
        EngineCombo.Items.AddObject(ItemText + ' (not available)', TObject(PtrInt(SavedEngineItem)));
        EngineCombo.ItemIndex := EngineCombo.Items.Count - 1;
      End;
  Finally
    EngineCombo.Items.EndUpdate;
  End;
End;

Procedure TSpeechSettingsFrame.FillCorrectors;
Var
  Kind, SavedKind: TSpeechCorrectorKind;
  Known: Boolean;
  Reason: String;
Begin
  Known := TextToSpeechCorrectorKind(SavedCorrectorText, SavedKind, Reason);
  CorrectorCombo.Items.BeginUpdate;
  Try
    { The index of each item is the order of its kind. }
    CorrectorCombo.Items.Clear;
    For Kind := Low(TSpeechCorrectorKind) To High(TSpeechCorrectorKind) Do
      CorrectorCombo.Items.Add(SpeechCorrectorDisplayName(Kind));
    If Not Known Then
      CorrectorCombo.Items.Add(SavedCorrectorText + ' (not available)');
  Finally
    CorrectorCombo.Items.EndUpdate;
  End;
  If Known Then
    CorrectorCombo.ItemIndex := Ord(SavedKind)
  Else
    CorrectorCombo.ItemIndex := CorrectorCombo.Items.Count - 1;
End;

{ None also when the saved one is not known. }
Function TSpeechSettingsFrame.ChosenCorrector: TSpeechCorrectorKind;
Begin
  Result := scoNone;
  If (CorrectorCombo.ItemIndex > 0) And (CorrectorCombo.ItemIndex <= Ord(High(TSpeechCorrectorKind))) Then
    Result := TSpeechCorrectorKind(CorrectorCombo.ItemIndex);
End;

Function SelectedModel(Combo: TComboBox; Names: TStringList): String;
Begin
  Result := '';
  If (Combo.ItemIndex >= 0) And (Combo.ItemIndex < Names.Count) Then
    Result := Names[Combo.ItemIndex];
End;

Function HasName(Const Names: TStringArray; Const NameToFind: String): Boolean;
Var
  Candidate: String;
Begin
  Result := False;
  For Candidate In Names Do
    If Candidate = NameToFind Then
      Exit(True);
End;

Function TSpeechSettingsFrame.ModelText(Corrector: TSpeechCorrectorKind; Const ModelName: String; IsFound: Boolean): String;
Var
  Download: TSpeechDownload;
  Size: Int64;
Begin
  Result := '';
  Size := 0;
  For Download In Downloads Do
    If (Download.Kind = sptModel) And (Download.Corrector = Corrector) And (InstalledSpeechName(Download) = ModelName) Then
      Begin
        Result := Download.Choice;
        If Result = '' Then
          Result := Download.Title;
        Size := Size + Download.Size;
      End;
  If Result = '' Then
    Begin
      Result := ModelName;
      If Not IsFound Then
        Result := Result + ' (not found)';
    End
  Else If IsFound Then
    Result := Result + ' (installed)'
  Else
    Result := Result + ' (' + FormatFloat('0', Size / 1000000) + ' MB, not installed)';
End;

{ Lists what can be installed, then other models that are in the speech folder. Without a saved name, the only model that is there
  is selected, or else the first that can be installed. }
Procedure TSpeechSettingsFrame.FillModels(Combo: TComboBox; Names: TStringList; Corrector: TSpeechCorrectorKind; Const SelectedName: String);
Var
  Download: TSpeechDownload;
  Found: TStringArray;
  FoundName, ModelName, NewName: String;

  Procedure Add(Const NameToAdd: String);
  Begin
    If (NameToAdd <> '') And (Names.IndexOf(NameToAdd) < 0) Then
      Names.Add(NameToAdd);
  End;

Begin
  Found := Nil;
  If DefaultSpeechFolder <> '' Then
    If Corrector = scoNone Then
      Found := ListVoskModels(DefaultSpeechFolder)
    Else
      Found := ListCorrectorModels(Corrector, DefaultSpeechFolder);
  Names.Clear;
  For Download In Downloads Do
    If (Download.Kind = sptModel) And (Download.Corrector = Corrector) Then
      Add(InstalledSpeechName(Download));
  NewName := SelectedName;
  If (NewName = '') And (Length(Found) = 1) Then
    NewName := Found[0]
  Else If (NewName = '') And (Names.Count > 0) Then
    NewName := Names[0];
  For FoundName In Found Do
    Add(FoundName);
  Add(NewName);
  { Selecting the same position again would leave the old text in the box. }
  Combo.ItemIndex := -1;
  Combo.Items.BeginUpdate;
  Try
    Combo.Items.Clear;
    For ModelName In Names Do
      Combo.Items.Add(ModelText(Corrector, ModelName, HasName(Found, ModelName)));
  Finally
    Combo.Items.EndUpdate;
  End;
  Combo.ItemIndex := Names.IndexOf(NewName);
End;

{ None also when the saved one is not available here. }
Function TSpeechSettingsFrame.ChosenEngine: TSpeechEngineKind;
Var
  ItemKind: PtrInt;
Begin
  Result := spkNone;
  If EngineCombo.ItemIndex < 0 Then
    Exit;
  ItemKind := PtrInt(EngineCombo.Items.Objects[EngineCombo.ItemIndex]);
  If ItemKind <> SavedEngineItem Then
    Result := TSpeechEngineKind(ItemKind);
End;

Function FieldSettings(LibraryEdit, PathEdit: TEdit; Combo: TComboBox; Names: TStringList): TSpeechCorrectorSettings;
Begin
  Result.LibraryPath := Trim(LibraryEdit.Text);
  Result.ModelName := SelectedModel(Combo, Names);
  Result.ModelPath := Trim(PathEdit.Text);
End;

Procedure TSpeechSettingsFrame.KeepFields;
Begin
  If EngineIsShown Then
    PartSettings[ShownEngine] := FieldSettings(EngineLibraryEdit, ModelFolderEdit, ModelCombo, ModelNames);
  If ShownCorrector <> scoNone Then
    PartSettings[ShownCorrector] := FieldSettings(CorrectorLibraryEdit, CorrectorModelPathEdit, CorrectorModelCombo, CorrectorModelNames);
End;

Procedure TSpeechSettingsFrame.ShowFields;
Var
  Kind: TSpeechCorrectorKind;
Begin
  { Half filled fields must not be kept, should a control report its change. }
  EngineIsShown := False;
  ShownCorrector := scoNone;
  ShownEngine := scoNone;
  ModelLabel.Caption := 'Vosk model:';
  EngineLibraryLabel.Caption := 'Vosk library:';
  ModelNoteLabel.Caption := VoskNote;
  If ChosenEngine = spkSherpa Then
    Begin
      ShownEngine := scoSherpa;
      ModelLabel.Caption := 'Model:';
      EngineLibraryLabel.Caption := 'Library:';
      ModelNoteLabel.Caption := SherpaNote;
    End;
  FillModels(ModelCombo, ModelNames, ShownEngine, PartSettings[ShownEngine].ModelName);
  ModelFolderEdit.Text := PartSettings[ShownEngine].ModelPath;
  EngineLibraryEdit.Text := PartSettings[ShownEngine].LibraryPath;
  EngineIsShown := True;
  Kind := ChosenCorrector;
  If (Kind = scoNone) Or (ShownEngine = scoSherpa) Then
    Begin
      CorrectorModelNames.Clear;
      CorrectorModelCombo.Items.Clear;
      CorrectorModelPathEdit.Text := '';
      CorrectorLibraryEdit.Text := '';
      Exit;
    End;
  FillModels(CorrectorModelCombo, CorrectorModelNames, Kind, PartSettings[Kind].ModelName);
  CorrectorModelPathEdit.Text := PartSettings[Kind].ModelPath;
  CorrectorLibraryEdit.Text := PartSettings[Kind].LibraryPath;
  ShownCorrector := Kind;
End;

Procedure TSpeechSettingsFrame.UpdateFields;
Var
  ForVosk, TakesSound, CanChoose, HasCorrector, HasWords: Boolean;
Begin
  ForVosk := ChosenEngine = spkVosk;
  TakesSound := ChosenEngine In [spkVosk, spkSherpa];
  { What is being installed depends on these, so they wait for it. }
  CanChoose := Not Assigned(Installer);
  { The native engines record the sound themselves, and sherpa-onnx is as good as a second pass, so only Vosk can have one. }
  HasCorrector := ForVosk And (ChosenCorrector <> scoNone);
  HasWords := ForVosk And (ChosenCorrector = scoWhisper);
  CorrectorLabel.Enabled := ForVosk;
  CorrectorCombo.Enabled := ForVosk And CanChoose;
  CorrectorModelLabel.Enabled := HasCorrector;
  CorrectorModelCombo.Enabled := HasCorrector And CanChoose And (Trim(CorrectorModelPathEdit.Text) = '');
  CorrectorModelPathLabel.Enabled := HasCorrector;
  CorrectorModelPathEdit.Enabled := HasCorrector And CanChoose;
  CorrectorLibraryLabel.Enabled := HasCorrector;
  CorrectorLibraryEdit.Enabled := HasCorrector And CanChoose;
  ExpectedWordsLabel.Enabled := HasWords;
  ExpectedWordsEdit.Enabled := HasWords;
  CorrectorNoteLabel.Enabled := ForVosk;
  LanguageLabel.Enabled := ChosenEngine <> spkSherpa;
  LanguageCombo.Enabled := ChosenEngine <> spkSherpa;
  ModelLabel.Enabled := TakesSound;
  ModelCombo.Enabled := TakesSound And CanChoose And (Trim(ModelFolderEdit.Text) = '');
  EngineCombo.Enabled := CanChoose;
  EngineLibraryLabel.Enabled := TakesSound;
  EngineLibraryEdit.Enabled := TakesSound And CanChoose;
  CaptureLibraryLabel.Enabled := TakesSound;
  CaptureLibraryEdit.Enabled := TakesSound And CanChoose;
  ModelFolderLabel.Enabled := TakesSound;
  ModelFolderEdit.Enabled := TakesSound And CanChoose;
  ModelNoteLabel.Enabled := TakesSound;
  UpdateInstall;
End;

{ What is missing of the choices on this page. A part whose path the user has chosen is theirs to provide. }
Function TSpeechSettingsFrame.OfferedDownloads: TSpeechDownloadArray;
Var
  Download: TSpeechDownload;
  IsWanted: Boolean;
Begin
  Result := Nil;
  If DefaultSpeechFolder = '' Then
    Exit;
  For Download In MissingSpeechDownloads(DefaultSpeechFolder, Downloads) Do
    Begin
      If Download.Kind = sptCapture Then
        IsWanted := Not CaptureFound And (Trim(CaptureLibraryEdit.Text) = '')
      Else If (Download.Corrector = ShownEngine) And (Download.Kind = sptLibrary) Then
        IsWanted := Not LibraryFound And (Trim(EngineLibraryEdit.Text) = '')
      Else If Download.Corrector = ShownEngine Then
        IsWanted := (Trim(ModelFolderEdit.Text) = '') And (InstalledSpeechName(Download) = SelectedModel(ModelCombo, ModelNames))
      Else If (ShownCorrector = scoNone) Or (Download.Corrector <> ShownCorrector) Then
        IsWanted := False
      Else If Download.Kind = sptLibrary Then
        IsWanted := Not CorrectorLibraryFound And (Trim(CorrectorLibraryEdit.Text) = '')
      Else
        IsWanted := (Trim(CorrectorModelPathEdit.Text) = '') And
          (InstalledSpeechName(Download) = SelectedModel(CorrectorModelCombo, CorrectorModelNames));
      If Not IsWanted Then
        Continue;
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Download;
    End;
End;

{ Why nothing can be installed now, or empty. }
Function TSpeechSettingsFrame.InstallBlockedReason: String;
Begin
  Result := '';
  If Not (ChosenEngine In [spkVosk, spkSherpa]) Then
    Result := 'Only Vosk and sherpa-onnx can be installed here, and another engine is chosen.'
  Else If Length(Downloads) = 0 Then
    Result := NoDownloadsReason
  Else If Checking Then
    Result := 'Wait until the check has finished.'
  Else If (Length(OfferedDownloads) = 0) And Not (HasLibraryPart(Downloads, ShownEngine) And HasLibraryPart(Downloads, ShownCorrector)) Then
    Result := 'Nothing to install. Some of what you chose has no automatic installation on this platform.'
  Else If Length(OfferedDownloads) = 0 Then
    Result := 'Nothing to install. The chosen libraries and models are already there, or you have chosen their paths above.';
End;

Procedure TSpeechSettingsFrame.UpdateInstall;
Var
  Reason: String;
Begin
  If Assigned(Installer) Then
    Begin
      InstallAction.Caption := 'Cancel';
      InstallAction.Hint := 'Stop the installation and remove what was downloaded.';
      InstallAction.Enabled := Not Cancelling;
      Exit;
    End;
  Reason := InstallBlockedReason;
  InstallAction.Caption := InstallCaption;
  InstallAction.Enabled := Reason = '';
  If Reason = '' Then
    Reason := 'Download the chosen libraries and models that are missing. You are asked first.';
  InstallAction.Hint := Reason;
End;

Procedure TSpeechSettingsFrame.SetDownloads(Const NewDownloads: TSpeechDownloadArray; Const NewReason: String);
Begin
  Downloads := Copy(NewDownloads);
  NoDownloadsReason := NewReason;
  { Not the model that was only suggested from the old list. }
  PartSettings[scoNone].ModelName := SavedModelName;
  ShowFields;
  UpdateInstall;
End;

Function InstallQuestion(Const Offered: TSpeechDownloadArray): String;
Var
  Download, Part: TSpeechDownload;
  PartName, LastName, Addresses: String;
  Size: Int64;
Begin
  Result := 'This will be downloaded:' + LineEnding + LineEnding;
  LastName := '';
  For Download In Offered Do
    Begin
      { The files of one part follow each other, and are described together. }
      PartName := InstalledSpeechName(Download);
      If PartName = LastName Then
        Continue;
      LastName := PartName;
      Size := 0;
      Addresses := '';
      For Part In Offered Do
        If InstalledSpeechName(Part) = PartName Then
          Begin
            Size := Size + Part.Size;
            Addresses := Addresses + Part.WebAddress + LineEnding;
          End;
      Result := Result + Download.Title + ', ' + FormatFloat('0.0', Size / 1000000) + ' MB, licence: ' + Download.Licence + LineEnding +
        Addresses + LineEnding;
    End;
  Result := Result + 'It will be installed in:' + LineEnding + DefaultSpeechFolder + LineEnding + LineEnding + 'Download and install it now?';
End;

Procedure TSpeechSettingsFrame.InstallActionExecute(Sender: TObject);
Var
  Offered: TSpeechDownloadArray;
Begin
  If Assigned(Installer) Then
    Begin
      { The outcome is awaited, because the last step may already have been done. }
      Cancelling := True;
      Installer.Terminate;
      StatusLabel.Caption := 'Cancelling…';
      UpdateInstall;
      Exit;
    End;
  Offered := OfferedDownloads;
  If (InstallBlockedReason <> '') Or Not SpeechQuestionRoutine(InstallQuestion(Offered)) Then
    Begin
      UpdateInstall;
      Exit;
    End;
  StopCheck;
  Cancelling := False;
  TestAction.Enabled := False;
  StatusLabel.Caption := 'Starting the download…';
  Installer := TSpeechInstaller.Create(DefaultSpeechFolder, Offered);
  { In time, because the events are called on this thread. }
  Installer.OnProgress := @InstallProgress;
  Installer.OnDone := @InstallDone;
  UpdateFields;
End;

Procedure TSpeechSettingsFrame.InstallProgress(Sender: TObject);
Begin
  If (Sender = Installer) And Not Cancelling Then
    StatusLabel.Caption := Installer.StatusText;
End;

Procedure TSpeechSettingsFrame.InstallDone(Sender: TObject);
Var
  Finished: TSpeechInstaller;
Begin
  If Sender <> Installer Then
    Exit;
  Finished := Installer;
  Installer := Nil;
  TestAction.Enabled := True;
  { The lists say what is installed. }
  KeepFields;
  ShowFields;
  UpdateFields;
  Case Finished.Outcome Of
    sioInstalled:
      Begin
        StartCheck(True);
        { Now, because the page may be closed before the model has loaded. }
        RefreshDictationAvailability;
      End;
    sioCancelled: StatusLabel.Caption := 'The installation was cancelled. Nothing was changed.';
  Else
    StatusLabel.Caption := Finished.Reason;
  End;
  { Last, because StartCheck frees retired threads and this one is still calling. }
  RetiredThreads.Add(Finished);
End;

Procedure TSpeechSettingsFrame.CopyActionExecute(Sender: TObject);
Begin
  Clipboard.AsText := CaptureCommandEdit.Text;
End;

Procedure TSpeechSettingsFrame.SettingsToControls(Const Settings: TSpeechSettings);
Var
  Kind: TSpeechCorrectorKind;
Begin
  SavedEngineText := Settings.EngineText;
  SavedCorrectorText := Settings.CorrectorText;
  SavedModelName := Settings.ModelName;
  { The fields still hold the earlier settings. }
  EngineIsShown := False;
  ShownCorrector := scoNone;
  PartSettings[scoNone].LibraryPath := Settings.EngineLibrary;
  PartSettings[scoNone].ModelName := Settings.ModelName;
  PartSettings[scoNone].ModelPath := Settings.ModelFolder;
  For Kind := Low(Settings.Correctors) To High(Settings.Correctors) Do
    PartSettings[Kind] := Settings.Correctors[Kind];
  FillEngines;
  FillCorrectors;
  ShowFields;
  LanguageCombo.Text := Settings.Language;
  CaptureLibraryEdit.Text := Settings.CaptureLibrary;
  InputDeviceEdit.Text := Settings.InputDevice;
  ExpectedWordsEdit.Text := Settings.ExpectedWords;
  UpdateFields;
  CheckIfChanged;
End;

Function TSpeechSettingsFrame.SettingsFromControls: TSpeechSettings;
Var
  Kind: TSpeechCorrectorKind;
Begin
  Result := DefaultSpeechSettings;
  If ChosenEngine <> spkNone Then
    Result.EngineText := SpeechEngineKindToText(ChosenEngine)
  Else If EngineCombo.ItemIndex >= 0 Then
    Result.EngineText := SavedEngineText;
  If Trim(LanguageCombo.Text) <> '' Then
    Result.Language := Trim(LanguageCombo.Text);
  KeepFields;
  Result.EngineLibrary := PartSettings[scoNone].LibraryPath;
  Result.ModelName := PartSettings[scoNone].ModelName;
  Result.ModelFolder := PartSettings[scoNone].ModelPath;
  For Kind := Low(Result.Correctors) To High(Result.Correctors) Do
    Result.Correctors[Kind] := PartSettings[Kind];
  Result.CaptureLibrary := Trim(CaptureLibraryEdit.Text);
  Result.InputDevice := Trim(InputDeviceEdit.Text);
  Result.CorrectorText := SpeechCorrectorKindToText(ChosenCorrector);
  If CorrectorCombo.ItemIndex > Ord(High(TSpeechCorrectorKind)) Then
    Result.CorrectorText := SavedCorrectorText;
  Result.ExpectedWords := Trim(ExpectedWordsEdit.Text);
End;

Procedure TSpeechSettingsFrame.LoadFromConfig;
Begin
  SettingsToControls(ReadSpeechSettings);
End;

Function TSpeechSettingsFrame.SaveToConfig(Out ErrorText: String): Boolean;
Begin
  Result := WriteSpeechSettings(SettingsFromControls, ErrorText);
  RefreshDictationAvailability;
End;

Procedure TSpeechSettingsFrame.EngineComboChange(Sender: TObject);
Begin
  KeepFields;
  ShowFields;
  UpdateFields;
  CheckIfChanged;
End;

Procedure TSpeechSettingsFrame.CorrectorComboChange(Sender: TObject);
Begin
  KeepFields;
  ShowFields;
  UpdateFields;
  CheckIfChanged;
End;

Procedure TSpeechSettingsFrame.OptionEditingDone(Sender: TObject);
Begin
  { A chosen path takes the place of the list above it. }
  UpdateFields;
  CheckIfChanged;
End;

Procedure TSpeechSettingsFrame.TestActionExecute(Sender: TObject);
Begin
  StartCheck(True);
End;

Initialization

RetiredThreads := TFPList.Create;
RegisterClass(TSpeechSettingsFrame);
RegisterDictationSettings(TSpeechSettingsFrame);

Finalization

FreeRetiredThreads(True);
FreeAndNil(RetiredThreads);

End.
