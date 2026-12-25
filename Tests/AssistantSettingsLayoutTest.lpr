Program AssistantSettingsLayoutTest;

{ Settings dialog layout checks at 100% and 150% (c) 2026 Michell Computing.

  Shows every page and every connection kind, then checks that no visible siblings overlap or touch, that controls
  stay inside their parent, and that text is not cut off. A capture of each view goes to LAZ_TEST_OUTPUT_DIR. }

{$MODE ObjFPC}{$H+}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, Controls, Classes, SysUtils, StdCtrls, ExtCtrls, Graphics, ComCtrls, Spin, Menus,
  LazIDEIntf, ProjectIntf, BaseIDEIntf, LazConfigStorage, SpellCheckerConfig, WorkflowSettings, SpeechLibrary, SpeechSettingsFrame,
  AssistantTestIDEHost, AssistantSettingsForm, AssistantTestSettingsFrame, AssistantConnections, AssistantOpenRouter;

Const
  MinimumGap = 4;

Type
  TMemoryConfig = Class(TConfigMemStorage)
    Procedure WriteToDisk; Override;
  End;

  TIDE = Class(TLazIDEInterface)
  Public
    Function GetActiveProject: TLazProject; Override;
    Class Function GetPrimaryConfigPath: String; Override;
  End;

Var
  ConfigRoot: String;
  FailureCount: Integer;

Procedure TMemoryConfig.WriteToDisk;
Begin
End;

Function MemoryConfig(Const Filename: String; LoadFromDisk: Boolean): TConfigStorage;
Begin
  Result := TMemoryConfig.Create('', False);
End;

Function TIDE.GetActiveProject: TLazProject;
Begin
  Result := Nil;
End;

Class Function TIDE.GetPrimaryConfigPath: String;
Begin
  Result := ConfigRoot;
End;

Procedure Fail(Const View, Note: String);
Begin
  WriteLn('FAIL ', View, ': ', Note);
  Inc(FailureCount);
End;

Function Describe(Control: TControl): String;
Begin
  Result := Format('%s [%d,%d %dx%d]', [Control.Name, Control.Left, Control.Top, Control.Width, Control.Height]);
End;

Procedure SaveCapture(Dialog: TForm; Const View: String);
Var
  Bitmap: TBitmap;
  PNG: TPortableNetworkGraphic;
  Directory: String;
Begin
  Directory := GetEnvironmentVariable('LAZ_TEST_OUTPUT_DIR');
  If Directory = '' Then
    Exit;
  Bitmap := Dialog.GetFormImage;
  PNG := TPortableNetworkGraphic.Create;
  Try
    PNG.Assign(Bitmap);
    PNG.SaveToFile(IncludeTrailingPathDelimiter(Directory) + 'settings-' + View + '.png');
  Finally
    PNG.Free;
    Bitmap.Free;
  End;
End;

{ Two controls in one row or one column must keep the minimum gap between them. }
Procedure CheckPair(Const View: String; First, Second: TControl);
Var
  GapX, GapY: Integer;
Begin
  If (First.Align <> alNone) Or (Second.Align <> alNone) Then
    Exit;
  GapX := Second.Left - (First.Left + First.Width);
  If First.Left - (Second.Left + Second.Width) > GapX Then
    GapX := First.Left - (Second.Left + Second.Width);
  GapY := Second.Top - (First.Top + First.Height);
  If First.Top - (Second.Top + Second.Height) > GapY Then
    GapY := First.Top - (Second.Top + Second.Height);
  If (GapX < 0) And (GapY < 0) Then
    Fail(View, Describe(First) + ' overlaps ' + Describe(Second))
  Else If (GapX < MinimumGap) And (GapY < MinimumGap) Then
    Fail(View, Describe(First) + ' touches ' + Describe(Second));
End;

Procedure CheckChildren(Const View: String; Parent: TWinControl);
Var
  I, J, PreferredWidth, PreferredHeight: Integer;
  Child: TControl;
