Unit AssistantMonitorMain;

{ IDE menu for the remote monitor (c) 2026 Michell Computing.

  Looks up the Assistant menu registered by LazAssistantTools. Does not create a
  second top-level Assistant menu, and does not edit that package. The menu and
  the dialog start and stop the HTTPS listener.
  Unregister the menu commands before stopping the listener. Shutdown WaitFor
  pumps the main thread, and a command that still points here could re-enter stop. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils;

Procedure RegisterAssistantMonitor;
Procedure StopAssistantMonitorListener;
Function StartAssistantMonitorListener(Out ErrorText: String): Boolean;
Function AssistantMonitorListenerRunning: Boolean;
Function AssistantMonitorStartError: String;
{ One sending live copy. True when it did not hash the plan file or list history. }
Function MonitorLiveCopySkippedCatalogue: Boolean;
{ Display-file presence checks made by one live copy of a turn with one image, then Copies more copies. }
Function MonitorLiveCopyImageChecks(Copies: Integer): Integer;

Implementation

Uses
  Classes, Contnrs, Dialogs, LazFileUtils, LCLType, MenuIntf, IDECommands, LazIDEIntf, WorkflowLog, WorkflowSettings, AssistantMonitorForm,
  AssistantMonitorSettings, AssistantMonitorServer, AssistantMonitorSnapshot, AssistantSessionObserve, AssistantConversation,
  AssistantPlan, AssistantPlanDocument, AssistantTasks, ProjectAssistantForm, AssistantMonitorStore, AssistantMonitorCommandHost,
  AssistantMonitorCodec, AssistantImages, AssistantMonitorApproval;

Type
  TIdeSnapshotSource = Class(TMonitorSnapshotSource)
  Private
    Metadata: TMonitorSnapshot;
    MetadataRoot: String;
    MetadataForm: TProjectAssistantForm;
    MetadataPlanAge: TDateTime;
    MetadataPlanSize: Int64;
    Procedure ApplyCatalogueCache(Snap: TMonitorSnapshot);
    Procedure ClearLive(Snap: TMonitorSnapshot);
  Public
    Destructor Destroy; Override;
    Function FillLive(Snap: TMonitorSnapshot): Boolean; Override;
    Function FillCatalogue(Snap: TMonitorSnapshot): Boolean; Override;
  End;

Var
  RemoteMonitorCommand, StartCommand, StopCommand: TIDECommand;
  StoppingListener: Boolean;
  ListenerStartError: String;

Function HashText(Const Text: String): String;
Var
  Hash: UInt64;
Begin
  Hash := AssistantPlanHashStart;
  If Text <> '' Then
    AssistantPlanHashFold(Hash, Text[1], Length(Text));
  Result := AssistantPlanHashHex(Hash);
End;

{ The in-flight turn's place among the stored turns. A plan run keeps a recorded turn live for its notes, and that turn
  is the last stored one. }
Function InFlightTurnIndex(Const TurnId: String): Integer;
Var
  Count: Integer;
  Last: TConversationTurn;
  LastId: String;
Begin
  Result := 0;
  If Not Assigned(ProjectAssistantConversation) Then
    Exit;
  Count := ProjectAssistantConversation.TurnCount;
  LastId := '';
  If (Count > 0) And ProjectAssistantConversation.GetTurn(Count - 1, Last) Then
    LastId := Last.Id;
  Result := MonitorInFlightTurnIndex(Count, LastId, TurnId);
End;

Destructor TIdeSnapshotSource.Destroy;
Begin
  If Assigned(Metadata) Then
    Metadata.Release;
  Inherited Destroy;
End;

Procedure TIdeSnapshotSource.ApplyCatalogueCache(Snap: TMonitorSnapshot);
Begin
  If Not Assigned(Metadata) Then
    Exit;
  Snap.ListConversations := Metadata.ListConversations;
  Snap.ListPlans := Metadata.ListPlans;
  Snap.ListTasks := Metadata.ListTasks;
  Snap.PlanTitle := Metadata.PlanTitle;
  Snap.PlanEtag := Metadata.PlanEtag;
  Snap.PlanRowsJson := Metadata.PlanRowsJson;
  Snap.PlanDocument := Metadata.PlanDocument;
  Snap.PlansJson := Metadata.PlansJson;
  Snap.TasksJson := Metadata.TasksJson;
End;

Procedure TIdeSnapshotSource.ClearLive(Snap: TMonitorSnapshot);
Begin
  Snap.Available := False;
  Snap.Busy := False;
  Snap.Sending := False;
  Snap.PlanRunning := False;
  Snap.SignedIn := False;
  Snap.CanSend := False;
  Snap.CanSteer := False;
  Snap.CanStop := False;
  Snap.CanChangeMode := False;
  Snap.RemoteApproval := False;
  Snap.StopPending := False;
  Snap.Mode := '';
  Snap.Phase := '';
  Snap.StatusText := '';
  Snap.Activity := '';
  Snap.ActivitySince := '';
  Snap.TurnStartedAt := '';
  Snap.ElapsedMs := 0;
  Snap.ErrorText := '';
  Snap.UsageCaption := '';
  Snap.UsageHint := '';
  Snap.PlanPath := '';
  Snap.PlanItem := '';
  Snap.PlanItemRunning := False;
  Snap.HasLive := False;
  Snap.LiveTurnId := '';
  Snap.LiveTurnIndex := 0;
  Snap.Prompt := '';
  Snap.ClientCommandId := '';
  Snap.LiveRev := 0;
  SetLength(Snap.Items, 0);
End;

{ Short IDE-thread copy. Does not list history, hash the plan, or read the plan document. }
Function TIdeSnapshotSource.FillLive(Snap: TMonitorSnapshot): Boolean;
Var
  Form: TProjectAssistantForm;
  View: TAssistantMonitorView;
  Turn: TAssistantMonitorTurn;
  ErrorText: String;
  Sent: TAssistantMonitorBlockArray;
  Index, ImageIndex: Integer;
Begin
  Result := True;
  Sent := Nil;
  Form := OpenProjectAssistantForm;
  If Not Assigned(Form) Or Not Form.Visible Then
    ClearLive(Snap)
  Else
    Begin
      Form.FillMonitorView(View);
      Snap.Available := View.Available;
      Snap.Busy := View.Busy;
      Snap.Sending := View.Sending;
      Snap.PlanRunning := View.PlanRunning;
      Snap.SignedIn := View.SignedIn;
      Snap.CanSend := View.CanSend;
      Snap.CanSteer := View.CanSteer;
      Snap.CanStop := View.CanStop;
      Snap.CanChangeMode := View.CanChangeMode;
      Snap.RemoteApproval := View.RemoteApproval;
      Snap.StopPending := View.Sending And Form.MonitorStopRequested;
      Snap.Mode := View.Mode;
      Snap.Phase := View.Phase;
      Snap.StatusText := View.StatusText;
      Snap.Activity := View.StatusText;
      Snap.ActivitySince := '';
      Snap.TurnStartedAt := View.StartedAt;
      If View.Sending Then
        Snap.ActivitySince := View.StartedAt;
      Snap.ElapsedMs := View.ElapsedMs;
      Snap.ErrorText := View.ErrorText;
      Snap.UsageCaption := View.UsageCaption;
      Snap.UsageHint := View.UsageHint;
      Snap.PlanPath := View.PlanPath;
      Snap.PlanItemRunning := View.PlanRunning;
      Snap.PlanItem := '';
      If View.PlanRunning Then
        Snap.PlanItem := Form.MonitorPlanItemTitle;
      SetLength(Sent, Length(Snap.Items));
      For Index := 0 To High(Snap.Items) Do
        Begin
          Sent[Index].BlockId := String(Snap.Items[Index].Id);
          Sent[Index].Revision := Snap.Items[Index].Revision;
          Sent[Index].Body := String(Snap.Items[Index].Body);
          { Hand back each image's presence, so the form stats a display file only when the image first appears. }
          SetLength(Sent[Index].Images, Length(Snap.Items[Index].Images));
          For ImageIndex := 0 To High(Snap.Items[Index].Images) Do
            Begin
              Sent[Index].Images[ImageIndex].Id := String(Snap.Items[Index].Images[ImageIndex].Id);
              Sent[Index].Images[ImageIndex].Name := String(Snap.Items[Index].Images[ImageIndex].Name);
              Sent[Index].Images[ImageIndex].Missing := Snap.Items[Index].Images[ImageIndex].Missing;
            End;
        End;
      If Form.FillMonitorLiveChanges(Sent, Turn, ErrorText) Then
        Begin
          Snap.HasLive := Turn.Id <> '';
          Snap.LiveTurnId := Turn.Id;
          Snap.LiveTurnIndex := Turn.TurnIndex;
          { The form marks the in-flight turn with a negative index. The phone orders and keys turns by index, so
            send the position the turn holds in the conversation instead. }
          If Snap.LiveTurnIndex < 0 Then
            Snap.LiveTurnIndex := InFlightTurnIndex(Turn.Id);
          Snap.Prompt := Turn.Prompt;
          Snap.ClientCommandId := Turn.ClientCommandId;
          If Snap.ClientCommandId = '' Then
            Snap.ClientCommandId := Form.LiveClientCommandId;
          CopyMonitorTurn(Turn, Snap);
        End
      Else
        Begin
          Snap.HasLive := False;
          Snap.LiveTurnId := '';
          Snap.Prompt := '';
          Snap.ClientCommandId := '';
          Snap.LiveRev := 0;
          SetLength(Snap.Items, 0);
        End;
    End;
  If Assigned(ProjectAssistantConversation) Then
    Begin
      Snap.ConversationId := ProjectAssistantConversation.MonitorConversationId;
      Snap.ConversationTitle := ProjectAssistantConversation.MonitorTitle;
      Snap.TurnCount := ProjectAssistantConversation.TurnCount;
      Snap.ConversationEtag := HashText(Snap.ConversationId + '#' + IntToStr(Snap.TurnCount));
    End;
  ApplyCatalogueCache(Snap);
  { The cached document belongs to the previous path. Do not publish it under a new one. }
  If Assigned(Metadata) And (Snap.PlanPath <> Metadata.PlanPath) Then
    Begin
      Snap.PlanEtag := '';
      Snap.PlanTitle := '';
      Snap.PlanRowsJson := '';
      Snap.PlanDocument := '';
    End;
End;

{ Plan, identity, and list refresh. Not called for a transcript wake. }
Function TIdeSnapshotSource.FillCatalogue(Snap: TMonitorSnapshot): Boolean;
Var
  Form: TProjectAssistantForm;
  ErrorText, Joined: String;
  History: TObjectList;
  Item: TConversationHistoryItem;
  Paths: TStringList;
  Tasks: TAssistantTaskArray;
  Index: Integer;
  FromCatalog: Boolean;
  Resolved, ItemJson: String;
  PlanRows: TAssistantMonitorPlanRows;
  TaskRows: TAssistantMonitorTaskRows;
  ChoicePaths, ChoiceCaptions: TStringList;
  Root: String;
  PlanAge: TDateTime;
  PlanSize: Int64;
  RefreshAll: Boolean;
Begin
  Result := True;
  Form := OpenProjectAssistantForm;
  Root := '';
  If Assigned(ProjectAssistantConversation) Then
    Root := ProjectAssistantConversation.ProjectRoot;
  RefreshAll := (Not Assigned(Metadata)) Or (MetadataRoot <> Root) Or (MetadataForm <> Form);
  If Not Assigned(Metadata) Then
    Metadata := TMonitorSnapshot.Create;
  If RefreshAll Or (Metadata.ConversationEtag <> Snap.ConversationEtag) Or
    (Snap.Notices * [asnIdentity, asnSession, asnTarget] <> []) Then
    Begin
      Metadata.ListConversations := '';
      If Assigned(ProjectAssistantConversation) Then
        Begin
          History := TObjectList.Create(True);
          Try
            Joined := '';
            If ProjectAssistantConversation.ListHistory(History) Then
              For Index := 0 To History.Count - 1 Do
                Begin
                  Item := TConversationHistoryItem(History[Index]);
                  Joined := Joined + Item.ArchiveId + '|' + Item.Title + '|' + Item.CreatedAt + '|' +
                    IntToStr(Item.TurnCount) + '|' + IntToStr(Ord(Item.IsCurrent)) + #10;
                End;
            Metadata.ListConversations := HashText(Joined);
          Finally
            History.Free;
          End;
        End;
      Metadata.ConversationEtag := Snap.ConversationEtag;
    End;
  PlanAge := -1;
  PlanSize := -1;
  If (Snap.PlanPath <> '') And ResolvePlanPath(Snap.PlanPath, Resolved, ErrorText) Then
    Begin
      If Not FileAge(Resolved, PlanAge) Then
        PlanAge := -1;
      PlanSize := FileSizeUTF8(Resolved);
    End;
  If RefreshAll Or (Metadata.PlanPath <> Snap.PlanPath) Or (MetadataPlanAge <> PlanAge) Or (MetadataPlanSize <> PlanSize) Or
    (Snap.Notices * [asnPlan, asnTasks, asnSession, asnTarget] <> []) Then
    Begin
      Metadata.PlanPath := Snap.PlanPath;
      Metadata.PlanTitle := '';
      Metadata.PlanEtag := '';
      Metadata.ListPlans := '';
      Metadata.ListTasks := '';
      Metadata.PlanRowsJson := '';
      Metadata.PlanDocument := '';
      Metadata.PlansJson := '';
      Metadata.TasksJson := '';
      If Assigned(ProjectAssistantConversation) Then
        Begin
          Paths := TStringList.Create;
          Try
            Joined := '';
            If ProjectAssistantConversation.LoadAvailablePlanPaths(Paths) Then
              For Index := 0 To Paths.Count - 1 Do
                Joined := Joined + Paths[Index] + #10;
            Metadata.ListPlans := HashText(Joined);
          Finally
            Paths.Free;
          End;
        End;
      If (Metadata.PlanPath <> '') And ResolvePlanPath(Metadata.PlanPath, Resolved, ErrorText) Then
        Metadata.PlanEtag := AssistantPlanHashFile(Resolved);
      If LoadAssistantTasks(Tasks, FromCatalog, ErrorText) Then
        Begin
          Joined := '';
          For Index := 0 To High(Tasks) Do
            Joined := Joined + Tasks[Index].Id + '|' + Tasks[Index].Title + '|' + Tasks[Index].Summary + '|' +
              IntToStr(Ord(Tasks[Index].Mode)) + '|' + IntToStr(Ord(Tasks[Index].Enabled)) + '|' +
              IntToStr(Ord(Tasks[Index].Hidden)) + #10;
          Metadata.ListTasks := HashText(Joined);
        End;
      If Assigned(Form) Then
        Begin
          Form.FillMonitorPlan(PlanRows);
          Joined := '[';
          For Index := 0 To High(PlanRows) Do
            Begin
              If Index > 0 Then
                Joined := Joined + ',';
              If PlanRows[Index].Actionable Then
                ItemJson := 'true'
              Else
                ItemJson := 'false';
              Joined := Joined + '{"index":' + IntToStr(PlanRows[Index].Index) + ',"level":' + IntToStr(PlanRows[Index].Level) +
                ',"title":' + MonitorJsonQuote(PlanRows[Index].Title) + ',"parent_title":' +
                MonitorJsonQuote(PlanRows[Index].ParentTitle) + ',"status":' + MonitorJsonQuote(PlanRows[Index].Status) +
                ',"actionable":' + ItemJson + '}';
            End;
          Metadata.PlanRowsJson := Joined + ']';
          Metadata.PlanDocument := Form.ReadMonitorPlanPreview;
          ChoicePaths := TStringList.Create;
          ChoiceCaptions := TStringList.Create;
          Try
            Form.FillMonitorPlanChoices(ChoicePaths, ChoiceCaptions);
            Joined := '[';
            For Index := 0 To ChoicePaths.Count - 1 Do
              Begin
                If Index > 0 Then
                  Joined := Joined + ',';
                If Index < ChoiceCaptions.Count Then
                  ItemJson := ChoiceCaptions[Index]
                Else
                  ItemJson := '';
                Joined := Joined + '{"path":' + MonitorJsonQuote(ChoicePaths[Index]) + ',"title":' + MonitorJsonQuote(ItemJson) + '}';
                If ChoicePaths[Index] = String(Metadata.PlanPath) Then
                  Metadata.PlanTitle := ItemJson;
              End;
            Metadata.PlansJson := Joined + ']';
          Finally
            ChoiceCaptions.Free;
            ChoicePaths.Free;
          End;
          Form.FillMonitorTasks(TaskRows);
          Joined := '[';
          For Index := 0 To High(TaskRows) Do
            Begin
              If Index > 0 Then
                Joined := Joined + ',';
              If TaskRows[Index].NeedsNote Then
                ItemJson := 'true'
              Else
                ItemJson := 'false';
              Joined := Joined + '{"id":' + MonitorJsonQuote(TaskRows[Index].Id) + ',"title":' +
                MonitorJsonQuote(TaskRows[Index].Title) + ',"needs_note":' + ItemJson + '}';
            End;
          Metadata.TasksJson := Joined + ']';
        End;
      { The rows are the form's parsed copy, which can trail a save. When it catches up, its asnPlan refill gives the
        same file hash, so the rows must change the etag or the phone keeps the stale rows. }
      Metadata.PlanEtag := MonitorPlanEtag(Metadata.PlanEtag, Metadata.PlanRowsJson);
      MetadataPlanAge := PlanAge;
      MetadataPlanSize := PlanSize;
    End;
  MetadataRoot := Root;
  MetadataForm := Form;
  ApplyCatalogueCache(Snap);
End;

Function AssistantMonitorListenerRunning: Boolean;
Begin
  Result := MonitorHttpsRunning;
End;

Procedure UnregisterMonitorCommands;
Begin
  If Assigned(RemoteMonitorCommand) Then
    RemoteMonitorCommand.OnExecute := Nil;
  If Assigned(StartCommand) Then
    StartCommand.OnExecute := Nil;
  If Assigned(StopCommand) Then
    StopCommand.OnExecute := Nil;
End;

Procedure StopAssistantMonitorListener;
Begin
  { A second entry must not join the listen thread again. }
  If StoppingListener Then
    Exit;
  StoppingListener := True;
  Try
    StopMonitorHttps;
    UnregisterMonitorFormCommands;
    StopMonitorSnapshot;
    ListenerStartError := '';
  Finally
    StoppingListener := False;
  End;
End;

Function AssistantMonitorStartError: String;
Begin
  Result := ListenerStartError;
End;

Function StartAssistantMonitorListener(Out ErrorText: String): Boolean;
Var
  Settings: TMonitorSettings;
  Address: String;
Begin
  Result := False;
  ErrorText := '';
  If StoppingListener Then
    Begin
      ErrorText := 'The monitor listener is stopping.';
      Exit;
    End;
  Try
    If AssistantMonitorListenerRunning Then
      Begin
        Result := True;
        Exit;
      End;
    If Not LoadMonitorSettings(Settings, ErrorText) Then
      Exit;
    ApplyMonitorRemoteApproval(Settings.RemoteApproval And Not MonitorApprovalRestricted);
    If Not ResolveMonitorBind(Settings, Address, ErrorText) Then
      Exit;
    If (Settings.Port <= 0) Or (Settings.Port > 65535) Then
      Begin
        ErrorText := 'The monitor port is not valid.';
        Exit;
      End;
    If Assigned(ProjectAssistantConversation) Then
      SetMonitorStoreRoot(ProjectAssistantConversation.ProjectRoot);
    RegisterMonitorFormCommands;
    StartMonitorSnapshot(TIdeSnapshotSource.Create);
    Result := StartMonitorHttps(Address, Settings.Port, ErrorText);
    If Not Result Then
      Begin
        UnregisterMonitorFormCommands;
        StopMonitorSnapshot;
      End;
  Finally
    If Result Then
      ListenerStartError := ''
    Else
      ListenerStartError := ErrorText;
  End;
End;

Procedure ShowRemoteMonitor(Sender: TObject);
Begin
  ShowAssistantMonitorForm;
End;

Procedure StartFromMenu(Sender: TObject);
Var
  Settings: TMonitorSettings;
  ErrorText: String;
Begin
  If AssistantMonitorListenerRunning Then
    Exit;
  If Not LoadMonitorSettings(Settings, ErrorText) Then
    Begin
      MessageDlg('Remote Monitor', ErrorText, mtError, [mbOK], 0);
      Exit;
    End;
  Settings.Enabled := True;
  If Not SaveMonitorSettings(Settings, ErrorText) Then
    Begin
      MessageDlg('Remote Monitor', 'Listener not started. ' + ErrorText, mtError, [mbOK], 0);
      Exit;
    End;
  MonitorStopPending := False;
  If Not StartAssistantMonitorListener(ErrorText) Then
    MessageDlg('Remote Monitor', ErrorText, mtError, [mbOK], 0);
End;

Procedure StopFromMenu(Sender: TObject);
Var
  Settings: TMonitorSettings;
  ErrorText: String;
Begin
  StopAssistantMonitorListener;
  MonitorStopPending := True;
  If LoadMonitorSettings(Settings, ErrorText) Then
    Begin
      Settings.Enabled := False;
      MonitorStopPending := Not SaveMonitorSettings(Settings, ErrorText);
    End;
  If MonitorStopPending Then
    MessageDlg('Remote Monitor', 'Listener stopped but may start again after IDE restart. ' + ErrorText, mtWarning, [mbOK], 0);
End;

Procedure RegisterRemoteMonitorMenu;
Var
  Item: TIDEMenuItem;
  AssistantMenu, MonitorSec: TIDEMenuSection;
  Cat: TIDECommandCategory;
  Key: TIDEShortCut;
Begin
  If Not Assigned(mnuMain) Then
    Exit;
  Item := mnuMain.FindByName('Assistant');
  If Not (Item Is TIDEMenuSection) Then
    Begin
      WorkflowLogger.Warning('AssistantMonitor', 'Assistant menu is not registered. Remote Monitor was not added.');
      Exit;
    End;
  AssistantMenu := TIDEMenuSection(Item);
  Cat := IDECommandList.FindCategoryByName('Assistant');
  If Cat = Nil Then
    Cat := IDECommandList.CreateCategory(Nil, 'Assistant', 'Assistant');
  Key := IDEShortCut(VK_UNKNOWN, []);
  If Not Assigned(RemoteMonitorCommand) Then
    RemoteMonitorCommand := RegisterIDECommand(Cat, 'AssistantRemoteMonitor', 'Remote Monitor', Key, Nil,
      @ShowRemoteMonitor);
  MonitorSec := RegisterIDEMenuSection(AssistantMenu, 'AssistantMonitorCmds');
  RegisterIDEMenuCommand(MonitorSec, 'AssistantRemoteMonitor', 'Remote Monitor…', Nil, Nil, RemoteMonitorCommand);
  If Not Assigned(StartCommand) Then
    StartCommand := RegisterIDECommand(Cat, 'AssistantRemoteMonitorStart', 'Start Remote Monitor', Key, Nil, @StartFromMenu);
  If Not Assigned(StopCommand) Then
    StopCommand := RegisterIDECommand(Cat, 'AssistantRemoteMonitorStop', 'Stop Remote Monitor', Key, Nil, @StopFromMenu);
  RegisterIDEMenuCommand(MonitorSec, 'AssistantRemoteMonitorStart', 'Start Remote Monitor', Nil, Nil, StartCommand);
  RegisterIDEMenuCommand(MonitorSec, 'AssistantRemoteMonitorStop', 'Stop Remote Monitor', Nil, Nil, StopCommand);
End;

Procedure RegisterAssistantMonitor;
Var
  Settings: TMonitorSettings;
  ErrorText: String;
Begin
  RegisterRemoteMonitorMenu;
  If (WorkflowSettingsDirectory = '') And Assigned(LazarusIDE) Then
    SetWorkflowSettingsDirectory(LazarusIDE.GetPrimaryConfigPath);
  If Not LoadMonitorSettings(Settings, ErrorText) Then
    Begin
      WorkflowLogger.Warning('AssistantMonitor', 'monitor settings were not read: ' + ErrorText);
      Exit;
    End;
  If Not Settings.Enabled Then
    Exit;
  If Not StartAssistantMonitorListener(ErrorText) Then
    WorkflowLogger.Warning('AssistantMonitor', 'enabled listener did not start: ' + ErrorText);
End;

Function MonitorLiveCopySkippedCatalogue: Boolean;
Var
  Form: TProjectAssistantForm;
  Source: TIdeSnapshotSource;
  Snap: TMonitorSnapshot;
  History: TObjectList;
  Index: Integer;
  Found: Boolean;
Begin
  Result := False;
  Form := TProjectAssistantForm.Create(Nil);
  Try
    Form.ArmMonitorLiveCopyProbe('item-live', 'latest body');
    ResetAssistantPlanHashCallCount;
    ResetConversationListHistoryCallCount;
    Source := TIdeSnapshotSource.Create;
    Snap := TMonitorSnapshot.Create;
    Try
      Source.FillLive(Snap);
      Found := False;
      For Index := 0 To High(Snap.Items) Do
        If Snap.Items[Index].Body = 'latest body' Then
          Found := True;
      If (AssistantPlanHashCallCount <> 0) Or (ConversationListHistoryCallCount <> 0) Or (Not Found) Then
        Exit;
    Finally
      Snap.Release;
      Source.Free;
    End;
    { A stuck counter would otherwise report a skip. These calls must move it. }
    AssistantPlanHashFile('');
    History := TObjectList.Create(True);
    Try
      ProjectAssistantConversation.ListHistory(History);
    Finally
      History.Free;
    End;
    Result := (AssistantPlanHashCallCount = 1) And (ConversationListHistoryCallCount = 1);
  Finally
    Form.Free;
  End;
End;

Function MonitorLiveCopyImageChecks(Copies: Integer): Integer;
Var
  Form: TProjectAssistantForm;
  Source: TIdeSnapshotSource;
  Snap: TMonitorSnapshot;
  Index: Integer;
Begin
  Result := -1;
  Form := TProjectAssistantForm.Create(Nil);
  Try
    Form.ArmMonitorLiveCopyProbe('item-live', 'latest body');
    Form.ArmMonitorLiveCopyImage('image-live', 'screen.png');
    Source := TIdeSnapshotSource.Create;
    Snap := TMonitorSnapshot.Create;
    Try
      ResetAssistantImageDisplayPresentCallCount;
      { The snapshot keeps its items between copies, as the publisher seeds each build from the last one. }
      For Index := 0 To Copies Do
        Source.FillLive(Snap);
      Result := AssistantImageDisplayPresentCallCount;
    Finally
      Snap.Release;
      Source.Free;
    End;
  Finally
    Form.Free;
  End;
End;

Initialization

Finalization

UnregisterMonitorCommands;
StopAssistantMonitorListener;

End.
