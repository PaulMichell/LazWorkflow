Program DictationAbsentTest;

{ Both windows without the speech package (c) 2026 Michell Computing.

  Do not use SpeechMemoController, SpeechSettingsFrame or RegLazWorkflowCommon here: they would install dictation.
  A capture of each window goes to LAZ_TEST_OUTPUT_DIR. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, Controls, Classes, SysUtils, Graphics, Process, FileUtil, AssistantTestIDEHost, BaseIDEIntf, LazConfigStorage,
  LazIDEIntf, ProjectIntf, fpjson, SpellCheckerConfig, WorkflowSettings, MemoDictation, ManageRepositoryForm, ProjectAssistantForm,
  AssistantSettingsForm;

Type
  TIDE = Class(TLazIDEInterface)
  Public
    Function GetActiveProject: TLazProject; Override;
    Class Function GetPrimaryConfigPath: String; Override;
  End;

Var
  FailureCount: Integer;
  ConfigRoot: String;

Function TIDE.GetActiveProject: TLazProject;
Begin
  Result := Nil;
End;

Class Function TIDE.GetPrimaryConfigPath: String;
Begin
  Result := ConfigRoot;
End;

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

Function MemoryConfig(Const FileName: String; LoadFromDisk: Boolean): TConfigStorage;
Begin
  Result := TConfigMemStorage.Create('', False);
End;

Procedure PumpFor(Milliseconds: Integer);
Var
  Deadline: QWord;
Begin
  Deadline := GetTickCount64 + Milliseconds;
  Repeat
    Application.ProcessMessages;
    CheckSynchronize(5);
  Until GetTickCount64 >= Deadline;
End;

Procedure Capture(Form: TForm; Const View: String);
Var
  Directory: String;
  Bitmap: TBitmap;
  PNG: TPortableNetworkGraphic;
Begin
  Directory := GetEnvironmentVariable('LAZ_TEST_OUTPUT_DIR');
  If Directory = '' Then
    Exit;
  Bitmap := Form.GetFormImage;
  PNG := TPortableNetworkGraphic.Create;
  Try
    PNG.Assign(Bitmap);
    PNG.SaveToFile(IncludeTrailingPathDelimiter(Directory) + 'absent-' + View + '.png');
  Finally
    PNG.Free;
    Bitmap.Free;
  End;
End;

Function Git(Const Root: String; Const Arguments: Array Of String): String;
Var
  Full: Array Of String;
  Index: Integer;
Begin
  SetLength(Full, Length(Arguments) + 2);
  Full[0] := '-C';
  Full[1] := Root;
  For Index := 0 To High(Arguments) Do
    Full[Index + 2] := Arguments[Index];
  If Not RunCommand('git', Full, Result) Then
    Raise Exception.Create('git ' + Arguments[0] + ' failed: ' + Result);
End;

{ The space between two buttons in one row. }
Function Gap(First, Second: TControl): Integer;
Begin
  Result := Second.Left - (First.Left + First.Width);
End;

Procedure TestPrompt;
Var
  Form: TProjectAssistantForm;
Begin
  Form := TProjectAssistantForm.Create(Nil);
  Try
    Form.SetBounds(0, 0, 1278, 661);
    Form.Show;
    PumpFor(300);
    Capture(Form, 'prompt');
    Check('the assistant has no dictation', Not Assigned(Form.Dictation));
    Check('its button is hidden', Not Form.DictateButton.IsControlVisible);
    Check('its status is hidden', Not Form.DictationStatusLabel.IsControlVisible);
    Check('it leaves no gap', Gap(Form.StopButton, Form.NewConversationButton) = Gap(Form.SendButton, Form.StopButton));
    Form.DictateActionExecute(Nil);
    Check('the command does nothing', Not Assigned(Form.Dictation));

    { There is no connection here, so make the form ready to steer. It takes the text, is refused, and puts it back. }
    Form.InputMemo.Text := 'hello';
    Form.FSending := True;
    Form.SendAction.Enabled := True;
    Form.SendActionExecute(Nil);
    Check('Send still works', Form.InputMemo.Text = 'hello');
    Form.FSending := False;
    Form.Hide;
    Check('the window hides', Not Form.Visible);
  Finally
    Form.FSending := False;
    Form.Free;
  End;
End;

Procedure TestCommitMessage(Const Root: String);
Var
  Form: TManageRepositoryForm;
  Subject: String;
  Deadline: QWord;
Begin
  Form := TManageRepositoryForm.Create(Nil);
  Try
    Form.SetBounds(0, 0, 1190, 660);
    Form.SetRepository(Root);
    Form.Show;
    Form.Pages.ActivePage := Form.ChangesTab;
    Form.PagesChange(Nil);
    Deadline := GetTickCount64 + 10000;
    While (Form.StagedList.Items.Count = 0) And (GetTickCount64 < Deadline) Do
      PumpFor(20);
    Check('the staged file is listed', Form.StagedList.Items.Count = 1);
    PumpFor(300);
    Capture(Form, 'commit');
    Check('the repository window has no dictation', Not Form.DictateAction.Visible);
    Check('its button is hidden', Not Form.DictateButton.IsControlVisible);
    Check('its status is hidden', Not Form.DictationStatusLabel.IsControlVisible);
    Check('it leaves no gap', Gap(Form.SuggestButton, Form.PushCheckBox) = Gap(Form.CommitButton, Form.SuggestButton));
    Form.DictateActionExecute(Nil);
    Form.Hide;
    Form.Show;
    Form.MessageEditor.Text := 'typed message';
    Form.CommitActionExecute(Nil);
    { Do not receive the job's result here. The form reports it in a dialog that nobody would close. }
    Deadline := GetTickCount64 + 10000;
    Repeat
      Sleep(100);
      Subject := Trim(Git(Root, ['log', '-1', '--format=%s']));
    Until (Subject <> 'initial') Or (GetTickCount64 > Deadline);
    Check('Commit still works', Subject = 'typed message');
  Finally
    Form.Free;
  End;
End;

Function SpeechSectionText: String;
Var
  Section: TJSONObject;
Begin
  Section := ReadWorkflowSection('speech');
  Try
    Result := '';
    If Assigned(Section) Then
      Result := Section.AsJSON;
  Finally
    Section.Free;
  End;
End;

{ Someone may have used speech before and removed the package. Their options must survive a save. }
Procedure TestSettings;
Var
  Dialog: TAssistantSettingsForm;
  Section: TJSONObject;
  Saved, ErrorText: String;
  IDE: TIDE;
Begin
  Section := TJSONObject.Create(['engine', 'vosk', 'language', 'fr-FR', 'later_option', 7]);
  Try
    Check('a speech section from an earlier install', WriteWorkflowSection('speech', Section, ErrorText));
  Finally
    Section.Free;
  End;
  Saved := SpeechSectionText;
  WorkflowSpellConfig.SetStorageFileName(WorkflowSettingsPath);
  IDE := TIDE.Create(Nil);
  LazarusIDE := IDE;
  Try
    Dialog := TAssistantSettingsForm.Create(Nil);
    Try
      Dialog.LoadFromConfig;
      Dialog.Show;
      PumpFor(300);
      Capture(Dialog, 'settings');
      Check('the Speech page is hidden', Not Dialog.SpeechPage.TabVisible);
      Check('the other pages are not', Dialog.SpellingPage.TabVisible And Dialog.TestsPage.TabVisible);
      Dialog.SaveToConfig;
    Finally
      Dialog.Free;
    End;
  Finally
    LazarusIDE := Nil;
    IDE.Free;
  End;
  Section := ReadWorkflowSection('assistant');
  Check('the dialog saved its own options', Assigned(Section) And (Section.Count > 0));
  Section.Free;
  Check('saving keeps the speech section', (Saved <> '') And (SpeechSectionText = Saved));
End;

Var
  Root, Settings: String;
  Guid: TGuid;
  Staged: TStringList;
Begin
  Try
    Application.Initialize;
    GetIDEConfigStorage := @MemoryConfig;
    CreateGUID(Guid);
    Root := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-no-dictation-' + GUIDToString(Guid);
    Settings := Root + '-settings';
    ForceDirectories(Root);
    ForceDirectories(Settings);
    ConfigRoot := Settings;
    SetWorkflowSettingsDirectory(Settings);
    Git(Root, ['init', '--quiet']);
    Git(Root, ['config', 'user.name', 'Test']);
    Git(Root, ['config', 'user.email', 'test@example.invalid']);
    Git(Root, ['config', 'commit.gpgsign', 'false']);
    Git(Root, ['commit', '--allow-empty', '-qm', 'initial']);
    Staged := TStringList.Create;
    Try
      Staged.Text := 'staged';
      Staged.SaveToFile(Root + PathDelim + 'staged.txt');
    Finally
      Staged.Free;
    End;
    Git(Root, ['add', '--', 'staged.txt']);
    Try
      Check('no speech package is registered', Not Assigned(CreateMemoDictation(Nil, Nil)));
      TestPrompt;
      TestCommitMessage(Root);
      TestSettings;
    Finally
      SetWorkflowSettingsDirectory('');
      DeleteDirectory(Root, False);
      DeleteDirectory(Settings, False);
    End;
  Except
    On E: Exception Do
      Begin
        WriteLn('FAIL ', E.ClassName, ': ', E.Message);
        DumpExceptionBackTrace(Output);
        Halt(1);
      End;
  End;
  If FailureCount > 0 Then
    Begin
      WriteLn(FailureCount, ' failures');
      Halt(1);
    End;
  WriteLn('ok   both windows without speech');
End.
