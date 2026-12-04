Program AssistantHarnessTest;

{ Console checks for installed skills, harness prompt, and todo_write (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, FileUtil, LazFileUtils, AssistantConversation, AssistantConnections,
  AssistantSkills, AssistantHarness, AssistantConfig, AssistantPlan, WorkflowSettings, AssistantCapabilities;

Var
  FailCount: Integer;
  GuidanceNames, GuidancePaths: TStringList;

Procedure EnumGuidanceFiles(Names, Paths: TStrings);
Begin
  If Assigned(GuidanceNames) Then
    Names.AddStrings(GuidanceNames);
  If Assigned(GuidancePaths) Then
    Paths.AddStrings(GuidancePaths);
End;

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

Procedure WriteTextFile(Const FileName, Body: String);
Var
  SL: TStringList;
  Dir: String;
Begin
  Dir := ExtractFilePath(FileName);
  If (Dir <> '') And (Not DirectoryExistsUTF8(Dir)) Then
    ForceDirectories(Dir);
  SL := TStringList.Create;
  Try
    SL.Text := Body;
    SL.SaveToFile(FileName);
  Finally
    SL.Free;
  End;
End;

Function MakeTempRoot: String;
Begin
  Result := IncludeTrailingPathDelimiter(GetTempDir) + 'lazworkflow-harness-' + FormatDateTime('hhnnsszzz', Now);
  Result := IncludeTrailingPathDelimiter(Result);
  If DirectoryExistsUTF8(ExcludeTrailingPathDelimiter(Result)) Then
    DeleteDirectory(ExcludeTrailingPathDelimiter(Result), False);
  ForceDirectories(Result);
End;

Procedure TestProjectSkillsAreNotDiscovered;
Var
  Root: String;
  Skills: TAssistantSkillList;
  I: Integer;
  Found: Boolean;
Begin
  Root := MakeTempRoot;
  Try
    WriteTextFile(Root + '.assistant' + PathDelim + 'skills' + PathDelim + 'alpha' + PathDelim + 'SKILL.md',
      '---' + LineEnding + 'name: alpha' + LineEnding + 'description: from assistant' + LineEnding +
      '---' + LineEnding + 'BODY-ASSISTANT' + LineEnding);
    WriteTextFile(Root + '.assistant' + PathDelim + 'skills' + PathDelim + 'beta' + PathDelim + 'SKILL.md',
      '---' + LineEnding + 'name: beta' + LineEnding + 'description: second skill' + LineEnding +
      '---' + LineEnding + 'BODY-BETA' + LineEnding);
    Check('a project root does not resolve a skill file', ResolveSkillFile('alpha', Root) = '');
    Check('a project root does not resolve a second skill file', ResolveSkillFile('beta', Root) = '');
    Skills := ListGuidanceDocuments(Root);
    Found := False;
    For I := 0 To High(Skills) Do
      If SameText(Skills[I].Name, 'alpha') Or SameText(Skills[I].Name, 'beta') Then
        Found := True;
    Check('an uninstalled project skill is not in the guidance list', Not Found);
  Finally
    DeleteDirectory(ExcludeTrailingPathDelimiter(Root), False);
  End;
End;

Procedure TestHarnessPrompt;
Var
  Root, Prompt, Body, Err: String;
  Harness: TAssistantHarness;
  Names: TStringList;
Begin
  Root := MakeTempRoot;
  Harness := TAssistantHarness.Create;
  Names := TStringList.Create;
  Try
    WriteTextFile(Root + 'AGENTS.md', 'Use PascalCase keywords in this repo.');
    WriteTextFile(Root + '.grok' + PathDelim + 'skills' + PathDelim + 'free-pascal-engineer' + PathDelim + 'SKILL.md',
      '---' + LineEnding + 'name: free-pascal-engineer' + LineEnding +
      'description: ignored project grok' + LineEnding + '---' + LineEnding +
      'DO NOT USE PROJECT GROK SKILL' + LineEnding);
    WriteTextFile(Root + '.assistant' + PathDelim + 'skills' + PathDelim + 'free-pascal-engineer' + PathDelim + 'SKILL.md',
      '---' + LineEnding + 'name: free-pascal-engineer' + LineEnding +
      'description: Michell Pascal style' + LineEnding + '---' + LineEnding +
      'ALWAYS USE PASCALCASE KEYWORDS.' + LineEnding);
    WriteTextFile(Root + '.assistant' + PathDelim + 'skills' + PathDelim + 'imagine' + PathDelim + 'SKILL.md',
      '---' + LineEnding + 'name: imagine' + LineEnding + 'description: image prompts' + LineEnding +
      'when-to-use: generating images' + LineEnding + '---' + LineEnding + 'IMAGINE BODY' + LineEnding);
    WriteTextFile(Root + '.assistant' + PathDelim + 'skills' + PathDelim + 'left-behind' + PathDelim + 'SKILL.md',
      '---' + LineEnding + 'name: left-behind' + LineEnding + 'description: not installed' + LineEnding +
      '---' + LineEnding + 'LEFT BEHIND' + LineEnding);
    AssistantChatConfig.SetSkillFile('free-pascal-engineer',
      Root + '.assistant' + PathDelim + 'skills' + PathDelim + 'free-pascal-engineer' + PathDelim + 'SKILL.md');
    AssistantChatConfig.SetSkillFile('imagine',
      Root + '.assistant' + PathDelim + 'skills' + PathDelim + 'imagine' + PathDelim + 'SKILL.md');
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, 'Documents/Plan.md');
    Check('build prompt names Build mode', Pos('Build mode', Prompt) > 0);
    Check('build prompt does not offer image files without a capable profile',
      (Pos('write_image', Prompt) = 0) And (Pos('<image_output>', Prompt) = 0) And
      (Pos('Create still images', Prompt) = 0) And
      (Pos('Prefer PNG for icons and UI art', Prompt) = 0) And
      (Pos('describing a file that was not written', Prompt) = 0) And
      (Pos('This model cannot write image files; say so, and do not invent a path or a PNG.', Prompt) > 0));
    Check('catalog lists imagine', Pos('imagine', Prompt) > 0);
    Check('catalog has when-to-use', Pos('generating images', Prompt) > 0);
    Check('an uninstalled project skill is not listed', Pos('LEFT BEHIND', Prompt) = 0);
    Check('an uninstalled project skill is not named', Pos('left-behind', Prompt) = 0);
    Check('build with no tags catalogs fpe and does not attach the body',
      (Pos('free-pascal-engineer', Prompt) > 0) And (Pos('ALWAYS USE PASCALCASE KEYWORDS', Prompt) = 0));
    Check('project .grok/skills is not loaded', Pos('DO NOT USE PROJECT GROK SKILL', Prompt) = 0);
    Check('AGENTS.md inlined', Pos('Use PascalCase keywords in this repo', Prompt) > 0);
    Check('work_policy section', Pos('<work_policy>', Prompt) > 0);
    Check('ide_fusion section', Pos('<ide_fusion>', Prompt) > 0);
    Check('build distinguishes native sandbox from IDE tools',
      (Pos('sandbox_mode=read-only restricts native filesystem and shell access', Prompt) > 0) And
      (Pos('it does not by itself disable registered IDE tools', Prompt) > 0));
    Check('build directs edits through offered project tools',
      (Pos('Build permits project edits and builds', Prompt) > 0) And
      (Pos('use replace_in_file / write_file / ensure_form_component and run_compile when offered', Prompt) > 0));
    Check('tool approval preserves scope and requires specific refusal evidence',
      (Pos('does not grant native filesystem access or bypass mode and target restrictions', Prompt) > 0) And
      (Pos('If a tool refuses, report that specific refusal', Prompt) > 0));
    Check('IDE workflow has its own enforced permission boundary',
      (Pos('native permission instructions govern native execution tools', Prompt) > 0) And
      (Pos('registered LazWorkflow tools enforce IDE mode, target and approval rules at the broker', Prompt) > 0) And
      (Pos('not native sandbox escalation', Prompt) > 0));
    Check('Build edit example does not require native writes',
      (Pos('carry out an authorized source edit with that tool even when', Prompt) > 0) And
      (Pos('Do not ask the user to enable native writes first', Prompt) > 0));
    Check('current capability is not inferred from stale assistant refusals',
      (Pos('A previous assistant refusal or bounded conversation recap', Prompt) > 0) And
      (Pos('is not evidence that project writes are currently blocked', Prompt) > 0));
    Check('permission checks use real work and report limited failures',
      (Pos('Never create probe files just to test permissions', Prompt) > 0) And
      (Pos('without extending that limitation to unrelated tools', Prompt) > 0));
    Names.Add('free-pascal-engineer');
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, 'Documents/Plan.md');
    Check('build with free-pascal-engineer tagged attaches its body', Pos('ALWAYS USE PASCALCASE KEYWORDS', Prompt) > 0);
    Names.Add('imagine');
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, 'Documents/Plan.md');
    Check('two tagged skills both attach', (Pos('ALWAYS USE PASCALCASE KEYWORDS', Prompt) > 0) And
      (Pos('IMAGINE BODY', Prompt) > 0));
    { Claude's budget: a body that does not fit is named with a read_skill call, not dropped. }
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, 'Documents/Plan.md', False, False, 200);
    Check('a budget attaches the bodies that fit', Pos('ALWAYS USE PASCALCASE KEYWORDS', Prompt) > 0);
    Check('a body over the budget is not attached', Pos('IMAGINE BODY', Prompt) = 0);
    Check('a body over the budget is named with read_skill', (Pos('skill not attached: imagine', Prompt) > 0) And
      (Pos('call `read_skill` with name "imagine"', Prompt) > 0));
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, 'Documents/Plan.md', False, False, 10);
    Check('a tiny budget names every tagged skill', (Pos('ALWAYS USE PASCALCASE KEYWORDS', Prompt) = 0) And
      (Pos('skill not attached: free-pascal-engineer', Prompt) > 0) And (Pos('skill not attached: imagine', Prompt) > 0));
    Prompt := Harness.BuildSystemPrompt(amChat, Names, Root, '', False, False, 10);
    Check('chat has no read_skill, so the budget does not apply there',
      (Pos('ALWAYS USE PASCALCASE KEYWORDS', Prompt) > 0) And (Pos('skill not attached', Prompt) = 0));
    Check('Claude''s registered budget keeps a 59 KB skill out of the prompt',
      (AssistantSkillBodyBudget('claude') > 0) And (AssistantSkillBodyBudget('claude') < 59000));
    Check('Grok and ChatGPT attach every tagged body', (AssistantSkillBodyBudget('grok') = 0) And
      (AssistantSkillBodyBudget('codex') = 0));
    Names.Clear;
    Prompt := Harness.BuildSystemPrompt(amChat, Names, Root, '');
    Check('chat names general chat', Pos('general chat', Prompt) > 0);
    Check('chat with no tags contains neither the body nor the catalog',
      (Pos('ALWAYS USE PASCALCASE KEYWORDS', Prompt) = 0) And (Pos('IMAGINE BODY', Prompt) = 0) And
      (Pos('free-pascal-engineer', Prompt) = 0) And (Pos('<skills>', Prompt) = 0));
    Check('chat does not inline AGENTS.md', Pos('AGENTS.md', Prompt) = 0);
    Check('chat has no tool policy', Pos('<work_policy>', Prompt) = 0);
    Check('chat says this model cannot write image files',
      Pos('This model cannot write image files; say so, and do not invent a path or a PNG.', Prompt) > 0);
    Names.Add('imagine');
    Prompt := Harness.BuildSystemPrompt(amChat, Names, Root, '');
    Check('chat with imagine tagged contains IMAGINE BODY', Pos('IMAGINE BODY', Prompt) > 0);
    Check('chat with imagine has no work policy', Pos('<work_policy>', Prompt) = 0);
    Names.Clear;
    Prompt := Harness.BuildSystemPrompt(amInspect, Names, Root, '');
    Check('inspect does not dump fpe body', Pos('ALWAYS USE PASCALCASE KEYWORDS', Prompt) = 0);
    Check('inspect still catalogs fpe', Pos('free-pascal-engineer', Prompt) > 0);
    Check('inspect may open and search', (Pos('open_file', Prompt) > 0) And (Pos('search_in_project', Prompt) > 0));
    Check('inspect overlay refuses writes', Pos('write_file', Prompt) > 0);
    Check('inspect sandbox guidance preserves read-only mode',
      (Pos('Inspect permits reads only', Prompt) > 0) And
      (Pos('Tool availability, mode gates, target scope and approval decisions still apply', Prompt) > 0));
    Prompt := Harness.BuildSystemPrompt(amPlan, Names, Root, '');
    Check('plan sandbox guidance permits documents and images, not source',
      (Pos('Document and Plan permit Markdown, image, and other document writes', Prompt) > 0) And
      (Pos('Never edit source (.pas/.lfm) in Plan mode', Prompt) > 0));
    Prompt := Harness.BuildSystemPrompt(amDocument, Names, Root, '');
    Check('document sandbox guidance permits documents and images, not source',
      (Pos('Document and Plan permit Markdown, image, and other document writes', Prompt) > 0) And
      (Pos('Do not edit source (.pas/.lfm)', Prompt) > 0));
    Names.Add('free-pascal-engineer');
    Prompt := Harness.BuildSystemPrompt(amInspect, Names, Root, '');
    Check('inspect tag attaches house skill', Pos('ALWAYS USE PASCALCASE KEYWORDS', Prompt) > 0);
    Names.Clear;
    Names.Add('imagine');
    Prompt := Harness.BuildSystemPrompt(amInspect, Names, Root, '');
    Check('inspect tag injects imagine body', Pos('IMAGINE BODY', Prompt) > 0);
    Check('read_skill loads imagine', Harness.ReadSkill('imagine', Root, Body, Err) And (Pos('IMAGINE BODY', Body) > 0));
    Check('read_skill ignores a file that is not installed',
      (Not Harness.ReadSkill('left-behind', Root, Body, Err)) And (Pos('LEFT BEHIND', Body) = 0));
  Finally
    If Assigned(AssistantChatConfig) Then
      Begin
        AssistantChatConfig.SetSkillFile('free-pascal-engineer', '');
        AssistantChatConfig.SetSkillFile('imagine', '');
      End;
    Names.Free;
    Harness.Free;
    DeleteDirectory(ExcludeTrailingPathDelimiter(Root), False);
  End;