Begin
  For I := 0 To Parent.ControlCount - 1 Do
    Begin
      Child := Parent.Controls[I];
      If Not Child.IsControlVisible Then
        Continue;
      If (Child.Left < 0) Or (Child.Left + Child.Width > Parent.ClientWidth) Then
        Fail(View, Describe(Child) + ' passes the side of ' + Describe(Parent));
      If Not (Parent Is TScrollBox) And ((Child.Top < 0) Or (Child.Top + Child.Height > Parent.ClientHeight)) Then
        Fail(View, Describe(Child) + ' passes the end of ' + Describe(Parent) + ' client height ' + IntToStr(Parent.ClientHeight));
      If (Child Is TCustomButton) Or (Child Is TCustomCheckBox) Or (Child Is TCustomEdit) Or (Child Is TCustomComboBox) Then
        Begin
          PreferredWidth := 0;
          PreferredHeight := 0;
          Child.GetPreferredSize(PreferredWidth, PreferredHeight, True);
          If (Child Is TCustomButton) And (Child.Width < PreferredWidth) Then
            Fail(View, Describe(Child) + ' cuts its caption, needs ' + IntToStr(PreferredWidth));
          If Not (Child Is TCustomMemo) And (Child.Height < PreferredHeight) Then
            Fail(View, Describe(Child) + ' is too short, needs ' + IntToStr(PreferredHeight));
        End;
      For J := I + 1 To Parent.ControlCount - 1 Do
        If Parent.Controls[J].IsControlVisible Then
          CheckPair(View, Child, Parent.Controls[J]);
      { The button panel and the spin edits lay out their own children. }
      If (Child Is TWinControl) And (Child.Name <> 'ButtonPanel') And Not (Child Is TCustomEdit) Then
        CheckChildren(View, TWinControl(Child));
    End;
End;

Procedure CheckView(Dialog: TAssistantSettingsForm; Const View: String);
Var
  Pass: Integer;
Begin
  { GTK allocates sizes and shows scroll bars over several idle passes. }
  For Pass := 1 To 20 Do
    Begin
      Application.ProcessMessages;
      Sleep(10);
    End;
  CheckChildren(View, Dialog.SettingsPages.ActivePage);
  SaveCapture(Dialog, View);
End;

{$PUSH}{$HINTS OFF}
Function NoSpeechLibrary(Kind: TSpeechLibraryKind; Const SavedPath, SpeechFolder: String): TSpeechLibrary;
Begin
  Result := Default(TSpeechLibrary);
  Result.State := slsMissing;
End;
{$POP}

{ The page is longest when PortAudio is missing on a Debian system. }
Procedure CheckSpeechAdvice(Dialog: TAssistantSettingsForm; Frame: TSpeechSettingsFrame; Const Suffix: String);
Var
  Lines: TStringList;
  SavedReleaseFile: String;
Begin
  SavedReleaseFile := SystemReleaseFile;
  SystemReleaseFile := ConfigRoot + PathDelim + 'os-release';
  SpeechLibraryRoutine := @NoSpeechLibrary;
  Lines := TStringList.Create;
  Try
    Lines.Text := 'ID=debian';
    Lines.SaveToFile(SystemReleaseFile);
    Frame.TestAction.Execute;
    CheckView(Dialog, 'speech-advice' + Suffix);
    If Not (Frame.CaptureAdviceLabel.Visible And Frame.CaptureCommandEdit.Visible And Frame.CopyButton.Visible) Then
      Fail('speech-advice' + Suffix, 'the PortAudio advice is not shown');
  Finally
    Lines.Free;
    DeleteFile(SystemReleaseFile);
    SystemReleaseFile := SavedReleaseFile;
    SpeechLibraryRoutine := @LoadSpeechLibrary;
  End;
End;

Procedure CheckScale(Percent: Integer);
Var
  Dialog: TAssistantSettingsForm;
  Suffix: String;
