Program AssistantConnectionsTest;
{$mode objfpc}{$H+}
Uses {$IFDEF UNIX}cthreads, {$ENDIF}Interfaces, Classes, SysUtils, AssistantConnections, AssistantCodexProfile, AssistantConfig,
  AssistantXaiProvider, FileUtil, TypInfo,
  WorkflowSettings, AssistantConversation, AssistantTools, AssistantHarness, AssistantPlan{$IFDEF UNIX}, BaseUnix{$ENDIF};
Const ModelList = '{"data":[{"model":"model-one","supportedReasoningEfforts":[{"reasoningEffort":"low"},{"reasoningEffort":"high"},{"reasoningEffort":"xhigh"}]},{"model":"model-two","supportedReasoningEfforts":[{"reasoningEffort":"medium"}]}]}';
Const ClaudeModelList = '[{"value":"default","displayName":"Default","supportedEffortLevels":["low","high"]}]';
Procedure Check(Const Name: String; OK: Boolean);
Begin If Not OK Then Begin WriteLn('FAIL ', Name); Halt(1); End; WriteLn('ok   ', Name); End;
Function Derived(Const ConfigRoot, ConnectionId: String): String;
Begin Result := IncludeTrailingPathDelimiter(ConfigRoot) + 'codex' + PathDelim + ConnectionId; End;
Function ImageToolSlice(Const ToolsJson: String): String;
Var
  StartAt, NextTool: Integer;
  Tail: String;
Begin
  StartAt := Pos('"name":"write_image"', ToolsJson);
  If StartAt = 0 Then
    Exit('');
  Tail := Copy(ToolsJson, StartAt + 1, MaxInt);
  NextTool := Pos('{"type":"function"', Tail);
  If NextTool = 0 Then
    Result := Copy(ToolsJson, StartAt, MaxInt)
  Else
    Result := Copy(ToolsJson, StartAt, NextTool);
End;
Procedure TestConfigRoundTrip;
Var
  Dir, Saved: String;
  Store: TAssistantConnections;
  Policy: TStringList;
Begin
  Dir := GetTempDir + 'laz-config-roundtrip';
  ForceDirectories(Dir);
  SetWorkflowSettingsDirectory(Dir);
  DeleteFile(WorkflowSettingsPath);
  Store := TAssistantConnections.Create(Dir);
  Policy := TStringList.Create;
  Try
    Policy.Text := '{"assistant":{"active_connection":"g1","connections":[' +
      '{"id":"g1","name":"Grok row","backend":"grok","model":"grok-4.5","thinking":"low","approval":"ask",' +
      '"api_base":"https://api.x.ai/v1","search_mode":"auto","image_output":true,"image_model":"grok-imagine"},' +
      '{"id":"c1","name":"Codex row","backend":"codex","model":"gpt-5","runtime":"/bin/codex","models_json":"[]"},' +
      '{"id":"l1","name":"Claude row","backend":"claude","model":"sonnet","runtime":"/bin/claude","thinking":"high"},' +
      '{"id":"o1","name":"Compatible row","backend":"openai-compatible","model":"local","api_base":"https://example.test/v1",' +
      '"preset":"custom","key_source":"env","key_env":"LOCAL_KEY","wire_api":"chat-completions"}]}}';
    Policy.SaveToFile(WorkflowSettingsPath);
    Store.Load;
    Check('old Grok row opens', (Store.Count = 4) And (Store[0].Model = 'grok-4.5') And
      (Store[0].ApiBase = 'https://api.x.ai/v1') And (Store[0].SearchMode = 'auto') And Store[0].ImageOutput);
    Check('old Grok row migrated into config', Assigned(Store[0].BackendConfig) And
      (Store[0].BackendConfig.Get('api_base', '') = 'https://api.x.ai/v1'));
    Check('old Codex row opens', (Store[1].Runtime = '/bin/codex') And
      (Store[1].BackendConfig.Get('runtime', '') = '/bin/codex'));
    Check('old Claude row opens', (Store[2].Runtime = '/bin/claude') And (Store[2].Model = 'sonnet'));
    Check('old compatible row opens', (Store[3].ApiBase = 'https://example.test/v1') And (Store[3].KeyEnv = 'LOCAL_KEY'));
    Check('save migrated rows', Store.Save);
    Policy.LoadFromFile(WorkflowSettingsPath);
    Saved := Policy.Text;
    Check('save writes the backend config object', Pos('"config"', Saved) > 0);
    Store.Load;
    Check('Grok round-trip', (Store[0].Model = 'grok-4.5') And (Store[0].ApiBase = 'https://api.x.ai/v1') And
      Store[0].ImageOutput And (Store[0].ImageModel = 'grok-imagine'));
    Check('Codex round-trip', (Store[1].Runtime = '/bin/codex') And (Store[1].Model = 'gpt-5'));
    Check('Claude round-trip', (Store[2].Runtime = '/bin/claude') And (Store[2].ReasoningEffort = 'high'));
    Check('compatible round-trip', (Store[3].Preset = 'custom') And (Store[3].WireApi = 'chat-completions') And
      (Store[3].KeyEnv = 'LOCAL_KEY'));
    Store[3].ApiBase := 'http://192.168.1.9:11434/v1';
    Store[3].InsecureHttpAcceptedFor := 'http://192.168.1.9:11434/v1';
    Check('save accepted http address', Store.Save);
    Store.Load;
    Check('accepted http address round-trips', (Store.Count = 4) And
      (Store[3].ApiBase = 'http://192.168.1.9:11434/v1') And
      (Store[3].InsecureHttpAcceptedFor = 'http://192.168.1.9:11434/v1'));
    Policy.LoadFromFile(WorkflowSettingsPath);
    Check('accepted http address is stored on the connection', Pos('insecure_http_accepted_for', Policy.Text) > 0);
    Policy.Text := '{"assistant":{"active_connection":"l2","connections":[' +
      '{"id":"l2","name":"Claude config","backend":"claude","model":"haiku","thinking":"low","approval":"ask",' +
      '"config":{"runtime":"/only/config/claude","models_json":"[]"}}]}}';
    Policy.SaveToFile(WorkflowSettingsPath);
    Store.Load;
    Check('config-only Claude row opens', (Store.Count = 1) And (Store[0].Runtime = '/only/config/claude') And
      (Store[0].Model = 'haiku'));
  Finally
    Policy.Free;
    Store.Free;
    DeleteFile(WorkflowSettingsPath);
  End;