End;

Procedure TestImageOutputPrompt;
Var
  Root, Settings, Prompt, Previous: String;
  Store: TAssistantConnections;
  Item: TAssistantConnection;
  Harness: TAssistantHarness;
  Names: TStringList;
Begin
  Root := MakeTempRoot;
  Settings := IncludeTrailingPathDelimiter(GetTempDir) + 'lazworkflow-harness-settings-' + FormatDateTime('hhnnsszzz', Now);
  ForceDirectories(Settings);
  Previous := WorkflowSettingsDirectory;
  SetWorkflowSettingsDirectory(Settings);
  Store := TAssistantConnections.Create(Settings);
  Harness := TAssistantHarness.Create;
  Names := TStringList.Create;
  Try
    Item := Store.AddStored('grok-prompt', 'Grok prompt', 'grok');
    Item.Model := 'kept-chat-model';
    Item.ImageOutput := False;
    Store.ActiveId := Item.Id;
    Check('flag-off prompt profile saved', Store.Save);
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, '');
    Check('flag off prompt does not offer write_image',
      (Pos('write_image', Prompt) = 0) And (Pos('<image_output>', Prompt) = 0) And
      (Pos('cannot write image files', Prompt) > 0));
    Item.ImageOutput := True;
    Item.ImageModel := AssistantGrokImageModel;
    Check('flag-on prompt profile saved', Store.Save);
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, '');
    Check('flag on prompt tells the model to call write_image once',
      (Pos('<image_output>', Prompt) > 0) And
      (Pos('Call `write_image` once with a short prompt and a project path.', Prompt) > 0) And
      (Pos('Do not pick or name an image model in the call.', Prompt) > 0) And
      (Pos('Do not spawn a subagent to draw.', Prompt) > 0) And
      (Pos('unless the result starts with Wrote.', Prompt) > 0) And
      (Pos('Exact pixels may differ across models.', Prompt) > 0) And
      (Pos('image_id', Prompt) = 0) And (Pos('cannot write image files', Prompt) = 0) And
      (Pos(AssistantGrokImageModel, Prompt) = 0) And (Pos('kept-chat-model', Prompt) = 0));
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, '', False);
    Check('a subagent prompt does not receive write_image',
      (Pos('<image_output>', Prompt) = 0) And (Pos('write_image', Prompt) = 0));
  Finally
    Names.Free;
    Harness.Free;
    Store.Free;
    SetWorkflowSettingsDirectory(Previous);
    DeleteDirectory(ExcludeTrailingPathDelimiter(Settings), False);
    DeleteDirectory(ExcludeTrailingPathDelimiter(Root), False);
  End;