Begin
  Suffix := '-' + IntToStr(Percent);
  Dialog := TAssistantSettingsForm.Create(Nil);
  Try
    Dialog.LoadFromConfig;
    If Percent <> 100 Then
      Dialog.AutoAdjustLayout(lapAutoAdjustForDPI, 96, 96 * Percent Div 100, Dialog.Width, Dialog.Width * Percent Div 100);
    Dialog.Show;
    Dialog.SettingsPages.ActivePage := Dialog.GeneralPage;
    CheckView(Dialog, 'general' + Suffix);
    Dialog.SettingsPages.ActivePage := Dialog.SpellingPage;
    CheckView(Dialog, 'spelling' + Suffix);
    Dialog.SettingsPages.ActivePage := Dialog.SpeechPage;
    CheckView(Dialog, 'speech' + Suffix);
    If (Dialog.SpeechPage.ControlCount <> 1) Or Not (Dialog.SpeechPage.Controls[0] Is TSpeechSettingsFrame) Then
      Fail('speech' + Suffix, 'the page has no settings frame')
    Else If TSpeechSettingsFrame(Dialog.SpeechPage.Controls[0]).EngineCombo.Text <> 'Vosk' Then
      Fail('speech' + Suffix, 'the page did not load its settings')
    Else
      CheckSpeechAdvice(Dialog, TSpeechSettingsFrame(Dialog.SpeechPage.Controls[0]), Suffix);
    Dialog.SettingsPages.ActivePage := Dialog.TestsPage;
    CheckView(Dialog, 'tests' + Suffix);
    Dialog.SettingsPages.ActivePage := Dialog.ConnectionsPage;
    CheckView(Dialog, 'empty' + Suffix);
    Dialog.GrokAccountItem.Click;
    CheckView(Dialog, 'grok' + Suffix);
    Dialog.ChatGptAccountItem.Click;
    CheckView(Dialog, 'chatgpt' + Suffix);
    Dialog.ClaudeAccountItem.Click;
    CheckView(Dialog, 'claude' + Suffix);
    Dialog.OpenRouterAccountItem.Click;
    CheckView(Dialog, 'openrouter' + Suffix);
    Dialog.CompatibleAccountItem.Click;
    CheckView(Dialog, 'generic' + Suffix);
    Dialog.KeySourceCombo.ItemIndex := 1;
    Dialog.KeySourceCombo.OnChange(Dialog.KeySourceCombo);
    CheckView(Dialog, 'generic-stored-key' + Suffix);
    Dialog.Width := Dialog.Constraints.MinWidth;
    Dialog.Height := Dialog.Constraints.MinHeight;
    CheckView(Dialog, 'generic-minimum' + Suffix);
  Finally
    Dialog.Free;
  End;
End;

{ A cached image model list fills the Image Model field without a network read, and the chosen id is saved. }
Procedure CheckOpenRouterImageModels;
Const
  Chosen = 'vendor/b-image';
Var
  Store: TAssistantConnections;
  Item: TAssistantConnection;
  Models: TOpenRouterModelArray;
  Dialog: TAssistantSettingsForm;
  ErrorText: String;