End;

Var Root, Profile, Id, ErrorText, PolicyText, ToolsJson, Prompt: String; Guid: TGuid;
  Store: TAssistantConnections; Item: TAssistantConnection; Raised: Boolean; I: Integer; Policy, Names: TStringList;
  Call: TAssistantProfileCall;

Procedure CheckCodexModes(Const Scenario: String; Supported: Boolean);
Var
  Mode: TAssistantMode;
  Expected: Boolean;
  Instructions, Catalogue, Executable: String;
Begin
  Executable := ExpandFileName(ParamStr(0));
  If Scenario <> 'affected' Then
    Begin
      Item.Runtime := IncludeTrailingPathDelimiter(Root) + Scenario + ExtractFileExt(Executable);
      Check('copy runtime ' + Scenario, FileUtil.CopyFile(Executable, Item.Runtime));
      {$IFDEF UNIX}
      Check('executable runtime ' + Scenario, fpChmod(PChar(Item.Runtime), &700) = 0);
      {$ENDIF}
    End;
  Try
    Check('save runtime ' + Scenario, Store.Save);
    For Mode := Low(TAssistantMode) To High(TAssistantMode) Do
      Begin
        Expected := Supported And (Mode In [amPlan, amDocument, amBuild]);
        Instructions := CodexDeveloperInstructions(Mode);
        Catalogue := BuildAssistantToolsJsonForMode(Mode);
        Check(Scenario + ' image policy in ' + GetEnumName(TypeInfo(TAssistantMode), Ord(Mode)),
          ((Pos('<image_output>', Instructions) > 0) = Expected) And
          ((Pos('write_image', Instructions) > 0) = Expected) And
          ((Pos('write_image', Catalogue) > 0) = Expected) And
          ((Pos('cannot save generated images', Instructions) > 0) <> Expected));
      End;
  Finally
    If Scenario <> 'affected' Then DeleteFile(Item.Runtime);
    Item.Runtime := Executable;
  End;
End;