End;

Procedure TestTodoWrite;
Var
  Harness: TAssistantHarness;
  OutText, Err: String;
  Ok: Boolean;
Begin
  Harness := TAssistantHarness.Create;
  Try
    Ok := Harness.ApplyTodoWrite(
      '{"todos":[{"id":"1","content":"read Foo","status":"pending"},{"id":"2","content":"patch Bar","status":"in_progress"}]}',
      OutText, Err);
    Check('todo replace ok', Ok And (Harness.TodoCount = 2));
    Check('todo lists in_progress', Pos('in_progress', OutText) > 0);
    Ok := Harness.ApplyTodoWrite('{"merge":true,"todos":[{"id":"1","status":"completed"}]}', OutText, Err);
    Check('todo merge ok', Ok And (Harness.TodoCount = 2) And (Harness.TodoItem(0).Status = 'completed'));
    Check('todo keeps other item', Harness.TodoItem(1).Content = 'patch Bar');
    Harness.ClearTurnTodos;
    Check('todo clear', Harness.TodoCount = 0);
  Finally
    Harness.Free;
  End;
End;

Procedure TestTurnMessages;
Var
  Root, Line: String;
  Store: TAssistantConversationStore;
  Turn: TConversationTurn;
  Entry: TConversationIndexEntry;
  Lines: TStringList;
