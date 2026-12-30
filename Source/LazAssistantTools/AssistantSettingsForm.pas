Unit AssistantSettingsForm;

{ Project Assistant settings dialog (c) 2026 Michell Computing.

  Size note: exceeds the 1000 line preference. General, Connections, Spelling, Speech
  and Tests are one streamed form so the designer opens a single resource.
  Reviewed 2026-10-13: the skills grid, path label, and add/remove bar are streamed
  in SkillsGroup. The skill-name cell hint shows the file path. Kind-specific
  groups stay here. General groups are alTop in reverse resource order so the
  page reads Transcript, Prompt, Context, Recovery, then Skills.
  Recovery is the first alTop group so it sits just above Skills. Reviewed 2026-10-16.
  Rows are anchored to each other and each group's ChildSizing owns its gutters. Groups on a connection page keep
  20px clear on the right, because GTK shows the scroll bar without aligning the page again. Reviewed 2026-12-23. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, Forms, Controls, Graphics, Dialogs, StdCtrls, ExtCtrls, Menus,
  ButtonPanel, ComCtrls, Spin, Grids, AssistantConnections, AssistantCodexSettings, AssistantSettingsPages,
  AssistantOpenRouter,
  SpellCheckerSettingsFrame, AssistantTestSettingsFrame;

Type
  TAssistantSettingsForm = Class(TForm)
    SettingsPages: TPageControl;
    GeneralPage: TTabSheet;
    GeneralScroll: TScrollBox;
    SkillsGroup: TGroupBox;
    SkillsHintLabel: TLabel;
    SkillPathLabel: TLabel;
    SkillsButtons: TPanel;
    AddSkillButton: TButton;
    RemoveSkillButton: TButton;
    SkillsGrid: TStringGrid;
    ContextGroup: TGroupBox;
    IncludeContextCheck: TCheckBox;
    AutoCompactCheck: TCheckBox;
    AutoNewChatCheck: TCheckBox;
    NewChatPercentEdit: TSpinEdit;
    NewChatPercentLabel: TLabel;
    PlanRunEffortLabel: TLabel;
    PlanRunEffortCombo: TComboBox;
    RecoveryGroup: TGroupBox;
    ReconnectIntervalLabel: TLabel;
    ReconnectIntervalEdit: TSpinEdit;
    CreditRetryLabel: TLabel;
    CreditRetryEdit: TSpinEdit;
    ContinuationCapLabel: TLabel;
    ContinuationCapEdit: TSpinEdit;
    FaultRetryLabel: TLabel;
    FaultRetryEdit: TSpinEdit;
    PromptGroup: TGroupBox;
    EnterNewlineCheck: TCheckBox;
    TranscriptGroup: TGroupBox;
    ShowThinkingCheck: TCheckBox;
    ShowToolCallsCheck: TCheckBox;
    ConversationSizeLabel: TLabel;
    ConversationSizeEdit: TSpinEdit;
    ConversationSizeNote: TLabel;
    ConnectionsPage: TTabSheet;
    ConnectionSidebar: TPanel;
    ConnectionButtons: TPanel;
    AddConnectionButton: TButton;
    RemoveConnectionButton: TButton;
    ConnectionsList: TListBox;
    ConnectionDetail: TPanel;
    IdentityPanel: TPanel;
    NameLabel: TLabel;
    ConnectionNameEdit: TEdit;
    UseConnectionButton: TButton;
    ConnectorSummaryLabel: TLabel;
    ImageOutputCheck: TCheckBox;
    ImageModelLabel: TLabel;
    ImageModelCombo: TComboBox;
    DetailHost: TPanel;
    EmptyConnectionLabel: TLabel;
    GrokPanel: TScrollBox;
    GrokAccountGroup: TGroupBox;
    StatusLabel: TLabel;
    StatusValueLabel: TLabel;
    SignInButton: TButton;
    SignOutButton: TButton;
    ManualLabel: TLabel;
    ManualEdit: TEdit;
    PasteCodeButton: TButton;
    GrokModelGroup: TGroupBox;
    ModelLabel: TLabel;
    RefreshModelsButton: TButton;
    ModelList: TListBox;
    ModelHintLabel: TLabel;
    ThinkingLabel: TLabel;
    ThinkingCombo: TComboBox;
    VerbosityLabel: TLabel;
    VerbosityCombo: TComboBox;
    MaxOutputLabel: TLabel;
    MaxOutputEdit: TSpinEdit;
    SearchLabel: TLabel;
    SearchCombo: TComboBox;
    CitationsCheck: TCheckBox;
    GrokEndpointGroup: TGroupBox;
    ApiBaseLabel: TLabel;
    ApiBaseEdit: TEdit;
    GrokPermissionsGroup: TGroupBox;
    ApprovalLabel: TLabel;
    ApprovalCombo: TComboBox;
    GrokUsageGroup: TGroupBox;
    GrokUsageLabel: TLabel;
    CodexPanel: TScrollBox;
    CodexFrame: TCodexConnectionFrame;
    CodexUsageGroup: TGroupBox;
    CodexUsageLabel: TLabel;
    CompatiblePanel: TScrollBox;
    CompatibleEndpointGroup: TGroupBox;
    CompatibleBaseLabel: TLabel;
    CompatibleBaseEdit: TEdit;
    KeySourceLabel: TLabel;
    KeySourceCombo: TComboBox;
    KeyEnvLabel: TLabel;
    KeyEnvEdit: TEdit;
    KeyValueLabel: TLabel;
    KeyValueEdit: TEdit;
    WireCaptionLabel: TLabel;
    CompatibleWireLabel: TLabel;
    TestConnectionButton: TButton;
    CompatibleStatusLabel: TLabel;
    CompatibleModelGroup: TGroupBox;
    CompatibleModelLabel: TLabel;
    CompatibleModelCombo: TComboBox;
    RefreshCompatibleButton: TButton;
    CompatibleMaxLabel: TLabel;
    CompatibleMaxOutputEdit: TSpinEdit;
    CompatiblePermissionsGroup: TGroupBox;
    CompatibleApprovalLabel: TLabel;
    CompatibleApprovalCombo: TComboBox;
    CompatibleUsageGroup: TGroupBox;
    CompatibleUsageLabel: TLabel;
    OpenRouterPanel: TScrollBox;
    OpenRouterAccountGroup: TGroupBox;
    OpenRouterBaseLabel: TLabel;
    OpenRouterBaseValue: TLabel;
    OpenRouterKeySourceLabel: TLabel;
    OpenRouterKeySourceCombo: TComboBox;
    OpenRouterKeyEnvLabel: TLabel;
    OpenRouterKeyEnvEdit: TEdit;
    OpenRouterKeyValueLabel: TLabel;
    OpenRouterKeyValueEdit: TEdit;
    OpenRouterRefreshModelsButton: TButton;
    OpenRouterStatusLabel: TLabel;
    OpenRouterModelGroup: TGroupBox;
    OpenRouterAuthorLabel: TLabel;
    OpenRouterAuthorList: TListBox;
    OpenRouterModelLabel: TLabel;
    OpenRouterModelList: TListBox;
    OpenRouterDetailLabel: TLabel;
    OpenRouterMaxLabel: TLabel;
    OpenRouterMaxOutputEdit: TSpinEdit;
    OpenRouterCreditsGroup: TGroupBox;
    OpenRouterCreditsLabel: TLabel;
    OpenRouterRefreshCreditsButton: TButton;
    OpenRouterPermissionsGroup: TGroupBox;
    OpenRouterApprovalLabel: TLabel;
    OpenRouterApprovalCombo: TComboBox;
    ClaudePanel: TScrollBox;
    ClaudeAccountGroup: TGroupBox;
    ClaudeExecutableLabel: TLabel;
    ClaudeRuntimeEdit: TEdit;
    ClaudeBrowseButton: TButton;
    ClaudeDetectButton: TButton;
    ClaudeSignInButton: TButton;
    ClaudeCheckButton: TButton;
    ClaudeStatusLabel: TLabel;
    ClaudeModelGroup: TGroupBox;
    ClaudeModelLabel: TLabel;
    ClaudeModelCombo: TComboBox;
    ClaudeRefreshModelsButton: TButton;
    ClaudeEffortLabel: TLabel;
    ClaudeEffortCombo: TComboBox;
    ClaudeModelHintLabel: TLabel;
    ClaudePermissionsGroup: TGroupBox;
    ClaudeApprovalLabel: TLabel;
    ClaudeApprovalCombo: TComboBox;
    ClaudeUsageGroup: TGroupBox;
    ClaudeUsageLabel: TLabel;
    SpellingPage: TTabSheet;
    GlobalSpellSettings: TSpellCheckerSettingsFrame;
    SpeechPage: TTabSheet;
    TestsPage: TTabSheet;
    ProjectTestSettings: TAssistantTestSettingsFrame;
    ButtonPanel: TButtonPanel;
    AddConnectionMenu: TPopupMenu;
    GrokAccountItem: TMenuItem;
    ChatGptAccountItem: TMenuItem;
    OpenRouterAccountItem: TMenuItem;
    CompatibleAccountItem: TMenuItem;
    ClaudeAccountItem: TMenuItem;
    Procedure FormCloseQuery(Sender: TObject; Var CanClose: Boolean);
    Procedure FormCreate(Sender: TObject);
    Procedure FormShow(Sender: TObject);
    Procedure AddConnectionClick(Sender: TObject);
    Procedure RemoveConnectionClick(Sender: TObject);
    Procedure ConnectionChanged(Sender: TObject);
    Procedure ConnectionNamingChanged(Sender: TObject);
    Procedure UseConnectionClick(Sender: TObject);
    Procedure AddGrokAccountClick(Sender: TObject);
    Procedure AddChatGptAccountClick(Sender: TObject);
    Procedure AddCompatibleAccountClick(Sender: TObject);
    Procedure AddOpenRouterAccountClick(Sender: TObject);
    Procedure AddClaudeAccountClick(Sender: TObject);
    Procedure SignInButtonClick(Sender: TObject);
    Procedure SignOutButtonClick(Sender: TObject);
    Procedure PasteCodeButtonClick(Sender: TObject);
    Procedure RefreshModelsButtonClick(Sender: TObject);
    Procedure GrokModelSelectionChange(Sender: TObject; User: Boolean);
    Procedure GrokSearchModeChange(Sender: TObject);
    Procedure KeySourceChange(Sender: TObject);
    Procedure TestConnectionClick(Sender: TObject);
    Procedure RefreshCompatibleClick(Sender: TObject);
    Procedure OpenRouterKeySourceChange(Sender: TObject);
    Procedure OpenRouterAuthorSelectionChange(Sender: TObject; User: Boolean);
    Procedure OpenRouterModelSelectionChange(Sender: TObject; User: Boolean);
    Procedure RefreshOpenRouterModelsClick(Sender: TObject);
    Procedure RefreshOpenRouterCreditsClick(Sender: TObject);
    Procedure ClaudeBrowseClick(Sender: TObject);
    Procedure ClaudeDetectClick(Sender: TObject);
    Procedure ClaudeSignInClick(Sender: TObject);
    Procedure ClaudeCheckClick(Sender: TObject);
    Procedure ClaudeRefreshModelsClick(Sender: TObject);
    Procedure ClaudeModelComboChange(Sender: TObject);
    Procedure AddSkillButtonClick(Sender: TObject);
    Procedure RemoveSkillButtonClick(Sender: TObject);
    Procedure SkillsGridSelection(Sender: TObject; ACol, ARow: Integer);
    Procedure SkillsGridGetCellHint(Sender: TObject; ACol, ARow: Integer; Var HintText: String);
    Procedure ImageOutputCheckClick(Sender: TObject);
  Private
    Connections: TAssistantConnections;
    SkillPaths: TStringList;
    FSkillAddDirectory: String;
    SelectedConnection: Integer;
    FFillingModels: Boolean;
    FLoading: Boolean;
    { True while a row is being applied, so a Cocoa click from the list rebuild returns. }
    FApplyingConnection: Boolean;
    FPlanUsageWorker: TThread;
    FPlanUsageTimer: TTimer;
    FPlanUsageClosed: Boolean;
    FPlanUsageConnectionId: String;
    { The model list Claude Code reported for the selected Claude connection. }
    ClaudeModelsJson: String;
    FOpenRouterCatalogue: TOpenRouterModelArray;
    FOpenRouterModelId: String;
    FOpenRouterCatalogueJson: String;
    SpeechFrame: TCustomFrame; { Nil without the speech package. Owned by the dialog, but not streamed. }
    Procedure AddSpeechSettings;
    Procedure LoadSpeechSettings;
    Procedure SaveSpeechSettings;
    Procedure EnsureStaticChoices;
    Procedure UpdateCompactAvailability;
    Function SettingsProjectRoot: String;
    Function SkillRowIndex(Const SkillName: String): Integer;
    Function SkillFileForRow(Row: Integer): String;
    Function SelectedSkillRow: Integer;
    Procedure AddSkillRow(Const SkillName, FilePath: String; Modes: TStrings);
    Procedure AddGuidanceFile(Const FileName: String);
    Procedure UpdateSkillSelection;
    Procedure SaveSkillModes;
    Procedure ShowConnectionKind(Const Backend: String);
    Procedure ApplyImageCapability(Item: TAssistantConnection);
    Procedure CodexCapabilityChanged(Sender: TObject);
    Procedure SelectConnectionRow(Index: Integer);
    Procedure RefreshConnections;
    Procedure StoreConnection;
    Procedure ShowConnectionUsage(Item: TAssistantConnection; UsageLabel: TLabel);
    Procedure ShowCodexPlanUsage(Item: TAssistantConnection);
    Procedure EnsureUsageTimer;
    Procedure StartPlanUsageRefresh(Item: TAssistantConnection);
    Procedure PlanUsageTimerTimer(Sender: TObject);
    Procedure ReleasePlanUsageRefresh;
    Procedure FillClaudeModels(Const SelectedModel: String);
    Procedure FillClaudeEffort(Const SelectedEffort: String);
    Function ClaudeEffort: String;
    Procedure FillPlanRunEffort(Const Stored: String);
    Function PlanRunEffortFromCombo: String;
    Procedure AddKind(Const Backend: String);
    Procedure RefreshGrokReasoningChoices(Const PreferredEffort: String);
    Procedure RefreshCompatibleModels;
    Procedure FillOpenRouterAuthors;
    Procedure FillOpenRouterModels;
    Procedure FillOpenRouterImageModels(Item: TAssistantConnection);
    Function LoadOpenRouterImageModels(Item: TAssistantConnection): String;
    Procedure ShowKeyEditors(Stored: Boolean; EnvLabel, EnvEdit, ValueLabel, ValueEdit: TControl);
  Public
    Destructor Destroy; Override;
    Procedure LoadGrokConnection(Item: TAssistantConnection);
    Procedure LoadCompatibleConnection(Item: TAssistantConnection);
    Procedure LoadOpenRouterConnection(Item: TAssistantConnection);
    Procedure LoadClaudeConnection(Item: TAssistantConnection);
    Procedure LoadCodexConnection(Item: TAssistantConnection);
    Procedure StoreGrokConnection(Item: TAssistantConnection);
    Procedure StoreCodexConnection(Item: TAssistantConnection);
    Procedure StoreCompatibleConnection(Item: TAssistantConnection);
    Procedure StoreOpenRouterConnection(Item: TAssistantConnection);
    Procedure StoreClaudeConnection(Item: TAssistantConnection);
    Function OpenRouterSelectedModel: String;
    Procedure RestoreOpenRouterModel(Const ModelId: String; Index: Integer);
    Procedure LoadFromConfig;
    Procedure SaveToConfig;
    Procedure RefreshAuthStatus;
    Procedure PopulateSkills;
    Procedure PopulateModels(ForceRefresh: Boolean);
  End;

Procedure ShowAssistantSettingsForm;

Implementation

{$R *.lfm}

Uses
  AssistantWorkTarget, AssistantConfig, AssistantService, GrokOAuth, AssistantSkills, AssistantHttps, WorkflowLog, MemoDictation,
  AssistantConversation, ProjectAssistantForm, AssistantXaiProvider, AssistantCompatibleClient, AssistantClaudeClient, AssistantClaudeStream,
  AssistantUsage, AssistantAccountUsage, AssistantAccountWorker,
  AssistantGrokSettings, AssistantClaudeSettings, AssistantCompatibleSettings, AssistantOpenRouterSettings,
  LCLIntf, LazIDEIntf, FileUtil, LazFileUtils;

Function ConfirmGenericHttp(Item: TAssistantConnection): Boolean; Forward;
Function ConfirmAllGenericHttp(Store: TAssistantConnections): Boolean; Forward;

Procedure AddFallbackModels(List: TStrings);
Begin
  If List.IndexOf(AssistantConfigDefaultModel) < 0 Then
    List.Add(AssistantConfigDefaultModel);
  If List.IndexOf('grok-4') < 0 Then
    List.Add('grok-4');
  If List.IndexOf('grok-3') < 0 Then
    List.Add('grok-3');
End;

Procedure SelectModelInList(List: TListBox; Const ModelName: String);
Var
  I: Integer;
  Wanted: String;
Begin
  Wanted := XaiModelIdFromDisplay(ModelName);
  If Wanted = '' Then
    Exit;
  For I := 0 To List.Items.Count - 1 Do
    If SameText(XaiModelIdFromDisplay(List.Items[I]), Wanted) Then
      Begin
        List.ItemIndex := I;
        Exit;
      End;
  List.Items.Insert(0, XaiModelDisplayText(Wanted));
  List.ItemIndex := 0;
End;

Procedure DecorateModelList(List: TStrings);
Var
  I: Integer;
Begin
  For I := 0 To List.Count - 1 Do
    List[I] := XaiModelDisplayText(XaiModelIdFromDisplay(List[I]));
End;

Function EffortFromCaption(Const Caption: String): String;
Begin
  If SameText(Caption, 'Low') Then
    Result := 'low'
  Else If SameText(Caption, 'Medium') Then
    Result := 'medium'
  Else If SameText(Caption, 'XHigh') Then
    Result := 'xhigh'
  Else
    Result := 'high';
End;

Function ApprovalIndex(Const Mode: String): Integer;
Begin
  If ApprovalModeToStr(StrToApprovalMode(Mode)) = 'always' Then
    Result := 1
  Else
    Result := 0;
End;

Function ApprovalFromIndex(Index: Integer): String;
Begin
  Case Index Of
    1: Result := 'always';
  Else
    Result := 'ask';
  End;
End;

Function NewConnectionId: String;
Var
  Id: TGuid;
Begin
  Result := '';
  If CreateGUID(Id) <> 0 Then
    Exit;
  Result := Copy(GUIDToString(Id), 2, 36);
End;

Procedure EnsureItems(Combo: TComboBox; Const Values: Array Of String; Index: Integer);
Var
  I: Integer;
Begin
  If Combo.Items.Count = 0 Then
    For I := Low(Values) To High(Values) Do
      Combo.Items.Add(Values[I]);
  If (Combo.ItemIndex < 0) And (Index >= 0) And (Index < Combo.Items.Count) Then
    Combo.ItemIndex := Index;
End;

Procedure ShowAssistantSettingsForm;
Var
  Form: TAssistantSettingsForm;
Begin
  Form := TAssistantSettingsForm.Create(Application.MainForm);
  Try
    Form.LoadFromConfig;
    If Form.ShowModal = mrOk Then
      Begin
        Form.SaveToConfig;
        If Assigned(AssistantClient) And Assigned(AssistantChatConfig) Then
          AssistantClient.ApplyConfig(AssistantChatConfig);
        WorkflowLogger.Info('AssistantSettings',
          Format('Saved – model=%s skill=%s thinking=%s approval=%s',
            [AssistantChatConfig.Model, AssistantChatConfig.ActiveSkill,
             AssistantChatConfig.ThinkingLevel, AssistantChatConfig.ApprovalMode]));
        NotifyOpenProjectAssistantFormsPreferencesChanged;
        NotifyOpenProjectAssistantFormsConnectionChanged;
      End;
  Finally
    Form.Free;
    If Assigned(AssistantClient) And Assigned(AssistantChatConfig) Then
      AssistantClient.ApplyConfig(AssistantChatConfig);
  End;
End;

Procedure TAssistantSettingsForm.EnsureStaticChoices;
Begin
  EnsureItems(SearchCombo, ['Off', 'Auto', 'On'], 0);
  EnsureItems(VerbosityCombo, ['Low', 'Medium', 'High'], 1);
  EnsureItems(ApprovalCombo, ['Ask — confirm each write/compile',
    'Always — never prompt (like Build always-approve)'], 0);
  EnsureItems(KeySourceCombo, ['Environment variable', 'Stored key'], 0);
  EnsureItems(OpenRouterKeySourceCombo, ['Environment variable', 'Stored key'], 0);
  EnsureItems(CompatibleApprovalCombo, ['Ask — confirm each write/compile',
    'Always — never prompt (like Build always-approve)'], 0);
  EnsureItems(OpenRouterApprovalCombo, ['Ask — confirm each write/compile',
    'Always — never prompt (like Build always-approve)'], 0);
  { Claude Code's own tools only read; these choices govern the Lazarus tools, which the broker runs. }
  EnsureItems(ClaudeApprovalCombo, ['Ask — confirm each edit, save, build and git command',
    'Always — run them without asking'], 0);
  CompatibleWireLabel.Caption := 'Chat Completions';
  CodexUsageLabel.Caption := 'This program did not report counts.';
  GrokUsageLabel.Caption := 'This connection did not report usage.';
  CompatibleUsageLabel.Caption := 'This connection did not report usage.';
  OpenRouterCreditsLabel.Caption := 'This connection did not report credits.';
  OpenRouterBaseValue.Caption := AssistantOpenRouterApiBase;
  ClaudeUsageLabel.Caption := 'This connection did not report usage.';
  ClaudeStatusLabel.Caption := ClaudeKeepsSessionText;
End;

Procedure TAssistantSettingsForm.ShowConnectionKind(Const Backend: String);
Var
  I: Integer;
  Page: TAssistantSettingsPage;
  Host: TComponent;
Begin
  For I := 0 To AssistantSettingsPageCount - 1 Do
    Begin
      Page := AssistantSettingsPageAt(I);
      Host := FindComponent(Page.PanelName);
      If Host Is TControl Then
        TControl(Host).Visible := Page.BackendId = Backend;
    End;
  EmptyConnectionLabel.Visible := Backend = '';
  Page := FindAssistantSettingsPage(Backend);
  If Assigned(Page) Then
    ConnectorSummaryLabel.Caption := Page.KindCaption + ' - ' + Page.SummaryText
  Else
    ConnectorSummaryLabel.Caption := '';
  ConnectionNameEdit.Enabled := Backend <> '';
  UseConnectionButton.Enabled := Backend <> '';
End;

Procedure TAssistantSettingsForm.CodexCapabilityChanged(Sender: TObject);
Var
  Item: TAssistantConnection;
Begin
  If FLoading Or FApplyingConnection Or Not Assigned(Connections) Or (SelectedConnection < 0) Or (SelectedConnection >= Connections.Count) Then Exit;
  Item := Connections[SelectedConnection];
  If Item.Backend <> 'codex' Then Exit;
  ConnectionNamingChanged(CodexFrame);
  If ImageOutputCheck.Enabled Then Item.ImageOutput := ImageOutputCheck.Checked;
  FLoading := True;
  Try
    ApplyImageCapability(Item);
  Finally
    FLoading := False;
  End;
End;

Procedure TAssistantSettingsForm.ApplyImageCapability(Item: TAssistantConnection);
Var
  CanDraw: Boolean;
Begin
  ImageOutputCheck.Visible := Assigned(Item);
  ImageModelLabel.Visible := Assigned(Item);
  If Not Assigned(Item) Then
    Begin
      ImageModelCombo.Visible := False;
      ImageOutputCheck.Checked := False;
      ImageOutputCheck.Enabled := False;
      ImageModelCombo.Text := '';
      ImageModelCombo.Enabled := False;
      ImageModelLabel.Caption := 'Image Model:';
      Exit;
    End;
  If Item.Backend = 'codex' Then
    CanDraw := AssistantBackendCanDraw(Item.Backend, Trim(CodexFrame.RuntimeEdit.Text), Connections.ProfileDir(Item), Trim(CodexFrame.ModelCombo.Text))
  Else
    CanDraw := AssistantBackendCanDraw(Item.Backend, Item.Runtime);
  If Item.Backend = 'codex' Then
    ImageOutputCheck.Hint := 'Allow approved project saves. Generation also requires access for the signed-in account and selected model.'
  Else
    ImageOutputCheck.Hint := 'The chat model is not the image model.';
  ImageModelCombo.Hint := ImageOutputCheck.Hint;
  ImageOutputCheck.Enabled := CanDraw;
  ImageOutputCheck.Checked := Item.ImageOutput And CanDraw;
  ImageModelCombo.Items.BeginUpdate;
  Try
    ImageModelCombo.Items.Clear;
    If Item.Backend = 'grok' Then
      Begin
        ImageModelCombo.Items.Add(AssistantGrokImageModel);
        ImageModelCombo.Items.Add('grok-imagine-image');
      End
    Else If Item.Backend = 'openrouter' Then
      FillOpenRouterImageModels(Item);
  Finally
    ImageModelCombo.Items.EndUpdate;
  End;
  ImageModelCombo.Text := Item.ImageModel;
  ImageModelCombo.Enabled := CanDraw And (Item.Backend <> 'codex');
  ImageModelCombo.Visible := ImageModelCombo.Enabled;
  If Item.Backend = 'codex' Then
    Begin
      If CanDraw Then ImageModelLabel.Caption := 'Uses the current Codex model'
      Else ImageModelLabel.Caption := 'Codex image output disabled or unverified';
    End
  Else If CanDraw Then
    ImageModelLabel.Caption := 'Image Model:'
  Else
    ImageModelLabel.Caption := 'This connection cannot draw.';
End;

{ The page is streamed, so its place is fixed. Its frame comes from the speech package, when that is installed. }
Procedure TAssistantSettingsForm.AddSpeechSettings;
Begin
  SpeechFrame := CreateDictationSettings(Self);
  SpeechPage.TabVisible := Assigned(SpeechFrame);
  If Not Assigned(SpeechFrame) Then
    Exit;
  SpeechFrame.BorderSpacing.Around := Scale96ToForm(8);
  SpeechFrame.Align := alClient;
  SpeechFrame.Parent := SpeechPage;
End;

Procedure TAssistantSettingsForm.LoadSpeechSettings;
Var
  SpeechSettings: IDictationSettings;
Begin
  If Supports(SpeechFrame, IDictationSettings, SpeechSettings) Then
    SpeechSettings.LoadFromConfig;
End;

Procedure TAssistantSettingsForm.SaveSpeechSettings;
Var
  SpeechSettings: IDictationSettings;
  ErrorText: String;
Begin
  If Supports(SpeechFrame, IDictationSettings, SpeechSettings) And Not SpeechSettings.SaveToConfig(ErrorText) Then
    WorkflowLogger.Error('AssistantSettings', 'Speech options were not saved. ' + ErrorText);
End;

Procedure TAssistantSettingsForm.FormCreate(Sender: TObject);
Var
  I, Selected: Integer;
Begin
  Caption := 'Project Assistant Settings';
  CodexFrame.OnCapabilityChange := @CodexCapabilityChanged;
  CodexFrame.RuntimeEdit.OnExit := @CodexCapabilityChanged;
  SkillsGrid.ShowHint := True;
  SkillsGrid.ParentShowHint := False;
  SkillsGrid.Options := SkillsGrid.Options + [goCellHints];
  SkillsGrid.OnGetCellHint := @SkillsGridGetCellHint;
  ButtonPanel.OKButton.Caption := 'OK';
  ButtonPanel.CancelButton.Caption := 'Cancel';
  KeyValueEdit.PasswordChar := '*';
  EnsureStaticChoices;
  KeySourceChange(Nil);
  SkillPaths := TStringList.Create;
  FSkillAddDirectory := '';
  SelectedConnection := -1;
  Connections := TAssistantConnections.Create(LazarusIDE.GetPrimaryConfigPath);
  Connections.Load;
  If AssistantTarget.Available Then
    ProjectTestSettings.Load(AssistantTarget.StoreDirectory, AssistantTarget.Manifest)
  Else
    ProjectTestSettings.Load('', '');
  GlobalSpellSettings.LoadFromConfig;
  AddSpeechSettings;
  LoadSpeechSettings;
  RefreshConnections;
  If Connections.Count > 0 Then
    Begin
      Selected := 0;
      For I := 0 To Connections.Count - 1 Do
        If Connections[I].Id = Connections.ActiveId Then
          Selected := I;
      SelectConnectionRow(Selected);
    End;
  ConnectionChanged(Nil);
  PopulateSkills;
  RefreshAuthStatus;
  SettingsPages.ActivePage := ConnectionsPage;
End;

{ The designed height suits a large display. On a smaller one, stay clear of the title bar and the desktop panels. }
Procedure TAssistantSettingsForm.FormShow(Sender: TObject);
Var
  Area: TRect;
  NewWidth, NewHeight: Integer;
Begin
  Area := Monitor.WorkareaRect;
  NewWidth := Width;
  NewHeight := Height;
  If NewWidth > Area.Width Then
    NewWidth := Area.Width;
  If NewHeight > Area.Height - Scale96ToForm(48) Then
    NewHeight := Area.Height - Scale96ToForm(48);
  If (NewWidth <> Width) Or (NewHeight <> Height) Then
    SetBounds(Area.Left + (Area.Width - NewWidth) Div 2, Area.Top + (Area.Height - NewHeight) Div 2, NewWidth, NewHeight);
End;

Destructor TAssistantSettingsForm.Destroy;
Begin
  ReleasePlanUsageRefresh;
  SkillPaths.Free;
  Connections.Free;
  Inherited Destroy;
End;

Procedure TAssistantSettingsForm.UpdateCompactAvailability;
Var
  CanCompact: Boolean;
Begin
  CanCompact := False;
  If Assigned(Connections) And (SelectedConnection >= 0) And (SelectedConnection < Connections.Count) Then
    CanCompact := Connections[SelectedConnection].CanCompactContext;
  { Greyed does not clear the saved flag. }
  AutoCompactCheck.Enabled := CanCompact;
  AutoCompactCheck.ShowHint := True;
  If CanCompact Then
    AutoCompactCheck.Hint := 'Compact older history when the context budget is nearly full.'
  Else
    AutoCompactCheck.Hint := 'This connection keeps its own transcript.';
End;

Function TAssistantSettingsForm.SettingsProjectRoot: String;
Begin
  Result := '';
  If Assigned(ProjectAssistantConversation) Then
    Result := ProjectAssistantConversation.ProjectRoot;
End;

Function TAssistantSettingsForm.SkillRowIndex(Const SkillName: String): Integer;
Var
  Row: Integer;
Begin
  Result := -1;
  If (Not Assigned(SkillsGrid)) Or (Trim(SkillName) = '') Then
    Exit;
  For Row := SkillsGrid.FixedRows To SkillsGrid.RowCount - 1 Do
    If SameText(SkillsGrid.Cells[0, Row], SkillName) Then
      Exit(Row);
End;

Function TAssistantSettingsForm.SelectedSkillRow: Integer;
Begin
  Result := -1;
  If (Not Assigned(SkillsGrid)) Or (Not Assigned(SkillPaths)) Then
    Exit;
  If (SkillsGrid.Row < SkillsGrid.FixedRows) Or (SkillsGrid.Row >= SkillsGrid.RowCount) Then
    Exit;
  If Trim(SkillsGrid.Cells[0, SkillsGrid.Row]) = '' Then
    Exit;
  If SkillsGrid.Row - SkillsGrid.FixedRows >= SkillPaths.Count Then
    Exit;
  Result := SkillsGrid.Row;
End;

Procedure TAssistantSettingsForm.AddSkillRow(Const SkillName, FilePath: String; Modes: TStrings);
Const
  ModeNames: Array[0..4] Of String = ('chat', 'inspect', 'document', 'plan', 'build');
Var
  Row, Col: Integer;
Begin
  If (Not Assigned(SkillsGrid)) Or (Not Assigned(SkillPaths)) Or (Trim(SkillName) = '') Then
    Exit;
  SkillsGrid.RowCount := SkillsGrid.RowCount + 1;
  Row := SkillsGrid.RowCount - 1;
  SkillsGrid.Cells[0, Row] := SkillName;
  For Col := 1 To 5 Do
    If Assigned(Modes) And (Modes.IndexOf(ModeNames[Col - 1]) >= 0) Then
      SkillsGrid.Cells[Col, Row] := '1'
    Else
      SkillsGrid.Cells[Col, Row] := '0';
  SkillPaths.Add(FilePath);
End;

Function TAssistantSettingsForm.SkillFileForRow(Row: Integer): String;
Var
  SkillName, FilePath: String;
Begin
  Result := '';
  If (Not Assigned(SkillsGrid)) Or (Not Assigned(SkillPaths)) Then
    Exit;
  If (Row < SkillsGrid.FixedRows) Or (Row >= SkillsGrid.RowCount) Then
    Exit;
  If Row - SkillsGrid.FixedRows >= SkillPaths.Count Then
    Exit;
  FilePath := Trim(SkillPaths[Row - SkillsGrid.FixedRows]);
  If FilePath <> '' Then
    Exit(ExpandFileName(FilePath));
  SkillName := Trim(SkillsGrid.Cells[0, Row]);
  If SkillName = '' Then
    Exit;
  Result := ResolveSkillFile(SkillName, '');
End;

Procedure TAssistantSettingsForm.UpdateSkillSelection;
Var
  Row: Integer;
  SkillName, FilePath, Resolved: String;
Begin
  If Not Assigned(RemoveSkillButton) Or Not Assigned(SkillPathLabel) Then
    Exit;
  Row := SelectedSkillRow;
  RemoveSkillButton.Enabled := Row >= 0;
  If Row < 0 Then
    Begin
      SkillPathLabel.Caption := 'Tick a cell to send that document in that mode.';
      SkillPathLabel.Hint := '';
      Exit;
    End;
  SkillName := SkillsGrid.Cells[0, Row];
  FilePath := SkillPaths[Row - SkillsGrid.FixedRows];
  Resolved := SkillFileForRow(Row);
  If FilePath <> '' Then
    SkillPathLabel.Caption := FilePath
  Else If Resolved <> '' Then
    SkillPathLabel.Caption := SkillName + ' - catalog skill'
  Else
    SkillPathLabel.Caption := SkillName + ' - file not found';
  If Resolved <> '' Then
    SkillPathLabel.Hint := Resolved
  Else
    SkillPathLabel.Hint := 'No catalog skill or added file was found for this name.';
End;

Procedure TAssistantSettingsForm.SkillsGridGetCellHint(Sender: TObject; ACol, ARow: Integer; Var HintText: String);
Begin
  HintText := '';
  If (Not Assigned(SkillsGrid)) Or (ACol <> 0) Or (ARow < SkillsGrid.FixedRows) Then
    Exit;
  HintText := SkillFileForRow(ARow);
End;

Procedure TAssistantSettingsForm.SaveSkillModes;
Const
  ModeNames: Array[0..4] Of String = ('chat', 'inspect', 'document', 'plan', 'build');
Var
  Seen, Modes: TStringList;
  Row, Col: Integer;
  SkillName: String;
Begin
  If (Not Assigned(AssistantChatConfig)) Or (Not Assigned(SkillsGrid)) Or (Not Assigned(SkillPaths)) Then
    Exit;
  Seen := TStringList.Create;
  Seen.CaseSensitive := False;
  Modes := TStringList.Create;
  Try
    For Row := SkillsGrid.FixedRows To SkillsGrid.RowCount - 1 Do
      Begin
        SkillName := Trim(SkillsGrid.Cells[0, Row]);
        If (SkillName = '') Or (Row - SkillsGrid.FixedRows >= SkillPaths.Count) Then
          Continue;
        Seen.Add(SkillName);
        Modes.Clear;
        For Col := 1 To 5 Do
          If SkillsGrid.Cells[Col, Row] = '1' Then
            Modes.Add(ModeNames[Col - 1]);
        AssistantChatConfig.SetSkillModes(SkillName, Modes);
        AssistantChatConfig.SetSkillFile(SkillName, SkillPaths[Row - SkillsGrid.FixedRows]);
      End;
    AssistantChatConfig.RetainSkillModes(Seen);
    AssistantChatConfig.RetainSkillFiles(Seen);
    If Not AssistantChatConfig.SkillIsInstalled(AssistantChatConfig.ActiveSkill) Then
      AssistantChatConfig.ActiveSkill := '';
  Finally
    Modes.Free;
    Seen.Free;
  End;
End;

Procedure TAssistantSettingsForm.SelectConnectionRow(Index: Integer);
Begin
  { Setting ItemIndex fires OnClick on Cocoa, which would store and load the connection a second time. }
  ConnectionsList.LockSelectionChange;
  Try
    ConnectionsList.ItemIndex := Index;
  Finally
    ConnectionsList.UnlockSelectionChange;
  End;
End;

Procedure TAssistantSettingsForm.RefreshConnections;
Var
  I, Selected: Integer;
  RowCaption: String;
  Item: TAssistantConnection;
Begin
  Selected := ConnectionsList.ItemIndex;
  { Clearing a row fires OnClick on Cocoa. ConnectionChanged calls this. }
  ConnectionsList.LockSelectionChange;
  Try
    ConnectionsList.Items.BeginUpdate;
    Try
      ConnectionsList.Items.Clear;
      For I := 0 To Connections.Count - 1 Do
        Begin
          Item := Connections[I];
          RowCaption := Item.Name;
          If RowCaption = '' Then
            RowCaption := 'Choose a model';
          If Item.Id = Connections.ActiveId Then
            RowCaption := RowCaption + ' (current)';
          ConnectionsList.Items.Add(RowCaption);
        End;
    Finally
      ConnectionsList.Items.EndUpdate;
    End;
  Finally
    ConnectionsList.UnlockSelectionChange;
  End;
  If Selected >= Connections.Count Then
    Selected := Connections.Count - 1;
  SelectConnectionRow(Selected);
End;

Procedure TAssistantSettingsForm.StoreConnection;
Var
  Item: TAssistantConnection;
  Page: TAssistantSettingsPage;
Begin
  If (Not Assigned(Connections)) Or (SelectedConnection < 0) Or (SelectedConnection >= Connections.Count) Then
    Exit;
  Item := Connections[SelectedConnection];
  Item.Name := Trim(ConnectionNameEdit.Text);
  { Capability only. The selected chat model is stored by the kind-specific block below. }
  If Item.Backend = 'codex' Then
    Begin
      { Preserve the user's preference while detection is unavailable. Recheck it on each turn. }
      If ImageOutputCheck.Enabled Then Item.ImageOutput := ImageOutputCheck.Checked;
    End
  Else If Not AssistantBackendCanDraw(Item.Backend, Item.Runtime) Then
    Item.ImageOutput := False
  Else
    Begin
      If ImageOutputCheck.Checked And (Not Item.ImageOutput) And (Item.Backend = 'grok') And
        (Trim(ImageModelCombo.Text) = '') Then
        ImageModelCombo.Text := AssistantGrokImageModel;
      If ImageOutputCheck.Checked And (Not Item.ImageOutput) Then
        ApplyImageOutputTurnedOn(Item);
      Item.ImageOutput := ImageOutputCheck.Checked;
      Item.ImageModel := Trim(ImageModelCombo.Text);
    End;
  Page := FindAssistantSettingsPage(Item.Backend);
  If Assigned(Page) Then
    Page.Store(Self, Item);
End;

Procedure TAssistantSettingsForm.StoreGrokConnection(Item: TAssistantConnection);
Begin
  If Not Assigned(Item) Then
    Exit;
  Item.ApiBase := Trim(ApiBaseEdit.Text);
  If (ModelList.ItemIndex >= 0) And (ModelList.ItemIndex < ModelList.Items.Count) Then
    Item.Model := XaiModelIdFromDisplay(ModelList.Items[ModelList.ItemIndex]);
  If ThinkingCombo.ItemIndex >= 0 Then
    Item.ReasoningEffort := EffortFromCaption(ThinkingCombo.Items[ThinkingCombo.ItemIndex]);
  Item.ApprovalMode := ApprovalFromIndex(ApprovalCombo.ItemIndex);
  Case SearchCombo.ItemIndex Of
    1: Item.SearchMode := 'auto';
    2: Item.SearchMode := 'on';
  Else
    Item.SearchMode := 'off';
  End;
  Item.SearchCitations := CitationsCheck.Checked;
  Case VerbosityCombo.ItemIndex Of
    0: Item.AnswerVerbosity := 'low';
    2: Item.AnswerVerbosity := 'high';
  Else
    Item.AnswerVerbosity := 'medium';
  End;
  Item.MaxOutputTokens := MaxOutputEdit.Value;
End;

Procedure TAssistantSettingsForm.StoreCodexConnection(Item: TAssistantConnection);
Begin
  If Not Assigned(Item) Then
    Exit;
  Item.Runtime := Trim(CodexFrame.RuntimeEdit.Text);
  Item.Model := Trim(CodexFrame.ModelCombo.Text);
  Item.ReasoningEffort := CodexFrame.ReasoningEffort;
  Item.ApprovalMode := CodexFrame.ApprovalMode;
  Item.CachedModelsJson := CodexFrame.CachedModelsJson;
End;

Procedure TAssistantSettingsForm.StoreCompatibleConnection(Item: TAssistantConnection);
Begin
  If Not Assigned(Item) Then
    Exit;
  Item.Preset := 'custom';
  Item.ApiBase := Trim(CompatibleBaseEdit.Text);
  If KeySourceCombo.ItemIndex = 1 Then
    Item.KeySource := 'stored'
  Else
    Item.KeySource := 'env';
  Item.KeyEnv := Trim(KeyEnvEdit.Text);
  Item.KeyValue := KeyValueEdit.Text;
  Item.WireApi := AssistantWireChatCompletions;
  Item.Model := Trim(CompatibleModelCombo.Text);
  Item.MaxOutputTokens := CompatibleMaxOutputEdit.Value;
  Item.ApprovalMode := ApprovalFromIndex(CompatibleApprovalCombo.ItemIndex);
End;

Procedure TAssistantSettingsForm.StoreClaudeConnection(Item: TAssistantConnection);
Begin
  If Not Assigned(Item) Then
    Exit;
  Item.Runtime := Trim(ClaudeRuntimeEdit.Text);
  Item.Model := Trim(ClaudeModelCombo.Text);
  If Item.Model = '' Then
    Item.Model := ClaudeDefaultModel;
  Item.ReasoningEffort := ClaudeEffort;
  Item.CachedModelsJson := ClaudeModelsJson;
  Item.ApprovalMode := ApprovalFromIndex(ClaudeApprovalCombo.ItemIndex);
End;

{ Latest completed turn, then the plan summary when that connection has one. }
Procedure TAssistantSettingsForm.ShowConnectionUsage(Item: TAssistantConnection; UsageLabel: TLabel);
Var
  Root, PlanText: String;
  Found: Boolean;
  Recorded: TAssistantUsageRecord;
Begin
  If Not Assigned(UsageLabel) Then
    Exit;
  Root := '';
  If Assigned(ProjectAssistantConversation) Then
    Root := ProjectAssistantConversation.ProjectRoot;
  Found := Assigned(Item) And (Root <> '') And LatestUsageRecord(Root, Item.Id, Recorded);
  UsageLabel.Caption := UsageDetailText(Found, Recorded);
  PlanText := '';
  If Assigned(Item) And (Item.Backend = 'grok') Then
    PlanText := AccountUsagePlanText(Item.Id)
  Else If Assigned(Item) And ((Item.Backend = 'codex') Or (Item.Backend = 'openrouter')) Then
    PlanText := AccountUsageSettingsText(Item.Id);
  { Prepaid credit is an amount left, not a percent of an allowance. Keep the turn line. }
  If Assigned(Item) And ((Item.Backend = 'openrouter') Or (Item.Backend = 'openai-compatible')) Then
    Begin
      If PlanText = '' Then
        PlanText := 'Credit balance was not reported.';
      UsageLabel.Caption := UsageLabel.Caption + LineEnding + PlanText;
      Exit;
    End;
  If PlanText = '' Then
    Exit;
  If (Not Found) Or (Recorded.State <> UsageStateReported) Then
    UsageLabel.Caption := PlanText
  Else
    UsageLabel.Caption := UsageLabel.Caption + LineEnding + PlanText;
End;

Procedure TAssistantSettingsForm.ReleasePlanUsageRefresh;
Begin
  FPlanUsageClosed := True;
  If Assigned(FPlanUsageTimer) Then
    Begin
      FPlanUsageTimer.Enabled := False;
      FPlanUsageTimer.OnTimer := Nil;
      FreeAndNil(FPlanUsageTimer);
    End;
  If Assigned(FPlanUsageWorker) Then
    Begin
      TAccountUsageWorker(FPlanUsageWorker).Detach;
      FPlanUsageWorker := Nil;
    End;
End;

Procedure TAssistantSettingsForm.ShowCodexPlanUsage(Item: TAssistantConnection);
Begin
  If Not Assigned(Item) Or (Item.Backend <> 'codex') Then
    Exit;
  ShowConnectionUsage(Item, CodexUsageLabel);
  If CodexUsageLabel.Caption = UsageUnavailableText Then
    CodexUsageLabel.Caption := 'This program did not report counts.';
End;

Procedure TAssistantSettingsForm.EnsureUsageTimer;
Begin
  If FPlanUsageClosed Then
    Exit;
  If Not Assigned(FPlanUsageTimer) Then
    Begin
      FPlanUsageTimer := TTimer.Create(Nil);
      FPlanUsageTimer.Interval := 1000;
      FPlanUsageTimer.OnTimer := @PlanUsageTimerTimer;
    End;
  FPlanUsageTimer.Enabled := True;
End;

Procedure TAssistantSettingsForm.PlanUsageTimerTimer(Sender: TObject);
Var
  Item: TAssistantConnection;
  CodexSelected: Boolean;
Begin
  If FPlanUsageClosed Then
    Exit;
  Item := Nil;
  If Assigned(Connections) And (SelectedConnection >= 0) And (SelectedConnection < Connections.Count) Then
    Item := Connections[SelectedConnection];
  CodexSelected := Assigned(Item) And (Item.Backend = 'codex');
  If Assigned(FPlanUsageWorker) And FPlanUsageWorker.Finished Then
    Begin
      If TAccountUsageWorker(FPlanUsageWorker).QueryOk Then
        PublishAccountUsageSnapshot(TAccountUsageWorker(FPlanUsageWorker).Snapshot);
      FreeAndNil(FPlanUsageWorker);
    End;
  If Assigned(FPlanUsageWorker) And Not CodexSelected Then
    Exit;
  If Assigned(FPlanUsageTimer) And (Not CodexSelected) Then
    FPlanUsageTimer.Enabled := False;
  NotifyOpenProjectAssistantFormsAccountUsage;
  If CodexSelected Then
    ShowCodexPlanUsage(Item)
  Else If Assigned(Item) And (Item.Id = FPlanUsageConnectionId) And (Item.Backend = 'grok') Then
    ShowConnectionUsage(Item, GrokUsageLabel)
  Else If Assigned(Item) And (Item.Id = FPlanUsageConnectionId) And (Item.Backend = 'openrouter') Then
    ShowConnectionUsage(Item, OpenRouterCreditsLabel);
End;

Procedure TAssistantSettingsForm.StartPlanUsageRefresh(Item: TAssistantConnection);
Var
  Worker: TAccountUsageWorker;
Begin
  If FPlanUsageClosed Or (Not Assigned(Item)) Or ((Item.Backend <> 'grok') And (Item.Backend <> 'openrouter')) Then
    Exit;
  If Assigned(FPlanUsageWorker) And (Not FPlanUsageWorker.Finished) Then
    Exit;
  If Assigned(FPlanUsageWorker) Then
    Begin
      FPlanUsageWorker.WaitFor;
      FreeAndNil(FPlanUsageWorker);
    End;
  Worker := TAccountUsageWorker.CreateForSettings(Item);
  FPlanUsageConnectionId := Item.Id;
  FPlanUsageWorker := Worker;
  EnsureUsageTimer;
  If Assigned(FPlanUsageTimer) Then
    FPlanUsageTimer.Interval := 250;
  Worker.Start;
End;

Procedure TAssistantSettingsForm.LoadGrokConnection(Item: TAssistantConnection);
Begin
  If Item.ApiBase <> '' Then
    ApiBaseEdit.Text := Item.ApiBase
  Else
    ApiBaseEdit.Text := AssistantConfigDefaultApiBase;
  If Item.Model <> '' Then
    SelectModelInList(ModelList, Item.Model);
  RefreshGrokReasoningChoices(Item.ReasoningEffort);
  If SameText(Item.SearchMode, 'on') Then
    SearchCombo.ItemIndex := 2
  Else If SameText(Item.SearchMode, 'auto') Then
    SearchCombo.ItemIndex := 1
  Else
    SearchCombo.ItemIndex := 0;
  GrokSearchModeChange(Nil);
  CitationsCheck.Checked := Item.SearchCitations;
  If SameText(Item.AnswerVerbosity, 'low') Then
    VerbosityCombo.ItemIndex := 0
  Else If SameText(Item.AnswerVerbosity, 'high') Then
    VerbosityCombo.ItemIndex := 2
  Else
    VerbosityCombo.ItemIndex := 1;
  If Item.MaxOutputTokens < 0 Then
    MaxOutputEdit.Value := 0
  Else If Item.MaxOutputTokens > MaxOutputEdit.MaxValue Then
    MaxOutputEdit.Value := MaxOutputEdit.MaxValue
  Else
    MaxOutputEdit.Value := Item.MaxOutputTokens;
  ApprovalCombo.ItemIndex := ApprovalIndex(Item.ApprovalMode);
  ShowConnectionUsage(Item, GrokUsageLabel);
  StartPlanUsageRefresh(Item);
End;

Procedure TAssistantSettingsForm.LoadCompatibleConnection(Item: TAssistantConnection);
Begin
  CompatibleBaseEdit.Text := Item.ApiBase;
  CompatibleBaseEdit.ReadOnly := False;
  If Item.KeySource = 'stored' Then
    KeySourceCombo.ItemIndex := 1
  Else
    KeySourceCombo.ItemIndex := 0;
  KeyEnvEdit.Text := Item.KeyEnv;
  KeyValueEdit.Text := Item.KeyValue;
  KeySourceChange(Nil);
  CompatibleWireLabel.Caption := 'Chat Completions';
  CompatibleModelCombo.Text := Item.Model;
  If Item.MaxOutputTokens < 0 Then
    CompatibleMaxOutputEdit.Value := 0
  Else If Item.MaxOutputTokens > CompatibleMaxOutputEdit.MaxValue Then
    CompatibleMaxOutputEdit.Value := CompatibleMaxOutputEdit.MaxValue
  Else
    CompatibleMaxOutputEdit.Value := Item.MaxOutputTokens;
  CompatibleApprovalCombo.ItemIndex := ApprovalIndex(Item.ApprovalMode);
  CompatibleStatusLabel.Caption := '';
  ShowConnectionUsage(Item, CompatibleUsageLabel);
End;

Procedure TAssistantSettingsForm.LoadClaudeConnection(Item: TAssistantConnection);
Var
  Found, Version, SavedVersion: String;
Begin
  ClaudeStatusLabel.Caption := '';
  ClaudeRuntimeEdit.Text := Item.Runtime;
  If (Item.Runtime = '') Or ClaudeInstallIsManaged(Item.Runtime) Then
    Begin
      Found := LocateClaudeExecutable(Version);
      SavedVersion := ClaudeVersionOfExecutable(Item.Runtime);
      If (Found <> '') And ((Item.Runtime = '') Or (Not FileIsExecutable(Item.Runtime)) Or
        ((Version <> '') And ((SavedVersion = '') Or (CompareClaudeVersions(Version, SavedVersion) > 0)))) Then
        Begin
          ClaudeRuntimeEdit.Text := Found;
          If Version <> '' Then
            ClaudeStatusLabel.Caption := 'Claude Code ' + Version + ' is the newest install. ' + ClaudeKeepsSessionText;
        End;
    End;
  ClaudeModelsJson := Item.CachedModelsJson;
  If Item.Model = '' Then
    FillClaudeModels(ClaudeDefaultModel)
  Else
    FillClaudeModels(Item.Model);
  FillClaudeEffort(Item.ReasoningEffort);
  ClaudeApprovalCombo.ItemIndex := ApprovalIndex(Item.ApprovalMode);
  If Pos('newest install', ClaudeStatusLabel.Caption) = 0 Then
    ClaudeStatusLabel.Caption := ClaudeKeepsSessionText;
  ShowConnectionUsage(Item, ClaudeUsageLabel);
End;

Procedure TAssistantSettingsForm.LoadCodexConnection(Item: TAssistantConnection);
Begin
  If Not Assigned(Item) Then
    Exit;
  Try
    CodexFrame.LoadConnection(Connections.ProfileDir(Item), Item.Runtime, Item.Model, Item.ReasoningEffort,
      Item.ApprovalMode, Item.CachedModelsJson);
  Except
    On E: Exception Do
      CodexFrame.ConnectionStatus.Caption := E.Message;
  End;
  NotifyOpenProjectAssistantFormsAccountUsage;
  ShowCodexPlanUsage(Item);
  EnsureUsageTimer;
  If Assigned(FPlanUsageTimer) Then
    FPlanUsageTimer.Interval := 1000;
End;

Procedure TAssistantSettingsForm.ConnectionChanged(Sender: TObject);
Var
  Item: TAssistantConnection;
  NewSelection: Integer;
  Page: TAssistantSettingsPage;
Begin
  If FApplyingConnection Then
    Exit;
  If CodexFrame.Busy Then
    Begin
      SelectConnectionRow(SelectedConnection);
      Exit;
    End;
  NewSelection := ConnectionsList.ItemIndex;
  If Not FLoading Then
    StoreConnection;
  FApplyingConnection := True;
  Try
    RefreshConnections;
    SelectedConnection := NewSelection;
    SelectConnectionRow(NewSelection);
    If (SelectedConnection < 0) Or (SelectedConnection >= Connections.Count) Then
      Begin
        ShowConnectionKind('');
        ConnectionNameEdit.Text := '';
        ConnectionNameEdit.TextHint := '';
        NameLabel.Caption := 'Name:';
        ApplyImageCapability(Nil);
        UpdateCompactAvailability;
        Exit;
      End;
    Item := Connections[SelectedConnection];
    FLoading := True;
    Try
      If Item.AutomaticName Then
        ConnectionNameEdit.Text := ''
      Else
        ConnectionNameEdit.Text := Item.Name;
      ShowConnectionKind(Item.Backend);
      Page := FindAssistantSettingsPage(Item.Backend);
      If Assigned(Page) Then
        Page.Load(Self, Item);
      ConnectionNamingChanged(Nil);
      ApplyImageCapability(Item);
    Finally
      FLoading := False;
    End;
    UpdateCompactAvailability;
  Finally
    FApplyingConnection := False;
  End;
End;

Procedure TAssistantSettingsForm.AddKind(Const Backend: String);
Var
  Item: TAssistantConnection;
  Id: String;
  Page: TAssistantSettingsPage;
Begin
  If CodexFrame.Busy Then
    Exit;
  StoreConnection;
  If Backend = 'codex' Then
    Item := Connections.AddChatGPT
  Else
    Begin
      Id := NewConnectionId;
      If Id = '' Then
        Begin
          MessageDlg('Cannot create a connection identifier.', mtError, [mbOK], 0);
          Exit;
        End;
      Item := Connections.AddStored(Id, '', Backend);
      If Not Assigned(Item) Then
        Exit;
      Item.ApprovalMode := 'ask';
      Page := FindAssistantSettingsPage(Backend);
      If Assigned(Page) Then
        Page.ApplyNew(Self, Item);
    End;
  SelectedConnection := -1;
  RefreshConnections;
  SelectConnectionRow(Connections.Count - 1);
  ConnectionChanged(Nil);
End;

Procedure TAssistantSettingsForm.AddConnectionClick(Sender: TObject);
Var
  Origin: TPoint;
Begin
  If CodexFrame.Busy Then
    Exit;
  { A saved row of the same kind does not disable these items. }
  GrokAccountItem.Enabled := True;
  ChatGptAccountItem.Enabled := True;
  OpenRouterAccountItem.Enabled := True;
  CompatibleAccountItem.Enabled := True;
  ClaudeAccountItem.Enabled := True;
  Origin := AddConnectionButton.ClientToScreen(Point(0, AddConnectionButton.Height));
  AddConnectionMenu.PopUp(Origin.X, Origin.Y);
End;

Procedure TAssistantSettingsForm.AddGrokAccountClick(Sender: TObject);
Begin
  AddKind('grok');
End;

Procedure TAssistantSettingsForm.AddChatGptAccountClick(Sender: TObject);
Begin
  AddKind('codex');
End;

Procedure TAssistantSettingsForm.AddCompatibleAccountClick(Sender: TObject);
Begin
  AddKind('openai-compatible');
End;

Procedure TAssistantSettingsForm.AddOpenRouterAccountClick(Sender: TObject);
Begin
  AddKind('openrouter');
End;

Procedure TAssistantSettingsForm.AddClaudeAccountClick(Sender: TObject);
Begin
  AddKind('claude');
End;

Procedure TAssistantSettingsForm.RemoveConnectionClick(Sender: TObject);
Begin
  If CodexFrame.Busy Or (SelectedConnection < 0) Then
    Exit;
  Connections.Remove(SelectedConnection);
  SelectedConnection := -1;
  RefreshConnections;
  If Connections.Count > 0 Then
    SelectConnectionRow(0)
  Else
    SelectConnectionRow(-1);
  ConnectionChanged(Nil);
End;

Procedure TAssistantSettingsForm.UseConnectionClick(Sender: TObject);
Var
  PreviousId: String;
Begin
  StoreConnection;
  If SelectedConnection < 0 Then
    Exit;
  If (Connections[SelectedConnection].Backend = 'codex') And
    ((Connections[SelectedConnection].Runtime = '') Or (Connections[SelectedConnection].Model = '')) Then
    Begin
      MessageDlg('Choose the runtime and sign in or refresh models first.', mtInformation, [mbOK], 0);
      Exit;
    End;
  If Not ConfirmAllGenericHttp(Connections) Then
    Exit;
  PreviousId := Connections.ActiveId;
  Connections.ActiveId := Connections[SelectedConnection].Id;
  If Not Connections.Save Then
    Begin
      Connections.ActiveId := PreviousId;
      MessageDlg('The current chat could not be switched. The assistant is still on the previous connection.', mtError, [mbOK], 0);
      Exit;
    End;
  RefreshConnections;
  NotifyOpenProjectAssistantFormsConnectionChanged;
End;

Procedure TAssistantSettingsForm.ShowKeyEditors(Stored: Boolean; EnvLabel, EnvEdit, ValueLabel, ValueEdit: TControl);
Begin
  If Assigned(EnvLabel) Then
    EnvLabel.Visible := Not Stored;
  If Assigned(EnvEdit) Then
    EnvEdit.Visible := Not Stored;
  If Assigned(ValueLabel) Then
    ValueLabel.Visible := Stored;
  If Assigned(ValueEdit) Then
    ValueEdit.Visible := Stored;
End;

Procedure TAssistantSettingsForm.KeySourceChange(Sender: TObject);
Begin
  ShowKeyEditors(KeySourceCombo.ItemIndex = 1, KeyEnvLabel, KeyEnvEdit, KeyValueLabel, KeyValueEdit);
End;

Procedure TAssistantSettingsForm.OpenRouterKeySourceChange(Sender: TObject);
Begin
  ShowKeyEditors(OpenRouterKeySourceCombo.ItemIndex = 1, OpenRouterKeyEnvLabel, OpenRouterKeyEnvEdit,
    OpenRouterKeyValueLabel, OpenRouterKeyValueEdit);
End;

Procedure TAssistantSettingsForm.FillOpenRouterAuthors;
Var
  Authors: TStringList;
  I, Kept: Integer;
  Author, KeptAuthor: String;
Begin
  KeptAuthor := 'All';
  If (OpenRouterAuthorList.ItemIndex > 0) And (OpenRouterAuthorList.ItemIndex < OpenRouterAuthorList.Items.Count) Then
    KeptAuthor := OpenRouterAuthorList.Items[OpenRouterAuthorList.ItemIndex];
  Authors := TStringList.Create;
  Try
    Authors.Sorted := True;
    Authors.Duplicates := dupIgnore;
    Authors.CaseSensitive := False;
    For I := 0 To High(FOpenRouterCatalogue) Do
      Begin
        Author := OpenRouterAuthorId(FOpenRouterCatalogue[I]);
        If Author <> '' Then
          Authors.Add(Author);
      End;
    FFillingModels := True;
    OpenRouterAuthorList.Items.BeginUpdate;
    Try
      OpenRouterAuthorList.Items.Clear;
      OpenRouterAuthorList.Items.Add('All');
      For I := 0 To Authors.Count - 1 Do
        OpenRouterAuthorList.Items.Add(Authors[I]);
      Kept := OpenRouterAuthorList.Items.IndexOf(KeptAuthor);
      If Kept < 0 Then
        Kept := 0;
      OpenRouterAuthorList.ItemIndex := Kept;
    Finally
      OpenRouterAuthorList.Items.EndUpdate;
      FFillingModels := False;
    End;
  Finally
    Authors.Free;
  End;
End;

Procedure TAssistantSettingsForm.FillOpenRouterModels;
Var
  Lines: TStringList;
  I, Selected, CatalogueIndex: Integer;
  Author, Line: String;
  ShowAuthor: Boolean;
Begin
  Author := '';
  ShowAuthor := OpenRouterAuthorList.ItemIndex <= 0;
  If Not ShowAuthor Then
    Author := OpenRouterAuthorList.Items[OpenRouterAuthorList.ItemIndex];
  Selected := -1;
  Lines := TStringList.Create;
  FFillingModels := True;
  OpenRouterModelList.Items.BeginUpdate;
  Try
    Lines.Sorted := True;
    Lines.Duplicates := dupAccept;
    Lines.CaseSensitive := False;
    For I := 0 To High(FOpenRouterCatalogue) Do
      Begin
        If (Author <> '') And (CompareText(OpenRouterAuthorId(FOpenRouterCatalogue[I]), Author) <> 0) Then
          Continue;
        Line := OpenRouterChoiceLine(FOpenRouterCatalogue[I], ShowAuthor);
        Lines.AddObject(Line, TObject(PtrInt(I)));
      End;
    OpenRouterModelList.Items.Clear;
    For I := 0 To Lines.Count - 1 Do
      Begin
        OpenRouterModelList.Items.AddObject(Lines[I], Lines.Objects[I]);
        CatalogueIndex := PtrInt(Lines.Objects[I]);
        If (CatalogueIndex >= 0) And (CatalogueIndex <= High(FOpenRouterCatalogue)) And
          (FOpenRouterCatalogue[CatalogueIndex].Id = FOpenRouterModelId) Then
          Selected := I;
      End;
    OpenRouterModelList.ItemIndex := Selected;
  Finally
    OpenRouterModelList.Items.EndUpdate;
    FFillingModels := False;
    Lines.Free;
  End;
  OpenRouterDetailLabel.Caption := OpenRouterSelectedDetail(FOpenRouterModelId, FOpenRouterCatalogue);
End;

{ Clearing the list can clear the field, so the chosen id is put back. }
Procedure TAssistantSettingsForm.FillOpenRouterImageModels(Item: TAssistantConnection);
Var
  Models: TOpenRouterModelArray;
  Ids: TStringList;
  Kept: String;
  I: Integer;
Begin
  Kept := ImageModelCombo.Text;
  Models := OpenRouterImageModels(Item);
  Ids := TStringList.Create;
  Try
    For I := 0 To High(Models) Do
      Ids.Add(Models[I].Id);
    Ids.Sort;
    ImageModelCombo.Items.Assign(Ids);
  Finally
    Ids.Free;
  End;
  ImageModelCombo.Text := Kept;
End;

{ Returns the status text. A failed read keeps the list that was already cached. }
Function TAssistantSettingsForm.LoadOpenRouterImageModels(Item: TAssistantConnection): String;
Var
  Client: TOpenRouterClient;
  Models: TOpenRouterModelArray;
  ErrorText: String;
Begin
  Client := TOpenRouterClient.Create;
  Try
    If Not Client.ListImageModels(Item, Models, ErrorText) Then
      Exit('Image models: ' + ErrorText);
  Finally
    Client.Free;
  End;
  StoreOpenRouterImageModels(Item, Models);
  FillOpenRouterImageModels(Item);
  Result := Format('%d image models available.', [Length(Models)]);
  If Trim(ImageModelCombo.Text) = '' Then
    Result := Result + ' Choose one in Image Model.';
End;

Procedure TAssistantSettingsForm.OpenRouterAuthorSelectionChange(Sender: TObject; User: Boolean);
Begin
  If FLoading Or FFillingModels Then
    Exit;
  FillOpenRouterModels;
End;

Procedure TAssistantSettingsForm.OpenRouterModelSelectionChange(Sender: TObject; User: Boolean);
Var
  CatalogueIndex: Integer;
Begin
  If FLoading Or FFillingModels Or (OpenRouterModelList.ItemIndex < 0) Then
    Exit;
  CatalogueIndex := PtrInt(OpenRouterModelList.Items.Objects[OpenRouterModelList.ItemIndex]);
  If (CatalogueIndex < 0) Or (CatalogueIndex > High(FOpenRouterCatalogue)) Then
    Exit;
  FOpenRouterModelId := FOpenRouterCatalogue[CatalogueIndex].Id;
  OpenRouterDetailLabel.Caption := OpenRouterSelectedDetail(FOpenRouterModelId, FOpenRouterCatalogue);
  If User Then
    ConnectionNamingChanged(OpenRouterModelList);
End;

Procedure TAssistantSettingsForm.LoadOpenRouterConnection(Item: TAssistantConnection);
Var
  ErrorText: String;
Begin
  OpenRouterBaseValue.Caption := AssistantOpenRouterApiBase;
  If Item.KeySource = 'stored' Then
    OpenRouterKeySourceCombo.ItemIndex := 1
  Else
    OpenRouterKeySourceCombo.ItemIndex := 0;
  If Item.KeyEnv <> '' Then
    OpenRouterKeyEnvEdit.Text := Item.KeyEnv
  Else
    OpenRouterKeyEnvEdit.Text := AssistantOpenRouterKeyEnv;
  OpenRouterKeyValueEdit.Text := Item.KeyValue;
  OpenRouterKeySourceChange(Nil);
  FOpenRouterModelId := Item.Model;
  FOpenRouterCatalogueJson := Item.CachedModelsJson;
  SetLength(FOpenRouterCatalogue, 0);
  ErrorText := '';
  If FOpenRouterCatalogueJson <> '' Then
    ParseOpenRouterCatalogue(FOpenRouterCatalogueJson, FOpenRouterCatalogue, ErrorText);
  FillOpenRouterAuthors;
  FillOpenRouterModels;
  If Item.MaxOutputTokens < 0 Then
    OpenRouterMaxOutputEdit.Value := 0
  Else If Item.MaxOutputTokens > OpenRouterMaxOutputEdit.MaxValue Then
    OpenRouterMaxOutputEdit.Value := OpenRouterMaxOutputEdit.MaxValue
  Else
    OpenRouterMaxOutputEdit.Value := Item.MaxOutputTokens;
  OpenRouterApprovalCombo.ItemIndex := ApprovalIndex(Item.ApprovalMode);
  OpenRouterStatusLabel.Caption := '';
  If Item.ImageOutput And (Length(OpenRouterImageModels(Item)) = 0) Then
    OpenRouterStatusLabel.Caption := 'Refresh Models also lists the image models.';
  ShowConnectionUsage(Item, OpenRouterCreditsLabel);
  StartPlanUsageRefresh(Item);
End;

Procedure TAssistantSettingsForm.StoreOpenRouterConnection(Item: TAssistantConnection);
Begin
  If Not Assigned(Item) Then
    Exit;
  Item.Preset := '';
  Item.ApiBase := AssistantOpenRouterApiBase;
  Item.WireApi := AssistantWireChatCompletions;
  If OpenRouterKeySourceCombo.ItemIndex = 1 Then
    Item.KeySource := 'stored'
  Else
    Item.KeySource := 'env';
  Item.KeyEnv := Trim(OpenRouterKeyEnvEdit.Text);
  Item.KeyValue := OpenRouterKeyValueEdit.Text;
  Item.Model := FOpenRouterModelId;
  Item.CachedModelsJson := FOpenRouterCatalogueJson;
  Item.MaxOutputTokens := OpenRouterMaxOutputEdit.Value;
  Item.ApprovalMode := ApprovalFromIndex(OpenRouterApprovalCombo.ItemIndex);
End;

Function TAssistantSettingsForm.OpenRouterSelectedModel: String;
Begin
  Result := FOpenRouterModelId;
End;

Procedure TAssistantSettingsForm.RestoreOpenRouterModel(Const ModelId: String; Index: Integer);
Begin
  If FOpenRouterModelId = ModelId Then
    Exit;
  FOpenRouterModelId := ModelId;
  If OpenRouterModelList.ItemIndex <> Index Then
    FillOpenRouterModels;
End;

Procedure TAssistantSettingsForm.RefreshOpenRouterModelsClick(Sender: TObject);
Var
  Item: TAssistantConnection;
  Client: TOpenRouterClient;
  Models: TOpenRouterModelArray;
  ErrorText: String;
Begin
  If (SelectedConnection < 0) Or (SelectedConnection >= Connections.Count) Then
    Exit;
  StoreConnection;
  Item := Connections[SelectedConnection];
  If Item.Backend <> 'openrouter' Then
    Exit;
  Client := TOpenRouterClient.Create;
  Try
    OpenRouterStatusLabel.Caption := 'Contacting OpenRouter…';
    Application.ProcessMessages;
    If Not Client.ListCatalogue(Item, Models, ErrorText) Then
      Begin
        OpenRouterStatusLabel.Caption := ErrorText;
        Exit;
      End;
    FOpenRouterCatalogue := Models;
    FOpenRouterCatalogueJson := OpenRouterCatalogueJson(Models);
    Item.CachedModelsJson := FOpenRouterCatalogueJson;
    FillOpenRouterAuthors;
    FillOpenRouterModels;
    ConnectionNamingChanged(OpenRouterModelList);
    ErrorText := Format('%d models available.', [Length(Models)]);
    If ImageOutputCheck.Checked Then
      ErrorText := ErrorText + ' ' + LoadOpenRouterImageModels(Item);
    OpenRouterStatusLabel.Caption := ErrorText;
  Finally
    Client.Free;
  End;
End;

Procedure TAssistantSettingsForm.RefreshOpenRouterCreditsClick(Sender: TObject);
Var
  Item: TAssistantConnection;
Begin
  If (SelectedConnection < 0) Or (SelectedConnection >= Connections.Count) Then
    Exit;
  StoreConnection;
  Item := Connections[SelectedConnection];
  If Item.Backend <> 'openrouter' Then
    Exit;
  OpenRouterCreditsLabel.Caption := 'Reading credits…';
  StartPlanUsageRefresh(Item);
End;

Procedure TAssistantSettingsForm.RefreshCompatibleModels;
Var
  Item: TAssistantConnection;
  Client: TAssistantCompatibleClient;
  Models: TStringList;
  ErrorText, KeptModel: String;
Begin
  If (SelectedConnection < 0) Or (SelectedConnection >= Connections.Count) Then
    Exit;
  StoreConnection;
  Item := Connections[SelectedConnection];
  If Item.Backend <> 'openai-compatible' Then
    Exit;
  If Not ConfirmGenericHttp(Item) Then
    Begin
      CompatibleStatusLabel.Caption := 'This address was not accepted.';
      Exit;
    End;
  KeptModel := Trim(CompatibleModelCombo.Text);
  Client := TAssistantCompatibleClient.Create;
  Models := TStringList.Create;
  Try
    CompatibleStatusLabel.Caption := 'Contacting the endpoint…';
    Application.ProcessMessages;
    If Not Client.ListModels(Item, Models, ErrorText) Then
      Begin
        CompatibleStatusLabel.Caption := ErrorText;
        Exit;
      End;
    CompatibleModelCombo.Items.Assign(Models);
    If KeptModel <> '' Then
      Begin
        CompatibleModelCombo.ItemIndex := CompatibleModelCombo.Items.IndexOf(KeptModel);
        If CompatibleModelCombo.ItemIndex < 0 Then
          CompatibleModelCombo.Text := KeptModel;
      End
    Else If CompatibleModelCombo.Items.Count > 0 Then
      CompatibleModelCombo.ItemIndex := 0;
    ConnectionNamingChanged(CompatibleModelCombo);
    CompatibleStatusLabel.Caption := Format('%d models available.', [Models.Count]);
  Finally
    Models.Free;
    Client.Free;
  End;
End;

Procedure TAssistantSettingsForm.TestConnectionClick(Sender: TObject);
Begin
  RefreshCompatibleModels;
End;

Procedure TAssistantSettingsForm.RefreshCompatibleClick(Sender: TObject);
Begin
  RefreshCompatibleModels;
End;

Procedure TAssistantSettingsForm.ClaudeBrowseClick(Sender: TObject);
Var
  Dialog: TOpenDialog;
  Stored: String;
Begin
  Dialog := TOpenDialog.Create(Nil);
  Try
    Dialog.Title := 'Select the Claude executable';
    Dialog.Options := [ofFileMustExist, ofPathMustExist, ofEnableSizing];
    If FileExists(ClaudeRuntimeEdit.Text) Then
      Dialog.FileName := ClaudeRuntimeEdit.Text;
    If Not Dialog.Execute Then
      Exit;
    Stored := ClaudeRuntimeFromBrowsedPath(Dialog.FileName);
    If Stored = '' Then
      ClaudeStatusLabel.Caption := 'The selected file is not an executable. ' + ClaudeKeepsSessionText
    Else
      Begin
        ClaudeRuntimeEdit.Text := Stored;
        ClaudeStatusLabel.Caption := 'Executable selected. ' + ClaudeKeepsSessionText;
      End;
  Finally
    Dialog.Free;
  End;
End;

Procedure TAssistantSettingsForm.ClaudeDetectClick(Sender: TObject);
Var
  Found, Version: String;
Begin
  Found := LocateClaudeExecutable(Version);
  If Found = '' Then
    ClaudeStatusLabel.Caption := 'Claude Code was not found in a native install, the Claude app, a package, or on PATH. ' +
      'Use Browse to select the installed executable. ' + ClaudeKeepsSessionText
  Else
    Begin
      ClaudeRuntimeEdit.Text := Found;
      If Version <> '' Then
        ClaudeStatusLabel.Caption := 'Claude Code ' + Version + ' detected. ' + ClaudeKeepsSessionText
      Else
        ClaudeStatusLabel.Caption := 'Installed executable detected. ' + ClaudeKeepsSessionText;
      { The new program's model list, not the list cached for the previous version. }
      ClaudeRefreshModelsClick(Sender);
    End;
End;

Procedure TAssistantSettingsForm.ClaudeSignInClick(Sender: TObject);
Var
  ErrorText: String;
Begin
  If StartClaudeSignIn(Trim(ClaudeRuntimeEdit.Text), ErrorText) Then
    ClaudeStatusLabel.Caption := 'Claude Code sign-in started. ' + ClaudeKeepsSessionText
  Else
    ClaudeStatusLabel.Caption := ErrorText + ' ' + ClaudeKeepsSessionText;
End;

Procedure TAssistantSettingsForm.ClaudeCheckClick(Sender: TObject);
Var
  Account: TClaudeAccount;
  ErrorText: String;
Begin
  ClaudeRuntimeEdit.Text := Trim(ClaudeRuntimeEdit.Text);
  If Not FileIsExecutable(ClaudeRuntimeEdit.Text) Then
    Begin
      ClaudeStatusLabel.Caption := 'Claude Code was not found. Browse to the installed executable. ' + ClaudeKeepsSessionText;
      Exit;
    End;
  { The program's own status report. Billing fields only; the account email is not read. }
  ForgetClaudeAccounts;
  If ReadClaudeAccount(ClaudeRuntimeEdit.Text, Account, ErrorText) Then
    ClaudeStatusLabel.Caption := ClaudeAccountText(Account)
  Else
    ClaudeStatusLabel.Caption := ErrorText;
End;

Procedure TAssistantSettingsForm.FillClaudeModels(Const SelectedModel: String);
Var
  Values: TStringList;
Begin
  Values := TStringList.Create;
  Try
    CollectClaudeModels(ClaudeModelsJson, Values);
    ClaudeModelCombo.Items.Assign(Values);
  Finally
    Values.Free;
  End;
  { A full model name the list does not show is still a valid choice. }
  ClaudeModelCombo.ItemIndex := ClaudeModelCombo.Items.IndexOf(SelectedModel);
  If ClaudeModelCombo.ItemIndex < 0 Then
    ClaudeModelCombo.Text := SelectedModel;
  ClaudeModelHintLabel.Caption := ClaudeModelDescription(ClaudeModelsJson, SelectedModel);
  If (ClaudeModelHintLabel.Caption = '') And (ClaudeModelsJson = '') Then
    ClaudeModelHintLabel.Caption := 'Refresh models to list every model this sign-in offers.';
End;

Procedure TAssistantSettingsForm.FillClaudeEffort(Const SelectedEffort: String);
Var
  Levels: TStringList;
Begin
  Levels := TStringList.Create;
  Try
    ClaudeEffortCombo.Items.Clear;
    ClaudeEffortCombo.Items.Add('Model default');
    If CollectClaudeEffortLevels(ClaudeModelsJson, Trim(ClaudeModelCombo.Text), Levels) Then
      ClaudeEffortCombo.Items.AddStrings(Levels);
  Finally
    Levels.Free;
  End;
  ClaudeEffortCombo.ItemIndex := ClaudeEffortCombo.Items.IndexOf(SelectedEffort);
  If ClaudeEffortCombo.ItemIndex < 0 Then
    ClaudeEffortCombo.ItemIndex := 0;
  ClaudeEffortCombo.Enabled := ClaudeEffortCombo.Items.Count > 1;
End;

Procedure TAssistantSettingsForm.FillPlanRunEffort(Const Stored: String);
Begin
  PlanRunEffortCombo.Items.BeginUpdate;
  Try
    PlanRunEffortCombo.Items.Clear;
    PlanRunEffortCombo.Items.Add('Default');
    PlanRunEffortCombo.Items.Add('Low');
    PlanRunEffortCombo.Items.Add('Medium');
    PlanRunEffortCombo.Items.Add('High');
  Finally
    PlanRunEffortCombo.Items.EndUpdate;
  End;
  Case NormalizePlanRunEffort(Stored) Of
    'low': PlanRunEffortCombo.ItemIndex := 1;
    'medium': PlanRunEffortCombo.ItemIndex := 2;
    'high': PlanRunEffortCombo.ItemIndex := 3;
  Else
    PlanRunEffortCombo.ItemIndex := 0;
  End;
End;

Function TAssistantSettingsForm.PlanRunEffortFromCombo: String;
Begin
  Case PlanRunEffortCombo.ItemIndex Of
    1: Result := 'low';
    2: Result := 'medium';
    3: Result := 'high';
  Else
    Result := '';
  End;
End;

Function TAssistantSettingsForm.ClaudeEffort: String;
Begin
  If ClaudeEffortCombo.ItemIndex <= 0 Then
    Result := ''
  Else
    Result := ClaudeEffortCombo.Items[ClaudeEffortCombo.ItemIndex];
End;

Procedure TAssistantSettingsForm.ClaudeModelComboChange(Sender: TObject);
Begin
  If FLoading Then
    Exit;
  ClaudeModelHintLabel.Caption := ClaudeModelDescription(ClaudeModelsJson, Trim(ClaudeModelCombo.Text));
  FillClaudeEffort(ClaudeEffort);
  ConnectionNamingChanged(ClaudeModelCombo);
End;

Procedure TAssistantSettingsForm.ClaudeRefreshModelsClick(Sender: TObject);
Var
  ModelsJson, ErrorText, Effort, Found, Version, SavedVersion: String;
  Values: TStringList;
Begin
  ClaudeRuntimeEdit.Text := Trim(ClaudeRuntimeEdit.Text);
  Version := ClaudeVersionOfExecutable(ClaudeRuntimeEdit.Text);
  { A managed install follows a newer native, desktop, or package copy. A path chosen with Browse stays. }
  If (ClaudeRuntimeEdit.Text = '') Or ClaudeInstallIsManaged(ClaudeRuntimeEdit.Text) Then
    Begin
      Found := LocateClaudeExecutable(Version);
      SavedVersion := ClaudeVersionOfExecutable(ClaudeRuntimeEdit.Text);
      If (Found <> '') And ((ClaudeRuntimeEdit.Text = '') Or (Not FileIsExecutable(ClaudeRuntimeEdit.Text)) Or
        ((Version <> '') And ((SavedVersion = '') Or (CompareClaudeVersions(Version, SavedVersion) > 0)))) Then
        ClaudeRuntimeEdit.Text := Found;
      If Version = '' Then
        Version := ClaudeVersionOfExecutable(ClaudeRuntimeEdit.Text);
    End;
  If Not FileIsExecutable(ClaudeRuntimeEdit.Text) Then
    Begin
      ClaudeStatusLabel.Caption := 'Claude Code was not found. Browse to the installed executable.';
      Exit;
    End;
  Effort := ClaudeEffort;
  { About a second. The program answers from the sign-in; nothing is sent to a model. }
  Screen.Cursor := crHourGlass;
  Try
    If Not ReadClaudeModels(ClaudeRuntimeEdit.Text, ModelsJson, ErrorText) Then
      Begin
        If Version <> '' Then
          ClaudeStatusLabel.Caption := 'Claude Code ' + Version + ' did not list its models. ' + ErrorText
        Else
          ClaudeStatusLabel.Caption := ErrorText;
        Exit;
      End;
  Finally
    Screen.Cursor := crDefault;
  End;
  ClaudeModelsJson := ModelsJson;
  If Assigned(Connections) And (SelectedConnection >= 0) And (SelectedConnection < Connections.Count) Then
    Connections[SelectedConnection].CachedModelsJson := ModelsJson;
  FillClaudeModels(Trim(ClaudeModelCombo.Text));
  ConnectionNamingChanged(ClaudeModelCombo);
  FillClaudeEffort(Effort);
  Values := TStringList.Create;
  Try
    CollectClaudeModels(ModelsJson, Values);
    If Version <> '' Then
      ClaudeStatusLabel.Caption := Format('Claude Code %s offers %d models for this sign-in.', [Version, Values.Count])
    Else
      ClaudeStatusLabel.Caption := Format('Claude Code offers %d models for this sign-in.', [Values.Count]);
  Finally
    Values.Free;
  End;
End;

Procedure TAssistantSettingsForm.PopulateSkills;
Var
  Skills: TAssistantSkillList;
  Modes, Listed, Extra: TStringList;
  I: Integer;
  Path: String;
Begin
  If (Not Assigned(SkillsGrid)) Or (Not Assigned(SkillPaths)) Then
    Exit;
  SkillsGrid.BeginUpdate;
  Try
    While SkillsGrid.RowCount > SkillsGrid.FixedRows Do
      SkillsGrid.DeleteColRow(False, SkillsGrid.RowCount - 1);
    SkillPaths.Clear;
    Skills := ListGuidanceDocuments(SettingsProjectRoot);
    Modes := TStringList.Create;
    Listed := TStringList.Create;
    Listed.CaseSensitive := False;
    Extra := TStringList.Create;
    Try
      For I := 0 To High(Skills) Do
        Begin
          Modes.Clear;
          Path := '';
          If Assigned(AssistantChatConfig) Then
            Begin
              AssistantChatConfig.CollectModesForSkill(Skills[I].Name, Modes);
              Path := AssistantChatConfig.SkillFilePath(Skills[I].Name);
            End;
          AddSkillRow(Skills[I].Name, Path, Modes);
          Listed.Add(Skills[I].Name);
        End;
      If Assigned(AssistantChatConfig) Then
        Begin
          AssistantChatConfig.CollectSkillModeNames(Extra);
          For I := 0 To Extra.Count - 1 Do
            If Listed.IndexOf(Extra[I]) < 0 Then
              Begin
                Modes.Clear;
                AssistantChatConfig.CollectModesForSkill(Extra[I], Modes);
                AddSkillRow(Extra[I], AssistantChatConfig.SkillFilePath(Extra[I]), Modes);
                Listed.Add(Extra[I]);
              End;
        End;
    Finally
      Extra.Free;
      Listed.Free;
      Modes.Free;
    End;
  Finally
    SkillsGrid.EndUpdate;
  End;
  If SkillsGrid.RowCount > SkillsGrid.FixedRows Then
    SkillsGrid.Row := SkillsGrid.FixedRows
  Else If SkillsGrid.FixedRows > 0 Then
    SkillsGrid.Row := 0;
  UpdateSkillSelection;
End;

Procedure TAssistantSettingsForm.AddGuidanceFile(Const FileName: String);
Var
  Expanded, SkillName: String;
  Existing: Integer;
Begin
  Expanded := ExpandFileName(Trim(FileName));
  If (Expanded = '') Or (Not FileExistsUTF8(Expanded)) Then
    Exit;
  For Existing := 0 To SkillPaths.Count - 1 Do
    If (SkillPaths[Existing] <> '') And SameFileName(ExpandFileName(SkillPaths[Existing]), Expanded) Then
      Begin
        SkillsGrid.Row := SkillsGrid.FixedRows + Existing;
        UpdateSkillSelection;
        Exit;
      End;
  SkillName := SkillDocumentName(Expanded);
  If SkillName = '' Then
    Exit;
  Existing := SkillRowIndex(SkillName);
  If Existing >= 0 Then
    Begin
      SkillPaths[Existing - SkillsGrid.FixedRows] := Expanded;
      SkillsGrid.Row := Existing;
      UpdateSkillSelection;
      Exit;
    End;
  AddSkillRow(SkillName, Expanded, Nil);
  SkillsGrid.Row := SkillsGrid.RowCount - 1;
  UpdateSkillSelection;
End;

Procedure TAssistantSettingsForm.AddSkillButtonClick(Sender: TObject);
Var
  Dialog: TOpenDialog;
  I: Integer;
Begin
  Dialog := TOpenDialog.Create(Nil);
  Try
    Dialog.Title := 'Add skill or guidance document';
    Dialog.Filter := 'Guidance documents (*.md;*.markdown;*.txt)|*.md;*.markdown;*.txt|All files|*';
    Dialog.Options := [ofFileMustExist, ofPathMustExist, ofEnableSizing, ofAllowMultiSelect];
    If FSkillAddDirectory <> '' Then
      Dialog.InitialDir := FSkillAddDirectory
    Else If SettingsProjectRoot <> '' Then
      Dialog.InitialDir := SettingsProjectRoot
    Else
      Dialog.InitialDir := GetUserDir;
    If Not Dialog.Execute Then
      Exit;
    If Dialog.Files.Count > 0 Then
      FSkillAddDirectory := ExtractFilePath(Dialog.Files[0]);
    For I := 0 To Dialog.Files.Count - 1 Do
      AddGuidanceFile(Dialog.Files[I]);
  Finally
    Dialog.Free;
  End;
  If Assigned(SkillsGrid) And SkillsGrid.CanFocus Then
    SkillsGrid.SetFocus;
End;

Procedure TAssistantSettingsForm.RemoveSkillButtonClick(Sender: TObject);
Var
  Row, NextRow: Integer;
Begin
  Row := SelectedSkillRow;
  If Row < 0 Then
    Exit;
  SkillPaths.Delete(Row - SkillsGrid.FixedRows);
  SkillsGrid.DeleteColRow(False, Row);
  If SkillsGrid.RowCount > SkillsGrid.FixedRows Then
    Begin
      NextRow := Row;
      If NextRow >= SkillsGrid.RowCount Then
        NextRow := SkillsGrid.RowCount - 1;
      SkillsGrid.Row := NextRow;
    End;
  UpdateSkillSelection;
End;

Procedure TAssistantSettingsForm.SkillsGridSelection(Sender: TObject; ACol, ARow: Integer);
Begin
  If Not Assigned(SkillPaths) Then
    Exit;
  UpdateSkillSelection;
End;

Procedure TAssistantSettingsForm.PopulateModels(ForceRefresh: Boolean);
Var
  ErrorText, CurrentModel: String;
  Ok: Boolean;
Begin
  FFillingModels := True;
  CurrentModel := AssistantConfigDefaultModel;
  If (ModelList.ItemIndex >= 0) And (ModelList.ItemIndex < ModelList.Items.Count) Then
    CurrentModel := XaiModelIdFromDisplay(ModelList.Items[ModelList.ItemIndex])
  Else If (SelectedConnection >= 0) And (SelectedConnection < Connections.Count) And
    (Connections[SelectedConnection].Backend = 'grok') And (Connections[SelectedConnection].Model <> '') Then
    CurrentModel := Connections[SelectedConnection].Model
  Else If Assigned(AssistantChatConfig) And (Trim(AssistantChatConfig.Model) <> '') Then
    CurrentModel := AssistantChatConfig.Model;
  ModelList.Items.BeginUpdate;
  Try
    ModelList.Items.Clear;
    Ok := False;
    ErrorText := '';
    If Assigned(AssistantClient) And AssistantClient.IsSignedIn And ForceRefresh Then
      Begin
        ModelHintLabel.Caption := 'Loading models…';
        Application.ProcessMessages;
        Ok := AssistantClient.ListAvailableModels(ModelList.Items, ErrorText);
      End
    Else
      ErrorText := 'Use Refresh list to discover models from the account.';
    If Not Ok Then
      Begin
        AddFallbackModels(ModelList.Items);
        If ErrorText <> '' Then
          ModelHintLabel.Caption := ErrorText + ' Showing fallback list.'
        Else
          ModelHintLabel.Caption := 'Showing fallback list.';
      End
    Else
      ModelHintLabel.Caption := Format('%d models available. Select one, then OK.', [ModelList.Items.Count]);
    DecorateModelList(ModelList.Items);
    SelectModelInList(ModelList, CurrentModel);
    If (SelectedConnection >= 0) And (SelectedConnection < Connections.Count) And
      (Connections[SelectedConnection].Backend = 'grok') Then
      RefreshGrokReasoningChoices(Connections[SelectedConnection].ReasoningEffort)
    Else If Assigned(AssistantChatConfig) Then
      RefreshGrokReasoningChoices(AssistantChatConfig.ThinkingLevel)
    Else
      RefreshGrokReasoningChoices('high');
  Finally
    ModelList.Items.EndUpdate;
    FFillingModels := False;
  End;
  If (SelectedConnection >= 0) And (SelectedConnection < Connections.Count) And (Connections[SelectedConnection].Backend = 'grok') Then
    ConnectionNamingChanged(ModelList);
End;

Procedure TAssistantSettingsForm.GrokModelSelectionChange(Sender: TObject; User: Boolean);
Var
  Effort: String;
Begin
  If (Not User) Or FFillingModels Or FLoading Then
    Exit;
  Effort := 'high';
  If ThinkingCombo.ItemIndex >= 0 Then
    Effort := EffortFromCaption(ThinkingCombo.Items[ThinkingCombo.ItemIndex]);
  RefreshGrokReasoningChoices(Effort);
  ConnectionNamingChanged(ModelList);
End;

Procedure TAssistantSettingsForm.GrokSearchModeChange(Sender: TObject);
Begin
  CitationsCheck.Enabled := SearchCombo.ItemIndex > 0;
End;

Procedure TAssistantSettingsForm.RefreshGrokReasoningChoices(Const PreferredEffort: String);
Var
  ModelId, Effort: String;
  Procedure AddLevel(Const Level, Caption: String);
  Begin
    If Not XaiModelAllowsEffort(ModelId, Level) Then
      Exit;
    ThinkingCombo.Items.Add(Caption);
  End;
  Function IndexOfCaption(Const Caption: String): Integer;
  Begin
    Result := ThinkingCombo.Items.IndexOf(Caption);
  End;
Begin
  ModelId := '';
  If (ModelList.ItemIndex >= 0) And (ModelList.ItemIndex < ModelList.Items.Count) Then
    ModelId := XaiModelIdFromDisplay(ModelList.Items[ModelList.ItemIndex]);
  Effort := LowerCase(Trim(PreferredEffort));
  If Effort = '' Then
    Effort := 'high';
  ThinkingCombo.Items.BeginUpdate;
  Try
    ThinkingCombo.Items.Clear;
    AddLevel('low', 'Low');
    AddLevel('medium', 'Medium');
    AddLevel('high', 'High');
    AddLevel('xhigh', 'XHigh');
    If ThinkingCombo.Items.Count = 0 Then
      Begin
        ThinkingCombo.Items.Add('Low');
        ThinkingCombo.Items.Add('Medium');
        ThinkingCombo.Items.Add('High');
        ThinkingCombo.Items.Add('XHigh');
      End;
  Finally
    ThinkingCombo.Items.EndUpdate;
  End;
  If SameText(Effort, 'low') And (IndexOfCaption('Low') >= 0) Then
    ThinkingCombo.ItemIndex := IndexOfCaption('Low')
  Else If SameText(Effort, 'medium') And (IndexOfCaption('Medium') >= 0) Then
    ThinkingCombo.ItemIndex := IndexOfCaption('Medium')
  Else If SameText(Effort, 'xhigh') And (IndexOfCaption('XHigh') >= 0) Then
    ThinkingCombo.ItemIndex := IndexOfCaption('XHigh')
  Else If IndexOfCaption('High') >= 0 Then
    ThinkingCombo.ItemIndex := IndexOfCaption('High')
  Else
    ThinkingCombo.ItemIndex := ThinkingCombo.Items.Count - 1;
End;

Procedure TAssistantSettingsForm.RefreshAuthStatus;
Var
  Busy, Pending, SignedIn: Boolean;
Begin
  Busy := False;
  Pending := False;
  SignedIn := False;
  If Assigned(GrokOAuthClient) Then
    Begin
      StatusValueLabel.Caption := GrokOAuthClient.StatusText;
      Busy := GrokOAuthClient.LoginBusy;
      Pending := GrokOAuthClient.HasPendingLogin;
      SignedIn := GrokOAuthClient.IsAuthenticated;
    End
  Else
    StatusValueLabel.Caption := 'OAuth unavailable';
  SignInButton.Enabled := Assigned(GrokOAuthClient) And (Not Busy);
  SignOutButton.Enabled := Assigned(GrokOAuthClient) And SignedIn And (Not Busy);
  PasteCodeButton.Enabled := Assigned(GrokOAuthClient) And (Not Busy);
  ManualEdit.Enabled := Assigned(GrokOAuthClient) And (Not Busy);
  RefreshModelsButton.Enabled := Assigned(AssistantClient) And SignedIn And (Not Busy);
  If SignedIn And (Not Pending) Then
    ManualLabel.Caption := 'Already signed in — paste is only for a failed browser redirect:'
  Else If Pending Then
    ManualLabel.Caption := 'Browser open — paste code or callback URL only if it did not redirect:'
  Else
    ManualLabel.Caption := 'If browser cannot redirect, paste code or callback URL:';
End;

Procedure TAssistantSettingsForm.LoadFromConfig;
Begin
  If Not Assigned(AssistantChatConfig) Then
    Exit;
  ApiBaseEdit.Text := AssistantChatConfig.ApiBase;
  IncludeContextCheck.Checked := AssistantChatConfig.IncludeIDEContext;
  EnterNewlineCheck.Checked := AssistantChatConfig.EnterInsertsNewline;
  AutoCompactCheck.Checked := AssistantChatConfig.AutoCompactContext;
  AutoNewChatCheck.Checked := AssistantChatConfig.AutoNewChatAtContextLimit;
  NewChatPercentEdit.Value := AssistantChatConfig.NewChatContextPercent;
  FillPlanRunEffort(AssistantChatConfig.PlanRunEffort);
  ReconnectIntervalEdit.Value := AssistantChatConfig.ReconnectIntervalSeconds;
  CreditRetryEdit.Value := AssistantChatConfig.CreditRetryMinutes;
  ContinuationCapEdit.Value := AssistantChatConfig.AutomaticContinuations;
  FaultRetryEdit.Value := AssistantChatConfig.FaultRetries;
  ShowThinkingCheck.Checked := AssistantChatConfig.ShowThinking;
  ShowToolCallsCheck.Checked := AssistantChatConfig.ShowToolCalls;
  ConversationSizeEdit.Value := AssistantChatConfig.ConversationFontSize;
  RefreshGrokReasoningChoices(AssistantChatConfig.ThinkingLevel);
  If SameText(AssistantChatConfig.SearchMode, 'on') Then
    SearchCombo.ItemIndex := 2
  Else If SameText(AssistantChatConfig.SearchMode, 'auto') Then
    SearchCombo.ItemIndex := 1
  Else
    SearchCombo.ItemIndex := 0;
  GrokSearchModeChange(Nil);
  CitationsCheck.Checked := AssistantChatConfig.SearchCitations;
  If SameText(AssistantChatConfig.AnswerVerbosity, 'low') Then
    VerbosityCombo.ItemIndex := 0
  Else If SameText(AssistantChatConfig.AnswerVerbosity, 'high') Then
    VerbosityCombo.ItemIndex := 2
  Else
    VerbosityCombo.ItemIndex := 1;
  MaxOutputEdit.Value := AssistantChatConfig.MaxOutputTokens;
  ApprovalCombo.ItemIndex := ApprovalIndex(AssistantChatConfig.ApprovalMode);
  PopulateSkills;
  If Assigned(GrokOAuthClient) And AssistantChatConfig.IsSignedIn Then
    GrokOAuthClient.SetTokens(AssistantChatConfig.ToOAuthTokens);
  If Assigned(AssistantClient) Then
    AssistantClient.ApplyConfig(AssistantChatConfig);
  RefreshAuthStatus;
  PopulateModels(False);
  GlobalSpellSettings.LoadFromConfig;
  LoadSpeechSettings;
  If ConnectionsList.ItemIndex >= 0 Then
    ConnectionChanged(Nil)
  Else
    UpdateCompactAvailability;
End;

Procedure TAssistantSettingsForm.SaveToConfig;
Var
  Item: TAssistantConnection;
Begin
  If Not Assigned(AssistantChatConfig) Then
    Exit;
  { Store the selected row first. Grok widgets belong to that row, not to every account. }
  StoreConnection;
  AssistantChatConfig.IncludeIDEContext := IncludeContextCheck.Checked;
  AssistantChatConfig.EnterInsertsNewline := EnterNewlineCheck.Checked;
  { Disabled compact still keeps the saved flag. }
  AssistantChatConfig.AutoCompactContext := AutoCompactCheck.Checked;
  AssistantChatConfig.AutoNewChatAtContextLimit := AutoNewChatCheck.Checked;
  AssistantChatConfig.NewChatContextPercent := NewChatPercentEdit.Value;
  AssistantChatConfig.PlanRunEffort := PlanRunEffortFromCombo;
  AssistantChatConfig.ReconnectIntervalSeconds := ReconnectIntervalEdit.Value;
  AssistantChatConfig.CreditRetryMinutes := CreditRetryEdit.Value;
  AssistantChatConfig.AutomaticContinuations := ContinuationCapEdit.Value;
  AssistantChatConfig.FaultRetries := FaultRetryEdit.Value;
  AssistantChatConfig.ShowThinking := ShowThinkingCheck.Checked;
  AssistantChatConfig.ShowToolCalls := ShowToolCallsCheck.Checked;
  AssistantChatConfig.ConversationFontSize := ConversationSizeEdit.Value;
  SaveSkillModes;
  Item := Nil;
  If Assigned(Connections) Then
    Item := Connections.Active;
  { The chat client reads the config. Adopt the current Grok account, not the last panel visited. }
  If Assigned(Item) And (Item.Backend = 'grok') Then
    AssistantChatConfig.AdoptGrokSampling(Item)
  Else If AssistantChatConfig.ApiBase = '' Then
    AssistantChatConfig.ApiBase := AssistantConfigDefaultApiBase;
  If Assigned(GrokOAuthClient) Then
    AssistantChatConfig.ApplyOAuthTokens(GrokOAuthClient.Tokens);
  AssistantChatConfig.Save;
  Connections.Save;
  { A changed Claude executable or sign-in is checked again on its next turn. }
  ForgetClaudeAccounts;
  GlobalSpellSettings.SaveToConfig;
  SaveSpeechSettings;
  ProjectTestSettings.Save;
End;

Procedure TAssistantSettingsForm.RefreshModelsButtonClick(Sender: TObject);
Begin
  If Assigned(AssistantClient) Then
    AssistantClient.SetEndpoint(Trim(ApiBaseEdit.Text), AssistantClient.Model);
  PopulateModels(True);
End;

Procedure TAssistantSettingsForm.SignInButtonClick(Sender: TObject);
Begin
  If Not Assigned(GrokOAuthClient) Then
    Exit;
  ManualEdit.Clear;
  StatusValueLabel.Caption := 'Waiting for browser sign-in…';
  SignInButton.Enabled := False;
  PasteCodeButton.Enabled := False;
  ManualEdit.Enabled := False;
  SignOutButton.Enabled := False;
  Try
    Application.ProcessMessages;
    If GrokOAuthClient.LoginWithBrowser Then
      Begin
        If Assigned(AssistantChatConfig) Then
          Begin
            AssistantChatConfig.ApplyOAuthTokens(GrokOAuthClient.Tokens);
            AssistantChatConfig.Save;
          End;
        If Assigned(AssistantClient) Then
          AssistantClient.ApplyConfig(AssistantChatConfig);
        ManualEdit.Clear;
        MessageDlg('Signed in with SuperGrok / X Premium.' + LineEnding + LineEnding +
          'You do not need to paste the browser code — it is single-use and was already consumed.',
          mtInformation, [mbOK], 0);
        PopulateModels(True);
      End
    Else If GrokOAuthClient.HasPendingLogin Then
      MessageDlg('Browser callback did not finish: ' + GrokOAuthClient.LastError + LineEnding + LineEnding +
        'If the browser showed a code (or a localhost URL with ?code=…), paste it below once and click "Use pasted code".',
        mtWarning, [mbOK], 0)
    Else
      MessageDlg('Sign-in failed: ' + GrokOAuthClient.LastError, mtWarning, [mbOK], 0);
  Finally
    RefreshAuthStatus;
  End;
End;

Procedure TAssistantSettingsForm.SignOutButtonClick(Sender: TObject);
Begin
  If Not Assigned(GrokOAuthClient) Then
    Exit;
  If MessageDlg('Sign out of SuperGrok / X Premium on this machine?', mtConfirmation, [mbYes, mbNo], 0) <> mrYes Then
    Exit;
  GrokOAuthClient.ClearTokens;
  If Assigned(AssistantChatConfig) Then
    Begin
      AssistantChatConfig.ClearOAuthTokens;
      AssistantChatConfig.Save;
    End;
  RefreshAuthStatus;
  PopulateModels(False);
  WorkflowLogger.Info('AssistantSettings', 'Signed out');
End;

Procedure TAssistantSettingsForm.PasteCodeButtonClick(Sender: TObject);
Var
  AuthUrl: String;
Begin
  If Not Assigned(GrokOAuthClient) Then
    Exit;
  If GrokOAuthClient.LoginBusy Then
    Begin
      MessageDlg('Sign-in is already in progress. Wait for the browser flow to finish.', mtInformation, [mbOK], 0);
      Exit;
    End;
  If Trim(ManualEdit.Text) = '' Then
    Begin
      If GrokOAuthClient.IsAuthenticated And (Not GrokOAuthClient.HasPendingLogin) Then
        Begin
          MessageDlg('You are already signed in. Paste is only needed when the browser cannot redirect back to Lazarus.',
            mtInformation, [mbOK], 0);
          Exit;
        End;
      If GrokOAuthClient.BeginManualLogin(AuthUrl) Then
        Begin
          OpenURL(AuthUrl);
          MessageDlg('Browser opened. After signing in, paste the callback URL or code into the box once, then click "Use pasted code".',
            mtInformation, [mbOK], 0);
        End
      Else
        MessageDlg(GrokOAuthClient.LastError, mtError, [mbOK], 0);
      RefreshAuthStatus;
      Exit;
    End;
  If GrokOAuthClient.LoginWithManualCode(ManualEdit.Text) Then
    Begin
      If Assigned(AssistantChatConfig) Then
        Begin
          AssistantChatConfig.ApplyOAuthTokens(GrokOAuthClient.Tokens);
          AssistantChatConfig.Save;
        End;
      If Assigned(AssistantClient) Then
        AssistantClient.ApplyConfig(AssistantChatConfig);
      ManualEdit.Clear;
      MessageDlg('Signed in with SuperGrok / X Premium.', mtInformation, [mbOK], 0);
      PopulateModels(True);
    End
  Else
    MessageDlg(GrokOAuthClient.LastError, mtWarning, [mbOK], 0);
  RefreshAuthStatus;
End;

Const
  InsecureHttpLead =
    'This address uses HTTP, so the connection is not encrypted. Your API key, prompts, source code and the replies ' +
    'can be read or altered by anyone on the network path. Only continue if you trust the network between this PC and the server.';

Function ConfirmGenericHttp(Item: TAssistantConnection): Boolean;
Var
  Base, Who, Prompt: String;
Begin
  Result := True;
  If (Not Assigned(Item)) Or (Item.Backend <> 'openai-compatible') Then
    Exit;
  Base := Trim(Item.ApiBase);
  If (Base = '') Or UrlIsHttps(Base) Or HttpUrlIsLoopback(Base) Then
    Exit;
  If UrlIsHttp(Base) And (Base = Trim(Item.InsecureHttpAcceptedFor)) Then
    Exit;
  If Not UrlIsHttp(Base) Then
    Begin
      MessageDlg('API base URL must be HTTP or HTTPS (for example http://127.0.0.1:11434/v1).', mtError, [mbOK], 0);
      Exit(False);
    End;
  Who := Trim(Item.Name);
  If Who = '' Then
    Who := 'Generic Endpoint';
  Prompt := InsecureHttpLead + LineEnding + LineEnding + Who + LineEnding + Base + LineEnding + LineEnding +
    'Use this address anyway?';
  If MessageDlg(Prompt, mtWarning, [mbYes, mbNo], 0, mbNo) <> mrYes Then
    Exit(False);
  Item.InsecureHttpAcceptedFor := Base;
End;

Function ConfirmAllGenericHttp(Store: TAssistantConnections): Boolean;
Var
  Index: Integer;
Begin
  Result := True;
  If Not Assigned(Store) Then
    Exit;
  For Index := 0 To Store.Count - 1 Do
    If Not ConfirmGenericHttp(Store[Index]) Then
      Exit(False);
End;

Procedure TAssistantSettingsForm.FormCloseQuery(Sender: TObject; Var CanClose: Boolean);
Var
  Note: String;
  ActiveConnection: TAssistantConnection;
Begin
  CanClose := True;
  If ModalResult <> mrOk Then
    Exit;
  If Not ProjectTestSettings.Validate(Note) Then
    Begin
      CanClose := False;
      MessageDlg(Note, mtError, [mbOK], 0);
      Exit;
    End;
  StoreConnection;
  If CodexFrame.Busy Then
    Begin
      CanClose := False;
      MessageDlg('Wait for the connection check, or Cancel to close settings.', mtInformation, [mbOK], 0);
      Exit;
    End;
  ActiveConnection := Connections.Active;
  If Assigned(ActiveConnection) And (ActiveConnection.Backend = 'codex') And
    ((ActiveConnection.Runtime = '') Or (ActiveConnection.Model = '')) Then
    Begin
      CanClose := False;
      MessageDlg('The current ChatGPT connection needs a runtime and model.', mtInformation, [mbOK], 0);
      Exit;
    End;
  If Not ConfirmAllGenericHttp(Connections) Then
    Begin
      CanClose := False;
      Exit;
    End;
  { A Codex or compatible edit must not be blocked by the Grok panel left over from another row. }
  If (SelectedConnection < 0) Or (SelectedConnection >= Connections.Count) Or
    (Connections[SelectedConnection].Backend <> 'grok') Then
    Exit;
  If Trim(ApiBaseEdit.Text) = '' Then
    Begin
      MessageDlg('API base URL is required (e.g. https://api.x.ai/v1).', mtError, [mbOK], 0);
      CanClose := False;
      Exit;
    End;
  If Not UrlIsHttps(Trim(ApiBaseEdit.Text)) Then
    Begin
      MessageDlg('API base URL must be HTTPS (e.g. https://api.x.ai/v1).', mtError, [mbOK], 0);
      CanClose := False;
      Exit;
    End;
  If (ModelList.ItemIndex < 0) Or (ModelList.ItemIndex >= ModelList.Items.Count) Or
    (Trim(ModelList.Items[ModelList.ItemIndex]) = '') Then
    Begin
      MessageDlg('Select a model from the list (e.g. grok-4.5).', mtError, [mbOK], 0);
      CanClose := False;
    End;
End;

Procedure TAssistantSettingsForm.ImageOutputCheckClick(Sender: TObject);
Var
  Backend, KeptText: String;
  KeptIndex: Integer;
  Page: TAssistantSettingsPage;
Begin
  KeptIndex := -1;
  KeptText := '';
  Backend := '';
  Page := Nil;
  If Assigned(Connections) And (SelectedConnection >= 0) And (SelectedConnection < Connections.Count) Then
    Begin
      Backend := Connections[SelectedConnection].Backend;
      Page := FindAssistantSettingsPage(Backend);
      If Assigned(Page) Then
        KeptText := Page.ModelText(Self);
      If Assigned(Page) And (Page.BackendId = 'grok') Then
        KeptIndex := ModelList.ItemIndex
      Else If Assigned(Page) And (Page.BackendId = 'codex') Then
        KeptIndex := CodexFrame.ModelCombo.ItemIndex
      Else If Assigned(Page) And (Page.BackendId = 'openai-compatible') Then
        KeptIndex := CompatibleModelCombo.ItemIndex
      Else If Assigned(Page) And (Page.BackendId = 'openrouter') Then
        KeptIndex := OpenRouterModelList.ItemIndex;
    End;
  If FLoading Then
    Exit;
  If ImageOutputCheck.Checked And Assigned(Connections) And (SelectedConnection >= 0) And
    (SelectedConnection < Connections.Count) And (Not Connections[SelectedConnection].ImageOutput) Then
    Begin
      If (Connections[SelectedConnection].Backend = 'grok') And (Trim(ImageModelCombo.Text) = '') Then
        ImageModelCombo.Text := AssistantGrokImageModel;
      ApplyImageOutputTurnedOn(Connections[SelectedConnection]);
    End;
  If ImageOutputCheck.Checked And (Backend = 'openrouter') And (ImageModelCombo.Items.Count = 0) Then
    Begin
      { The key on the page may not be stored yet. }
      StoreConnection;
      OpenRouterStatusLabel.Caption := 'Reading the image models…';
      OpenRouterStatusLabel.Update;
      OpenRouterStatusLabel.Caption := LoadOpenRouterImageModels(Connections[SelectedConnection]);
    End;
  { Turning the flag on must not replace the chat model with the image model. }
  If Assigned(Page) Then
    Page.RestoreModelText(Self, KeptText, KeptIndex);
End;

Procedure TAssistantSettingsForm.ConnectionNamingChanged(Sender: TObject);
Var
  Item: TAssistantConnection;
  Page: TAssistantSettingsPage;
  DefaultText: String;
Begin
  If Assigned(Sender) And (FLoading Or FApplyingConnection) Then
    Exit;
  If Not Assigned(Connections) Or (SelectedConnection < 0) Or (SelectedConnection >= Connections.Count) Then
    Exit;
  Item := Connections[SelectedConnection];
  If Sender <> ConnectionNameEdit Then
    Begin
      Page := FindAssistantSettingsPage(Item.Backend);
      If Assigned(Page) Then
        Begin
          Item.Model := Trim(Page.ModelText(Self));
          If Item.Backend = 'grok' Then
            Item.Model := XaiModelIdFromDisplay(Item.Model)
          Else If Item.Backend = 'codex' Then
            Item.CachedModelsJson := CodexFrame.CachedModelsJson
          Else If Item.Backend = 'openrouter' Then
            Item.CachedModelsJson := FOpenRouterCatalogueJson
          Else If Item.Backend = 'claude' Then
            Begin
              Item.CachedModelsJson := ClaudeModelsJson;
              If Item.Model = '' Then
                Item.Model := ClaudeDefaultModel;
            End;
        End;
    End;
  Item.Name := Trim(ConnectionNameEdit.Text);
  DefaultText := Item.DefaultName;
  ConnectionNameEdit.TextHint := DefaultText;
  If DefaultText = '' Then
    DefaultText := 'the selected model';
  NameLabel.Caption := 'Name:';
  NameLabel.Hint := 'Clear to use the default: ' + DefaultText;
  RefreshConnections;
End;

Initialization

RegisterClass(TAssistantTestSettingsFrame);
RegisterClass(TCodexConnectionFrame);
RegisterClass(TSpellCheckerSettingsFrame);

End.
