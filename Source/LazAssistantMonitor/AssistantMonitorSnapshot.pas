Unit AssistantMonitorSnapshot;

{ Immutable host snapshot for the remote monitor (c) 2026 Michell Computing.

  A transcript wake copies the live slot at most 50 ms after the first dirty
  wake, and again at once if that copy was already running. Plan, identity, and
  list notices keep the one-second catalogue backstop. The IDE thread copies
  the trace and retains each body under the snapshot lock. The publisher thread
  must not read the trace. Encoders use the published string reference. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils, AssistantSessionObserve;

Const
  MonitorLiveDelayMs = 50;
  { Catalogue coalesce. Transcript wakes use MonitorLiveDelayMs and do not slide. }
  MonitorSnapshotDelayMs = 100;
  { Catalogue backstop for plan, identity, and list notices. Not used for transcript wakes. }
  MonitorSnapshotBackstopMs = 1000;
  { Idle wait. A change sets the wake event; the scheduler does not poll. }
  MonitorSnapshotIdleWaitMs = 60000;

Type
  { Missing is the display-file check made when the image first appeared. The next live copy hands it back to the
    form, so the file is not stat'ed again. The codec does not send the pixel size. }
  TMonitorSnapshotImage = Record
    Id: AnsiString;
    Name: AnsiString;
    Missing: Boolean;
  End;

  TMonitorSnapshotItem = Record
    Id: AnsiString;
    Kind: AnsiString;
    State: AnsiString;
    Title: AnsiString;
    ToolName: AnsiString;
    Revision: QWord;
    DurationMs: Integer;
    Body: AnsiString;
    Images: Array Of TMonitorSnapshotImage;
  End;

  TMonitorSnapshot = Class
  Private
    FRef: Integer;
  Public
    Rev: Int64;
    { MonitorWallClockMs when the publisher published this copy. Zero for a copy that was never published. }
    PublishedMs: Int64;
    Available, Busy, Sending, PlanRunning, SignedIn: Boolean;
    CanSend, CanSteer, CanStop, CanChangeMode, RemoteApproval, StopPending: Boolean;
    Mode, Phase, StatusText, Activity, ActivitySince, TurnStartedAt: AnsiString;
    ErrorText, UsageCaption, UsageHint: AnsiString;
    ElapsedMs: Integer;
    ConversationId, ConversationTitle, ConversationEtag: AnsiString;
    TurnCount: Integer;
    HasLive: Boolean;
    LiveTurnId: AnsiString;
    LiveTurnIndex: Integer;
    Prompt, ClientCommandId: AnsiString;
    LiveRev: QWord;
    Items: Array Of TMonitorSnapshotItem;
    PlanPath, PlanEtag, PlanItem, PlanTitle, PlanRowsJson, PlanDocument: AnsiString;
    PlanItemRunning: Boolean;
    ListConversations, ListPlans, ListTasks, PlansJson, TasksJson: AnsiString;
    ApprovalActive: Boolean;
    ApprovalId, ApprovalTool, ApprovalSummary, ApprovalMode: AnsiString;
    ApprovalDecisions: Boolean;
    Notices: Set Of TAssistantSessionNoticeKind;
    Constructor Create;
    Procedure Retain;
    Procedure Release;
  End;

  TMonitorSnapshotSource = Class
  Public
    Function Fill(Snap: TMonitorSnapshot): Boolean; Virtual;
    Function FillLive(Snap: TMonitorSnapshot): Boolean; Virtual;
    Function FillCatalogue(Snap: TMonitorSnapshot): Boolean; Virtual;
  End;

  { Millisecond tick. Tests replace it so the copy schedule does not depend on machine load. }
  TMonitorSnapshotClock = Function: QWord;

Procedure CopyMonitorTurn(Const Turn: TAssistantMonitorTurn; Snap: TMonitorSnapshot);
Procedure StartMonitorSnapshot(Source: TMonitorSnapshotSource);
Procedure StopMonitorSnapshot;
Function MonitorSnapshotRunning: Boolean;
{ Caller must Release the result. Nil when nothing has been published. }
Function PublishedMonitorSnapshot: TMonitorSnapshot;
Function MonitorSnapshotRev: Int64;
{ Called after a snapshot is published, outside the publisher lock. }
Procedure SetMonitorPublishWake(Wake: TProcedure);
{ Nil restores GetTickCount64. Change it only while no copy is pending, such as just after StartMonitorSnapshot. }
Procedure SetMonitorSnapshotClock(Clock: TMonitorSnapshotClock);
{ True when no copy is due at the current clock and none is running. }
Function MonitorSnapshotSettled: Boolean;
{ UTC wall clock in Unix milliseconds: the clock of server_time and published_ms. Not the copy schedule's clock. }
Function MonitorWallClockMs: Int64;
{ Snapshots published because the live slot was due, since the package loaded. The Remote Monitor dialog turns
  two readings into copies per second. }
Function MonitorSnapshotLiveCopies: Int64;

Implementation

Uses
  Classes, SyncObjs, DateUtils, WorkflowLog;

Const
  { Conversation and task lists ride on session, target, and tasks notices. }
  CatalogueNotices = [asnPlan, asnIdentity, asnTasks, asnSession, asnTarget];
  LiveNotices = [asnTranscript, asnPhase, asnMode, asnStatus, asnApproval, asnError, asnSnapshot];

Type
  TSnapshotScheduler = Class(TThread)
  Protected
    Procedure Execute; Override;
  End;

  TMonitorSnapshotPublisher = Class
    Source: TMonitorSnapshotSource;
    Lock: TRTLCriticalSection;
    WakeEvent: PRTLEvent;
    Scheduler: TSnapshotScheduler;
    PublishedSnap: TMonitorSnapshot;
    LiveDirty, CatalogueDirty: Boolean;
    LiveOpen, CatalogueOpen: Boolean;
    PendingNotices: Set Of TAssistantSessionNoticeKind;
    LiveFirst, LiveDue, CatalogueFirst, CatalogueDue: QWord;
    Building: Boolean;
    Stopping: Boolean;
    Procedure NoteLive;
    Procedure NoteCatalogue;
    Procedure Hear(Kind: TAssistantSessionNoticeKind);
    Procedure Wake;
    Function DueWhileLocked: Boolean;
    Function WaitWhileLocked: Integer;
    Procedure Build;
    Procedure Publish(Snap: TMonitorSnapshot);
  End;

Var
  Publisher: TMonitorSnapshotPublisher;
  PublishWake: TProcedure;
  SnapshotClock: TMonitorSnapshotClock;
  { Written under Publisher.Lock. Read under it while a publisher exists; nothing writes it otherwise. }
  LiveCopies: Int64;

Function SnapshotNow: QWord;
Begin
  If Assigned(SnapshotClock) Then
    Result := SnapshotClock()
  Else
    Result := GetTickCount64;
End;

Constructor TMonitorSnapshot.Create;
Begin
  Inherited Create;
  FRef := 1;
End;

Procedure TMonitorSnapshot.Retain;
Begin
  InterlockedIncrement(FRef);
End;

Procedure TMonitorSnapshot.Release;
Begin
  If InterlockedDecrement(FRef) = 0 Then
    Destroy;
End;

Function TMonitorSnapshotSource.Fill(Snap: TMonitorSnapshot): Boolean;
Begin
  If Not Assigned(Snap) Then
    Exit(False);
  Result := True;
End;

Function TMonitorSnapshotSource.FillLive(Snap: TMonitorSnapshot): Boolean;
Begin
  Result := Fill(Snap);
End;

Function TMonitorSnapshotSource.FillCatalogue(Snap: TMonitorSnapshot): Boolean;
Begin
  { Do not call Fill. A combined build already ran FillLive, and Fill may wait.
    Catalogue work is an override. }
  If Not Assigned(Snap) Then
    Exit(False);
  Result := True;
End;

Function ItemState(Const Block: TAssistantMonitorBlock): String;
Begin
  If Block.Running Then
    Result := 'running'
  Else If Not Block.Ok Then
    Result := 'failed'
  Else
    Result := 'done';
End;

Procedure FoldOutlineByte(Var Hash: QWord; Value: Byte);
Begin
  { The multiply wraps. A range-checked build must not treat that as an error. }
  {$PUSH}{$Q-}{$R-}
  Hash := Hash Xor QWord(Value);
  Hash := Hash * 1099511628211;
  {$POP}
End;

Procedure FoldOutlineText(Var Hash: QWord; Const Text: AnsiString);
Var
  Index: Integer;
Begin
  For Index := 1 To Length(Text) Do
    FoldOutlineByte(Hash, Ord(Text[Index]));
  FoldOutlineByte(Hash, 0);
End;

{ Structural: changes when an item appears, closes, is renamed, or gains an image. A token does not change it,
  because each item's revision and byte length travel in live.items, and DurationMs ticks while a tool runs. }
Function OutlineRevision(Const Items: Array Of TMonitorSnapshotItem): QWord;
Var
  Index, ImageIndex: Integer;
Begin
  Result := QWord(14695981039346656037);
  If Length(Items) = 0 Then
    Exit(0);
  For Index := 0 To High(Items) Do
    Begin
      FoldOutlineText(Result, Items[Index].Id);
      FoldOutlineText(Result, Items[Index].Kind);
      FoldOutlineText(Result, Items[Index].State);
      FoldOutlineText(Result, Items[Index].Title);
      FoldOutlineText(Result, Items[Index].ToolName);
      For ImageIndex := 0 To High(Items[Index].Images) Do
        Begin
          FoldOutlineText(Result, Items[Index].Images[ImageIndex].Id);
          FoldOutlineText(Result, Items[Index].Images[ImageIndex].Name);
        End;
    End;
End;

Procedure CopySnapshotContent(Source, Dest: TMonitorSnapshot);
Var
  Index, ImageIndex: Integer;
Begin
  Dest.Available := Source.Available;
  Dest.Busy := Source.Busy;
  Dest.Sending := Source.Sending;
  Dest.PlanRunning := Source.PlanRunning;
  Dest.SignedIn := Source.SignedIn;
  Dest.CanSend := Source.CanSend;
  Dest.CanSteer := Source.CanSteer;
  Dest.CanStop := Source.CanStop;
  Dest.CanChangeMode := Source.CanChangeMode;
  Dest.RemoteApproval := Source.RemoteApproval;
  Dest.StopPending := Source.StopPending;
  Dest.Mode := Source.Mode;
  Dest.Phase := Source.Phase;
  Dest.StatusText := Source.StatusText;
  Dest.Activity := Source.Activity;
  Dest.ActivitySince := Source.ActivitySince;
  Dest.TurnStartedAt := Source.TurnStartedAt;
  Dest.ErrorText := Source.ErrorText;
  Dest.UsageCaption := Source.UsageCaption;
  Dest.UsageHint := Source.UsageHint;
  Dest.ElapsedMs := Source.ElapsedMs;
  Dest.ConversationId := Source.ConversationId;
  Dest.ConversationTitle := Source.ConversationTitle;
  Dest.ConversationEtag := Source.ConversationEtag;
  Dest.TurnCount := Source.TurnCount;
  Dest.HasLive := Source.HasLive;
  Dest.LiveTurnId := Source.LiveTurnId;
  Dest.LiveTurnIndex := Source.LiveTurnIndex;
  Dest.Prompt := Source.Prompt;
  Dest.ClientCommandId := Source.ClientCommandId;
  Dest.LiveRev := Source.LiveRev;
  Dest.PlanPath := Source.PlanPath;
  Dest.PlanEtag := Source.PlanEtag;
  Dest.PlanItem := Source.PlanItem;
  Dest.PlanTitle := Source.PlanTitle;
  Dest.PlanRowsJson := Source.PlanRowsJson;
  Dest.PlanDocument := Source.PlanDocument;
  Dest.PlanItemRunning := Source.PlanItemRunning;
  Dest.ListConversations := Source.ListConversations;
  Dest.ListPlans := Source.ListPlans;
  Dest.ListTasks := Source.ListTasks;
  Dest.PlansJson := Source.PlansJson;
  Dest.TasksJson := Source.TasksJson;
  Dest.ApprovalActive := Source.ApprovalActive;
  Dest.ApprovalId := Source.ApprovalId;
  Dest.ApprovalTool := Source.ApprovalTool;
  Dest.ApprovalSummary := Source.ApprovalSummary;
  Dest.ApprovalMode := Source.ApprovalMode;
  Dest.ApprovalDecisions := Source.ApprovalDecisions;
  SetLength(Dest.Items, Length(Source.Items));
  For Index := 0 To High(Source.Items) Do
    Begin
      Dest.Items[Index] := Source.Items[Index];
      SetLength(Dest.Items[Index].Images, Length(Source.Items[Index].Images));
      For ImageIndex := 0 To High(Source.Items[Index].Images) Do
        Dest.Items[Index].Images[ImageIndex] := Source.Items[Index].Images[ImageIndex];
    End;
End;

{ Retains each body string under the snapshot lock. Call on the IDE thread. }
Procedure CopyMonitorTurn(Const Turn: TAssistantMonitorTurn; Snap: TMonitorSnapshot);
Var
  Index, ImageIndex: Integer;
  Locked: Boolean;
Begin
  Locked := Assigned(Publisher);
  If Locked Then
    EnterCriticalSection(Publisher.Lock);
  Try
    SetLength(Snap.Items, Length(Turn.Blocks));
    For Index := 0 To High(Turn.Blocks) Do
      Begin
        Snap.Items[Index].Id := Turn.Blocks[Index].BlockId;
        Snap.Items[Index].Kind := Turn.Blocks[Index].Kind;
        Snap.Items[Index].State := ItemState(Turn.Blocks[Index]);
        Snap.Items[Index].Title := Turn.Blocks[Index].Title;
        Snap.Items[Index].ToolName := Turn.Blocks[Index].ToolName;
        Snap.Items[Index].Revision := Turn.Blocks[Index].Revision;
        Snap.Items[Index].DurationMs := Turn.Blocks[Index].DurationMs;
        Snap.Items[Index].Body := Turn.Blocks[Index].Body;
        SetLength(Snap.Items[Index].Images, Length(Turn.Blocks[Index].Images));
        For ImageIndex := 0 To High(Turn.Blocks[Index].Images) Do
          Begin
            Snap.Items[Index].Images[ImageIndex].Id := Turn.Blocks[Index].Images[ImageIndex].Id;
            Snap.Items[Index].Images[ImageIndex].Name := Turn.Blocks[Index].Images[ImageIndex].Name;
            Snap.Items[Index].Images[ImageIndex].Missing := Turn.Blocks[Index].Images[ImageIndex].Missing;
          End;
      End;
    Snap.LiveRev := OutlineRevision(Snap.Items);
  Finally
    If Locked Then
      LeaveCriticalSection(Publisher.Lock);
  End;
End;

Function SameImages(Const Left, Right: Array Of TMonitorSnapshotImage): Boolean;
Var
  Index: Integer;
Begin
  Result := Length(Left) = Length(Right);
  If Not Result Then
    Exit;
  For Index := 0 To High(Left) Do
    If (Left[Index].Id <> Right[Index].Id) Or (Left[Index].Name <> Right[Index].Name) Then
      Exit(False);
End;

{ Revision and length, not the body. A token still differs. A plan-file reread does not. }
Function SameItems(Const Left, Right: Array Of TMonitorSnapshotItem): Boolean;
Var
  Index: Integer;
Begin
  Result := Length(Left) = Length(Right);
  If Not Result Then
    Exit;
  For Index := 0 To High(Left) Do
    If (Left[Index].Id <> Right[Index].Id) Or (Left[Index].Kind <> Right[Index].Kind) Or
      (Left[Index].State <> Right[Index].State) Or (Left[Index].Title <> Right[Index].Title) Or
      (Left[Index].ToolName <> Right[Index].ToolName) Or (Left[Index].Revision <> Right[Index].Revision) Or
      (Length(Left[Index].Body) <> Length(Right[Index].Body)) Or (Left[Index].DurationMs <> Right[Index].DurationMs) Or
      (Not SameImages(Left[Index].Images, Right[Index].Images)) Then
      Exit(False);
End;

Function SameSnapshot(Left, Right: TMonitorSnapshot): Boolean;
Begin
  Result := Assigned(Left) And Assigned(Right) And
    (Left.Available = Right.Available) And (Left.Busy = Right.Busy) And (Left.Sending = Right.Sending) And
    (Left.PlanRunning = Right.PlanRunning) And (Left.SignedIn = Right.SignedIn) And
    (Left.CanSend = Right.CanSend) And (Left.CanSteer = Right.CanSteer) And (Left.CanStop = Right.CanStop) And
    (Left.CanChangeMode = Right.CanChangeMode) And (Left.RemoteApproval = Right.RemoteApproval) And
    (Left.StopPending = Right.StopPending) And (Left.Mode = Right.Mode) And (Left.Phase = Right.Phase) And
    (Left.StatusText = Right.StatusText) And (Left.Activity = Right.Activity) And
    (Left.ActivitySince = Right.ActivitySince) And (Left.TurnStartedAt = Right.TurnStartedAt) And
    (Left.ErrorText = Right.ErrorText) And (Left.UsageCaption = Right.UsageCaption) And
    (Left.UsageHint = Right.UsageHint) And (Left.ConversationId = Right.ConversationId) And
    (Left.ConversationTitle = Right.ConversationTitle) And (Left.ConversationEtag = Right.ConversationEtag) And
    (Left.TurnCount = Right.TurnCount) And (Left.HasLive = Right.HasLive) And (Left.LiveTurnId = Right.LiveTurnId) And
    (Left.LiveTurnIndex = Right.LiveTurnIndex) And (Left.LiveRev = Right.LiveRev) And
    (Left.Prompt = Right.Prompt) And (Left.ClientCommandId = Right.ClientCommandId) And
    (Left.PlanPath = Right.PlanPath) And (Left.PlanEtag = Right.PlanEtag) And (Left.PlanItem = Right.PlanItem) And
    (Left.PlanItemRunning = Right.PlanItemRunning) And (Left.ListConversations = Right.ListConversations) And
    (Left.ListPlans = Right.ListPlans) And (Left.ListTasks = Right.ListTasks) And
    (Left.ApprovalActive = Right.ApprovalActive) And (Left.ApprovalId = Right.ApprovalId) And
    (Left.ApprovalTool = Right.ApprovalTool) And (Left.ApprovalSummary = Right.ApprovalSummary) And
    (Left.ApprovalMode = Right.ApprovalMode) And (Left.ApprovalDecisions = Right.ApprovalDecisions) And
    SameItems(Left.Items, Right.Items);
End;

Procedure ApplyApproval(Snap: TMonitorSnapshot);
Var
  Notice: TAssistantApprovalNotice;
Begin
  Notice := CurrentAssistantApproval;
  Snap.ApprovalActive := Notice.Active;
  Snap.ApprovalId := Notice.ToolId;
  Snap.ApprovalTool := Notice.ToolName;
  Snap.ApprovalSummary := Notice.Summary;
  Snap.ApprovalMode := Notice.ModeCaption;
  Snap.ApprovalDecisions := Notice.DecisionsAccepted;
End;

Procedure SeedFromPublished(Dest: TMonitorSnapshot);
Begin
  If Not Assigned(Publisher) Or Not Assigned(Dest) Then
    Exit;
  EnterCriticalSection(Publisher.Lock);
  Try
    If Assigned(Publisher.PublishedSnap) Then
      CopySnapshotContent(Publisher.PublishedSnap, Dest);
  Finally
    LeaveCriticalSection(Publisher.Lock);
  End;
End;

Procedure TMonitorSnapshotPublisher.NoteLive;
Var
  NowTick: QWord;
Begin
  NowTick := SnapshotNow;
  EnterCriticalSection(Lock);
  Try
    LiveDirty := True;
    { A copy already running publishes again as soon as it finishes. Do not add another delay. }
    If Building Then
      LiveDue := NowTick
    Else If Not LiveOpen Then
      Begin
        LiveOpen := True;
        LiveFirst := NowTick;
        LiveDue := NowTick + MonitorLiveDelayMs;
      End;
  Finally
    LeaveCriticalSection(Lock);
  End;
  RTLEventSetEvent(WakeEvent);
End;

Procedure TMonitorSnapshotPublisher.NoteCatalogue;
Var
  NowTick, Soon, Backstop: QWord;
Begin
  NowTick := SnapshotNow;
  EnterCriticalSection(Lock);
  Try
    CatalogueDirty := True;
    If Not CatalogueOpen Then
      Begin
        CatalogueOpen := True;
        CatalogueFirst := NowTick;
      End;
    Soon := NowTick + MonitorSnapshotDelayMs;
    Backstop := CatalogueFirst + MonitorSnapshotBackstopMs;
    If Soon < Backstop Then
      CatalogueDue := Soon
    Else
      CatalogueDue := Backstop;
  Finally
    LeaveCriticalSection(Lock);
  End;
  RTLEventSetEvent(WakeEvent);
End;

Procedure TMonitorSnapshotPublisher.Hear(Kind: TAssistantSessionNoticeKind);
Begin
  EnterCriticalSection(Lock);
  Try
    Include(PendingNotices, Kind);
  Finally
    LeaveCriticalSection(Lock);
  End;
  If Kind In CatalogueNotices Then
    NoteCatalogue;
  NoteLive;
End;

Procedure TMonitorSnapshotPublisher.Wake;
Begin
  NoteLive;
End;

Function TMonitorSnapshotPublisher.DueWhileLocked: Boolean;
Var
  NowTick: QWord;
Begin
  NowTick := SnapshotNow;
  Result := (LiveDirty And (NowTick >= LiveDue)) Or (CatalogueDirty And (NowTick >= CatalogueDue));
End;

Function TMonitorSnapshotPublisher.WaitWhileLocked: Integer;
Var
  NowTick: QWord;
  Wait, Candidate: Integer;

  Procedure Consider(IsDirty: Boolean; Due: QWord);
  Begin
    If Not IsDirty Then
      Exit;
    If NowTick >= Due Then
      Candidate := 0
    Else If Due - NowTick > 1000 Then
      Candidate := 1000
    Else
      Candidate := Integer(Due - NowTick);
    If Candidate < Wait Then
      Wait := Candidate;
  End;

Begin
  NowTick := SnapshotNow;
  Wait := MonitorSnapshotIdleWaitMs;
  Consider(LiveDirty, LiveDue);
  Consider(CatalogueDirty, CatalogueDue);
  Result := Wait;
End;

Procedure TMonitorSnapshotPublisher.Publish(Snap: TMonitorSnapshot);
Var
  Previous: TMonitorSnapshot;
Begin
  Previous := Nil;
  EnterCriticalSection(Lock);
  Try
    Previous := PublishedSnap;
    PublishedSnap := Snap;
  Finally
    LeaveCriticalSection(Lock);
  End;
  If Assigned(Previous) Then
    Previous.Release;
  If Assigned(PublishWake) Then
    PublishWake;
End;

Procedure SetMonitorPublishWake(Wake: TProcedure);
Begin
  PublishWake := Wake;
End;

Procedure SetMonitorSnapshotClock(Clock: TMonitorSnapshotClock);
Begin
  SnapshotClock := Clock;
End;

Function MonitorWallClockMs: Int64;
Begin
  Result := Round((LocalTimeToUniversal(Now) - UnixDateDelta) * MSecsPerDay);
End;

Function MonitorSnapshotLiveCopies: Int64;
Begin
  If Not Assigned(Publisher) Then
    Exit(LiveCopies);
  EnterCriticalSection(Publisher.Lock);
  Try
    Result := LiveCopies;
  Finally
    LeaveCriticalSection(Publisher.Lock);
  End;
End;

Function MonitorSnapshotSettled: Boolean;
Begin
  Result := True;
  If Not Assigned(Publisher) Then
    Exit;
  EnterCriticalSection(Publisher.Lock);
  Try
    Result := (Not Publisher.Building) And (Not Publisher.DueWhileLocked);
  Finally
    LeaveCriticalSection(Publisher.Lock);
  End;
End;

Procedure TMonitorSnapshotPublisher.Build;
Var
  Next, Current: TMonitorSnapshot;
  NextRev: Int64;
  DoLive, DoCatalogue: Boolean;
  NowTick: QWord;
Begin
  If Not Assigned(Source) Or Stopping Then
    Exit;
  NowTick := SnapshotNow;
  DoLive := False;
  DoCatalogue := False;
  EnterCriticalSection(Lock);
  Try
    DoLive := LiveDirty And (NowTick >= LiveDue);
    DoCatalogue := CatalogueDirty And (NowTick >= CatalogueDue);
    If DoLive Or DoCatalogue Then
      Begin
        If DoLive Then
          Begin
            LiveDirty := False;
            LiveOpen := False;
          End;
        If DoCatalogue Then
          Begin
            CatalogueDirty := False;
            CatalogueOpen := False;
          End;
        Building := True;
      End;
  Finally
    LeaveCriticalSection(Lock);
  End;
  If Not (DoLive Or DoCatalogue) Then
    Exit;
  Next := TMonitorSnapshot.Create;
  Try
    Try
      SeedFromPublished(Next);
      EnterCriticalSection(Lock);
      Try
        Next.Notices := PendingNotices;
        If DoLive Then
          PendingNotices := PendingNotices - LiveNotices;
        If DoCatalogue Then
          PendingNotices := PendingNotices - CatalogueNotices;
      Finally
        LeaveCriticalSection(Lock);
      End;
      If DoLive Then
        Source.FillLive(Next);
      If DoCatalogue Then
        Source.FillCatalogue(Next);
      ApplyApproval(Next);
    Except
      On E: Exception Do
        Begin
          WorkflowLogger.Warning('AssistantMonitor', 'snapshot build failed: ' + E.Message);
          Next.Release;
          Next := Nil;
        End;
    End;
    If Assigned(Next) Then
      Current := PublishedMonitorSnapshot
    Else
      Current := Nil;
    Try
      If Assigned(Next) And SameSnapshot(Current, Next) Then
        Next.Release
      Else If Assigned(Next) Then
        Begin
          EnterCriticalSection(Lock);
          Try
            If Assigned(PublishedSnap) Then
              NextRev := PublishedSnap.Rev + 1
            Else
              NextRev := 1;
            If DoLive Then
              Inc(LiveCopies);
          Finally
            LeaveCriticalSection(Lock);
          End;
          Next.Rev := NextRev;
          { Stamped last, so the phone's published-to-received figure includes this copy's own build time. }
          Next.PublishedMs := MonitorWallClockMs;
          Publish(Next);
        End;
    Finally
      If Assigned(Current) Then
        Current.Release;
    End;
  Finally
    EnterCriticalSection(Lock);
    Try
      Building := False;
    Finally
      LeaveCriticalSection(Lock);
    End;
  End;
End;

Procedure TSnapshotScheduler.Execute;
Var
  WaitMs: Integer;
Begin
  While Not Terminated Do
    Begin
      EnterCriticalSection(Publisher.Lock);
      Try
        { Reset before the predicate check so a signal after the check is not erased. }
        RTLEventResetEvent(Publisher.WakeEvent);
        If Publisher.DueWhileLocked Then
          WaitMs := 0
        Else
          WaitMs := Publisher.WaitWhileLocked;
      Finally
        LeaveCriticalSection(Publisher.Lock);
      End;
      If Terminated Then
        Exit;
      { The copy runs on the IDE thread. This thread must not read the trace. }
      If WaitMs = 0 Then
        Synchronize(@Publisher.Build)
      Else
        RTLEventWaitFor(Publisher.WakeEvent, WaitMs);
    End;
End;

Function MonitorSnapshotRunning: Boolean;
Begin
  Result := Assigned(Publisher);
End;

Function PublishedMonitorSnapshot: TMonitorSnapshot;
Begin
  Result := Nil;
  If Not Assigned(Publisher) Then
    Exit;
  EnterCriticalSection(Publisher.Lock);
  Try
    Result := Publisher.PublishedSnap;
    If Assigned(Result) Then
      Result.Retain;
  Finally
    LeaveCriticalSection(Publisher.Lock);
  End;
End;

Function MonitorSnapshotRev: Int64;
Var
  Snap: TMonitorSnapshot;
Begin
  Snap := PublishedMonitorSnapshot;
  If Assigned(Snap) Then
    Begin
      Result := Snap.Rev;
      Snap.Release;
    End
  Else
    Result := 0;
End;

Procedure StartMonitorSnapshot(Source: TMonitorSnapshotSource);
Begin
  If Assigned(Publisher) Then
    Begin
      Source.Free;
      Exit;
    End;
  { AnsiString reference counts are atomic only when this is set. The IDE copy
    retains each body under the snapshot lock so a later encode uses that
    reference and does not read the trace. }
  IsMultiThread := True;
  Publisher := TMonitorSnapshotPublisher.Create;
  InitCriticalSection(Publisher.Lock);
  Publisher.WakeEvent := RTLEventCreate;
  Publisher.Source := Source;
  SetAssistantMirrorWake(@Publisher.Wake);
  SetAssistantSessionListener(@Publisher.Hear);
  { Schedule the first snapshot, then publish it once so callers see revision one.
    Further changes stay with the scheduler. A rebuild does not loop on this thread. }
  Publisher.NoteLive;
  Publisher.NoteCatalogue;
  EnterCriticalSection(Publisher.Lock);
  Try
    Publisher.LiveDue := Publisher.LiveFirst;
    Publisher.CatalogueDue := Publisher.CatalogueFirst;
  Finally
    LeaveCriticalSection(Publisher.Lock);
  End;
  Publisher.Build;
  Publisher.Scheduler := TSnapshotScheduler.Create(False);
End;

Procedure StopMonitorSnapshot;
Var
  Snap: TMonitorSnapshot;
  Scheduler: TSnapshotScheduler;
Begin
  If Not Assigned(Publisher) Then
    Exit;
  If Publisher.Stopping Then
    Exit;
  Publisher.Stopping := True;
  SetAssistantMirrorWake(Nil);
  SetAssistantSessionListener(Nil);
  Publisher.Scheduler.Terminate;
  RTLEventSetEvent(Publisher.WakeEvent);
  Scheduler := Publisher.Scheduler;
  While Not Scheduler.Finished Do
    CheckSynchronize(10);
  Scheduler.WaitFor;
  Scheduler.Free;
  EnterCriticalSection(Publisher.Lock);
  Try
    Snap := Publisher.PublishedSnap;
    Publisher.PublishedSnap := Nil;
  Finally
    LeaveCriticalSection(Publisher.Lock);
  End;
  If Assigned(Snap) Then
    Snap.Release;
  RTLEventDestroy(Publisher.WakeEvent);
  DoneCriticalSection(Publisher.Lock);
  Publisher.Source.Free;
  Publisher.Free;
  Publisher := Nil;
End;

End.