Begin
  Root := MakeTempRoot;
  Store := TAssistantConversationStore.Create;
  Lines := TStringList.Create;
  Try
    Store.SetProjectRoot(ExcludeTrailingPathDelimiter(Root));
    Turn.Id := 'turn-1';
    Turn.Mode := 'build';
    Turn.Prompt := 'display prompt';
    Turn.Response := 'display answer';
    Turn.CreatedAt := '2026-09-23T12:00:00Z';
    Turn.MessagesJson := '[{"role":"assistant","content":"","toolCallId":"","toolCallsJson":"call-1"},' +
      '{"role":"tool","content":"tool body","toolCallId":"call-1","toolCallsJson":""}]';
    Check('turn stores model messages', Store.AppendTurn(Turn, Entry));
    Check('session file is not created', Not FileExistsUTF8(Root + '.lazgrokchat-session'));
    Check('readme is not generated', Not FileExistsUTF8(Root + '.assistant' + PathDelim + 'README.txt'));
    Lines.LoadFromFile(Root + '.assistant' + PathDelim + 'conversation.jsonl');
    Line := Lines.Text;
    Check('jsonl keeps the message list on the turn', (Pos('"messages":', Line) > 0) And (Pos('call-1', Line) > 0) And
      (Pos('tool body', Line) > 0));
    Store.Load;
    Check('reload restores message list', Store.GetTurn(0, Turn) And (Pos('call-1', Turn.MessagesJson) > 0) And
      (Pos('tool body', Turn.MessagesJson) > 0));
    Check('reload keeps display fields', (Turn.Prompt = 'display prompt') And (Turn.Response = 'display answer'));
  Finally
    Lines.Free;
    Store.Free;
    DeleteDirectory(ExcludeTrailingPathDelimiter(Root), False);
  End;
