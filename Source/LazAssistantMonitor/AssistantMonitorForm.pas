Unit AssistantMonitorForm;

{ Remote Monitor options dialog (c) 2026 Michell Computing.

  Static layout. The listener outlives the dialog. The phone connects to the
  shown endpoint, which is the default-route address rather than a virtual
  adapter such as WSL. The certificate fingerprint is the SHA-256 of that host
  certificate, grouped in pairs. Pairing codes are optional and off by default.
  While one client holds the link, another pair is refused. The session token
  is not stored. Start and Stop open and close the HTTPS listener.
  LCL has no adapter list. Adapter enumeration lives in AssistantMonitorSettings.

  LoadFields sets FieldsLoading while it fills the controls. Setting
  RemoteApprovalCheck.Checked fires its OnClick, and that handler must not
  save half-loaded fields (plan item 3.4 of Documents/Plan-20261105-130659.md).

  LinkLabel shows the connected client, pulses per second, average pulse size
  and live copies per second. Only the status timer samples the link totals,
  so each rate covers one timer interval, not the gap to a button click. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, ActnList, Spin, Dialogs, AssistantMonitorPulse;

Type
  TAssistantMonitorForm = Class(TForm)
    ActionList: TActionList;
    EnableAction: TAction;
    DisableAction: TAction;
    BindGroup: TGroupBox;
    AddressLabel: TLabel;
    AddressEdit: TComboBox;
    PortLabel: TLabel;
    PortEdit: TSpinEdit;
    BindAllCheck: TCheckBox;
    RemoteApprovalCheck: TCheckBox;
    RequirePairCodeCheck: TCheckBox;
    ButtonStrip: TPanel;
    EnableButton: TButton;
    DisableButton: TButton;
    CloseButton: TButton;
    EndpointLabel: TLabel;
    FingerprintLabel: TLabel;
    StatusMemo: TMemo;
    FeedbackLabel: TLabel;
    LinkLabel: TLabel;
    StatusTimer: TTimer;
    PairCodeEdit: TEdit;
    PairButton: TButton;
    PairAction: TAction;
    Procedure FormCreate(Sender: TObject);
    Procedure FormShow(Sender: TObject);
    Procedure FormClose(Sender: TObject; Var CloseAction: TCloseAction);
    Procedure EnableActionExecute(Sender: TObject);
    Procedure DisableActionExecute(Sender: TObject);
    Procedure RemoteApprovalCheckClick(Sender: TObject);
    Procedure RequirePairCodeCheckClick(Sender: TObject);
    Procedure StatusTimerTimer(Sender: TObject);
    Procedure BindAllCheckClick(Sender: TObject);

    Procedure PairActionExecute(Sender: TObject);
  Private
    { True while LoadFields fills the controls. Control events do not save then. }
    FieldsLoading, PairCodeRequired: Boolean;
    SettingsError, LastStatus: String;
    PairCodeReady, FingerprintRunning: Boolean;
    FingerprintGeneration: QWord;
    FingerprintDer: TBytes;
    FingerprintCaption: String;
    { The link totals at the previous timer tick. }
    LinkSample: TMonitorLinkCounters;
    Procedure LoadFields;
    Procedure FillAddressChoices;
    Function EndpointCaption: String;
    { WriteEnabled false keeps the stored enabled flag. Closing the dialog must not
      clear it merely because the listener is stopped. }
    Function SaveFields(WriteEnabled, NewEnabled: Boolean; Out ErrorText: String): Boolean;
    Procedure ShowStatus(Const Status: String);
    Procedure RefreshState;
    Procedure RefreshLinkFigures;
  Protected
    Function ListenerRunning: Boolean; Virtual;
    Function GeneratePairCode(Out Code: String): Boolean; Virtual;
    Function StartListener(Out ErrorText: String): Boolean; Virtual;
    Procedure StopListener; Virtual;
    Function ConfirmUnsaved(Const ErrorText: String): TModalResult; Virtual;
  Public
    Destructor Destroy; Override;
  End;

Procedure ShowAssistantMonitorForm;

Implementation

{$R *.lfm}

Uses
  AssistantMonitorSettings, AssistantMonitorApproval, AssistantMonitorMain, AssistantMonitorPair, AssistantMonitorServer,
  AssistantMonitorCommands, AssistantMonitorTls, WorkflowLog;

Function IsLoopback(Const Address: String): Boolean;
Begin
  Result := Copy(Address, 1, 4) = '127.';
End;

Function TAssistantMonitorForm.StartListener(Out ErrorText: String): Boolean;
Begin
  Result := StartAssistantMonitorListener(ErrorText);
End;

Procedure TAssistantMonitorForm.StopListener;
Begin
  StopAssistantMonitorListener;
End;

Function TAssistantMonitorForm.ListenerRunning: Boolean;
Begin
  Result := AssistantMonitorListenerRunning;
End;

Procedure ShowAssistantMonitorForm;
Var
  Form: TAssistantMonitorForm;
Begin
  Form := TAssistantMonitorForm.Create(Nil);
  Try
    Form.ShowModal;
  Finally
    Form.Free;
  End;
End;

Procedure TAssistantMonitorForm.FillAddressChoices;
Var
  Found: TStringList;
  Current: String;
  I: Integer;
Begin
  Current := AddressEdit.Text;
  Found := MonitorInterfaceAddresses;
  Try
    AddressEdit.Items.BeginUpdate;
    Try
      AddressEdit.Items.Clear;
      For I := 0 To Found.Count - 1 Do
        If Not IsLoopback(Found[I]) Then
          AddressEdit.Items.Add(Found[I]);
      AddressEdit.Items.Add('127.0.0.1');
    Finally
      AddressEdit.Items.EndUpdate;
    End;
  Finally
    Found.Free;
  End;
  AddressEdit.Text := Current;
End;

Function TAssistantMonitorForm.EndpointCaption: String;
Var
  Found: TStrings;
  I: Integer;
  Line, Address: String;
  Port: Integer;
Begin
  If Not ListenerRunning Then
    Exit('Listener stopped. Choose an endpoint, then Enable.');
  Port := MonitorHttpsPort;
  If MonitorHttpsAddress = MonitorBindAllAddress Then
    Begin
      Found := AddressEdit.Items;
      Line := '';
      For I := 0 To Found.Count - 1 Do
        Begin
          Address := Found[I];
          If IsLoopback(Address) Then
            Continue;
          If Line <> '' Then
            Line := Line + ', ';
          Line := Line + Address + ':' + IntToStr(Port);
        End;
      If Line = '' Then
        Line := 'no LAN address found';
      Result := 'Phone endpoints  ' + Line + '. Emulator  127.0.0.1:' + IntToStr(Port);
    End
  Else
    Result := 'Monitor endpoint  ' + MonitorHttpsAddress + ':' + IntToStr(Port);
End;

Procedure TAssistantMonitorForm.LoadFields;
Var
  Settings: TMonitorSettings;
  ErrorText: String;
Begin
  FieldsLoading := True;
  Try
    If Not LoadMonitorSettings(Settings, ErrorText) Then
      Settings := DefaultMonitorSettings;
    PortEdit.Value := Settings.Port;
    BindAllCheck.Checked := Settings.BindAll;
    RemoteApprovalCheck.Checked := Settings.RemoteApproval And Not MonitorApprovalRestricted;
    PairCodeRequired := RequirePairCode;
    RequirePairCodeCheck.Checked := PairCodeRequired;
    { A stored address that is not on an adapter is kept. One that exists only on a virtual adapter,
      such as WSL 172.29.0.1, is not reachable from the LAN and is replaced by the default-route address. }
    If (Settings.BindAddress <> '') And MonitorBindAddressReachesLan(Settings.BindAddress) Then
      AddressEdit.Text := Settings.BindAddress
    Else
      AddressEdit.Text := MonitorPreferredBindAddress;
    SettingsError := ErrorText;
    If MonitorStopPending Then
      SettingsError := 'Listener stopped. Restart settings were not saved. The listener may start again after IDE restart.';
    FillAddressChoices;
  Finally
    FieldsLoading := False;
  End;
End;

Function TAssistantMonitorForm.SaveFields(WriteEnabled, NewEnabled: Boolean; Out ErrorText: String): Boolean;
Var
  Settings: TMonitorSettings;
Begin
  Result := False;
  If WriteEnabled And Not NewEnabled Then
    MonitorStopPending := True;
  { Revocations take effect even when the store is unavailable. }
  If Not RemoteApprovalCheck.Checked Then
    Begin
      MonitorApprovalRestricted := True;
      ApplyMonitorRemoteApproval(False);
    End;
  If RequirePairCodeCheck.Checked Then
    Begin
      PairCodeRequired := True;
      RestrictMonitorPairing(True);
    End;
  If LoadMonitorSettings(Settings, ErrorText) Then
    Begin
      If WriteEnabled Then
        Settings.Enabled := NewEnabled
      Else If MonitorStopPending Then
        Settings.Enabled := False;
      Settings.Port := PortEdit.Value;
      Settings.BindAddress := Trim(AddressEdit.Text);
      Settings.BindAll := BindAllCheck.Checked;
      Settings.RemoteApproval := RemoteApprovalCheck.Checked;
      Settings.RequirePairCode := RequirePairCodeCheck.Checked;
      Result := SaveMonitorSettings(Settings, ErrorText);
    End;
  If Result Then
    Begin
      MonitorStopPending := False;
      MonitorApprovalRestricted := False;
      SettingsError := '';
      PairCodeRequired := Settings.RequirePairCode;
      RestrictMonitorPairing(PairCodeRequired);
      ApplyMonitorRemoteApproval(Settings.RemoteApproval);
    End
  Else
    Begin
      If PairCodeRequired Then
        RestrictMonitorPairing(True);
      SettingsError := 'Monitor settings not saved. ' + ErrorText;
      If MonitorStopPending Then
        SettingsError := 'Listener stopped but may start again after IDE restart. ' + SettingsError
      Else If WriteEnabled Then
        SettingsError := 'Listener not started. Retry Enable. ' + SettingsError
      Else
        SettingsError := 'New permissions are inactive. Restrictions may be lost on restart. ' + SettingsError;
      ErrorText := SettingsError;
    End;
End;

Procedure TAssistantMonitorForm.RefreshState;
Var
  Status, NewCaption, PairText: String;
  Generation: QWord;
  Running: Boolean;
Begin
  Running := ListenerRunning;
  EnableAction.Enabled := Not Running;
  DisableAction.Enabled := Running;
  PairAction.Enabled := Running;
  PairText := '';
  If Running And PairCodeRequired Then
    PairText := MonitorPairCodeText;
  If PairCodeReady And (PairText = '') Then
    Begin
      PairCodeReady := False;
      FeedbackLabel.Caption := '';
    End;
  If Not PairCodeRequired Then
    PairText := 'No pairing code is required. Any phone that reaches this endpoint can pair.'
  Else If PairText = '' Then
    PairText := 'Generate a pairing code, then enter it on the phone. Codes expire after two minutes.';
  If PairCodeEdit.Text <> PairText Then
    PairCodeEdit.Text := PairText;
  AddressEdit.Enabled := Not Running;
  PortEdit.Enabled := Not Running;
  BindAllCheck.Enabled := Not Running;
  NewCaption := EndpointCaption;
  If EndpointLabel.Caption <> NewCaption Then
    EndpointLabel.Caption := NewCaption;
  { The command generation advances on stop, even when a restart occurs between ticks. }
  Generation := MonitorCommandGeneration;
  If (Generation <> FingerprintGeneration) Or (Running <> FingerprintRunning) Then
    Begin
      FingerprintDer := Nil;
      FingerprintGeneration := Generation;
      FingerprintRunning := Running;
    End;
  NewCaption := MonitorFingerprintCaption(FingerprintDer, FingerprintCaption);
  If FingerprintLabel.Caption <> NewCaption Then
    FingerprintLabel.Caption := NewCaption;
  If Running Then
    Status := 'Listener listening' + LineEnding + 'Bound ' + MonitorHttpsAddress + ' port ' + IntToStr(MonitorHttpsPort)
  Else
    Begin
      Status := 'Listener stopped';
      If AssistantMonitorStartError <> '' Then
        Status := Status + LineEnding + AssistantMonitorStartError;
    End;
  ShowStatus(Status);
End;

Procedure TAssistantMonitorForm.ShowStatus(Const Status: String);
Var
  NewStatus: String;
Begin
  If SettingsError <> '' Then
    NewStatus := SettingsError + LineEnding + Status
  Else
    NewStatus := Status;
  { The native memo can normalise line endings. Compare the supplied text. }
  If LastStatus <> NewStatus Then
    Begin
      StatusMemo.Text := NewStatus;
      LastStatus := NewStatus;
    End;
End;

Procedure TAssistantMonitorForm.RefreshLinkFigures;
Var
  Latest: TMonitorLinkCounters;
  NewCaption: String;
Begin
  Latest := MonitorLinkCounters;
  If ListenerRunning Then
    NewCaption := MonitorLinkCaption(Latest, MonitorLinkRates(LinkSample, Latest), MonitorSlotSilenceMs)
  Else
    NewCaption := 'Client  none connected' + LineEnding + 'Listener stopped.';
  If LinkLabel.Caption <> NewCaption Then
    LinkLabel.Caption := NewCaption;
  LinkSample := Latest;
End;

Procedure TAssistantMonitorForm.FormCreate(Sender: TObject);
Begin
  LoadFields;
  RefreshState;
  { The first rate needs two samples, so the label waits for the first timer tick. }
  LinkSample := MonitorLinkCounters;
  LinkLabel.Caption := 'Client  measuring…';
End;

Procedure TAssistantMonitorForm.FormShow(Sender: TObject);
Var
  Settings: TMonitorSettings;
  ErrorText: String;
Begin
  FillAddressChoices;
  { Enabled is the user's intent. A rebuild that could not bind still retries here. }
  If (Not ListenerRunning) And (Not MonitorStopPending) Then
    If LoadMonitorSettings(Settings, ErrorText) And Settings.Enabled Then
      StartListener(ErrorText);
  RefreshState;
End;

Function TAssistantMonitorForm.ConfirmUnsaved(Const ErrorText: String): TModalResult;
Begin
  Result := MessageDlg('Remote Monitor', ErrorText + LineEnding + LineEnding +
    'Retry saving, ignore to discard unsaved settings and close, or cancel to keep editing.',
    mtWarning, [mbRetry, mbIgnore, mbCancel], 0, mbCancel);
End;

Procedure TAssistantMonitorForm.FormClose(Sender: TObject; Var CloseAction: TCloseAction);
Var
  ErrorText: String;
Begin
  CloseAction := caNone;
  While Not SaveFields(False, False, ErrorText) Do
    Begin
      RefreshState;
      Case ConfirmUnsaved(ErrorText) Of
        mrRetry: Continue;
        mrIgnore: Break;
      Else
        Exit;
      End;
    End;
  CloseAction := caHide;
End;

Destructor TAssistantMonitorForm.Destroy;
Begin
  Inherited Destroy;
End;

Procedure TAssistantMonitorForm.EnableActionExecute(Sender: TObject);
Var
  ErrorText: String;
Begin
  If ListenerRunning Then
    Exit;
  { Store enabled before start. A failed bind must still be retried after the IDE restarts. }
  If Not SaveFields(True, True, ErrorText) Then
    Begin
      RefreshState;
      Exit;
    End;
  If Not StartListener(ErrorText) Then
    Begin
      MessageDlg('Remote Monitor', ErrorText, mtError, [mbOK], 0);
      RefreshState;
      Exit;
    End;
  RefreshState;
End;

Procedure TAssistantMonitorForm.DisableActionExecute(Sender: TObject);
Var
  ErrorText: String;
Begin
  { WaitFor pumps the main loop. A second click must not turn the timer back on while the listen thread is still clearing strings. }
  If Not DisableAction.Enabled Then
    Exit;
  DisableAction.Enabled := False;
  StatusTimer.Enabled := False;
  Try
    StopListener;
    If SaveFields(True, False, ErrorText) Then
      WorkflowLogger.Info('AssistantMonitor', 'listen disabled')
    Else
      WorkflowLogger.Warning('AssistantMonitor', ErrorText);
  Finally
    RefreshState;
    StatusTimer.Enabled := True;
  End;
End;

Procedure TAssistantMonitorForm.RemoteApprovalCheckClick(Sender: TObject);
Var
  ErrorText: String;
Begin
  If FieldsLoading Then
    Exit;
  SaveFields(False, False, ErrorText);
  RefreshState;
End;

Procedure TAssistantMonitorForm.RequirePairCodeCheckClick(Sender: TObject);
Begin
  RemoteApprovalCheckClick(Sender);
End;

Procedure TAssistantMonitorForm.StatusTimerTimer(Sender: TObject);
Begin
  RefreshState;
  RefreshLinkFigures;
End;

Procedure TAssistantMonitorForm.BindAllCheckClick(Sender: TObject);
Begin
  If FieldsLoading Then
    Exit;
  FillAddressChoices;
  RefreshState;
End;

Function TAssistantMonitorForm.GeneratePairCode(Out Code: String): Boolean;
Begin
  Result := IssueMonitorPairCode(Code);
End;

Procedure TAssistantMonitorForm.PairActionExecute(Sender: TObject);
Var
  Code: String;
Begin
  If Not ListenerRunning Then
    Exit;
  PairCodeReady := False;
  If Not PairCodeRequired Then
    Begin
      FeedbackLabel.Caption := '';
      Exit;
    End;
  If Not GeneratePairCode(Code) Then
    Begin
      FeedbackLabel.Caption := 'Could not generate a pairing code. Try again.';
      Exit;
    End;
  PairCodeReady := True;
  PairCodeEdit.Text := Code;
  FeedbackLabel.Caption := 'Pairing code ready. It expires in two minutes.';
End;
End.