Begin
  If Not ParseOpenRouterCatalogue('{"data":[{"id":"vendor/b-image"},{"id":"vendor/a-image"}]}', Models, ErrorText) Then
    Fail('image models', ErrorText);
  Store := TAssistantConnections.Create(ConfigRoot);
  Try
    Item := Store.AddStored('image-fixture', 'Image fixture', 'openrouter');
    Item.ApiBase := AssistantOpenRouterApiBase;
    Item.KeySource := 'stored';
    Item.Model := 'vendor/chat';
    StoreOpenRouterImageModels(Item, Models);
    Store.ActiveId := Item.Id;
    If Not Store.Save Then
      Fail('image models', 'the fixture was not saved');
  Finally
    Store.Free;
  End;
  Dialog := TAssistantSettingsForm.Create(Nil);
  Try
    Dialog.LoadFromConfig;
    Dialog.SettingsPages.ActivePage := Dialog.ConnectionsPage;
    Dialog.Show;
    If (Dialog.ImageModelCombo.Items.Count <> 2) Or (Dialog.ImageModelCombo.Items[0] <> 'vendor/a-image') Then
      Fail('image models', 'the cached list is not offered');
    Dialog.ImageOutputCheck.Checked := True;
    Dialog.ImageModelCombo.Text := Chosen;
    CheckView(Dialog, 'openrouter-image-models');
    Dialog.UseConnectionButton.Click;
    If Dialog.OpenRouterSelectedModel <> 'vendor/chat' Then
      Fail('image models', 'the chat model changed');
  Finally
    Dialog.Free;
  End;
  Store := TAssistantConnections.Create(ConfigRoot);
  Try
    Store.Load;
    If (Store.Count <> 1) Or Not Store[0].ImageOutput Or (Store[0].ImageModel <> Chosen) Or
      (Store[0].Model <> 'vendor/chat') Or (Length(OpenRouterImageModels(Store[0])) <> 2) Then
      Fail('image models', 'the choice and the list were not saved');
    Store.ClearStored;
    Store.Save;
  Finally
    Store.Free;
  End;
End;

{ The Tests page is streamed. Check that its fields are wired by saving and loading a command. }
Procedure CheckTestCommand;
Var
  Frame: TAssistantTestSettingsFrame;
  StoreDirectory, ProjectFile, Note: String;
Begin
  StoreDirectory := ConfigRoot + PathDelim + '.assistant' + PathDelim;
  ProjectFile := ConfigRoot + PathDelim + 'fixture.lpi';
  Frame := TAssistantTestSettingsFrame.Create(Nil);
  Try
    Frame.Load(StoreDirectory, ProjectFile);
    Frame.EnabledCheck.Checked := True;
    Frame.ExecutableEdit.Text := ParamStr(0);
    Frame.ArgumentMemo.Lines.Text := 'two words';
    Frame.TimeoutEdit.Value := 15;
    Frame.ReportCombo.ItemIndex := 1;
    Frame.MinimumEdit.Value := 3;
    If Not Frame.Validate(Note) Then
      Fail('test command', Note);
    Frame.Save;
  Finally
    Frame.Free;
  End;
  Frame := TAssistantTestSettingsFrame.Create(Nil);
  Try
    Frame.Load(StoreDirectory, ProjectFile);
    If Not Frame.EnabledCheck.Checked Or (Frame.ArgumentMemo.Lines.Count <> 1) Or (Frame.TimeoutEdit.Value <> 15) Or
      (Frame.ReportCombo.ItemIndex <> 1) Or (Frame.MinimumEdit.Value <> 3) Then
      Fail('test command', 'the saved values did not load again');
  Finally
    Frame.Free;
    DeleteFile(StoreDirectory + 'config.json');
    DeleteFile(StoreDirectory + 'config.json.lock');
    RemoveDir(ExcludeTrailingPathDelimiter(StoreDirectory));
  End;
End;

Var
  IDE: TIDE;
  Guid: TGuid;
Begin
  Application.Initialize;
  CreateGUID(Guid);
  ConfigRoot := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-settings-layout-' + GUIDToString(Guid);
  ForceDirectories(ConfigRoot);
  GetIDEConfigStorage := @MemoryConfig;
  SetWorkflowSettingsDirectory(ConfigRoot);
  WorkflowSpellConfig.SetStorageFileName(WorkflowSettingsPath);
  IDE := TIDE.Create(Nil);
  LazarusIDE := IDE;
  Try
    CheckTestCommand;
    CheckScale(100);
    CheckScale(150);
    CheckOpenRouterImageModels;
  Finally
    LazarusIDE := Nil;
    IDE.Free;
    DeleteFile(WorkflowSettingsPath);
    DeleteFile(WorkflowSettingsPath + '.lock');
    SetWorkflowSettingsDirectory('');
    RemoveDir(ConfigRoot);
  End;
  If FailureCount > 0 Then
    Begin
      WriteLn(FailureCount, ' layout failures');
      Halt(1);
    End;
  WriteLn('ok   settings layout');
End.