End;

Procedure TestGuidanceNames;
Var
  Root, SkillFile: String;
  Skills: TAssistantSkillList;
  I: Integer;
  Found: Boolean;
Begin
  Check('file stem keeps letters digits and hyphen', SkillNameFromFile('/tmp/My Notes (2).md') = 'My-Notes-2');
  Check('safe stem is unchanged', SkillNameFromFile('/tmp/free-pascal-engineer.md') = 'free-pascal-engineer');
  Check('unsafe stem falls back to guidance', SkillNameFromFile('/tmp/???.md') = 'guidance');
  Check('long stem is capped', Length(SkillNameFromFile('/tmp/' + StringOfChar('a', 80) + '.md')) = 64);
  Root := MakeTempRoot;
  Try
    SkillFile := Root + '.assistant' + PathDelim + 'skills' + PathDelim + 'alpha' + PathDelim + 'SKILL.md';
    WriteTextFile(SkillFile, '---' + LineEnding + 'name: alpha' + LineEnding + '---' + LineEnding + 'BODY' + LineEnding);
    Check('catalog name from SKILL.md', CatalogNameForSkillFile(SkillFile, Root) = 'alpha');
    Check('plain markdown is not a catalog skill', CatalogNameForSkillFile(Root + 'notes.md', Root) = '');
    Skills := ListGuidanceDocuments(Root);
    Found := False;
    For I := 0 To High(Skills) Do
      If SameText(Skills[I].Name, 'alpha') Then
        Found := True;
    Check('a project catalog file is not installed by itself', Not Found);
    WriteTextFile(Root + 'renamed-skill.md',
      '---' + LineEnding + 'name: alpha' + LineEnding + '---' + LineEnding + 'FILE BODY' + LineEnding);
    WriteTextFile(Root + 'plain-notes.md', 'No front matter.' + LineEnding);
    Check('document name is the front matter name', SkillDocumentName(Root + 'renamed-skill.md') = 'alpha');
    Check('missing name uses the file stem', SkillDocumentName(Root + 'plain-notes.md') = 'plain-notes');
    Check('missing file has no document name', SkillDocumentName(Root + 'absent.md') = '');
  Finally
    DeleteDirectory(ExcludeTrailingPathDelimiter(Root), False);
  End;
