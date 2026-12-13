#!/usr/bin/env instantfpc
Program MonitorSaveTest;

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, Controls, Classes, SysUtils, Process, AssistantTestIDEHost, WorkflowSettings,
  AssistantMonitorForm, AssistantMonitorSettings, AssistantMonitorApproval, AssistantMonitorPair;

Type
  TTestMonitor = Class(TAssistantMonitorForm)
  Public
    Running, FailBind: Boolean;
    Starts: Integer;
    Decision: TModalResult;
    Function ListenerRunning: Boolean; Override;
    Function StartListener(Out ErrorText: String): Boolean; Override;
    Procedure StopListener; Override;
    Function ConfirmUnsaved(Const ErrorText: String): TModalResult; Override;
  End;

Var
  Directory, LockPath: String;
  Identifier: TGUID;
  Monitor: TTestMonitor;
  Action: TCloseAction;

Procedure Check(Condition: Boolean; Const Description: String);
Begin
  If Not Condition Then
    Raise Exception.Create(Description);
  WriteLn('PASS ', Description);
End;

Function TTestMonitor.ListenerRunning: Boolean;
Begin
  Result := Running;
End;

Function TTestMonitor.StartListener(Out ErrorText: String): Boolean;
Begin
  Inc(Starts);
  Running := Not FailBind;
  ErrorText := '';
  Result := Running;
End;

Procedure TTestMonitor.StopListener;
Begin
  Running := False;
End;

Function TTestMonitor.ConfirmUnsaved(Const ErrorText: String): TModalResult;
Begin
  Result := Decision;
  If Decision = mrRetry Then
    Begin
      Decision := mrCancel;
      Check(RemoveDir(LockPath), 'unblock writer');
    End;
End;

Procedure BlockWriter;
Begin
  DeleteFile(LockPath);
  Check(CreateDir(LockPath), 'block settings lock path');
End;

Function Stored: TMonitorSettings;
Var
  ErrorText: String;
Begin
  If Not LoadMonitorSettings(Result, ErrorText) Then
    Raise Exception.Create(ErrorText);
End;

Procedure CheckStatus(Const Expected: String);
Begin
  Monitor.StatusTimerTimer(Nil);
  Monitor.StatusTimerTimer(Nil);
  Check(Pos(Expected, Monitor.StatusMemo.Text) > 0, Expected);
End;

Procedure CheckRestart(Expected: Boolean);
Var
  Child: TProcess;
Begin
  Child := TProcess.Create(Nil);
  Try
    Child.Executable := ExpandFileName(ParamStr(0));
    Child.Parameters.Add(Directory);
    Child.Parameters.Add(IntToStr(Ord(Expected)));
    Child.Execute;
    Check(Child.WaitOnExit(15000) And (Child.ExitStatus = 0), 'restart running = ' + BoolToStr(Expected, True));
  Finally
    Child.Free;
  End;
End;

Begin
  Application.Initialize;
  If ParamCount = 2 Then
    Begin
      SetWorkflowSettingsDirectory(ParamStr(1));
      Monitor := TTestMonitor.Create(Nil);
      Try
        Monitor.FormShow(Nil);
        If Monitor.Running <> (ParamStr(2) = '1') Then
          ExitCode := 1;
      Finally
        Monitor.Free;
      End;
      Exit;
    End;
  Check(CreateGUID(Identifier) = 0, 'GUID');
  Directory := ExpandFileName('Temporary' + DirectorySeparator + GUIDToString(Identifier));
  ForceDirectories(Directory);
  SetWorkflowSettingsDirectory(Directory);
  LockPath := WorkflowSettingsPath + '.lock';
  Try
    Monitor := TTestMonitor.Create(Nil);
    BlockWriter;
    Monitor.EnableActionExecute(Nil);
    Check((Monitor.Starts = 0) And Not Stored.Enabled, 'failed enable stays stopped');
    CheckStatus('Listener not started');
    CheckRestart(False);
    Monitor.RemoteApprovalCheck.Checked := True;
    Monitor.RemoteApprovalCheckClick(Nil);
    Check(Not MonitorRemoteApprovalEnabled And Not Stored.RemoteApproval, 'no broader approvals');
    CheckStatus('not saved');
    Monitor.Decision := mrRetry;
    Monitor.FormClose(Nil, Action);
    Check((Action = caHide) And Stored.RemoteApproval And MonitorRemoteApprovalEnabled, 'successful retry');
    Monitor.EnableActionExecute(Nil);
    Check(Monitor.Running And Stored.Enabled, 'enabled after successful save');
    BlockWriter;
    Monitor.RemoteApprovalCheck.Checked := False;
    Monitor.RemoteApprovalCheckClick(Nil);
    Monitor.RequirePairCodeCheck.Checked := True;
    Monitor.RequirePairCodeCheckClick(Nil);
    Check(Not MonitorRemoteApprovalEnabled And RequirePairCode, 'runtime restrictions');
    Check(Stored.RemoteApproval And Not Stored.RequirePairCode, 'saved permissions unchanged');
    Monitor.RequirePairCodeCheck.Checked := False;
    Monitor.RequirePairCodeCheckClick(Nil);
    Check(RequirePairCode, 'failed relaxation retains code requirement');
    Monitor.DisableActionExecute(Nil);
    Check(Not Monitor.Running And Stored.Enabled, 'stop despite failed save');
    CheckStatus('after IDE restart');
    Monitor.RemoteApprovalCheck.Checked := True;
    Monitor.RemoteApprovalCheckClick(Nil);
    Check(Not MonitorRemoteApprovalEnabled, 'failed grant preserves runtime revocation');
    CheckStatus('after IDE restart');
    CheckRestart(True);
    Monitor.Decision := mrCancel;
    Monitor.FormClose(Nil, Action);
    Check(Action = caNone, 'cancel keeps dialog open');
    Monitor.Decision := mrIgnore;
    Monitor.FormClose(Nil, Action);
    Check((Action = caHide) And Stored.Enabled, 'explicit discard');
    FreeAndNil(Monitor);
    Monitor := TTestMonitor.Create(Nil);
    Monitor.FormShow(Nil);
    Check(Monitor.Starts = 0, 'reopening respects pending stop');
    Monitor.Decision := mrRetry;
    Monitor.FormClose(Nil, Action);
    Check(Not Stored.Enabled, 'retry stores stop');
    CheckRestart(False);
    FreeAndNil(Monitor);
    Monitor := TTestMonitor.Create(Nil);
    Monitor.FormShow(Nil);
    Check(Monitor.Starts = 0, 'saved stop survives reload');
    Monitor.EnableActionExecute(Nil);
    FreeAndNil(Monitor);
    Monitor := TTestMonitor.Create(Nil);
    Monitor.FailBind := True;
    Monitor.FormShow(Nil);
    Monitor.FormClose(Nil, Action);
    Check(Stored.Enabled And Not Monitor.Running, 'failed bind preserves enabled intent');
    CheckRestart(True);
    Monitor.FailBind := False;
    Monitor.FormShow(Nil);
    Check(Monitor.Running And (Monitor.Starts = 2), 'retry after failed bind');
  Finally
    Monitor.Free;
    RemoveDir(LockPath);
    DeleteFile(LockPath);
    DeleteFile(WorkflowSettingsPath);
    RemoveDir(Directory);
  End;
End.