Begin
  If ParamStr(1) = '--version' Then
    Begin
      Case ChangeFileExt(ExtractFileName(ParamStr(0)), '') Of
        'alpha': WriteLn('codex-cli 0.167.0-alpha.3.2');
        'unsupported': WriteLn('codex-cli 0.177.5');
        'missing': Halt;
      Else
        WriteLn('codex-cli 0.177.4');
      End;
      Halt;
    End;
  If (ParamStr(1) = 'features') And (ParamStr(2) = 'list') Then
    Begin
      WriteLn('defer_image_generation   stable   true');
      If (StringReplace(ParamStr(4), '"', '', [rfReplaceAll]) = 'model=codex-model') And (ExtractFileName(GetEnvironmentVariable('CODEX_HOME')) = 'codex-draw') Then
        WriteLn('image_generation   stable   true')
      Else If StringReplace(ParamStr(4), '"', '', [rfReplaceAll]) = 'model=disabled' Then
        WriteLn('image_generation   stable   false');
      Halt;
    End;
  TestConfigRoundTrip;
  CreateGUID(Guid); Root := GetTempDir + 'laz-connections-' + GUIDToString(Guid); ForceDirectories(Root);
  SetWorkflowSettingsDirectory(Root);
  Policy := TStringList.Create;
  Try
    Policy.Text := 'Model=migrated-model-must-not-load';
    Policy.SaveToFile(Root + '/assistant-backend.ini');
    Policy.Text := 'legacy-marker-must-not-load';
    Policy.SaveToFile(Root + '/assistant-connections.ini');
  Finally Policy.Free; End;
  Store := TAssistantConnections.Create(Root);
  Try
    Store.Load;
    Check('missing document has no connections', (Store.Count = 0) And (Store.Active = Nil) And (Store.ActiveId = ''));
    Check('a turn with no capable profile omits write_image',
      (Pos('write_image', BuildAssistantToolsJsonForMode(amBuild)) = 0) And
      (Pos('<image_output>', WorkflowAssistantHarness.BuildSystemPrompt(amBuild, Nil, Root, '')) = 0) And
      (Not ToolAllowedInMode('write_image', amBuild)));
    Check('legacy backend file is not read', Store.Count = 0);
    Check('load does not write LazWorkflow.json or create a profile',
      Not FileExists(WorkflowSettingsPath) And Not DirectoryExists(Root + '/codex') And Not DirectoryExists(Root + '/assistant-codex-preview'));
    Policy := TStringList.Create;
    Try
      Policy.Text := '{"assistant":{"active_connection":"desk-grok","connections":[' +
        '{"id":"desk-grok","name":"Desk Grok","backend":"grok","model":"grok-kept","thinking":"low","approval":"ask"}]}}';
      Policy.SaveToFile(WorkflowSettingsPath);
    Finally Policy.Free; End;
    Store.Load;
    Check('a saved Grok row is loaded with its id', Assigned(Store.Active) And (Store.Count = 1) And (Store.Active.Id = 'desk-grok') And
      (Store.Active.Name = 'Desk Grok') And (Store.Active.Backend = 'grok') And (Store.Active.Model = 'grok-kept'));
    Check('a profile without image output stays off and keeps its model',
      (Not Store.Active.ImageOutput) And (Store.Active.Model = 'grok-kept'));
    Raised := False;
    Try Store.ProfileDir(Store.Active); Except On E: Exception Do Raised := True; End;
    Check('Grok has no Codex profile', Raised);
    Store.Remove(0);
    Check('removing the active row does not recreate Grok', (Store.Count = 0) And (Store.Active = Nil) And (Store.ActiveId = ''));
    Store.Save; Store.Load;
    Check('saving a removed Grok row leaves the list empty', (Store.Count = 0) And (Store.ActiveId = ''));
    Policy := TStringList.Create;
    Try
      Policy.LoadFromFile(WorkflowSettingsPath);
      Check('empty save does not write a Grok row', Pos('grok', LowerCase(Policy.Text)) = 0);
    Finally Policy.Free; End;
    Item := Store.AddChatGPT;
    Id := Item.Id;
    Store.ActiveId := Id;
    Check('new profile waits for the chat model', Item.AutomaticName And (Item.Name = ''));
    Item.Model := 'model-one';
    Check('model id is the fallback', Item.Name = 'model-one');
    Item.Model := 'moonshotai/kimi-k3.1-pro';
    Check('status caption strips the provider path', (Item.Name = Item.Model) And (Item.StatusCaption = 'kimi-k3.1-pro'));
    Item.Name := 'My favourite model';
    Check('status caption keeps a custom name', Item.StatusCaption = 'My favourite model');
    Item.Name := '';
    Item.Model := 'model-one';
    Item.CachedModelsJson := '{"data":[{"model":"model-one","displayName":"First model"}]}';
    Check('late catalogue resolves the display name', (Item.Name = 'First model') And (Item.Model = 'model-one'));
    Check('save automatic name', Store.Save);
    Store.Load;
    Item := Store.Active;
    Check('automatic name survives reload', Assigned(Item) And (Item.Id = Id) And Item.AutomaticName And (Item.Name = 'First model'));
    Item.Model := 'model-two';
    Check('automatic name follows selection', Item.Name = 'model-two');
    Item.Name := 'model-two';
    Item.Model := 'model-one';
    Check('explicit matching name stays custom', (Not Item.AutomaticName) And (Item.Name = 'model-two'));
    Store.ClearStored;
    Item := Store.AddStored('legacy', 'ChatGPT 1', 'codex');
    Item.Model := 'model-one';
    Check('legacy numbered name is ambiguous', (Not Item.AutomaticName) And (Item.Name = 'ChatGPT 1'));
    Item := Store.AddStored('unnamed', '', 'claude');
    Item.CachedModelsJson := ClaudeModelList;
    Item.Model := 'default';
    Check('missing name follows late Claude selection', Item.AutomaticName And (Item.Name = 'Default') And (Item.Id = 'unnamed'));
    Store.ClearStored;
    Item := Store.AddChatGPT; Item.Name := 'Only Codex'; Item.Model := 'codex-only'; Item.Runtime := '/installed/codex'; Id := Item.Id;
    Store.ActiveId := Id; Store.Save; Store.Load;
    Check('codex-only roundtrip keeps one row', (Store.Count = 1) And (Store[0].Id = Id) And (Store[0].Backend = 'codex') And
      (Store[0].Model = 'codex-only'));
    Policy := TStringList.Create;
    Try
      Policy.LoadFromFile(WorkflowSettingsPath);
      Check('codex-only file has no Grok row', Pos('grok', LowerCase(Policy.Text)) = 0);
    Finally Policy.Free; End;
    Check('loaded Codex row asks with no effort until set', (Store[0].ApprovalMode = 'ask') And (Store[0].ReasoningEffort = ''));
    Store[0].ApprovalMode := 'always';
    Check('save Codex Always policy', Store.Save);
    AssistantChatConfig.ApprovalMode := 'ask';
    Store.Load;
    Check('Codex Always reaches the project-tool approval gate', AssistantChatConfig.GetApprovalMode = aamAlways);
    Store[0].ApprovalMode := 'ask';
    Check('save Codex Ask policy', Store.Save);
    Store.Load;
    Check('Codex Ask restores project-tool confirmations', AssistantChatConfig.GetApprovalMode = aamAsk);
    Store[0].Name := 'First account'; Store[0].Model := 'model-one'; Store[0].CachedModelsJson := ModelList;
    Profile := Store.ProfileDir(Store[0]);
    Check('connection uses a derived Codex profile', Profile = Derived(Root, Id));
    Check('profile is not created until launch', Not DirectoryExists(Profile));
    Item := Store.AddChatGPT; Item.Name := 'Second account'; Item.Model := 'model-two'; Item.Runtime := '/other/codex';
    Item.ReasoningEffort := 'high'; Item.ApprovalMode := 'auto';
    Check('additional account gets a distinct profile', Store.ProfileDir(Item) = Derived(Root, Item.Id));
    Check('additional profile is not created until launch', Not DirectoryExists(Store.ProfileDir(Item)));
    Store.ActiveId := Item.Id; Store.Save; Store.Load;
    Check('legacy Auto applies Always to project tools', AssistantChatConfig.GetApprovalMode = aamAlways);
    Check('save writes the IDE document and leaves legacy files in place',
      FileExists(WorkflowSettingsPath) And FileExists(Root + '/assistant-connections.ini') And FileExists(Root + '/assistant-backend.ini'));
    Policy := TStringList.Create;
    Try
      Policy.LoadFromFile(Root + '/assistant-connections.ini');
      Check('save does not replace the legacy connections file', Pos('legacy-marker-must-not-load', Policy.Text) > 0);
      Policy.LoadFromFile(WorkflowSettingsPath);
      Check('IDE document contains the saved connection', Pos('Second account', Policy.Text) > 0);
    Finally Policy.Free; End;
    Check('save does not create Codex profile directories', Not DirectoryExists(IncludeTrailingPathDelimiter(Root) + 'codex'));
    Check('roundtrip preserves all connections', Store.Count = 2);
    Check('model and reasoning cache belongs to its connection',
      (Store[0].CachedModelsJson = ModelList) And (Store[1].CachedModelsJson = ''));
    AssistantChatConfig.Save;
    Store.Load;
    Check('saving general preferences preserves the model cache', Store[0].CachedModelsJson = ModelList);
    Item := Store.AddStored('claude-cache', 'Claude account', 'claude');
    Item.CachedModelsJson := ClaudeModelList;
    Store.Save; Store.Load;
    Check('a Claude model list is kept until Refresh models replaces it',
      (Store.Count = 3) And (Store[2].Backend = 'claude') And (Store[2].CachedModelsJson = ClaudeModelList));
    Store.Remove(2); Store.Save; Store.Load;
    Check('reasoning and permissions belong to each connection', (Store.Active.ReasoningEffort = 'high') And (Store.Active.ApprovalMode = 'always') And (Store[0].ApprovalMode = 'ask'));
    Check('roundtrip preserves current connection', (Store.Active.Name = 'Second account') And (Store.Active.Model = 'model-two') And (Store.Active.Runtime = '/other/codex'));
    Store.ActiveId := 'grok'; Store.Save; Store.Load;
    Check('an unresolved Grok id does not create a row', (Store.Count = 2) And (Store.Active.Backend = 'codex') And (Store[1].Model = 'model-two'));
    Policy := TStringList.Create;
    Try
      Policy.LoadFromFile(WorkflowSettingsPath);
      Check('save does not write active_connection grok', Pos('grok', LowerCase(Policy.Text)) = 0);
    Finally Policy.Free; End;
    Store[1].Model := Store[0].Model;
    Store.ActiveId := Store[1].Id;
    Check('save second shared-model selection', Store.Save);
    Store.Load;
    Check('second account routes to its own profile', (Store[0].Model = Store[1].Model) And (Store.Active = Store[1]) And
      (Store.Active.Name = 'Second account') And (Store.ProfileDir(Store.Active) <> Profile) And (AssistantChatConfig.GetApprovalMode = aamAlways));
    Store.ActiveId := Id;
    Check('save first shared-model selection', Store.Save);
    Store.Load;
    Check('first account routes to its own profile', (Store.Active.Id = Id) And (Store.Active.Name = 'First account') And
      (Store.ProfileDir(Store.Active) = Profile) And (AssistantChatConfig.GetApprovalMode = aamAsk));
    Store.ActiveId := Store[1].Id; Store.Remove(1);
    Check('removing the active row selects another remaining row', (Store.Count = 1) And Assigned(Store.Active) And (Store.Active.Id = Id));
    Store.Load; Check('discarding draft removal restores definitions', Store.Count = 2);
    Check('launch creates the derived profile', PrepareCodexProfile(Profile, ErrorText) And DirectoryExists(Profile) And FileExists(Profile + PathDelim + 'config.toml'));
    Policy := TStringList.Create;
    Try
      Policy.LoadFromFile(Profile + PathDelim + 'config.toml');
      Policy.Add('model = "should-not-persist"');
      Policy.Add('approval = "always"');
      Policy.Add('token = "session-token-must-not-leak"');
      Policy.SaveToFile(Profile + PathDelim + 'config.toml');
      Check('relaunch rewrites the fixed profile policy', PrepareCodexProfile(Profile, ErrorText));
      Policy.LoadFromFile(Profile + PathDelim + 'config.toml');
      PolicyText := Policy.Text;
      Check('profile keeps ChatGPT login', Pos('forced_login_method = "chatgpt"', PolicyText) > 0);
      Check('profile keeps on-request approval', Pos('approval_policy = "on-request"', PolicyText) > 0);
      Check('profile keeps read-only sandbox', Pos('sandbox_mode = "read-only"', PolicyText) > 0);
      Check('profile keeps web search off', Pos('web_search = "disabled"', PolicyText) > 0);
      Check('profile keeps shell tools off', (Pos('shell_tool = false', PolicyText) > 0) And (Pos('unified_exec = false', PolicyText) > 0));
      Check('profile does not keep turn model effort or approval', (Pos('should-not-persist', PolicyText) = 0) And (Pos('always', PolicyText) = 0) And (Pos('token = ', PolicyText) = 0));
      Policy.Clear; Policy.Add('session-token-must-not-leak'); Policy.SaveToFile(Profile + PathDelim + 'auth.json');
    Finally Policy.Free; End;
    Store.Save;
    Policy := TStringList.Create;
    Try
      Policy.LoadFromFile(WorkflowSettingsPath);
      Check('IDE document does not copy runtime credentials', Pos('session-token-must-not-leak', Policy.Text) = 0);
    Finally Policy.Free; End;
    Check('save does not delete the profile directory', FileExists(Profile + PathDelim + 'auth.json'));
    For I := Store.Count - 1 DownTo 0 Do If Store[I].Id = Id Then Store.Remove(I);
    Check('removing a definition keeps the profile directory', DirectoryExists(Profile));
    Store.Load;
    Check('unsaved removal leaves the profile directory', DirectoryExists(Profile) And (Store.Count = 2));
    Check('explicit delete removes only the profile directory', DeleteCodexProfileDirectory(Profile, ErrorText) And Not DirectoryExists(Profile));
    Store.Save;
    Check('save does not recreate a deleted profile', Not DirectoryExists(Profile) And Not FileExists(Profile + PathDelim + 'auth.json'));
    Store.Load; Check('deleted profile is not part of the connection definition', Store.Count = 2);
    Check('old preview path is not a derived profile', Not CodexProfilePathIsDerived(Root + '/assistant-codex-preview'));
    Check('refuses to delete a non-derived path', Not DeleteCodexProfileDirectory(Root + '/assistant-codex-preview', ErrorText));
    Check('refusal does not create the old preview path', Not DirectoryExists(Root + '/assistant-codex-preview'));
    {$IFDEF UNIX}
    ForceDirectories(IncludeTrailingPathDelimiter(Root) + 'codex');
    ForceDirectories(Root + '/outside-profile');
    Policy := TStringList.Create;
    Try Policy.Add('keep'); Policy.SaveToFile(Root + '/outside-profile/marker.txt'); Finally Policy.Free; End;
    Check('symlink setup', FpSymlink(PChar(Root + '/outside-profile'), PChar(Profile)) = 0);
    Check('explicit delete refuses a symlink profile', Not DeleteCodexProfileDirectory(Profile, ErrorText));
    Check('symlink target was not deleted', FileExists(Root + '/outside-profile/marker.txt'));
    DeleteFile(Profile);
    {$ENDIF}
    Item := Store.AddStored('desk-grok', 'Desk Grok', 'grok');
    Check('a Grok row can be stored beside Codex rows', Assigned(Item) And (Item.Id = 'desk-grok'));
    Store.ActiveId := Item.Id; Store.Save; Store.Load;
    Check('reloaded Grok row keeps its id beside Codex rows', (Store.Count = 3) And Assigned(Store.Active) And (Store.Active.Id = 'desk-grok'));
    Store.Remove(Store.Count - 1);
    Check('removing the active Grok row selects another row', (Store.Count = 2) And Assigned(Store.Active) And (Store.Active.Backend = 'codex'));
    Store.Save; Store.Load;
    Check('saved removal of Grok does not recreate it', (Store.Count = 2) And Assigned(Store.Active) And (Store.Active.Backend = 'codex'));
    Policy := TStringList.Create;
    Try
      Policy.LoadFromFile(WorkflowSettingsPath);
      Check('saved removal leaves no Grok row', Pos('grok', LowerCase(Policy.Text)) = 0);
    Finally Policy.Free; End;
    Item := Store.AddStored('image-profile', 'Image profile', 'openai-compatible');
    Item.Model := 'kept-chat-model';
    Item.ImageOutput := True;
    Store.ActiveId := Item.Id;
    Check('enabling image output does not replace the model', Item.Model = 'kept-chat-model');
    Store.Save;
    Store.Load;
    Check('image output roundtrip keeps the flag and the model',
      Assigned(Store.Active) And Store.Active.ImageOutput And
      (Store.Active.Model = 'kept-chat-model') And (Store.Active.Id = 'image-profile'));
    Policy := TStringList.Create;
    Try
      Policy.LoadFromFile(WorkflowSettingsPath);
      Check('save does not write image_delivery', Pos('image_delivery', Policy.Text) = 0);
    Finally Policy.Free; End;
    Store.Active.ImageOutput := False;
    Store.Save;
    Store.Load;
    Check('turning image output off keeps the model',
      Assigned(Store.Active) And (Not Store.Active.ImageOutput) And (Store.Active.Model = 'kept-chat-model'));
    Policy := TStringList.Create;
    Try
      Policy.Text := '{"assistant":{"active_connection":"image-profile","connections":[' +
        '{"id":"image-profile","name":"Image profile","backend":"openai-compatible","model":"kept-chat-model",' +
        '"image_output":true,"image_delivery":"not-a-product"}]}}';
      Policy.SaveToFile(WorkflowSettingsPath);
    Finally Policy.Free; End;
    Store.Load;
    Check('a stored delivery value does not select another model',
      Assigned(Store.Active) And Store.Active.ImageOutput And (Store.Active.Model = 'kept-chat-model'));
    Store.Save;
    Policy := TStringList.Create;
    Try
      Policy.LoadFromFile(WorkflowSettingsPath);
      Check('resave drops a stored image_delivery value', Pos('image_delivery', Policy.Text) = 0);
    Finally Policy.Free; End;
    Item := Store.AddStored('grok-images', 'Grok images', 'grok');
    Item.Model := 'kept-grok-model';
    Item.ImageOutput := True;
    Store.ActiveId := Item.Id;
    AssistantChatConfig.Model := 'kept-grok-model';
    Store.Save;
    Store.Load;
    Check('Grok profile keeps image output and its model',
      Assigned(Store.Active) And (Store.Active.Id = 'grok-images') And Store.Active.ImageOutput And
      (Store.Active.Model = 'kept-grok-model') And (Store.Active.ImageModel = ''));
    Check('loading image output does not invent an image model', Store.Active.ImageModel = '');
    ApplyImageOutputTurnedOn(Store.Active);
    Check('turning Grok image output on sets the default image model',
      (Store.Active.ImageModel = AssistantGrokImageModel) And (Store.Active.Model = 'kept-grok-model'));
    Store.Active.ImageModel := 'grok-imagine-image';
    ApplyImageOutputTurnedOn(Store.Active);
    Check('a stored image model is not replaced by the Grok default',
      (Store.Active.ImageModel = 'grok-imagine-image') And (Store.Active.Model = 'kept-grok-model'));
    Store.Save;
    Store.Load;
    Check('image model roundtrips separately from the chat model',
      Assigned(Store.Active) And (Store.Active.ImageModel = 'grok-imagine-image') And
      (Store.Active.Model = 'kept-grok-model'));
    Check('active profile call keeps the image model beside the chat model',
      ReadActiveProfileCall(Call) And (Call.ImageModel = 'grok-imagine-image') And (Call.Model = 'kept-grok-model') And
      (Call.ImageModel <> Call.Model));
    Item := Store.AddStored('compatible-draw', 'Compatible draw', 'openai-compatible');
    Item.Model := 'kept-chat-model';
    Item.ImageOutput := True;
    ApplyImageOutputTurnedOn(Item);
    Check('compatible image output has no default and does not copy the chat model',
      (Item.ImageModel = '') And (Item.Model = 'kept-chat-model') And AssistantBackendCanDraw('openai-compatible'));
    Item.ImageModel := 'vendor/flux-schnell';
    Store.ActiveId := Item.Id;
    Store.Save;
    Store.Load;
    Check('an image model outside the chat picker is stored as typed',
      (Store.Active.ImageModel = 'vendor/flux-schnell') And (Store.Active.Model = 'kept-chat-model'));
    Item := Store.AddStored('codex-draw', 'Codex draw', 'codex');
    Item.Model := 'codex-model';
    Item.ImageOutput := True;
    ApplyImageOutputTurnedOn(Item);
    Check('Codex gets no image model and cannot draw',
      (Item.ImageModel = '') And (Item.Model = 'codex-model') And (Not AssistantBackendCanDraw('codex')));
    Item.Runtime := ExpandFileName(ParamStr(0));
    Store.ActiveId := Item.Id;
    CheckCodexModes('alpha', True);
    CheckCodexModes('unsupported', False);
    CheckCodexModes('missing', False);
    CheckCodexModes('affected', True);
    Check('qualified Codex profile saved', Store.Save);
    Check('qualified parent offers PNG in writable modes', AssistantTurnOffersImageOutput(amBuild) And
      AssistantTurnOffersImageOutput(amDocument) And AssistantTurnOffersImageOutput(amPlan));
    Check('read-only modes omit PNG', Not AssistantTurnOffersImageOutput(amInspect) And Not AssistantTurnOffersImageOutput(amChat));
    Prompt := CodexDeveloperInstructions(amPlan);
    Check('Plan advertises a reservation and native generation together',
      (Pos('write_image', BuildAssistantToolsJsonForMode(amPlan)) > 0) And (Pos('<image_output>', Prompt) > 0) And
      (Pos('After approval, use native image generation once.', Prompt) > 0) And (Pos('cannot save generated images', Prompt) = 0));
    Check('a changed model or backend cannot inherit the offer',
      Not AssistantTurnOffersImageOutput(amPlan, 'codex', 'disabled') And Not AssistantTurnOffersImageOutput(amPlan, 'claude'));
    With Store.AddStored('codex-other', 'Other Codex session', 'codex') Do
      Begin
        Runtime := Item.Runtime;
        Model := Item.Model;
        ImageOutput := True;
      End;
    Store.ActiveId := 'codex-other';
    Check('another profile cannot inherit image output', Store.Save And Not AssistantTurnOffersImageOutput(amPlan) And
      (Pos('write_image', BuildAssistantToolsJsonForMode(amPlan)) = 0) And (Pos('<image_output>', CodexDeveloperInstructions(amPlan)) = 0));
    Store.ActiveId := Item.Id;
    Check('returning to the qualified profile restores image output', Store.Save And AssistantTurnOffersImageOutput(amPlan));
    Item.Model := 'missing-feature';
    Check('missing feature is conservative', Store.Save And Not AssistantTurnOffersImageOutput(amPlan) And
      (Pos('write_image', BuildAssistantToolsJsonForMode(amPlan)) = 0) And (Pos('write_image', CodexDeveloperInstructions(amPlan)) = 0));
    Item.Model := 'codex-model';
    Item.Runtime := '';
    Check('clearing the executable removes the offer', Store.Save And Not AssistantTurnOffersImageOutput(amPlan));
    Item.Runtime := ExpandFileName(ParamStr(0));
    Check('restoring the executable restores the offer', Store.Save And AssistantTurnOffersImageOutput(amPlan));
    Check('child catalogue omits write_image', Pos('write_image', BuildAssistantToolsJsonForSession(amBuild, False, False)) = 0);
    Item.ImageOutput := False;
    Check('disabled Codex profile omits PNG', Store.Save And Not AssistantTurnOffersImageOutput(amBuild));
    Store.ActiveId := 'compatible-draw';
    Check('restore compatible profile', Store.Save);
    Item := Store.AddStored('claude-draw', 'Claude draw', 'claude');
    Item.Model := 'claude-model';
    Item.ImageOutput := True;
    ApplyImageOutputTurnedOn(Item);
    Check('Claude gets no image model and cannot draw',
      (Item.ImageModel = '') And (Item.Model = 'claude-model') And (Not AssistantBackendCanDraw('claude')) And
      AssistantBackendCanDraw('grok'));
    Check('chat picker still hides media ids',
      (Not LooksLikeChatModelId(AssistantGrokImageModel)) And (Not LooksLikeChatModelId('grok-imagine-image')) And
      (Not LooksLikeChatModelId('some-image-gen')) And LooksLikeChatModelId('grok-4'));
    Names := TStringList.Create;
    Try
      ToolsJson := BuildAssistantToolsJsonForMode(amBuild);
      Prompt := WorkflowAssistantHarness.BuildSystemPrompt(amBuild, Names, Root, '');
      Check('a capable Build turn registers write_image and the image-output prompt',
        (Pos('"name":"write_image"', ToolsJson) > 0) And
        (Pos('"image_id"', ImageToolSlice(ToolsJson)) = 0) And
        (Pos('"required":["path","prompt"]', ImageToolSlice(ToolsJson)) > 0) And
        (Pos('"prompt":', ImageToolSlice(ToolsJson)) > 0) And
        (Pos('"shape":', ImageToolSlice(ToolsJson)) > 0) And
        (Pos('grok', LowerCase(ImageToolSlice(ToolsJson))) = 0) And
        (Pos('<image_output>', Prompt) > 0) And
        (Pos('Call `write_image` once with a short prompt and a project path.', Prompt) > 0) And
        (Pos('Do not pick or name an image model in the call.', Prompt) > 0) And
        (Pos('Do not spawn a subagent to draw.', Prompt) > 0) And
        (Pos('unless the result starts with Wrote.', Prompt) > 0) And
        (Pos('Exact pixels may differ across models.', Prompt) > 0) And
        (Pos('Create still images only with `write_image`', Prompt) = 0) And
        (Pos('image_id', Prompt) = 0) And
        (Pos('cannot write image files', Prompt) = 0) And
        ToolAllowedInMode('write_image', amBuild));
      Check('a capable Plan or Document turn registers write_image',
        (Pos('"name":"write_image"', BuildAssistantToolsJsonForMode(amPlan)) > 0) And
        (Pos('"name":"write_image"', BuildAssistantToolsJsonForMode(amDocument)) > 0) And
        (Pos('<image_output>', WorkflowAssistantHarness.BuildSystemPrompt(amPlan, Names, Root, '')) > 0) And
        (Pos('<image_output>', WorkflowAssistantHarness.BuildSystemPrompt(amDocument, Names, Root, '')) > 0) And
        ToolAllowedInMode('write_image', amPlan) And ToolAllowedInMode('write_image', amDocument));
      Check('Inspect and Chat do not offer image writing',
        (Pos('write_image', BuildAssistantToolsJsonForMode(amInspect)) = 0) And
        (BuildAssistantToolsJsonForMode(amChat) = '') And (Not ToolAllowedInMode('write_image', amInspect)));
      Policy := TStringList.Create;
      Try
        Policy.Text := '{"assistant":{"active_connection":"grok-images","connections":[' +
          '{"id":"grok-images","name":"Grok images","backend":"grok","model":"kept-grok-model",' +
          '"image_output":true,"image_delivery":"tool-prompt"}]}}';
        Policy.SaveToFile(WorkflowSettingsPath);
      Finally Policy.Free; End;
      Store.Load;
      ToolsJson := BuildAssistantToolsJsonForMode(amBuild);
      Check('a stored delivery value does not change the tool schema',
        (Store.Active.Model = 'kept-grok-model') And Store.Active.ImageOutput And
        (Pos('"name":"write_image"', ToolsJson) > 0) And
        (Pos('"image_id"', ImageToolSlice(ToolsJson)) = 0) And
        (Pos('"prompt":', ImageToolSlice(ToolsJson)) > 0) And
        (Pos('"shape":', ImageToolSlice(ToolsJson)) > 0) And
        (Pos('"required":["path","prompt"]', ImageToolSlice(ToolsJson)) > 0) And
        (Pos('grok', LowerCase(ImageToolSlice(ToolsJson))) = 0));
      Prompt := '';
      ErrorText := '';
      Check('a Plan image call is no longer an unknown tool',
        ToolAllowedInMode('write_image', amPlan) And
        (Pos('"name":"write_image"', BuildAssistantToolsJsonForMode(amPlan)) > 0));
      Store.Active.ImageOutput := False;
      Store.Save;
      ToolsJson := BuildAssistantToolsJsonForMode(amBuild);
      Prompt := WorkflowAssistantHarness.BuildSystemPrompt(amBuild, Names, Root, '');
      Check('the next turn omits write_image when the profile flag is off',
        (Pos('write_image', ToolsJson) = 0) And (Pos('<image_output>', Prompt) = 0) And
        (Pos('Create still images', Prompt) = 0) And
        (Pos('Prefer PNG for icons and UI art', Prompt) = 0) And
        (Pos('describing a file that was not written', Prompt) = 0) And
        (Pos('This model cannot write image files; say so, and do not invent a path or a PNG.', Prompt) > 0) And
        (Not ToolAllowedInMode('write_image', amBuild)) And
        (Store.Active.Model = 'kept-grok-model'));
      Prompt := '';
      ErrorText := '';
      Check('an incapable call is an unknown tool and writes nothing',
        (Not ExecuteAssistantToolForMode('write_image', '{"path":"icons/dot.png","prompt":"a dot"}', Root, amBuild,
          Prompt, ErrorText)) And (ErrorText = 'Unknown tool: write_image') And (Prompt = '') And
        (Not FileExists(IncludeTrailingPathDelimiter(Root) + 'icons' + PathDelim + 'dot.png')));
      Policy := TStringList.Create;
      Try
        Policy.Text := '{"assistant":{"active_connection":"claude-saved","connections":[' +
          '{"id":"claude-saved","name":"Claude saved","backend":"claude","model":"default","image_output":true}]}}';
        Policy.SaveToFile(WorkflowSettingsPath);
      Finally Policy.Free; End;
      Prompt := WorkflowAssistantHarness.BuildSystemPrompt(amPlan, Names, Root, '');
      Check('a Claude profile saved with image_output does not offer image output',
        ReadActiveProfileCall(Call) And Call.ImageOutput And (Call.Backend = 'claude') And
        (Not ActiveProfileImageOutput) And (Not AssistantTurnOffersImageOutput(amPlan)) And
        (Not AssistantTurnOffersImageOutput(amDocument)) And (Not AssistantTurnOffersImageOutput(amBuild)) And
        (Pos('write_image', BuildAssistantToolsJsonForMode(amBuild)) = 0) And
        (Pos('<image_output>', Prompt) = 0) And (Pos('cannot write image files', Prompt) > 0));
      Policy := TStringList.Create;
      Try
        Policy.LoadFromFile(WorkflowSettingsPath);
        Check('the saved Claude image_output flag is ignored, not rewritten', Pos('"image_output":true', Policy.Text) > 0);
      Finally Policy.Free; End;
      Prompt := AssistantPlanDirective('Documents/Plan.md', False) + AssistantDocumentDirective('Documents/Notes.md', False);
      Check('Plan and Document directives without image output do not name write_image',
        (Pos('write_image', Prompt) = 0) And (Pos('write_file', Prompt) = 0) And
        (Pos('This turn cannot generate images', Prompt) > 0) And (Pos('SVG and other text documents', Prompt) > 0) And
        (Pos('write_markdown', Prompt) > 0) And (Pos('Documents/Plan.md', Prompt) > 0) And (Pos('Documents/Notes.md', Prompt) > 0));
      Prompt := AssistantPlanDirective('Documents/Plan.md') + AssistantDocumentDirective('Documents/Notes.md', True);
      Check('Plan and Document directives with image output still name write_image',
        (Pos('Images use write_image.', Prompt) > 0) And (Pos('cannot generate images', Prompt) = 0));
    Finally
      Names.Free;
    End;
    Item := Store.AddStored('grok-other', 'Other Grok', 'grok');
    Item.Model := 'other-grok-model';
    Item.ReasoningEffort := 'low';
    Item.ApprovalMode := 'always';
    Item.ApiBase := 'https://other.example/v1';
    Store.ActiveId := 'grok-images';
    Store.Active.ReasoningEffort := 'high';
    Store.Active.ApprovalMode := 'ask';
    AssistantChatConfig.Model := 'stale-global-model';
    AssistantChatConfig.ThinkingLevel := 'xhigh';
    Store.Save;
    Store.Load;
    Check('save keeps a second Grok account when the global model differs',
      Assigned(Store.Active) And (Store.Active.Id = 'grok-images') And (Store.Active.Model = 'kept-grok-model') And
      Assigned(Store[Store.Count - 1]) And (Store[Store.Count - 1].Id = 'grok-other') And
      (Store[Store.Count - 1].Model = 'other-grok-model') And (Store[Store.Count - 1].ReasoningEffort = 'low') And
      (Store[Store.Count - 1].ApprovalMode = 'always'));
    Check('load adopts the active Grok model, not the other account or the stale global model',
      (AssistantChatConfig.Model = 'kept-grok-model') And (AssistantChatConfig.ThinkingLevel = 'high'));
    AssistantChatConfig.Model := 'stale-global-model';
    AssistantChatConfig.Save;
    Store.Load;
    Check('a token save does not copy the global model onto every Grok account',
      (Store.Active.Model = 'kept-grok-model') And (Store[Store.Count - 1].Model = 'other-grok-model') And
      (AssistantChatConfig.Model = 'kept-grok-model'));
  Finally
    Store.Free;
    DeleteCodexProfileDirectory(Derived(Root, Id), ErrorText);
    DeleteFile(Derived(Root, Id));
    DeleteFile(Root + '/outside-profile/marker.txt');
    RemoveDir(Root + '/outside-profile');
    RemoveDir(IncludeTrailingPathDelimiter(Root) + 'codex');
    DeleteFile(WorkflowSettingsPath);
    DeleteFile(WorkflowSettingsPath + '.tmp');
    DeleteFile(Root + '/assistant-connections.ini');
    DeleteFile(Root + '/assistant-backend.ini');
    SetWorkflowSettingsDirectory('');
    RemoveDir(Root);
  End;
End.