End;

Procedure TestAdoptedSkillName;
Var
  Root, NoteFile: String;
  Config: TAssistantConfig;
  Modes, Names: TStringList;
  PreviousEnum: TSkillFileEnumerator;
  Skills: TAssistantSkillList;
  I: Integer;
  FoundAlpha, FoundSuffix: Boolean;
Begin
  Root := MakeTempRoot;
  Config := TAssistantConfig.Create;
  Modes := TStringList.Create;
  Names := TStringList.Create;
  PreviousEnum := SkillFileEnumerator;
  Try
    NoteFile := Root + 'renamed-skill.md';
    WriteTextFile(Root + '.assistant' + PathDelim + 'skills' + PathDelim + 'alpha' + PathDelim + 'SKILL.md',
      '---' + LineEnding + 'name: alpha' + LineEnding + '---' + LineEnding + 'CATALOG' + LineEnding);
    WriteTextFile(NoteFile, '---' + LineEnding + 'name: alpha' + LineEnding + '---' + LineEnding + 'FILE' + LineEnding);
    Config.SetSkillFile('alpha-2', NoteFile);
    Modes.Add('chat');
    Config.SetSkillModes('alpha-2', Modes);
    Check('an absent name does not scan other skill files', Config.SkillFilePath('alpha') = '');
    Config.AdoptSkillDocumentNames;
    Names.Clear;
    Config.CollectSkillModeNames(Names);
    Check('suffixed skill key is forgotten', Names.IndexOf('alpha-2') < 0);
    Check('modes follow the document name', Names.IndexOf('alpha') >= 0);
    Check('file is stored under the document name', SameFileName(Config.SkillFilePath('alpha'), ExpandFileName(NoteFile)));
    GuidanceNames := TStringList.Create;
    GuidancePaths := TStringList.Create;
    Try
      GuidanceNames.Add('alpha-2');
      GuidancePaths.Add(NoteFile);
      SkillFileEnumerator := @EnumGuidanceFiles;
      Skills := ListGuidanceDocuments(Root);
      FoundAlpha := False;
      FoundSuffix := False;
      For I := 0 To High(Skills) Do
        Begin
          If SameText(Skills[I].Name, 'alpha') Then
            FoundAlpha := True;
          If SameText(Skills[I].Name, 'alpha-2') Then
            FoundSuffix := True;
        End;
      Check('guidance list uses the document name once', FoundAlpha And (Not FoundSuffix));
    Finally
      SkillFileEnumerator := PreviousEnum;
      GuidancePaths.Free;
      GuidanceNames.Free;
      GuidanceNames := Nil;
      GuidancePaths := Nil;
    End;
  Finally
    Modes.Free;
    Names.Free;
    Config.Free;
    DeleteDirectory(ExcludeTrailingPathDelimiter(Root), False);
  End;
End;

Function RepositoryRoot: String;
Var
  Dir, Parent: String;
  Pass: Integer;
Begin
  Result := '';
  For Pass := 1 To 2 Do
    Begin
      If Pass = 1 Then
        Dir := ExcludeTrailingPathDelimiter(GetCurrentDir)
      Else
        Dir := ExcludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
      While Dir <> '' Do
        Begin
          If FileExistsUTF8(IncludeTrailingPathDelimiter(Dir) + 'Documents' + PathDelim + 'Plan.md') And
            FileExistsUTF8(IncludeTrailingPathDelimiter(Dir) + '.assistant' + PathDelim + 'skills' + PathDelim +
            AssistantMethodologySkillName + PathDelim + 'SKILL.md') Then
            Exit(IncludeTrailingPathDelimiter(Dir));
          Parent := ExcludeTrailingPathDelimiter(ExtractFilePath(Dir));
          If (Parent = '') Or (Parent = Dir) Then
            Break;
          Dir := Parent;
        End;
    End;
End;

Procedure TestDeclaredSkillModes;
Var
  Root, Prompt: String;
  Harness: TAssistantHarness;
  Names, Modes: TStringList;
