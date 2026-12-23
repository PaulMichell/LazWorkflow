Program AssistantSettingsTest;
{$mode objfpc}{$H+}
Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces,
  {$IFDEF TEST_PRIVATE_SAVE}FileFailureFixtures,{$ENDIF}
  Forms, Controls, Classes, SysUtils, StdCtrls, Graphics, ComCtrls, Menus,
  LazIDEIntf, ProjectIntf, BaseIDEIntf, LazConfigStorage, SpellCheckerConfig, WorkflowSettings, AssistantTestIDEHost, AssistantSettingsForm, AssistantConnections, AssistantCodexSettings, AssistantCodexProfile, AssistantConfig, AssistantClaudeClient, AssistantTestSettings, AssistantTestSettingsFrame;
Const ModelList = '{"data":[{"model":"model-one","supportedReasoningEfforts":[{"reasoningEffort":"low"},{"reasoningEffort":"high"},{"reasoningEffort":"xhigh"}]},{"model":"model-two","supportedReasoningEfforts":[{"reasoningEffort":"medium"}]}]}';
Var ConfigRoot: String;
Type
  TMemoryConfig = Class(TConfigMemStorage)
    Procedure WriteToDisk; Override;
  End;
  TIDE = Class(TLazIDEInterface)
  Public
    Function GetActiveProject: TLazProject; Override;
    Class Function GetPrimaryConfigPath: String; Override;
  End;
