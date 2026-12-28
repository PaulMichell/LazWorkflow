Program DictationFormsTest;

{ Dictation in the assistant prompt and the commit message, with a fake engine (c) 2026 Michell Computing.

  A capture of each window while it listens goes to LAZ_TEST_OUTPUT_DIR. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, Classes, SysUtils, Graphics, Process, FileUtil, AssistantTestIDEHost, BaseIDEIntf, LazConfigStorage,
  WorkflowSettings, SpellMemo, SpeechEngine, SpeechDictation, SpeechMemoController, FakeSpeechEngine,
  ManageRepositoryForm, ProjectAssistantForm;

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

Procedure CheckText(Const Note, Found, Expected: String);
Begin
  Check(Note, Found = Expected);
  If Found <> Expected Then
    WriteLn('     got "', Found, '" not "', Expected, '"');
End;

Function MemoryConfig(Const FileName: String; LoadFromDisk: Boolean): TConfigStorage;
Begin
  Result := TConfigMemStorage.Create('', False);
End;

Procedure Pump;
Begin
  Application.ProcessMessages;
  CheckSynchronize(5);
End;

Procedure PumpFor(Milliseconds: Integer);
Var
  Deadline: QWord;
Begin
  Deadline := GetTickCount64 + Milliseconds;
  Repeat
    Pump;
  Until GetTickCount64 >= Deadline;
End;

Procedure WaitText(Const Note: String; Memo: TSpellMemo; Const Expected: String);
Var
  Deadline: QWord;
Begin
  Deadline := GetTickCount64 + 10000;
  While (Memo.Text <> Expected) And (GetTickCount64 < Deadline) Do
    Pump;
  CheckText(Note, Memo.Text, Expected);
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
    PNG.SaveToFile(IncludeTrailingPathDelimiter(Directory) + 'dictation-' + View + '.png');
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

Procedure TestPrompt;
Var
  Form: TProjectAssistantForm;
Begin
  Form := TProjectAssistantForm.Create(Nil);
  Try
    Form.SetBounds(0, 0, 1278, 661);
    Form.Show;
    PumpFor(300);
    Check('the command starts as Dictate', (Form.DictateButton.Caption = 'Dictate') And Not Form.DictationStatusLabel.Visible);
    Check('the order is Send, Stop, Dictate, New', (Form.SendButton.Left < Form.StopButton.Left) And
      (Form.StopButton.Left < Form.DictateButton.Left) And (Form.DictateButton.Left < Form.NewConversationButton.Left));
    Form.DictateAction.Execute;
    PumpFor(200);
    Check('it becomes Stop Dictation', Form.DictateButton.Caption = 'Stop Dictation');
    CheckText('and the state is shown in words', Form.DictationStatusLabel.Caption, DictationListeningMessage);
    SayPartial('hello');
    WaitText('partial text is in the prompt', Form.InputMemo, 'hello');
    PumpFor(100);
    Capture(Form, 'prompt');

    { There is no connection here, so make the form ready to steer. It takes the text, is refused, and puts it back. }
    Form.FSending := True;
    Form.SendAction.Enabled := True;
    SayUndeliveredFinal('hello there');
    Form.InputMemo.SelStart := 0;
    Form.SendActionExecute(Nil);
    Check('Send ends dictation', Not Form.Dictation.Listening);
    CheckText('Send used the text that was shown', Form.InputMemo.Text, 'hello');
    PumpFor(200);
    CheckText('a late final is ignored', Form.InputMemo.Text, 'hello');

    Form.DictateAction.Execute;
    PumpFor(100);
    Form.SendAction.Enabled := False;
    Form.SendActionExecute(Nil);
    Check('a refused Send does not stop dictation', Form.Dictation.Listening);
    Form.FSending := False;
    Form.Hide;
    Check('hiding the window stops dictation', Not Form.Dictation.Listening);
  Finally
    Form.FSending := False;
    Form.Free;
  End;
End;

{ Speech is installed, but its engine does not work. }
Procedure TestUnavailable;
Const
  MissingReason = 'The fake library is missing.';
Var
  Prompt: TProjectAssistantForm;
  Commit: TManageRepositoryForm;
Begin
  SetFakeUnavailable(MissingReason);
  Prompt := TProjectAssistantForm.Create(Nil);
  Commit := TManageRepositoryForm.Create(Nil);
  Try
    Prompt.SetBounds(0, 0, 1278, 661);
    Prompt.Show;
    Commit.SetBounds(0, 0, 1190, 660);
    Commit.Show;
    PumpFor(300);
    Check('the prompt command is shown but disabled', Prompt.DictateButton.Visible And Not Prompt.DictateButton.Enabled);
    Check('and says why', Prompt.DictationStatusLabel.Visible And (Pos(MissingReason, Prompt.DictationStatusLabel.Hint) = 1));
    Check('the commit command is disabled too', Commit.DictateAction.Visible And Not Commit.DictateAction.Enabled);
    Capture(Prompt, 'unavailable');
    SetFakeUnavailable('');
    RefreshDictationAvailability;
    PumpFor(300);
    Check('both are enabled once the engine works', Prompt.DictateButton.Enabled And Commit.DictateAction.Enabled And
      Not Prompt.DictationStatusLabel.Visible);
  Finally
    SetFakeUnavailable('');
    Commit.Free;
    Prompt.Free;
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
      Pump;
    Check('the staged file is listed', Form.StagedList.Items.Count = 1);
    Form.CommitAction.Update;
    Check('Commit is disabled without a message', Not Form.CommitAction.Enabled);
    Form.DictateAction.Execute;
    PumpFor(200);
    SayPartial('fix the window');
    WaitText('partial text is in the message', Form.MessageEditor, 'fix the window');
    Form.CommitAction.Update;
    Check('dictated text enables Commit', Form.CommitAction.Enabled);
    PumpFor(100);
    Capture(Form, 'commit');
    Form.MessageEditor.Text := 'Suggested message';
    Check('a suggested message ends dictation', Form.DictateAction.Caption = 'Dictate');
    Form.DictateAction.Execute;
    PumpFor(100);
    Check('dictation starts again', Form.DictateAction.Caption = 'Stop Dictation');
    Form.Hide;
    Check('hiding the window stops dictation', Form.DictateAction.Caption = 'Dictate');

    Form.Show;
    Form.MessageEditor.Clear;
    Form.DictateAction.Execute;
    PumpFor(100);
    SayPartial('close the door');
    WaitText('the message to commit', Form.MessageEditor, 'close the door');
    SayUndeliveredFinal('close the door now');
    Form.CommitActionExecute(Nil);
    Check('Commit ends dictation', Form.DictateAction.Caption = 'Dictate');
    { Do not receive the job's result here. The form reports it in a dialog that nobody would close. }
    Deadline := GetTickCount64 + 10000;
    Repeat
      Sleep(100);
      Subject := Trim(Git(Root, ['log', '-1', '--format=%s']));
    Until (Subject <> 'initial') Or (GetTickCount64 > Deadline);
    CheckText('the message shown was committed', Subject, 'close the door');
  Finally
    Form.Free;
  End;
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
    Root := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-dictation-' + GUIDToString(Guid);
    Settings := Root + '-settings';
    ForceDirectories(Root);
    ForceDirectories(Settings);
    SetWorkflowSettingsDirectory(Settings);
    RegisterSpeechEngine(TFakeSpeechEngine);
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
      TestPrompt;
      TestUnavailable;
      TestCommitMessage(Root);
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
  WriteLn('ok   dictation in both forms');
End.