Begin
  Root := MakeTempRoot;
  Harness := TAssistantHarness.Create;
  Names := TStringList.Create;
  Modes := TStringList.Create;
  Try
    WriteTextFile(Root + '.assistant' + PathDelim + 'skills' + PathDelim + 'declared-skill' + PathDelim + 'SKILL.md',
      '---' + LineEnding + 'name: declared-skill' + LineEnding + 'description: declared process' + LineEnding +
      'modes: plan, build' + LineEnding + '---' + LineEnding + 'DECLARED BODY' + LineEnding);
    WriteTextFile(Root + '.assistant' + PathDelim + 'skills' + PathDelim + 'secret-skill' + PathDelim + 'SKILL.md',
      '---' + LineEnding + 'name: secret-skill' + LineEnding + 'description: hidden process' + LineEnding +
      'modes: plan, build' + LineEnding + '---' + LineEnding + 'SECRET BODY' + LineEnding);
    WriteTextFile(Root + '.assistant' + PathDelim + 'skills' + PathDelim + AssistantRetiredBehaviourSkillName +
      PathDelim + 'SKILL.md',
      '---' + LineEnding + 'name: ' + AssistantRetiredBehaviourSkillName + LineEnding +
      'modes: plan, build' + LineEnding + '---' + LineEnding + 'BEHAVE BODY' + LineEnding);
    WriteTextFile(Root + '.assistant' + PathDelim + 'skills' + PathDelim + AssistantMethodologySkillName +
      PathDelim + 'SKILL.md',
      '---' + LineEnding + 'name: ' + AssistantMethodologySkillName + LineEnding +
      'modes: plan, build' + LineEnding + '---' + LineEnding + 'METHOD BODY' + LineEnding);
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, '');
    Check('a project skill file is not attached by itself', Pos('DECLARED BODY', Prompt) = 0);
    Check('a project root does not resolve a declared skill file', ResolveSkillFile('declared-skill', Root) = '');
    AssistantChatConfig.CollectSkillModeNames(Modes);
    Check('a project skill file is not written into settings', Modes.IndexOf('declared-skill') < 0);
    Check('build does not attach a chat-only absence error', Pos('could not be loaded', Prompt) = 0);
    Names.Add('missing-skill');
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, '');
    Check('absent skill is not injected', (Pos('could not be loaded', Prompt) = 0) And
      (Pos('missing-skill', Prompt) = 0));
    Names.Clear;
    Names.Add('secret-skill');
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, '');
    Check('naming an uninstalled file does not attach it', Pos('SECRET BODY', Prompt) = 0);
    AssistantChatConfig.SetSkillFile('declared-skill',
      Root + '.assistant' + PathDelim + 'skills' + PathDelim + 'declared-skill' + PathDelim + 'SKILL.md');
    AssistantChatConfig.SetSkillFile(AssistantRetiredBehaviourSkillName,
      Root + '.assistant' + PathDelim + 'skills' + PathDelim + AssistantRetiredBehaviourSkillName + PathDelim + 'SKILL.md');
    AssistantChatConfig.SetSkillFile(AssistantMethodologySkillName,
      Root + '.assistant' + PathDelim + 'skills' + PathDelim + AssistantMethodologySkillName + PathDelim + 'SKILL.md');
    Modes.Clear;
    Modes.Add('plan');
    Modes.Add('build');
    AssistantChatConfig.SetSkillModes('declared-skill', Modes);
    Names.Clear;
    AssistantChatConfig.CollectSkillsForMode('build', Names);
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, '');
    Check('an installed build tag attaches the file', Pos('DECLARED BODY', Prompt) > 0);
    Names.Clear;
    AssistantChatConfig.CollectSkillsForMode('chat', Names);
    Prompt := Harness.BuildSystemPrompt(amChat, Names, Root, '');
    Check('an installed skill is not attached on an untagged mode', Pos('DECLARED BODY', Prompt) = 0);
    Names.Clear;
    Names.Add(AssistantRetiredBehaviourSkillName);
    Names.Add(AssistantMethodologySkillName);
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, '');
    Check('replacement is attached beside the engineer tag list', Pos('METHOD BODY', Prompt) > 0);
    Check('retired BEHAVE is not attached with the replacement', Pos('BEHAVE BODY', Prompt) = 0);
    Names.Clear;
    Names.Add(AssistantRetiredBehaviourSkillName);
    Prompt := Harness.BuildSystemPrompt(amInspect, Names, Root, '');
    Check('retired BEHAVE still attaches when it is the only tag', Pos('BEHAVE BODY', Prompt) > 0);
  Finally
    Modes.Clear;
    If Assigned(AssistantChatConfig) Then
      Begin
        AssistantChatConfig.SetSkillModes('declared-skill', Modes);
        AssistantChatConfig.SetSkillFile('declared-skill', '');
        AssistantChatConfig.SetSkillFile(AssistantRetiredBehaviourSkillName, '');
        AssistantChatConfig.SetSkillFile(AssistantMethodologySkillName, '');
      End;
    Modes.Free;
    Names.Free;
    Harness.Free;
    DeleteDirectory(ExcludeTrailingPathDelimiter(Root), False);
  End;