Procedure TMemoryConfig.WriteToDisk;
Begin End;
Function MemoryConfig(Const Filename: String; LoadFromDisk: Boolean): TConfigStorage;
Begin Result := TMemoryConfig.Create('', False); End;
Function TIDE.GetActiveProject: TLazProject;
Begin Result := Nil; End;
Class Function TIDE.GetPrimaryConfigPath: String;
Begin Result := ConfigRoot; End;
Procedure Check(Const Name: String; OK: Boolean);
Begin If Not OK Then Begin WriteLn('FAIL ', Name); Halt(1); End; WriteLn('ok   ', Name); End;
{ A capture goes beside the runner's logs, which are under Temporary/ in the project. }
Function CaptureFileName(Const Name: String): String;
Begin
  Result := GetEnvironmentVariable('LAZ_TEST_OUTPUT_DIR');
  If Result = '' Then Result := ConfigRoot;
  Result := IncludeTrailingPathDelimiter(Result) + Name;
End;
Procedure CheckPlanRunEffort;
Var
  Config: TAssistantConfig;
  Dialog: TAssistantSettingsForm;
  Combo: TComboBox;
  Args: TStringList;
Begin
  Config := TAssistantConfig.Create;
  Try
    Config.PlanRunEffort := 'High';
    Config.Save;
    Config.PlanRunEffort := 'low';
    Config.Load;
    Check('plan run effort round-trips', Config.PlanRunEffort = 'high');
    Config.PlanRunEffort := 'default';
    Config.Save;
    Config.Load;
    Check('plan run effort default stores empty', Config.PlanRunEffort = '');
  Finally
    Config.Free;
  End;
  Dialog := TAssistantSettingsForm.Create(Nil);
  Try
    AssistantChatConfig.PlanRunEffort := 'medium';
    Dialog.LoadFromConfig;
    Combo := TComboBox(Dialog.FindComponent('PlanRunEffortCombo'));
    Check('plan run effort offers Default, Low, Medium and High', Assigned(Combo) And (Combo.Items.Count = 4) And
      (Combo.Items[0] = 'Default') And (Combo.Items[1] = 'Low') And (Combo.Items[2] = 'Medium') And
      (Combo.Items[3] = 'High') And (Combo.ItemIndex = 2));
    Combo.ItemIndex := 3;
    Dialog.SaveToConfig;
    Check('settings form stores High', AssistantChatConfig.PlanRunEffort = 'high');
  Finally
    Dialog.Free;
  End;
  Args := TStringList.Create;
  Try
    AppendClaudePlanItemArguments('sonnet', PlanRunTurnEffort(True, 'low', 'medium'), 'item-1', False, Args);
    Check('a plan item turn passes the plan-run effort', (Args.IndexOf('--effort') >= 0) And
      (Args[Args.IndexOf('--effort') + 1] = 'medium') And (Args.IndexOf('--resume') < 0));
    Args.Clear;
    AppendClaudePlanItemArguments('sonnet', PlanRunTurnEffort(False, 'low', 'medium'), 'item-1', True, Args);
    Check('a non-plan turn keeps its own effort', (Args.IndexOf('--effort') >= 0) And
      (Args[Args.IndexOf('--effort') + 1] = 'low') And (Args.IndexOf('--resume') >= 0));
  Finally
    Args.Free;
  End;
End;
Procedure RejectModels(Frame: TCodexConnectionFrame; Const Value: String);
Var
  Cached, Models, Efforts, Model, Effort: String;
  Raised: Boolean;
Begin
  Cached := Frame.CachedModelsJson;
  Models := Frame.ModelCombo.Items.Text;
  Efforts := Frame.EffortCombo.Items.Text;
  Model := Frame.ModelCombo.Text;
  Effort := Frame.ReasoningEffort;
  Raised := False;
  Try Frame.LoadModels(Value); Except On E: Exception Do Raised := True; End;
  Check('invalid discovery keeps the last valid lists and selections',
    Raised And (Frame.CachedModelsJson = Cached) And (Frame.ModelCombo.Items.Text = Models)
    And (Frame.EffortCombo.Items.Text = Efforts) And (Frame.ModelCombo.Text = Model)
    And (Frame.ReasoningEffort = Effort));
End;
Function CodexSettings(Dialog: TAssistantSettingsForm): TCodexConnectionFrame;
Var I: Integer;
Begin
  For I := 0 To Dialog.ComponentCount - 1 Do
    If Dialog.Components[I] Is TCodexConnectionFrame Then
      Exit(TCodexConnectionFrame(Dialog.Components[I]));
  Raise Exception.Create('Missing Codex settings frame');
End;
Procedure CheckConnectionNames;
Var
  Dialog: TAssistantSettingsForm;
  Store: TAssistantConnections;
  FirstId: String;
Begin
  Store := TAssistantConnections.Create(ConfigRoot);
  Try
    Dialog := TAssistantSettingsForm.Create(Nil);
    Try
      Dialog.LoadFromConfig;
      Dialog.SettingsPages.ActivePage := Dialog.ConnectionsPage;
      Dialog.Show;
      Check('add menu lists the providers in order',
        (Dialog.GrokAccountItem.Caption = 'Grok Account') And
        (Dialog.ChatGptAccountItem.Caption = 'ChatGPT Account') And
        (Dialog.ClaudeAccountItem.Caption = 'Claude Account') And
        (Dialog.OpenRouterAccountItem.Caption = 'OpenRouter Endpoint') And
        (Dialog.CompatibleAccountItem.Caption = 'Generic Endpoint') And
        (Dialog.GrokAccountItem.MenuIndex < Dialog.ChatGptAccountItem.MenuIndex) And
        (Dialog.ChatGptAccountItem.MenuIndex < Dialog.ClaudeAccountItem.MenuIndex) And
        (Dialog.ClaudeAccountItem.MenuIndex < Dialog.OpenRouterAccountItem.MenuIndex) And
        (Dialog.OpenRouterAccountItem.MenuIndex < Dialog.CompatibleAccountItem.MenuIndex));
      Dialog.OpenRouterAccountItem.Click;
      Check('OpenRouter heading is above the connection name',
        (Dialog.ConnectorSummaryLabel.Top < Dialog.NameLabel.Top) And
        (Dialog.ConnectorSummaryLabel.Caption =
        'OpenRouter Endpoint - OpenRouter catalogue and credits over the chat completions API'));
      Check('OpenRouter author list starts with All',
        (Dialog.OpenRouterAuthorList.Items.Count >= 1) And (Dialog.OpenRouterAuthorList.Items[0] = 'All') And
        (Dialog.OpenRouterAuthorList.ItemIndex = 0));
      Check('OpenRouter shows that no model is selected yet', Dialog.OpenRouterDetailLabel.Caption = 'No model selected.');
      Dialog.RemoveConnectionButton.Click;
      Dialog.CompatibleAccountItem.Click;
      Application.ProcessMessages;
      Check('connection name is visible and editable', Dialog.ConnectionNameEdit.Showing And Dialog.ConnectionNameEdit.Enabled And
        Not Dialog.ConnectionNameEdit.ReadOnly);
      Dialog.CompatibleModelCombo.Text := 'model-one';
      Dialog.CompatibleModelCombo.OnChange(Dialog.CompatibleModelCombo);
      Check('empty name displays the live default', (Dialog.ConnectionNameEdit.Text = '') And
        (Dialog.ConnectionNameEdit.TextHint = 'model-one') And (Dialog.NameLabel.Caption = 'Name:') And
        (Pos('clear', Dialog.NameLabel.Hint) > 0) And
        (Dialog.ConnectionsList.Items[0] = 'model-one'));
      Dialog.ConnectionNameEdit.Text := '  Desk  ';
      Dialog.CompatibleModelCombo.Text := 'model-two';
      Dialog.CompatibleModelCombo.OnChange(Dialog.CompatibleModelCombo);
      Check('custom name survives model selection', (Dialog.ConnectionsList.Items[0] = 'Desk') And
        (Dialog.ConnectionNameEdit.TextHint = 'model-two'));
      Dialog.ChatGptAccountItem.Click;
      CodexSettings(Dialog).LoadModels(ModelList);
      Check('discovered model updates the second name', Dialog.ConnectionNameEdit.TextHint = 'model-one');
      Dialog.ConnectionsList.ItemIndex := 0;
      Dialog.ConnectionsList.OnClick(Dialog.ConnectionsList);
      Check('switching preserves trimmed custom text', Dialog.ConnectionNameEdit.Text = 'Desk');
      Dialog.SaveToConfig;
      Store.Load;
      FirstId := Store[0].Id;
      Check('save preserves both naming modes', (Store[0].Name = 'Desk') And Store[1].AutomaticName);
      Dialog.ConnectionNameEdit.Text := '   ';
      Check('blank restores the default in the list', Pos('model-two', Dialog.ConnectionsList.Items[0]) = 1);
      Dialog.SaveToConfig;
      Store.Load;
      Check('save clears the override without changing identity', Store[0].AutomaticName And (Store[0].Id = FirstId) And
        (Store[0].Name = 'model-two'));
      Dialog.ConnectionNameEdit.Text := 'Discard';
      Dialog.ConnectionsList.ItemIndex := 1;
      Dialog.ConnectionsList.OnClick(Dialog.ConnectionsList);
      Dialog.ModalResult := mrCancel;
    Finally
      Dialog.Free;
    End;
    Store.Load;
    Check('cancel discards the edited name after switching', Store[0].AutomaticName And (Store[0].Name = 'model-two'));
    Dialog := TAssistantSettingsForm.Create(Nil);
    Try
      Dialog.LoadFromConfig;
      Dialog.ConnectionsList.ItemIndex := 0;
      Dialog.ConnectionsList.OnClick(Dialog.ConnectionsList);
      Check('reopening settings restores the automatic model name', (Dialog.ConnectionNameEdit.Text = '') And
        (Dialog.ConnectionNameEdit.TextHint = 'model-two') And (Store[0].Id = FirstId));
    Finally
      Dialog.Free;
    End;
  Finally
    Store.Free;
    DeleteFile(WorkflowSettingsPath);
  End;
End;

Var Frame: TCodexConnectionFrame; IDE: TIDE; Dialog, CancelledDialog: TAssistantSettingsForm; OriginalContext: Boolean; List: TListBox; Names: TEdit;
  TestFrame: TAssistantTestSettingsFrame; TestSettings: TAssistantTestSettings; Note, StoreDir, KeptModel: String;
  Pages: TPageControl; Store: TAssistantConnections; Guid: TGuid; Bitmap: TBitmap; PNG: TPortableNetworkGraphic;
  ImageCheck: TCheckBox; KeptIndex: Integer;
Begin
  Application.Initialize;
  CreateGUID(Guid);
  ConfigRoot := ExpandFileName('Temporary' + PathDelim + 'laz-settings-' + GUIDToString(Guid));
  ForceDirectories(ConfigRoot);
  GetIDEConfigStorage := @MemoryConfig;
  SetWorkflowSettingsDirectory(ConfigRoot);
  {$IFDEF TEST_PRIVATE_SAVE}
  Try
    CheckSettingsFailures;
  Finally
    DeleteFile(WorkflowSettingsPath);
    DeleteFile(WorkflowSettingsPath + '.lock');
  End;
  If ParamStr(1) = '--file-failures' Then
    Begin
      SetWorkflowSettingsDirectory('');
      RemoveDir(ConfigRoot);
      Exit;
    End;
  {$ENDIF}
  WorkflowSpellConfig.SetStorageFileName(WorkflowSettingsPath);
  StoreDir := IncludeTrailingPathDelimiter(ConfigRoot) + '.assistant' + PathDelim;
  IDE := TIDE.Create(Nil); LazarusIDE := IDE;
  CheckConnectionNames;
  If ParamStr(1) = '--connection-names' Then
    Begin
      LazarusIDE := Nil;
      IDE.Free;
      DeleteFile(WorkflowSettingsPath + '.lock');
      SetWorkflowSettingsDirectory('');
      RemoveDir(ConfigRoot);
      Exit;
    End;
  CheckPlanRunEffort;
  Frame := TCodexConnectionFrame.Create(Nil);
  Try
    Frame.LoadConnection(ConfigRoot, ParamStr(0), 'model-one', 'high', 'auto');
    Check('existing custom executable remains selected', Frame.RuntimeEdit.Text = ParamStr(0));
    Check('runtime Browse and Auto-detect controls available',
      Assigned(Frame.FindComponent('BrowseRuntimeButton')) And Assigned(Frame.FindComponent('DetectRuntimeButton')));
    If FindCodexExecutable <> '' Then
      Begin
        Frame.LoadConnection(ConfigRoot, ConfigRoot + '/removed-extension/codex', 'model-one', 'high', 'auto');
        Check('missing saved executable recovered without changing connection identity',
          (Frame.RuntimeEdit.Text = FindCodexExecutable) And (Frame.Profile = ConfigRoot)
          And (Frame.ModelCombo.Text = 'model-one') And (Frame.ReasoningEffort = 'high')
          And (Pos('no longer available', TLabel(Frame.FindComponent('ConnectionStatus')).Caption) > 0));
      End;
    Frame.LoadModels(ModelList);
    Check('model discovery preserves supported saved reasoning and approval',
      (Frame.ReasoningEffort = 'high') And (Frame.ApprovalMode = 'auto') And (Frame.EffortCombo.Items.Count = 4));
    RejectModels(Frame, '{');
    RejectModels(Frame, '[]');
    RejectModels(Frame, '{"data":[]}');
    RejectModels(Frame, '{"data":{}}');
    RejectModels(Frame, '{"data":[null]}');
    RejectModels(Frame, '{"data":[{"model":42,"supportedReasoningEfforts":[]}]}');
    RejectModels(Frame, '{"data":[{"model":"model-one","supportedReasoningEfforts":"high"}]}');
    RejectModels(Frame, '{"data":[{"model":"model-one","supportedReasoningEfforts":[{"reasoningEffort":false}]}]}');
    RejectModels(Frame, '{"data":[{"model":"valid","supportedReasoningEfforts":[]},{"model":"broken"}]}');
    Frame.LoadConnection(ConfigRoot, ParamStr(0), 'model-one', 'xhigh', 'auto', Frame.CachedModelsJson);
    Check('cached discovery restores model and reasoning choices without a query',
      (Frame.ModelCombo.Items.Count = 2) And (Frame.ModelCombo.Text = 'model-one')
      And (Frame.EffortCombo.Items.Count = 4) And (Frame.ReasoningEffort = 'xhigh')
      And (Frame.CachedModelsJson = ModelList) And Not Frame.Busy);
    Frame.ModelCombo.ItemIndex := 1; Frame.ModelCombo.OnChange(Frame.ModelCombo);
    Check('switching model removes unsupported reasoning values',
      (Frame.ReasoningEffort = '') And (Frame.EffortCombo.Items.Count = 2) And (Frame.EffortCombo.Items[1] = 'medium'));
    Frame.LoadConnection(ConfigRoot, ParamStr(0), 'new-model', 'future-effort', 'auto', ModelList);
    Check('older cached models retain the saved model and effort',
      (Frame.ModelCombo.Text = 'new-model') And (Frame.ReasoningEffort = 'future-effort')
      And (Frame.ModelCombo.Items.Count = 3) And (Frame.CachedModelsJson = ModelList));
    Frame.LoadConnection(ConfigRoot, ParamStr(0), 'model-one', 'future-effort', 'auto', ModelList);
    Check('older cached reasoning levels retain a newer saved effort',
      (Frame.ReasoningEffort = 'future-effort') And (Frame.EffortCombo.Items.Count = 5));
    Frame.LoadConnection(ConfigRoot, ParamStr(0), 'model-one', '', 'ask', ModelList);
    Check('cached discovery retains Model default', Frame.ReasoningEffort = '');
    Frame.LoadConnection(ConfigRoot, ParamStr(0), 'model-one', 'high', 'auto', '{"data":[]}');
    Check('invalid stored cache falls back to saved choices',
      (Frame.ModelCombo.Text = 'model-one') And (Frame.ReasoningEffort = 'high')
      And (Frame.CachedModelsJson = ''));
    Frame.LoadConnection(ConfigRoot, ParamStr(0), 'model-two', '', 'ask',
      '{"data":[{"id":"model-two","supportedReasoningEfforts":[]}]}');
    Check('id-only models and default-only reasoning are supported',
      (Frame.ModelCombo.Items.Count = 1) And (Frame.EffortCombo.Items.Count = 1));
    Frame.LoadConnection(ConfigRoot, '', 'model-one', '', 'invalid');
    Check('loading an uncached connection clears the previous lists',
      (Frame.CachedModelsJson = '') And (Frame.ModelCombo.Items.Count = 1)
      And (Frame.EffortCombo.Items.Count = 1));
    Check('unknown approval falls back to Ask', Frame.ApprovalMode = 'ask');
  Finally Frame.Free; End;
  Dialog := TAssistantSettingsForm.Create(Nil);
  Try
    Dialog.LoadFromConfig;
    Pages := TPageControl(Dialog.FindComponent('SettingsPages'));
    Check('settings pages are streamed', Assigned(Pages) And (Pages.PageCount = 4));
    Check('General page', Pages.Pages[0].Caption = 'General');
    Check('Connections page', Pages.Pages[1].Caption = 'Connections');
    Check('Spelling page', Pages.Pages[2].Caption = 'Spelling');
    Check('Tests page', Pages.Pages[3].Caption = 'Tests');
    Pages.ActivePageIndex := 0; Application.ProcessMessages;
    Pages.ActivePageIndex := 1; Application.ProcessMessages;
    Pages.ActivePageIndex := 2; Application.ProcessMessages;
    Pages.ActivePageIndex := 3; Application.ProcessMessages;
    List := TListBox(Dialog.FindComponent('ConnectionsList'));
    Names := TEdit(Dialog.FindComponent('ConnectionNameEdit'));
    Check('connection list is present without requiring a Grok row', Assigned(List) And (List.Items.Count = 0));
    Check('add menu items stay enabled when no row of that kind exists',
      TMenuItem(Dialog.FindComponent('GrokAccountItem')).Enabled And
      TMenuItem(Dialog.FindComponent('ChatGptAccountItem')).Enabled And
      TMenuItem(Dialog.FindComponent('CompatibleAccountItem')).Enabled And
      TMenuItem(Dialog.FindComponent('ClaudeAccountItem')).Enabled);
    TMenuItem(Dialog.FindComponent('ChatGptAccountItem')).Click;
    Check('ChatGPT connection can be added', List.Items.Count = 1);
    Check('add menu items stay enabled after a row of that kind exists',
      TMenuItem(Dialog.FindComponent('GrokAccountItem')).Enabled And
      TMenuItem(Dialog.FindComponent('ChatGptAccountItem')).Enabled And
      TMenuItem(Dialog.FindComponent('CompatibleAccountItem')).Enabled And
      TMenuItem(Dialog.FindComponent('ClaudeAccountItem')).Enabled);
    Names.Text := 'Another ChatGPT account';
    Frame := CodexSettings(Dialog);
    Frame.RuntimeEdit.Text := ParamStr(0);
    Frame.LoadModels(ModelList);
    Frame.EffortCombo.ItemIndex := Frame.EffortCombo.Items.IndexOf('xhigh');
    ImageCheck := TCheckBox(Dialog.FindComponent('ImageOutputCheck'));
    KeptModel := Frame.ModelCombo.Text;
    Check('selected profile may draw, but Codex cannot',
      Assigned(ImageCheck) And ImageCheck.Visible And (ImageCheck.Caption = 'May draw images') And
      (Not ImageCheck.Enabled) And (Not ImageCheck.Checked) And (Dialog.FindComponent('ImageDeliveryCombo') = Nil) And
      (TLabel(Dialog.FindComponent('ImageModelLabel')).Caption = 'This connection cannot draw.') And
      (Not TComboBox(Dialog.FindComponent('ImageModelCombo')).Enabled) And
      (TComboBox(Dialog.FindComponent('ImageModelCombo')).Style = csDropDown) And
      (KeptModel = 'model-one'));
    ImageCheck.Checked := True;
    ImageCheck.OnClick(ImageCheck);
    Check('a disabled Codex checkbox does not replace the chat model',
      (Frame.ModelCombo.Text = KeptModel) And (Frame.ModelCombo.Text = 'model-one'));
    List.ItemIndex := 0; List.OnClick(List);
    TButton(Dialog.FindComponent('UseConnectionButton')).Click;
    Dialog.Show; Application.ProcessMessages;
    If GetEnvironmentVariable('LAZ_SETTINGS_CAPTURE') <> '' Then
      Begin
        Bitmap := Dialog.GetFormImage; PNG := TPortableNetworkGraphic.Create;
        Try PNG.Assign(Bitmap); PNG.SaveToFile(CaptureFileName('laz-assistant-settings.png')); Finally PNG.Free; Bitmap.Free; End;
        Pages.ActivePageIndex := 0; Application.ProcessMessages;
        Bitmap := Dialog.GetFormImage; PNG := TPortableNetworkGraphic.Create;
        Try PNG.Assign(Bitmap); PNG.SaveToFile(CaptureFileName('laz-assistant-general.png')); Finally PNG.Free; Bitmap.Free; End;
        Pages.ActivePageIndex := 2; Application.ProcessMessages;
        Bitmap := Dialog.GetFormImage; PNG := TPortableNetworkGraphic.Create;
        Try PNG.Assign(Bitmap); PNG.SaveToFile(CaptureFileName('laz-assistant-spelling.png')); Finally PNG.Free; Bitmap.Free; End;
      End;
    Pages.ActivePageIndex := 2; Application.ProcessMessages;
    Check('spell settings fit inside the Spelling page',
      TControl(Dialog.FindComponent('GlobalSpellSettings')).Left +
      TControl(Dialog.FindComponent('GlobalSpellSettings')).Width <= Pages.ActivePage.ClientWidth);
    Pages.ActivePageIndex := 3; Application.ProcessMessages;
    TestFrame := TAssistantTestSettingsFrame(Dialog.FindComponent('ProjectTestSettings'));
    Check('project test controls disabled without a saved project', Not TestFrame.Enabled);
    TestFrame.Load(StoreDir, ConfigRoot + '/fixture.lpi'); TestFrame.EnabledCheck.Checked := True;
    TestFrame.ExecutableEdit.Text := ParamStr(0); TestFrame.ArgumentMemo.Lines.Add('--all');
    TestFrame.ArgumentMemo.Lines.Add('two words'); TestFrame.TimeoutEdit.Value := 15;
    TestFrame.ReportCombo.ItemIndex := 1; TestFrame.MinimumEdit.Value := 3;
    Check('test settings validate without launching a process', TestFrame.Validate(Note));
    If GetEnvironmentVariable('LAZ_SETTINGS_CAPTURE') <> '' Then
      Begin
        Pages.ActivePageIndex := 3; Application.ProcessMessages;
        Bitmap := Dialog.GetFormImage; PNG := TPortableNetworkGraphic.Create;
        Try PNG.Assign(Bitmap); PNG.SaveToFile(CaptureFileName('laz-assistant-project-tests.png')); Finally PNG.Free; Bitmap.Free; End;
      End;
    Dialog.SaveToConfig;
    TestSettings := TAssistantTestSettings.Create(StoreDir, ConfigRoot + '/fixture.lpi');
    Try TestSettings.Load; Check('test settings UI saves exact project command', TestSettings.Enabled And
      (TestSettings.Arguments.Count = 2) And (TestSettings.Arguments[1] = 'two words') And (TestSettings.TimeoutSeconds = 15) And (TestSettings.ReportFormat = 'fpcunit-xml') And (TestSettings.MinimumTests = 3));
    Finally TestSettings.Free; End;
    Store := TAssistantConnections.Create(ConfigRoot);
    Try
      Store.Load; Check('settings save preserves the added connection', (Store.Count = 1) And (Store[0].Name = 'Another ChatGPT account'));
      Check('settings save wrote the IDE document and the target document',
        FileExists(WorkflowSettingsPath) And FileExists(StoreDir + 'config.json') And
        Not FileExists(ConfigRoot + '/assistant-connections.ini') And Not FileExists(ConfigRoot + '/spell.xml'));
      Check('saving settings persists the discovered lists', Store[0].CachedModelsJson = ModelList);
      Check('saving settings does not invent a Grok row', Store[0].Backend = 'codex');
      Check('Codex save does not turn drawing on or invent an image model',
        (Not Store[0].ImageOutput) And (Store[0].Model = 'model-one') And (Store[0].ImageModel = ''));
      OriginalContext := AssistantChatConfig.IncludeIDEContext;
      CancelledDialog := TAssistantSettingsForm.Create(Nil);
      Try
        CancelledDialog.LoadFromConfig;
        List := TListBox(CancelledDialog.FindComponent('ConnectionsList'));
        List.ItemIndex := 0; List.OnClick(List);
        Frame := CodexSettings(CancelledDialog);
        Check('reopening settings restores saved model and reasoning lists',
          (Frame.ModelCombo.Items.Count = 2) And (Frame.ModelCombo.Text = 'model-one')
          And (Frame.EffortCombo.Items.Count = 4) And (Frame.ReasoningEffort = 'xhigh')
          And Not Frame.Busy);
        ImageCheck := TCheckBox(CancelledDialog.FindComponent('ImageOutputCheck'));
        Check('reopened Codex profile still cannot draw and keeps the chat model',
          (Not ImageCheck.Checked) And (Not ImageCheck.Enabled) And
          (TLabel(CancelledDialog.FindComponent('ImageModelLabel')).Caption = 'This connection cannot draw.') And
          (Frame.ModelCombo.Text = 'model-one'));
        TMenuItem(CancelledDialog.FindComponent('ChatGptAccountItem')).Click;
        Check('new connections do not inherit discovered lists',
          (Frame.CachedModelsJson = '') And (Frame.ModelCombo.Items.Count = 0));
        Check('a new profile does not inherit image output',
          (Not TCheckBox(CancelledDialog.FindComponent('ImageOutputCheck')).Checked) And
          (Frame.ModelCombo.Text = ''));
        Frame.LoadModels('{"data":[{"model":"other-account-model","supportedReasoningEfforts":[]}]}');
        List.ItemIndex := 0; List.OnClick(List);
        Check('switching connections restores their own discovery cache',
          (Frame.CachedModelsJson = ModelList) And (Frame.ModelCombo.Items.Count = 2)
          And (Frame.ReasoningEffort = 'xhigh'));
        Check('switching profiles restores the Codex draw block without changing that model',
          (Not TCheckBox(CancelledDialog.FindComponent('ImageOutputCheck')).Checked) And
          (Not TComboBox(CancelledDialog.FindComponent('ImageModelCombo')).Enabled) And
          (Frame.ModelCombo.Text = 'model-one'));
        Frame.LoadModels('{"data":[{"model":"unsaved-model","supportedReasoningEfforts":[]}]}');
        TMenuItem(CancelledDialog.FindComponent('GrokAccountItem')).Click;
        Check('Grok detail does not show ChatGPT account fields',
          TControl(CancelledDialog.FindComponent('GrokPanel')).Visible And
          Not TControl(CancelledDialog.FindComponent('CodexPanel')).Visible);
        KeptIndex := TListBox(CancelledDialog.FindComponent('ModelList')).ItemIndex;
        KeptModel := '';
        If KeptIndex >= 0 Then
          KeptModel := TListBox(CancelledDialog.FindComponent('ModelList')).Items[KeptIndex];
        ImageCheck := TCheckBox(CancelledDialog.FindComponent('ImageOutputCheck'));
        Check('Grok offers both Imagine ids in an editable field',
          ImageCheck.Enabled And TComboBox(CancelledDialog.FindComponent('ImageModelCombo')).Enabled And
          (TComboBox(CancelledDialog.FindComponent('ImageModelCombo')).Items.IndexOf(AssistantGrokImageModel) >= 0) And
          (TComboBox(CancelledDialog.FindComponent('ImageModelCombo')).Items.IndexOf('grok-imagine-image') >= 0) And
          (TLabel(CancelledDialog.FindComponent('ImageModelLabel')).Caption = 'Image Model:'));
        ImageCheck.Checked := True;
        ImageCheck.OnClick(ImageCheck);
        Check('enabling Grok drawing fills an empty image model and keeps the chat model',
          (TComboBox(CancelledDialog.FindComponent('ImageModelCombo')).Text = AssistantGrokImageModel) And
          (TListBox(CancelledDialog.FindComponent('ModelList')).ItemIndex = KeptIndex) And
          ((KeptIndex < 0) Or (TListBox(CancelledDialog.FindComponent('ModelList')).Items[KeptIndex] = KeptModel)));
        ImageCheck.Checked := False;
        ImageCheck.OnClick(ImageCheck);
        Check('disabling drawing does not clear the stored image model',
          TComboBox(CancelledDialog.FindComponent('ImageModelCombo')).Text = AssistantGrokImageModel);
        TButton(CancelledDialog.FindComponent('RemoveConnectionButton')).Click;
        Check('Remove deletes a Grok row', List.Items.Count = 2);
        TMenuItem(CancelledDialog.FindComponent('OpenRouterAccountItem')).Click;
        Check('OpenRouter explains its catalogue and credits',
          TLabel(CancelledDialog.FindComponent('ConnectorSummaryLabel')).Caption =
          'OpenRouter Endpoint - OpenRouter catalogue and credits over the chat completions API');
        Check('OpenRouter fills the endpoint and default env name',
          (TLabel(CancelledDialog.FindComponent('OpenRouterBaseValue')).Caption = 'https://openrouter.ai/api/v1') And
          (TEdit(CancelledDialog.FindComponent('OpenRouterKeyEnvEdit')).Text = 'OPENROUTER_API_KEY'));
        Check('OpenRouter does not select an image product',
          (TListBox(CancelledDialog.FindComponent('OpenRouterModelList')).ItemIndex < 0) And
          (Not TCheckBox(CancelledDialog.FindComponent('ImageOutputCheck')).Checked) And
          TCheckBox(CancelledDialog.FindComponent('ImageOutputCheck')).Enabled And
          (TComboBox(CancelledDialog.FindComponent('ImageModelCombo')).Text = '') And
          TComboBox(CancelledDialog.FindComponent('ImageModelCombo')).Enabled And
          (TComboBox(CancelledDialog.FindComponent('ImageModelCombo')).Items.Count = 0));
        Check('OpenRouter stored key edit is a password edit',
          TEdit(CancelledDialog.FindComponent('OpenRouterKeyValueEdit')).PasswordChar = '*');
        TMenuItem(CancelledDialog.FindComponent('CompatibleAccountItem')).Click;
        Check('Generic Endpoint names the chat completions interface',
          TLabel(CancelledDialog.FindComponent('ConnectorSummaryLabel')).Caption =
          'Generic Endpoint - Generic Endpoint supporting any /v1/chat/completions compatible server');
        Check('Generic Endpoint leaves the base URL editable',
          Not TEdit(CancelledDialog.FindComponent('CompatibleBaseEdit')).ReadOnly);
        Check('stored key edit is a password edit', TEdit(CancelledDialog.FindComponent('KeyValueEdit')).PasswordChar = '*');
        Check('switching kind hides the other account fields',
          TControl(CancelledDialog.FindComponent('CompatiblePanel')).Visible And
          Not TControl(CancelledDialog.FindComponent('OpenRouterPanel')).Visible And
          Not TControl(CancelledDialog.FindComponent('GrokPanel')).Visible And
          Not TControl(CancelledDialog.FindComponent('CodexPanel')).Visible And
          Not TControl(CancelledDialog.FindComponent('ClaudePanel')).Visible);
        CancelledDialog.IncludeContextCheck.Checked := Not OriginalContext;
        TestFrame := TAssistantTestSettingsFrame(CancelledDialog.FindComponent('ProjectTestSettings'));
        TestFrame.Load(StoreDir, ConfigRoot + '/fixture.lpi'); TestFrame.EnabledCheck.Checked := False;
        CancelledDialog.ModalResult := mrCancel;
      Finally CancelledDialog.Free; End;
      TestSettings := TAssistantTestSettings.Create(StoreDir, ConfigRoot + '/fixture.lpi');
      Try TestSettings.Load; Check('Cancel retains saved project test command', TestSettings.Enabled);
        DeleteFile(TestSettings.StorageFilename);
      Finally TestSettings.Free; End;
      Store.Load;
      Check('Cancel discards connection and general preference edits',
        (Store.Count = 1) And (AssistantChatConfig.IncludeIDEContext = OriginalContext));
      Check('Cancel retains the saved discovery cache', Store[0].CachedModelsJson = ModelList);
    Finally Store.Free; End;
  Finally Dialog.Free; LazarusIDE := Nil; IDE.Free; DeleteFile(WorkflowSettingsPath); DeleteFile(StoreDir + 'config.json');
    DeleteFile(WorkflowSettingsPath + '.lock');
    RemoveDir(ExcludeTrailingPathDelimiter(StoreDir)); SetWorkflowSettingsDirectory(''); RemoveDir(ConfigRoot); End;
End.
