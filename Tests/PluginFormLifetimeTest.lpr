Program PluginFormLifetimeTest;

{ Creates and frees the plugin forms repeatedly, each while it is listening to a fake speech engine (c) 2026 Michell Computing. }

{$mode objfpc}{$H+}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF} Interfaces, Forms, Classes, SysUtils, Process, FileUtil,
  AssistantTestIDEHost, BaseIDEIntf, LazConfigStorage, WorkflowSettings, SpeechEngine, FakeSpeechEngine,
  SpeechMemoController, ManageRepositoryForm, ProjectAssistantForm, WorkflowEvents;

Function TestConfig(Const Filename: String; LoadFromDisk: Boolean): TConfigStorage;
Begin
  Result := TConfigMemStorage.Create('', False);
End;

{ Leaves a final result posted but not received, so that it arrives after the form is freed. }
Procedure LeaveListening(Const FormName, StatusText: String);
Begin
  If StatusText <> 'Stop Dictation' Then
    Raise Exception.Create(FormName + ' did not start dictation');
  SayUndeliveredFinal('too late');
End;

Var
  Repo: TManageRepositoryForm;
  Assistant: TProjectAssistantForm;
  I, Before: Integer;
  TempRoot, OutputText: String;
Begin
  Try
    Application.Initialize;
    GetIDEConfigStorage := @TestConfig;
    TempRoot := GetTempFileName(GetTempDir, 'plugin-lifetime-');
    DeleteFile(TempRoot);
    If Not RunCommand('git', ['init', '--quiet', TempRoot], OutputText) Then
      Raise Exception.Create('Cannot create repository fixture: ' + OutputText);
    If Not RunCommand('git', ['-C', TempRoot, '-c', 'user.name=Test',
      '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false',
      'commit', '--allow-empty', '-qm', 'initial'], OutputText) Then
      Raise Exception.Create('Cannot commit repository fixture: ' + OutputText);
    { No settings file, so the defaults apply and the user's own settings are not read. }
    SetWorkflowSettingsDirectory(TempRoot + '-settings');
    RegisterSpeechEngine(TFakeSpeechEngine);
    Before := Screen.CustomFormCount;
    For I := 1 To 10 Do
      Begin
        Repo := TManageRepositoryForm.Create(Nil);
        Try
          Repo.SetRepository(TempRoot);
          Repo.GraphHostResize(Nil);
          Repo.Show;
          Application.ProcessMessages;
          Repo.Hide;
          Repo.Show;
          Application.ProcessMessages;
          Repo.DictateAction.Execute;
          LeaveListening('The repository form', Repo.DictateAction.Caption);
        Finally
          Repo.Free;
        End;
        Assistant := TProjectAssistantForm.Create(Nil);
        Try
          Assistant.DictateAction.Execute;
          LeaveListening('The assistant form', Assistant.DictateAction.Caption);
        Finally
          Assistant.Free;
        End;
        CheckSynchronize;
        WorkflowEventBus.NotifyDocumentSaved('closed-view-fixture');
        WorkflowEventBus.NotifyWorkingTreeChanged('closed-view-fixture');
        If Screen.CustomFormCount <> Before Then
          Raise Exception.Create('A disposed plugin form remained registered');
      End;
    SetWorkflowSettingsDirectory('');
    DeleteDirectory(TempRoot, False);
    DeleteDirectory(TempRoot + '-settings', False);
    WriteLn('PASS repeated plugin form disposal while listening');
  Except
    On E: Exception Do
      Begin
        WriteLn(StdErr, 'FAIL ', E.ClassName, ': ', E.Message);
        DumpExceptionBackTrace(StdErr);
        Halt(1);
      End;
  End;
End.
