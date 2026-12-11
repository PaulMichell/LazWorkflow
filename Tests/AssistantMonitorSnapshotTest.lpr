Program AssistantMonitorSnapshotTest;

{ Coalesced host snapshot: one rev for a burst, a change during a build is kept,
  and readers do not leak. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, SyncObjs, AssistantSessionObserve, AssistantMonitorSnapshot;

Var
  FailCount: Integer;
  PlanWakes: Integer;

Type
  TFakeSource = Class(TMonitorSnapshotSource)
    Text, PlanPath, PlanEtag, PlanItem: String;
    PlanRunning: Boolean;
    Hold: Boolean;
    Held, ReleaseBuild: PRTLEvent;
    Function Fill(Snap: TMonitorSnapshot): Boolean; Override;
  End;

  TSplitSource = Class(TMonitorSnapshotSource)
    Body, PlanEtag: String;
    Revision: QWord;
    LiveFills, CatalogueFills: Integer;
    Function FillLive(Snap: TMonitorSnapshot): Boolean; Override;
    Function FillCatalogue(Snap: TMonitorSnapshot): Boolean; Override;
  End;

  TReaderThread = Class(TThread)
    Procedure Execute; Override;
  End;

  TChangeThread = Class(TThread)
    Source: TFakeSource;
    Procedure Execute; Override;
  End;

Var
  ReadersDone: Boolean;

Procedure Check(Const Title: String; Condition: Boolean);
Begin
  If Condition Then
    WriteLn('ok   ', Title)
  Else
    Begin
      WriteLn('FAIL ', Title);
      Inc(FailCount);
    End;
End;

Function TFakeSource.Fill(Snap: TMonitorSnapshot): Boolean;
Begin
  Snap.Available := True;
  Snap.StatusText := Text;
  Snap.HasLive := True;
  Snap.LiveTurnId := 'live';
  SetLength(Snap.Items, 1);
  Snap.Items[0].Id := 'item';
  Snap.Items[0].Kind := 'thinking';
  Snap.Items[0].State := 'running';
  Snap.Items[0].Revision := 1;
  Snap.Items[0].Body := Text;
  Snap.PlanPath := PlanPath;
  Snap.PlanEtag := PlanEtag;
  Snap.PlanItem := PlanItem;
  Snap.PlanItemRunning := PlanRunning;
  If Hold Then
    Begin
      Hold := False;
      RTLEventSetEvent(Held);
      RTLEventWaitFor(ReleaseBuild, 5000);
    End;
  Result := True;
End;

Function TSplitSource.FillLive(Snap: TMonitorSnapshot): Boolean;
Begin
  Inc(LiveFills);
  Snap.Available := True;
  Snap.HasLive := True;
  Snap.LiveTurnId := 'live';
  Snap.StatusText := 'live';
  SetLength(Snap.Items, 1);
  Snap.Items[0].Id := 'item';
  Snap.Items[0].Kind := 'answer';
  Snap.Items[0].State := 'running';
  Snap.Items[0].Revision := Revision;
  Snap.Items[0].Body := Body;
  Result := True;
End;

Function TSplitSource.FillCatalogue(Snap: TMonitorSnapshot): Boolean;
Begin
  Inc(CatalogueFills);
  Snap.PlanPath := 'Documents/Plan.md';
  Snap.PlanEtag := PlanEtag;
  Result := True;
End;

Procedure TReaderThread.Execute;
Var
  Snap: TMonitorSnapshot;
  Body: AnsiString;
Begin
  While Not ReadersDone Do
    Begin
      Snap := PublishedMonitorSnapshot;
      If Assigned(Snap) Then
        Begin
          If Length(Snap.Items) > 0 Then
            Body := Snap.Items[0].Body;
          Snap.Release;
        End;
    End;
  Body := '';
End;

Procedure TChangeThread.Execute;
Begin
  RTLEventWaitFor(Source.Held, 5000);
  Source.Text := 'two';
  TouchAssistantMirror;
  RTLEventSetEvent(Source.ReleaseBuild);
End;

Procedure Pump(Ms: Integer);
Var
  Start: QWord;
Begin
  Start := GetTickCount64;
  While GetTickCount64 - Start < QWord(Ms) Do
    CheckSynchronize(20);
End;

Procedure TestBurst;
Var
  Source: TFakeSource;
  Before, After: Int64;
  Index: Integer;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'burst';
  StartMonitorSnapshot(Source);
  Check('reference counts are atomic', IsMultiThread);
  Before := MonitorSnapshotRev;
  Check('startup publishes revision one synchronously', Before = 1);
  Source.Text := 'burst changed';
  For Index := 1 To 50 Do
    TouchAssistantMirror;
  Pump(400);
  After := MonitorSnapshotRev;
  Check('burst is one or two revs', (After > Before) And (After - Before <= 2));
  StopMonitorSnapshot;
  Check('stopped clears the publisher', Not MonitorSnapshotRunning);
End;

Procedure TestChangeDuringBuild;
Var
  Source: TFakeSource;
  Changer: TChangeThread;
  Snap: TMonitorSnapshot;
  Seen: String;
  Held, ReleaseHold: PRTLEvent;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'one';
  Source.Hold := True;
  Source.Held := RTLEventCreate;
  Source.ReleaseBuild := RTLEventCreate;
  Changer := TChangeThread.Create(True);
  Changer.FreeOnTerminate := False;
  Changer.Source := Source;
  Changer.Start;
  StartMonitorSnapshot(Source);
  TouchAssistantMirror;
  Pump(800);
  Changer.WaitFor;
  Changer.Free;
  Snap := PublishedMonitorSnapshot;
  If Assigned(Snap) Then
    Begin
      Seen := Snap.StatusText;
      Snap.Release;
    End
  Else
    Seen := '';
  Check('change during build is published', Seen = 'two');
  Check('second build advanced the rev', MonitorSnapshotRev >= 2);
  Held := Source.Held;
  ReleaseHold := Source.ReleaseBuild;
  StopMonitorSnapshot;
  RTLEventDestroy(Held);
  RTLEventDestroy(ReleaseHold);
End;

Procedure TestReaders;
Var
  Source: TFakeSource;
  Readers: Array[0..1] Of TReaderThread;
  Index: Integer;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'read';
  StartMonitorSnapshot(Source);
  ReadersDone := False;
  For Index := 0 To 1 Do
    Begin
      Readers[Index] := TReaderThread.Create(False);
      Readers[Index].FreeOnTerminate := False;
    End;
  For Index := 1 To 20 Do
    Begin
      Source.Text := 'read-' + IntToStr(Index);
      TouchAssistantMirror;
      Pump(120);
    End;
  ReadersDone := True;
  For Index := 0 To 1 Do
    Begin
      Readers[Index].WaitFor;
      Readers[Index].Free;
    End;
  StopMonitorSnapshot;
  Check('readers finished', True);
End;

Procedure TestApprovalDetailAdvancesRev;
Var
  Source: TFakeSource;
  Notice: TAssistantApprovalNotice;
  Before: Int64;
  Snap: TMonitorSnapshot;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'approval';
  StartMonitorSnapshot(Source);
  Before := MonitorSnapshotRev;
  Notice := Default(TAssistantApprovalNotice);
  Notice.Active := True;
  Notice.ToolId := 'tool-1';
  Notice.ToolName := 'run_command';
  Notice.Summary := 'first';
  Notice.ModeCaption := 'Ask';
  Notice.DecisionsAccepted := True;
  PublishAssistantApproval(Notice);
  Pump(400);
  Check('approval publish advances rev', MonitorSnapshotRev > Before);
  Before := MonitorSnapshotRev;
  Notice.Summary := 'second';
  PublishAssistantApproval(Notice);
  Pump(400);
  Check('approval detail advances rev', MonitorSnapshotRev > Before);
  Snap := PublishedMonitorSnapshot;
  Check('approval summary is published', Assigned(Snap) And (Snap.ApprovalSummary = 'second'));
  If Assigned(Snap) Then
    Snap.Release;
  ClearAssistantApproval('tool-1', 'done');
  StopMonitorSnapshot;
End;

Procedure CountPlanWake;
Begin
  Inc(PlanWakes);
End;

Procedure TestPlanTabReload;
Var
  Source: TFakeSource;
  Before: Int64;
  Index: Integer;
Begin
  Source := TFakeSource.Create;
  Source.Text := 'plan';
  Source.PlanPath := 'Documents/Plan.md';
  Source.PlanEtag := 'etag-1';
  SetMonitorPublishWake(@CountPlanWake);
  StartMonitorSnapshot(Source);
  PlanWakes := 0;
  Before := MonitorSnapshotRev;
  Source.PlanEtag := 'etag-2';
  Source.PlanItem := '4.1';
  Source.PlanRunning := True;
  TouchAssistantMirror;
  Pump(400);
  Check('active plan reload wakes one pulse', (MonitorSnapshotRev = Before + 1) And (PlanWakes = 1));
  PlanWakes := 0;
  Before := MonitorSnapshotRev;
  TouchAssistantMirror;
  Pump(400);
  Check('unchanged plan does not pulse', (MonitorSnapshotRev = Before) And (PlanWakes = 0));
  Source.PlanEtag := 'etag-3';
  PlanWakes := 0;
  Before := MonitorSnapshotRev;
  For Index := 1 To 20 Do
    TouchAssistantMirror;
  Pump(400);
  Check('a burst of reloads is one pulse', (MonitorSnapshotRev > Before) And (MonitorSnapshotRev - Before <= 2) And
    (PlanWakes >= 1) And (PlanWakes <= 2));
  StopMonitorSnapshot;
  SetMonitorPublishWake(Nil);
End;

Procedure NoteFor(Ms: Integer; Catalogue: Boolean);
Var
  Start: QWord;
Begin
  Start := GetTickCount64;
  While GetTickCount64 - Start < QWord(Ms) Do
    Begin
      If Catalogue Then
        AssistantSessionObserve.AssistantSessionObserve(asnPlan)
      Else
        TouchAssistantMirror;
      CheckSynchronize(15);
    End;
End;

Procedure TestLiveSlot;
Var
  Source: TSplitSource;
  StartedLive, StartedCatalogue, Before: Int64;
Begin
  Source := TSplitSource.Create;
  Source.Body := 'aa';
  Source.Revision := 1;
  Source.PlanEtag := 'etag';
  StartMonitorSnapshot(Source);
  StartedLive := Source.LiveFills;
  StartedCatalogue := Source.CatalogueFills;
  NoteFor(250, False);
  Check('live copy does not wait for the catalogue backstop', Source.LiveFills > StartedLive);
  Check('transcript wakes do not fill the catalogue', Source.CatalogueFills = StartedCatalogue);
  Before := MonitorSnapshotRev;
  Source.Body := 'bb';
  TouchAssistantMirror;
  Pump(250);
  Check('same revision and length does not publish', MonitorSnapshotRev = Before);
  Source.Revision := 2;
  Source.Body := 'bbb';
  TouchAssistantMirror;
  Pump(250);
  Check('a token still publishes', MonitorSnapshotRev > Before);
  Before := MonitorSnapshotRev;
  StartedCatalogue := Source.CatalogueFills;
  AssistantSessionObserve.AssistantSessionObserve(asnPlan);
  Pump(400);
  Check('a plan-file reread does not publish', (MonitorSnapshotRev = Before) And (Source.CatalogueFills > StartedCatalogue));
  StopMonitorSnapshot;
  StartedCatalogue := 0;
  Source := TSplitSource.Create;
  Source.Body := 'plan';
  Source.Revision := 1;
  Source.PlanEtag := 'etag';
  StartMonitorSnapshot(Source);
  StartedCatalogue := Source.CatalogueFills;
  NoteFor(800, True);
  Check('catalogue backstop holds plan notices', Source.CatalogueFills = StartedCatalogue);
  NoteFor(500, True);
  Check('catalogue backstop then fills', Source.CatalogueFills > StartedCatalogue);
  StopMonitorSnapshot;
End;

Begin
  FailCount := 0;
  ReadersDone := False;
  TestBurst;
  TestChangeDuringBuild;
  TestReaders;
  TestApprovalDetailAdvancesRev;
  TestPlanTabReload;
  TestLiveSlot;
  If FailCount = 0 Then
    WriteLn('AssistantMonitorSnapshotTest passed')
  Else
    Begin
      WriteLn(FailCount, ' check(s) failed');
      Halt(1);
    End;
End.
