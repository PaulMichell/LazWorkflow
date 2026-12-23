Unit AssistantTestSettingsFrame;

{ Configured-test settings editor (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, Forms, Controls, StdCtrls, Spin, AssistantTestSettings;

Type
  TAssistantTestSettingsFrame = Class(TFrame)
    ProjectLabel: TLabel;
    EnabledCheck: TCheckBox;
    ExecutableLabel: TLabel;
    ExecutableEdit: TEdit;
    BrowseButton: TButton;
    ArgumentLabel: TLabel;
    ArgumentMemo: TMemo;
    TimeoutLabel: TLabel;
    TimeoutEdit: TSpinEdit;
    ReportCombo: TComboBox;
    MinimumLabel: TLabel;
    MinimumEdit: TSpinEdit;
    NoteLabel: TLabel;
    Procedure Browse(Sender: TObject);
  Private
    Settings: TAssistantTestSettings;
    Procedure Store;
  Public
    Destructor Destroy; Override;
    Procedure Load(Const ConfigRoot, ProjectFile: String);
    Function Validate(Out ErrorText: String): Boolean;
    Procedure Save;
  End;

Implementation

{$R *.lfm}

Uses
  Dialogs;

Destructor TAssistantTestSettingsFrame.Destroy;
Begin
  Settings.Free;
  Inherited Destroy;
End;

Procedure TAssistantTestSettingsFrame.Load(Const ConfigRoot, ProjectFile: String);
Begin
  FreeAndNil(Settings);
  Settings := TAssistantTestSettings.Create(ConfigRoot, ProjectFile);
  Settings.Load;
  Enabled := ProjectFile <> '';
  ProjectLabel.Caption := 'Target: ' + ProjectFile;
  If ProjectFile = '' Then ProjectLabel.Caption := 'Select a saved project or package to configure its test command.';
  EnabledCheck.Checked := Settings.Enabled;
  ExecutableEdit.Text := Settings.Executable;
  If Settings.ReportFormat = 'fpcunit-xml' Then ReportCombo.ItemIndex := 1
  Else ReportCombo.ItemIndex := 0;
  MinimumEdit.Value := Settings.MinimumTests;
  ArgumentMemo.Lines.Assign(Settings.Arguments);
  TimeoutEdit.Value := Settings.TimeoutSeconds;
End;

Procedure TAssistantTestSettingsFrame.Store;
Begin
  If Not Assigned(Settings) Then Exit;
  Settings.Enabled := EnabledCheck.Checked;
  Settings.Executable := Trim(ExecutableEdit.Text);
  If ReportCombo.ItemIndex = 1 Then Settings.ReportFormat := 'fpcunit-xml'
  Else Settings.ReportFormat := 'exit-code';
  Settings.MinimumTests := MinimumEdit.Value;
  Settings.Arguments.Assign(ArgumentMemo.Lines);
  Settings.TimeoutSeconds := TimeoutEdit.Value;
End;

Function TAssistantTestSettingsFrame.Validate(Out ErrorText: String): Boolean;
Begin
  ErrorText := '';
  If Not Enabled Then Exit(True);
  Store;
  Result := Settings.Validate(ErrorText);
End;

Procedure TAssistantTestSettingsFrame.Save;
Begin
  If Not Enabled Then Exit;
  Store;
  Settings.Save;
End;

Procedure TAssistantTestSettingsFrame.Browse(Sender: TObject);
Var
  Dialog: TOpenDialog;
Begin
  Dialog := TOpenDialog.Create(Self);
  Try
    Dialog.Title := 'Select the project test executable';
    Dialog.Options := [ofFileMustExist];
    If Dialog.Execute Then ExecutableEdit.Text := Dialog.FileName;
  Finally
    Dialog.Free;
  End;
End;
End.
