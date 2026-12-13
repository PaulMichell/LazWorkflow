#!/usr/bin/env instantfpc
Program DocumentPublicationTest;

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

{ Run with -dTEST_PRIVATE_SAVE and project source plus Lazarus unit paths. }

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, Classes, SysUtils, AssistantTestIDEHost, WorkflowSettings,
  WorkflowEvents, SafeFileAccess, FileFailureFixtures, AssistantMarkdownDisk, AssistantMarkdownForm, AssistantWorkTarget, AssistantPlan, GitService;

Type
  TObserver = Class(TInterfacedObject, IMarkdownDocumentChanged, IGitRepositoryChanged)
  Public
    Saves, Changes, TreeChanges: Integer;
    Procedure DocumentChanged(Const FileName, NewContent: String);
    Procedure DocumentSaved(Const FileName: String);
    Procedure RepositoryStateChanged(Const RepoPath: String; NewState: TGitRepositoryState);
    Procedure WorkingTreeChanged(Const RepoPath: String);
    Procedure HeadChanged(Const RepoPath, NewHeadSha: String);
    Procedure RemoteUpdated(Const RepoPath, RemoteName: String);
  End;

Procedure TObserver.DocumentChanged(Const FileName, NewContent: String);
Begin
  Inc(Changes);
End;

Procedure TObserver.DocumentSaved(Const FileName: String);
Begin
  Inc(Saves);
End;

Procedure TObserver.WorkingTreeChanged(Const RepoPath: String);
Begin
  Inc(TreeChanges);
End;

Procedure TObserver.RepositoryStateChanged(Const RepoPath: String; NewState: TGitRepositoryState);
Begin
End;

Procedure TObserver.HeadChanged(Const RepoPath, NewHeadSha: String);
Begin
End;

Procedure TObserver.RemoteUpdated(Const RepoPath, RemoteName: String);
Begin
End;

Const
  Original = '## Tasks'#13#10'### First'#13#10'Status: not started'#13#10;
  Marker = #$EF#$BB#$BF;

Var
  Root, Path, ErrorText, Resolved, StoredAction: String;
  Identifier: TGUID;
  Observer: TObserver;
  Listener: IInterface;
  Editor: TAssistantMarkdownForm;
  Git: TGitService;
  Lines: TStringList;
  Replacements, BeforeChanges: Integer;

Procedure Check(Condition: Boolean; Const Description: String);
Begin
  If Not Condition Then
    Raise Exception.Create(Description + ' ' + ErrorText);
  WriteLn('PASS ', Description);
End;

Procedure Seed(Const Contents: RawByteString);
Var
  Output: TFileStream;
Begin
  Output := TFileStream.Create(Path, fmCreate);
  Try
    Output.WriteBuffer(Contents[1], Length(Contents));
  Finally
    Output.Free;
  End;
  SaveFailure := sfWrite;
End;