End;

Procedure TestMethodologySkillResolves;
Var
  Root, Prompt, Body, Err: String;
  Harness: TAssistantHarness;
  Names: TStringList;
Begin
  Root := RepositoryRoot;
  Check('methodology skill is in this repository', Root <> '');
  If Root = '' Then
    Exit;
  Harness := TAssistantHarness.Create;
  Names := TStringList.Create;
  Try
    Check('methodology file is in this repository',
      FileExistsUTF8(Root + '.assistant' + PathDelim + 'skills' + PathDelim + AssistantMethodologySkillName +
      PathDelim + 'SKILL.md'));
    Check('an uninstalled project skill does not load',
      Not LoadSkillBody(AssistantMethodologySkillName, Root, Body, Err));
    Check('AGENTS.md was not written', Not FileExistsUTF8(Root + 'AGENTS.md'));
    Names.Add(AssistantDefaultSkillName);
    Prompt := Harness.BuildSystemPrompt(amBuild, Names, Root, 'Documents/Plan.md');
    Check('build does not attach an uninstalled project skill',
      Pos('----- begin skill: ' + AssistantMethodologySkillName + ' -----', Prompt) = 0);
    Check('build prompt does not attach a missing-skill error', Pos('could not be loaded', Prompt) = 0);
  Finally
    Names.Free;
    Harness.Free;
  End;
End;

Procedure TestStablePrefix;
Var
  Harness: TAssistantHarness;
  Names: TStringList;
  DocumentA, DocumentB, PlanA, PlanB, BuildA, InspectA: String;
Begin
  Harness := TAssistantHarness.Create;
  Names := TStringList.Create;
  Try
    SetDocumentRelativePath('Documents/Report-A.md');
    DocumentA := Harness.BuildSystemPrompt(amDocument, Names, 'C:\Projects\Sample', 'Documents/Plan.md');
    SetDocumentRelativePath('Documents/Report-B.md');
    DocumentB := Harness.BuildSystemPrompt(amDocument, Names, 'C:\Projects\Sample', 'Documents/Plan.md');
    Check('document path is not in the stable prefix', DocumentA = DocumentB);
    Check('a document path is not copied into instructions', Pos('Report-A.md', DocumentA) = 0);
    Check('the turn directive names the document', Pos('this turn''s directive', DocumentA) > 0);
    Check('active file is not in the prefix', Pos('Active file:', DocumentA) = 0);
    Check('IDE context is not in the prefix', Pos('----- begin IDE context', DocumentA) = 0);
    Check('live editor state stays on the current turn', Pos('only on the current turn', DocumentA) > 0);
    Check('an attached body is not reloaded', Pos('do not call `read_skill` for that name', DocumentA) > 0);
    PlanA := Harness.BuildSystemPrompt(amPlan, Names, 'C:\Projects\Sample', 'Documents/Plan.md');
    PlanB := Harness.BuildSystemPrompt(amPlan, Names, 'C:\Projects\Sample', 'Documents/Other.md');
    Check('a plan-path change is a configuration change', PlanA <> PlanB);
    BuildA := Harness.BuildSystemPrompt(amBuild, Names, 'C:\Projects\Sample', 'Documents/Plan.md');
    Check('the same configuration rebuilds the same prefix',
      BuildA = Harness.BuildSystemPrompt(amBuild, Names, 'C:\Projects\Sample', 'Documents/Plan.md'));
    InspectA := Harness.BuildSystemPrompt(amInspect, Names, 'C:\Projects\Sample', 'Documents/Plan.md');
    Check('a mode change changes the prefix', InspectA <> BuildA);
  Finally
    Names.Free;
    Harness.Free;
  End;
End;

Begin
  FailCount := 0;
  TestProjectSkillsAreNotDiscovered;
  TestStablePrefix;
  TestHarnessPrompt;
  TestImageOutputPrompt;
  TestGuidanceNames;
  TestAdoptedSkillName;
  TestDeclaredSkillModes;
  TestMethodologySkillResolves;
  TestTodoWrite;
  TestTurnMessages;
  If FailCount = 0 Then
    Begin
      WriteLn('All AssistantHarness tests passed.');
      Halt(0);
    End
  Else
    Begin
      WriteLn(FailCount, ' AssistantHarness test(s) failed.');
      Halt(1);
    End;
End.
