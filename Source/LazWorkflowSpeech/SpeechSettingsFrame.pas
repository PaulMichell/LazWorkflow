Unit SpeechSettingsFrame;

{ Speech input settings frame (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ActnList, MemoDictation, SpeechConfig, SpeechLibrary, SpeechInstaller;

Type
  { Loading the settings checks for the engine's files on a worker. Only the Test command loads a model, and nothing here
    opens the microphone. Nothing is downloaded until the user has agreed to it. }
  TSpeechSettingsFrame = Class(TFrame, IDictationSettings)
    ActionList: TActionList;
    TestAction: TAction;
    InstallAction: TAction;
    CopyAction: TAction;
    SpeechGroup: TGroupBox;
    EngineLabel: TLabel;
    EngineCombo: TComboBox;
    LanguageLabel: TLabel;
    LanguageCombo: TComboBox;
    EngineLibraryLabel: TLabel;
    EngineLibraryEdit: TEdit;
    CaptureLibraryLabel: TLabel;
    CaptureLibraryEdit: TEdit;
    ModelFolderLabel: TLabel;
    ModelFolderEdit: TEdit;
    InputDeviceLabel: TLabel;
    InputDeviceEdit: TEdit;
    ModelNoteLabel: TLabel;
    TestButton: TButton;
    InstallButton: TButton;
    StatusLabel: TLabel;
    CaptureAdviceLabel: TLabel;
    CaptureCommandEdit: TEdit;
    CopyButton: TButton;
    Procedure EngineComboChange(Sender: TObject);
    Procedure OptionEditingDone(Sender: TObject);
    Procedure TestActionExecute(Sender: TObject);
    Procedure InstallActionExecute(Sender: TObject);
    Procedure CopyActionExecute(Sender: TObject);
  Private
    Check: TThread;
    Checking: Boolean; { Check has not reported yet }
    CheckedText: String; { the settings that the shown state belongs to }
    SavedEngineText: String;
    Installer: TSpeechInstaller; { Nil unless an installation runs }
    Cancelling: Boolean;
    Downloads: TSpeechDownloadArray; { all that this platform has }
    NoDownloadsReason: String;
    LibraryFound, CaptureFound: Boolean; { by the last check, in any place }
    Procedure FillEngines;
    Procedure UpdateFields;
    Procedure UpdateInstall;
    Procedure StartCheck(LoadsModel: Boolean);
    Procedure CheckIfChanged;
    Procedure StopCheck;
    Procedure CheckDone(Sender: TObject);
    Function IsForVosk: Boolean;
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
  Math, Dialogs, Clipbrd, SpeechEngine, SpeechDictation, SpeechMemoController;

Const
  { The combo item for a saved engine that this platform does not have. }
  SavedEngineItem = -1;

  InstallCaption = 'Install Vosk…';
  DebianCaptureCommand = 'sudo apt install libportaudio2';
  CaptureAdvice = 'PortAudio is missing. It records from the microphone. ';
  ManualCaptureAdvice = 'The button above cannot install it. ';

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
    CaptureMissing, CaptureFound: Boolean; { an unusable library is neither }
    OnDone: TNotifyEvent; { read and cleared on the main thread only }
    Procedure Deliver;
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
  Result := MessageDlg('Install Vosk', QuestionText, mtConfirmation, [mbYes, mbCancel], 0, mbCancel) = mrYes;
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

Procedure TSpeechCheck.RunCheck;
Var
  EngineClass: TSpeechEngineClass;
  Engine: TSpeechEngine;
  CaptureLibrary: TSpeechLibrary;
Begin
  EngineClass := FindSpeechEngine(Kind, Reason);
  If Not Assigned(EngineClass) Then
    Exit;
  { Both libraries are looked for first, so that everything that is missing is known even when the engine fails. }
  If Kind = spkVosk Then
    LibraryFound := SpeechLibraryRoutine(slkVosk, Options.EngineLibrary, Options.SpeechFolder).State = slsLoaded;
  If Not EngineClass.CapturesOwnAudio Then
    Begin
      { Loading PortAudio opens no device. }
      CaptureLibrary := SpeechLibraryRoutine(slkPortAudio, Options.CaptureLibrary, Options.SpeechFolder);
      CaptureMissing := CaptureLibrary.State = slsMissing;
      CaptureFound := CaptureLibrary.State = slsLoaded;
    End;
  If LoadsModel Then
    Begin
      Engine := EngineClass.Create(Options);
      Try
        Passed := Engine.Load;
        Reason := Engine.LastError;
      Finally
        Engine.Free;
      End;
    End
  Else
    Passed := EngineClass.CheckAvailable(Options, Reason);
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
  FindSpeechDownloads(Downloads, NoDownloadsReason);
End;

Destructor TSpeechSettingsFrame.Destroy;
Begin
  StopInstall;
  StopCheck;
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
Begin
  Result := Settings.EngineText + LineEnding + Settings.Language + LineEnding + Settings.EngineLibrary + LineEnding +
    Settings.CaptureLibrary + LineEnding + Settings.ModelFolder + LineEnding + Settings.InputDevice;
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
Begin
  If Sender <> Check Then
    Exit;
  Finished := TSpeechCheck(Sender);
  Checking := False;
  LibraryFound := Finished.LibraryFound;
  CaptureFound := Finished.CaptureFound;
  TestAction.Enabled := True;
  { The button's hint has this reason too, but not every system shows the hint of a disabled button. }
  If Not Finished.Passed And IsForVosk And (Length(Downloads) = 0) Then
    StatusLabel.Caption := Trim(Finished.Reason + ' ' + NoDownloadsReason)
  Else If Not Finished.Passed Then
    StatusLabel.Caption := Finished.Reason
  Else If Finished.LoadsModel Then
    StatusLabel.Caption := SpeechEngineDisplayName(Finished.Kind) + ' loaded correctly.'
  Else
    StatusLabel.Caption := SpeechEngineDisplayName(Finished.Kind) + ' was found. Choose Test to check that it loads.';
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

Function TSpeechSettingsFrame.IsForVosk: Boolean;
Begin
  Result := SettingsFromControls.EngineText = SpeechEngineKindToText(spkVosk);
End;

Procedure TSpeechSettingsFrame.UpdateFields;
Var
  ForVosk, CanChoose: Boolean;
Begin
  ForVosk := IsForVosk;
  { What is being installed depends on these, so they wait for it. }
  CanChoose := Not Assigned(Installer);
  EngineCombo.Enabled := CanChoose;
  EngineLibraryLabel.Enabled := ForVosk;
  EngineLibraryEdit.Enabled := ForVosk And CanChoose;
  CaptureLibraryLabel.Enabled := ForVosk;
  CaptureLibraryEdit.Enabled := ForVosk And CanChoose;
  ModelFolderLabel.Enabled := ForVosk;
  ModelFolderEdit.Enabled := ForVosk And CanChoose;
  ModelNoteLabel.Enabled := ForVosk;
  UpdateInstall;
End;

{ What is missing. A part whose path the user has chosen is theirs to provide. }
Function TSpeechSettingsFrame.OfferedDownloads: TSpeechDownloadArray;
Var
  Download: TSpeechDownload;
  IsProvided: Boolean;
Begin
  Result := Nil;
  If DefaultSpeechFolder = '' Then
    Exit;
  For Download In MissingSpeechDownloads(DefaultSpeechFolder, Downloads) Do
    Begin
      If Download.Kind = sptLibrary Then
        IsProvided := LibraryFound Or (Trim(EngineLibraryEdit.Text) <> '')
      Else If Download.Kind = sptCapture Then
        IsProvided := CaptureFound Or (Trim(CaptureLibraryEdit.Text) <> '')
      Else
        IsProvided := Trim(ModelFolderEdit.Text) <> '';
      If IsProvided Then
        Continue;
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Download;
    End;
End;

{ Why nothing can be installed now, or empty. }
Function TSpeechSettingsFrame.InstallBlockedReason: String;
Begin
  Result := '';
  If Not IsForVosk Then
    Result := 'Only Vosk can be installed here, and another engine is chosen.'
  Else If Length(Downloads) = 0 Then
    Result := NoDownloadsReason
  Else If Checking Then
    Result := 'Wait until the check has finished.'
  Else If Length(OfferedDownloads) = 0 Then
    Result := 'Nothing to install. All the parts are already there, or you have chosen their paths above.';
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
    Reason := 'Download the parts that are missing. You are asked first.';
  InstallAction.Hint := Reason;
End;

Procedure TSpeechSettingsFrame.SetDownloads(Const NewDownloads: TSpeechDownloadArray; Const NewReason: String);
Begin
  Downloads := Copy(NewDownloads);
  NoDownloadsReason := NewReason;
  UpdateInstall;
End;

Function InstallQuestion(Const Offered: TSpeechDownloadArray): String;
Var
  Download: TSpeechDownload;
Begin
  Result := 'This will be downloaded:' + LineEnding + LineEnding;
  For Download In Offered Do
    Result := Result + Download.Title + LineEnding + Download.WebAddress + LineEnding + FormatFloat('0.0', Download.Size / 1000000) +
      ' MB, licence: ' + Download.Licence + LineEnding + LineEnding;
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
Begin
  SavedEngineText := Settings.EngineText;
  FillEngines;
  LanguageCombo.Text := Settings.Language;
  EngineLibraryEdit.Text := Settings.EngineLibrary;
  CaptureLibraryEdit.Text := Settings.CaptureLibrary;
  ModelFolderEdit.Text := Settings.ModelFolder;
  ModelFolderEdit.TextHint := DefaultSpeechFolder;
  InputDeviceEdit.Text := Settings.InputDevice;
  UpdateFields;
  CheckIfChanged;
End;

Function TSpeechSettingsFrame.SettingsFromControls: TSpeechSettings;
Var
  ItemKind: PtrInt;
Begin
  Result := DefaultSpeechSettings;
  If EngineCombo.ItemIndex >= 0 Then
    Begin
      ItemKind := PtrInt(EngineCombo.Items.Objects[EngineCombo.ItemIndex]);
      If ItemKind = SavedEngineItem Then
        Result.EngineText := SavedEngineText
      Else
        Result.EngineText := SpeechEngineKindToText(TSpeechEngineKind(ItemKind));
    End;
  If Trim(LanguageCombo.Text) <> '' Then
    Result.Language := Trim(LanguageCombo.Text);
  Result.EngineLibrary := Trim(EngineLibraryEdit.Text);
  Result.CaptureLibrary := Trim(CaptureLibraryEdit.Text);
  Result.ModelFolder := Trim(ModelFolderEdit.Text);
  Result.InputDevice := Trim(InputDeviceEdit.Text);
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
  UpdateFields;
  CheckIfChanged;
End;

Procedure TSpeechSettingsFrame.OptionEditingDone(Sender: TObject);
Begin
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