Begin
  Application.Initialize;
  CreateGUID(Identifier);
  Root := IncludeTrailingPathDelimiter(ExpandFileName('Temporary' + DirectorySeparator + GUIDToString(Identifier)));
  ForceDirectories(Root);
  SetWorkflowSettingsDirectory(Root);
  Check(AssistantTarget.SelectFolder(Root, ErrorText), 'select isolated folder');
  Observer := TObserver.Create;
  Listener := Observer;
  WorkflowEventBus.AddListener(Listener);
  Try
    Path := Root + 'editor.md';
    Seed(Marker + 'before'#10);
    Editor := TAssistantMarkdownForm.Create(Nil);
    Try
      Check(Editor.OpenFile(Path), 'load document');
      Editor.SourceModeAction.Execute;
      Editor.SourceMemo.Text := 'after' + LineEnding + 'second' + LineEnding;
      BeforeChanges := Observer.Changes;
      Try
        Editor.SaveActionExecute(Nil);
        Raise Exception.Create('expected failed editor save');
      Except
        On E: EWriteError Do
          Check(Pos('short write', E.Message) > 0, 'editor short write');
      End;
      Check(Editor.Dirty And (Editor.SourceMemo.Lines[0] = 'after') And FixtureIntact(Path, Marker + 'before'#10), 'draft and disk intact');
      Check((Observer.Saves = 0) And (Observer.Changes = BeforeChanges), 'no editor notification');
      SaveFailure := sfReplace;
      Try
        Editor.SaveActionExecute(Nil);
        Raise Exception.Create('expected editor replacement failure');
      Except
        On E: EWriteError Do
          Check(Pos('replacement failure', E.Message) > 0, 'editor replacement failure');
      End;
      Check(Editor.Dirty And (Observer.Saves = 0) And (Observer.Changes = BeforeChanges) And
        FixtureIntact(Path, Marker + 'before'#10), 'replacement preserves editor state and disk');
      SaveFailure := sfNone;
      Editor.SaveActionExecute(Nil);
      Check(Not Editor.Dirty And (Observer.Saves = 1), 'editor retry publishes once');
      Check(ReadMarkdownBytes(Path) = Marker + 'after'#10'second'#10, 'editor marker and LF');
    Finally
      Editor.Free;
      DeleteFile(Path);
    End;
    Path := Root + 'plan.md';
    Seed(Original);
    BeforeChanges := Observer.Changes;
    SaveFailure := sfReplace;
    Check(Not WriteMarkdownFile(Path, 'other', Resolved, ErrorText) And (Pos('replacement failure', ErrorText) > 0) And
      FixtureIntact(Path, Original), 'plan replacement fails without changing bytes');
    SaveFailure := sfWrite;
    Check(Not WriteMarkdownFile(Path, 'other', Resolved, ErrorText), 'plan rewrite fails');
    Check(Not ReplaceInMarkdownFile(Path, 'First', 'Next', False, Resolved, ErrorText, Replacements) And (Replacements = 0), 'no replacements');
    Check(Not SetPlanSectionBlocked(Path, 1, 'review', StoredAction, ErrorText) And (StoredAction = ''), 'no stored action');
    Check(Not SetPlanSectionStatus(Path, 1, pssInProgress, ErrorText) And (Pos('short write', ErrorText) > 0), 'status short write');
    Check(FixtureIntact(Path, Original) And (Observer.Saves = 1) And (Observer.Changes = BeforeChanges), 'plan unchanged and silent');
    SaveFailure := sfNone;
    Check(SetPlanSectionStatus(Path, 1, pssInProgress, ErrorText), 'status retry');
    Check((Observer.Saves = 2) And (Observer.Changes = BeforeChanges + 1) And
      (ReadMarkdownBytes(Path) = '## Tasks'#13#10'### First'#13#10'Status: in progress'#13#10), 'plan published once with CRLF');
    Check(WriteMarkdownFile(Path, Original, Resolved, ErrorText) And (Observer.Saves = 3) And
      FixtureIntact(Path, Original), 'rewrite retry publishes once');
    Check(ReplaceInMarkdownFile(Path, 'First', 'Next', False, Resolved, ErrorText, Replacements) And
      (Replacements = 1) And (Observer.Saves = 4) And (Pos('### Next', ReadMarkdownBytes(Path)) > 0), 'replacement retry publishes once');
    Check(SetPlanSectionBlocked(Path, 1, 'review', StoredAction, ErrorText) And (StoredAction = 'review') And
      (Observer.Saves = 5) And (Pos('User action: review', ReadMarkdownBytes(Path)) > 0), 'blocked retry publishes once');
    DeleteFile(Path);
    Path := Root + '.gitignore';
    Seed('before'#10);
    Git := TGitService.Create;
    Lines := TStringList.Create;
    Try
      Git.RepoPath := Root;
      Lines.Add('before');
      Lines.Add('after' + #$C3#$A9);
      Check(Not Git.SaveIgnoreFile(Lines) And (Pos('short write', Git.LastError) > 0), 'ignore short write');
      Check((Observer.TreeChanges = 0) And FixtureIntact(Path, 'before'#10), 'ignore unchanged and silent');
      SaveFailure := sfReplace;
      Check(Not Git.SaveIgnoreFile(Lines) And (Observer.TreeChanges = 0) And
        FixtureIntact(Path, 'before'#10), 'ignore replacement failure preserves disk without notification');
      SaveFailure := sfNone;
      Check(Git.SaveIgnoreFile(Lines) And (Observer.TreeChanges = 1) And
        (ReadMarkdownBytes(Path) = 'before'#10'after'#$C3#$A9#10), 'ignore retry publishes once with LF');
    Finally
      Lines.Free;
      Git.Free;
    End;
  Finally
    WorkflowEventBus.RemoveListener(Listener);
    SaveFailure := sfNone;
    DeleteFile(Path);
    RemoveDir(Root);
  End;
End.
