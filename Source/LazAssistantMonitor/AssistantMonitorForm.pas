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
    FieldsLoading: Boolean;
    { The link totals at the previous timer tick. }
    LinkSample: TMonitorLinkCounters;
    Procedure LoadFields;
    Procedure FillAddressChoices;
    Function EndpointCaption: String;
    { WriteEnabled false keeps the stored enabled flag. Closing the dialog must not
      clear it merely because the listener is stopped. }
    Procedure SaveFields(WriteEnabled, NewEnabled: Boolean);
    Procedure RefreshState;
    Procedure RefreshLinkFigures;
  Public
    Destructor Destroy; Override;
  End;

Procedure ShowAssistantMonitorForm;

Implementation

{$R *.lfm}

Uses
  AssistantMonitorSettings, AssistantMonitorApproval, AssistantMonitorMain, AssistantMonitorPair, AssistantMonitorServer,
  AssistantMonitorTls, WorkflowLog;

Function IsLoopback(Const Address: String): Boolean;
Begin
  Result := Copy(Address, 1, 4) = '127.';
End;

Function ListenerRunning: Boolean;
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
    RemoteApprovalCheck.Checked := Settings.RemoteApproval;
    RequirePairCodeCheck.Checked := Settings.RequirePairCode;
    { A stored address that is not on an adapter is kept. One that exists only on a virtual adapter,
      such as WSL 172.29.0.1, is not reachable from the LAN and is replaced by the default-route address. }
    If (Settings.BindAddress <> '') And MonitorBindAddressReachesLan(Settings.BindAddress) Then
      AddressEdit.Text := Settings.BindAddress
    Else
      AddressEdit.Text := MonitorPreferredBindAddress;
    If ErrorText <> '' Then
      StatusMemo.Text := ErrorText;
    FillAddressChoices;
  Finally
    FieldsLoading := False;
  End;
End;

Procedure TAssistantMonitorForm.SaveFields(WriteEnabled, NewEnabled: Boolean);
Var
  Settings: TMonitorSettings;
  ErrorText: String;
Begin
  If Not LoadMonitorSettings(Settings, ErrorText) Then
    Settings := DefaultMonitorSettings;
  If WriteEnabled Then
    Settings.Enabled := NewEnabled
  Else If ListenerRunning Then
    Settings.Enabled := True;
  Settings.Port := PortEdit.Value;
  Settings.BindAddress := Trim(AddressEdit.Text);
  Settings.BindAll := BindAllCheck.Checked;
  Settings.RemoteApproval := RemoteApprovalCheck.Checked;
  Settings.RequirePairCode := RequirePairCodeCheck.Checked;
  If Not SaveMonitorSettings(Settings, ErrorText) Then
    StatusMemo.Text := ErrorText;
  ApplyMonitorRemoteApproval(Settings.RemoteApproval);
End;

Procedure TAssistantMonitorForm.RefreshState;
Var
  Status, Fingerprint, FingerprintError: String;
  Running: Boolean;
Begin
  Running := ListenerRunning;
  EnableAction.Enabled := Not Running;
  DisableAction.Enabled := Running;
  PairAction.Enabled := Running;
  If Not RequirePairCodeCheck.Checked Then
    PairCodeEdit.Text := 'No pairing code is required. Any phone that reaches this endpoint can pair.'
  Else If Running And (MonitorPairCodeText <> '') Then
    PairCodeEdit.Text := MonitorPairCodeText
  Else
    PairCodeEdit.Text := 'Generate a pairing code, then enter it on the phone. Codes expire after two minutes.';
  AddressEdit.Enabled := Not Running;
  PortEdit.Enabled := Not Running;
  BindAllCheck.Enabled := Not Running;
  EndpointLabel.Caption := EndpointCaption;
  If MonitorHostFingerprint(Fingerprint, FingerprintError) Then
    FingerprintLabel.Caption := 'Fingerprint  ' + MonitorFingerprintText(Fingerprint)
  Else If FingerprintError <> '' Then
    FingerprintLabel.Caption := 'Fingerprint  ' + FingerprintError
  Else
    FingerprintLabel.Caption := 'Fingerprint';
  If Running Then
    Status := 'Listener listening' + LineEnding + 'Bound ' + MonitorHttpsAddress + ' port ' + IntToStr(MonitorHttpsPort)
  Else
    Begin
      Status := 'Listener stopped';
      If AssistantMonitorStartError <> '' Then
        Status := Status + LineEnding + AssistantMonitorStartError;
    End;
  StatusMemo.Text := Status;
End;

Procedure TAssistantMonitorForm.RefreshLinkFigures;
Var
  Latest: TMonitorLinkCounters;
Begin
  Latest := MonitorLinkCounters;
  If ListenerRunning Then
    LinkLabel.Caption := MonitorLinkCaption(Latest, MonitorLinkRates(LinkSample, Latest), MonitorSlotSilenceMs)
  Else
    LinkLabel.Caption := 'Client  none connected' + LineEnding + 'Listener stopped.';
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
  If Not ListenerRunning Then
    If LoadMonitorSettings(Settings, ErrorText) And Settings.Enabled Then
      StartAssistantMonitorListener(ErrorText);
  RefreshState;
End;

Procedure TAssistantMonitorForm.FormClose(Sender: TObject; Var CloseAction: TCloseAction);
Begin
  SaveFields(False, False);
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
  SaveFields(True, True);
  If Not StartAssistantMonitorListener(ErrorText) Then
    Begin
      MessageDlg('Remote Monitor', ErrorText, mtError, [mbOK], 0);
      RefreshState;
      Exit;
    End;
  RefreshState;
End;

Procedure TAssistantMonitorForm.DisableActionExecute(Sender: TObject);
Begin
  { WaitFor pumps the main loop. A second click must not turn the timer back on while the listen thread is still clearing strings. }
  If Not DisableAction.Enabled Then
    Exit;
  DisableAction.Enabled := False;
  StatusTimer.Enabled := False;
  Try
    StopAssistantMonitorListener;
    SaveFields(True, False);
    WorkflowLogger.Info('AssistantMonitor', 'listen disabled');
  Finally
    RefreshState;
    StatusTimer.Enabled := True;
  End;
End;

Procedure TAssistantMonitorForm.RemoteApprovalCheckClick(Sender: TObject);
Begin
  { LoadFields setting Checked fires this. The loaded value is not a user change. }
  If FieldsLoading Then
    Exit;
  SaveFields(False, False);
  RefreshState;
End;

Procedure TAssistantMonitorForm.RequirePairCodeCheckClick(Sender: TObject);
Begin
  { LoadFields setting Checked fires this. The loaded value is not a user change. }
  If FieldsLoading Then
    Exit;
  SaveFields(False, False);
  RefreshState;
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

Procedure TAssistantMonitorForm.PairActionExecute(Sender: TObject);
Var
  Code: String;
Begin
  If Not ListenerRunning Then
    Exit;
  If Not RequirePairCodeCheck.Checked Then
    Begin
      PairCodeEdit.Text := 'No pairing code is required. Any phone that reaches this endpoint can pair.';
      Exit;
    End;
  If Not IssueMonitorPairCode(Code) Then
    Begin
      StatusMemo.Text := 'Could not generate a pairing code.';
      Exit;
    End;
  PairCodeEdit.Text := Code;
  StatusMemo.Text := 'Pairing code ready. It expires in two minutes.';
End;
End.
