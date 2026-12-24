Unit SpeechSettingsFrame;

{ Speech input settings frame (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ActnList, MemoDictation, SpeechConfig;

Type
  { Loading the settings checks for the engine's files on a worker. Only the Test command loads a model, and nothing here
    opens the microphone. }
  TSpeechSettingsFrame = Class(TFrame, IDictationSettings)
    ActionList: TActionList;
    TestAction: TAction;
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
    StatusLabel: TLabel;
    Procedure EngineComboChange(Sender: TObject);
    Procedure OptionEditingDone(Sender: TObject);
    Procedure TestActionExecute(Sender: TObject);
  Private
    Check: TThread;
    CheckedText: String; { the settings that the shown state belongs to }
    SavedEngineText: String;
    Procedure FillEngines;
    Procedure UpdateFields;
    Procedure StartCheck(LoadsModel: Boolean);
    Procedure CheckIfChanged;
    Procedure StopCheck;
    Procedure CheckDone(Sender: TObject);
  Public
    Destructor Destroy; Override;
    Procedure LoadFromConfig;
    Function SaveToConfig(Out ErrorText: String): Boolean;
    Procedure SettingsToControls(Const Settings: TSpeechSettings);
    Function SettingsFromControls: TSpeechSettings;
  End;

Implementation

{$R *.lfm}

Uses
  Math, SpeechEngine, SpeechLibrary, SpeechDictation;

Const
  { The combo item for a saved engine that this platform does not have. }
  SavedEngineItem = -1;

Type
  { Looks for one engine's files, or loads the engine and frees it again. }
  TSpeechCheck = Class(TThread)
  Private
    Kind: TSpeechEngineKind;
    Options: TSpeechEngineOptions;
    LoadsModel: Boolean;
    Passed: Boolean;
    Reason: String;
    OnDone: TNotifyEvent; { read and cleared on the main thread only }
    Procedure Deliver;
    Procedure RunCheck;
  Protected
    Procedure Execute; Override;
  Public
    Constructor Create(NewKind: TSpeechEngineKind; Const NewOptions: TSpeechEngineOptions; WithModel: Boolean; DoneHandler: TNotifyEvent);
  End;

Var
  { Checks whose frame has gone or has moved on. A model load cannot be interrupted, and closing Settings must not wait for it. }
  RetiredChecks: TFPList;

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
      { Loading PortAudio opens no device. }
      CaptureLibrary := LoadSpeechLibrary(slkPortAudio, Options.CaptureLibrary, Options.SpeechFolder);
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

Procedure FreeRetiredChecks(WaitForAll: Boolean);
Var
  Index: Integer;
  Retired: TSpeechCheck;
Begin
  For Index := RetiredChecks.Count - 1 DownTo 0 Do
    Begin
      Retired := TSpeechCheck(RetiredChecks[Index]);
      If Not (WaitForAll Or Retired.Finished) Then
        Continue;
      RetiredChecks.Delete(Index);
      Retired.WaitFor;
      TThread.RemoveQueuedEvents(Retired);
      Retired.Free;
    End;
End;

Destructor TSpeechSettingsFrame.Destroy;
Begin
  StopCheck;
  Inherited Destroy;
End;

Procedure TSpeechSettingsFrame.StopCheck;
Begin
  If Assigned(Check) Then
    Begin
      TSpeechCheck(Check).OnDone := Nil;
      RetiredChecks.Add(Check);
      Check := Nil;
    End;
  FreeRetiredChecks(False);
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
      Exit;
    End;
  { One load at a time: a model can need several hundred megabytes. }
  TestAction.Enabled := Not LoadsModel;
  If LoadsModel Then
    StatusLabel.Caption := DictationLoadingMessage
  Else
    StatusLabel.Caption := 'Checking…';
  Check := TSpeechCheck.Create(Kind, Options, LoadsModel, @CheckDone);
End;

Procedure TSpeechSettingsFrame.CheckDone(Sender: TObject);
Var
  Finished: TSpeechCheck;
Begin
  If Sender <> Check Then
    Exit;
  Finished := TSpeechCheck(Sender);
  TestAction.Enabled := True;
  If Not Finished.Passed Then
    StatusLabel.Caption := Finished.Reason
  Else If Finished.LoadsModel Then
    StatusLabel.Caption := SpeechEngineDisplayName(Finished.Kind) + ' loaded correctly.'
  Else
    StatusLabel.Caption := SpeechEngineDisplayName(Finished.Kind) + ' was found. Choose Test to check that it loads.';
End;

Procedure TSpeechSettingsFrame.CheckIfChanged;
Begin
  If SettingsText(SettingsFromControls) <> CheckedText Then
    StartCheck(False);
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

Procedure TSpeechSettingsFrame.UpdateFields;
Var
  ForVosk: Boolean;
Begin
  ForVosk := SettingsFromControls.EngineText = SpeechEngineKindToText(spkVosk);
  EngineLibraryLabel.Enabled := ForVosk;
  EngineLibraryEdit.Enabled := ForVosk;
  CaptureLibraryLabel.Enabled := ForVosk;
  CaptureLibraryEdit.Enabled := ForVosk;
  ModelFolderLabel.Enabled := ForVosk;
  ModelFolderEdit.Enabled := ForVosk;
  ModelNoteLabel.Enabled := ForVosk;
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

RetiredChecks := TFPList.Create;
RegisterClass(TSpeechSettingsFrame);
RegisterDictationSettings(TSpeechSettingsFrame);

Finalization

FreeRetiredChecks(True);
FreeAndNil(RetiredChecks);

End.
