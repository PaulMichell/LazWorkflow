Unit FileFailureFixtures;

{ Isolated file failure checks (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

{ Rebuild with -B -dTEST_PRIVATE_SAVE and the Tests and source unit paths.
  From the repository root, pass --file-failures to AssistantSettingsTest
  and AssistantClaudeClientTest for just these checks. Run PrivateFileTest,
  DocumentPublicationTest and WorkflowSettingsLockTest with the same define.
  The lock test also runs the settings checks without the widgetset. }

Interface

Function FixtureBytes(Const Path: String): RawByteString;
Function FixtureIntact(Const Path: String; Const Original: RawByteString): Boolean;
Procedure CheckSettingsFailures;

Implementation

Uses
  Classes, SysUtils, fpjson, SafeFileAccess, WorkflowSettings;

Function FixtureBytes(Const Path: String): RawByteString;
Var
  Input: TFileStream;
Begin
  Input := TFileStream.Create(Path, fmOpenRead);
  Try
    SetLength(Result, Input.Size);
    If Result <> '' Then
      Input.ReadBuffer(Result[1], Length(Result));
  Finally
    Input.Free;
  End;
End;

Function FixtureIntact(Const Path: String; Const Original: RawByteString): Boolean;
Var
  Entry: TSearchRec;
Begin
  Result := FileExists(Path) And (FixtureBytes(Path) = Original);
  If FindFirst(Path + '.*tmp', faAnyFile, Entry) = 0 Then
    Begin
      FindClose(Entry);
      Result := False;
    End;
End;

{ Negative controls recreate the earlier save sequences only in a disposable
  sibling of the isolated fixture. Each must fail the same preservation check. }
Procedure CheckLegacyFailures;
Var
  Path: String;
  Original: RawByteString;
  Lines: TStringList;
  Output: TFileStream;
Begin
  Path := WorkflowSettingsPath + '.control';
  Lines := TStringList.Create;
  Try
    Lines.Add('{"kept":{"value":1}}');
    Lines.SaveToFile(Path);
    Original := FixtureBytes(Path);
    If Not FixtureIntact(Path, Original) Then
      Raise Exception.Create('Invalid preservation control');
    { Former read fallback saved just the newly written section. }
    Lines.Text := '{"new":{"value":2}}';
    Lines.SaveToFile(Path);
    If FixtureIntact(Path, Original) Then
      Raise Exception.Create('Missed empty-object fallback');
    Lines.Text := Original;
    Lines.SaveToFile(Path);
    If Not FixtureIntact(Path, Original) Then
      Raise Exception.Create('Could not restore short-write control');
    { Direct truncating save followed by a short write. }
    Output := TFileStream.Create(Path, fmCreate);
    Try
      Output.WriteBuffer(Original[1], Length(Original) Div 2);
    Finally
      Output.Free;
    End;
    If FixtureIntact(Path, Original) Then
      Raise Exception.Create('Missed truncated document');
    { The old rename retry removed the destination before a failing rename. }
    Lines.Text := Original;
    Lines.SaveToFile(Path);
    If Not FixtureIntact(Path, Original) Or Not DeleteFile(Path) Or RenameFile(Path + '.missing', Path) Then
      Raise Exception.Create('Could not exercise delete-before-rename');
    If FixtureIntact(Path, Original) Then
      Raise Exception.Create('Missed missing destination');
    WriteLn('PASS rejected empty fallback, short write and delete-before-rename controls');
  Finally
    Lines.Free;
    DeleteFile(Path);
  End;
End;

Procedure CheckSettingsFailures;
Var
  Section, Kept: TJSONObject;
  Original: RawByteString;
  Failure: TSaveFailure;
  ErrorText: String;
Begin
  If (WorkflowSettingsPath = '') Or FileExists(WorkflowSettingsPath) Then
    Raise Exception.Create('Expected an isolated empty settings fixture');
  If Not ForceDirectories(WorkflowSettingsDirectory) Then
    Raise Exception.Create('Cannot create fixture directory');
  CheckLegacyFailures;
  Section := TJSONObject.Create(['value', 1]);
  Try
    If Not WriteWorkflowSection('kept', Section, ErrorText) Then
      Raise Exception.Create(ErrorText);
    Original := FixtureBytes(WorkflowSettingsPath);
    Section.Integers['value'] := 2;
    For Failure := sfRead To sfReplace Do
      Begin
        SaveFailure := Failure;
        Try
          If WriteWorkflowSection('new', Section, ErrorText) Or (ErrorText = '') Then
            Raise Exception.Create('Expected settings failure ' + IntToStr(Ord(Failure)));
        Finally
          SaveFailure := sfNone;
        End;
        If Not FixtureIntact(WorkflowSettingsPath, Original) Then
          Raise Exception.Create('Settings changed or temporary file leaked');
        WriteLn('PASS settings ', Failure);
      End;
    If Not WriteWorkflowSection('new', Section, ErrorText) Then
      Raise Exception.Create(ErrorText);
    Kept := ReadWorkflowSection('kept');
    Try
      If Not Assigned(Kept) Or (Kept.Get('value', 0) <> 1) Then
        Raise Exception.Create('Unrelated settings lost');
    Finally
      Kept.Free;
    End;
    Kept := ReadWorkflowSection('new');
    Try
      If Not Assigned(Kept) Or (Kept.Get('value', 0) <> 2) Then
        Raise Exception.Create('Retry did not publish the new section');
    Finally
      Kept.Free;
    End;
    WriteLn('PASS settings retry preserves unrelated section');
  Finally
    Section.Free;
  End;
End;

End.
