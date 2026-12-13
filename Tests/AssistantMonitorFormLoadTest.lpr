Program AssistantMonitorFormLoadTest;

{ Streams the Remote Monitor form and checks Pascal fields against LFM objects.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms, Classes, SysUtils, FileUtil, AssistantTestIDEHost, WorkflowSettings, AssistantMonitorForm,
  AssistantMonitorPair, AssistantMonitorPulse, AssistantMonitorSettings, AssistantMonitorTls, AssistantMonitorCommands;

Var
  FailCount: Integer;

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

Function RepositoryRoot: String;
Var
  I: Integer;
  Dir, Probe: String;
Begin
  Result := '';
  Dir := GetCurrentDir;
  For I := 1 To 8 Do
    Begin
      If FileExists(IncludeTrailingPathDelimiter(Dir) + 'Tests' + PathDelim + 'RunAssistantTests.pas') And
        DirectoryExists(IncludeTrailingPathDelimiter(Dir) + 'Source') Then
        Exit(ExcludeTrailingPathDelimiter(Dir));
      Probe := ExpandFileName(IncludeTrailingPathDelimiter(Dir) + '..');
      If Probe = Dir Then
        Break;
      Dir := Probe;
    End;
End;

Function FormPath(Const Root, Extension: String): String;
Begin
  Result := IncludeTrailingPathDelimiter(Root) + 'Source' + PathDelim + 'LazAssistantMonitor' + PathDelim +
    'AssistantMonitorForm.' + Extension;
End;

Procedure AddMember(List: TStringList; Const Name, ClassName: String);
Begin
  If (Name = '') Or (ClassName = '') Then
    Exit;
  List.Values[Name] := ClassName;
End;

{ Component fields in the unnamed section. Methods and the Private section are not fields. }
Procedure ReadPascalFields(Const Path: String; Fields: TStringList);
Var
  Lines: TStringList;
  I, Colon, Semi: Integer;
  Line, Name, ClassName: String;
  InClass: Boolean;
Begin
  Lines := TStringList.Create;
  Try
    Lines.LoadFromFile(Path);
    InClass := False;
    For I := 0 To Lines.Count - 1 Do
      Begin
        Line := Trim(Lines[I]);
        If Not InClass Then
          Begin
            InClass := Pos('TAssistantMonitorForm = Class(TForm)', Line) = 1;
            Continue;
          End;
        If (Line = 'Private') Or (Line = 'Protected') Or (Line = 'Public') Or (Line = 'Published') Or (Line = 'End;') Then
          Break;
        If (Pos('Procedure ', Line) = 1) Or (Pos('Function ', Line) = 1) Or (Pos('Constructor ', Line) = 1) Or
          (Pos('Destructor ', Line) = 1) Then
          Continue;
        Colon := Pos(':', Line);
        Semi := Pos(';', Line);
        If (Colon < 2) Or (Semi < Colon) Then
          Continue;
        Name := Trim(Copy(Line, 1, Colon - 1));
        ClassName := Trim(Copy(Line, Colon + 1, Semi - Colon - 1));
        If (Pos(' ', Name) > 0) Or (ClassName = '') Or (ClassName[1] <> 'T') Then
          Continue;
        AddMember(Fields, Name, ClassName);
      End;
  Finally
    Lines.Free;
  End;
End;

{ Nested LFM objects, excluding the form root. }
Procedure ReadLfmObjects(Const Path: String; Objects: TStringList);
Var
  Lines: TStringList;
  I, Colon, NameAt: Integer;
  Line, Name, ClassName: String;
Begin
  Lines := TStringList.Create;
  Try
    Lines.LoadFromFile(Path);
    For I := 0 To Lines.Count - 1 Do
      Begin
        Line := Trim(Lines[I]);
        If Pos('object ', Line) <> 1 Then
          Continue;
        Colon := Pos(':', Line);
        NameAt := 8;
        If (Colon < NameAt) Or (Copy(Line, 1, 7) <> 'object ') Then
          Continue;
        Name := Trim(Copy(Line, NameAt, Colon - NameAt));
        ClassName := Trim(Copy(Line, Colon + 1, MaxInt));
        If ClassName = 'TAssistantMonitorForm' Then
          Continue;
        AddMember(Objects, Name, ClassName);
      End;
  Finally
    Lines.Free;
  End;
End;

Procedure CollectComponents(Owner: TComponent; Found: TStringList);
Var
  I: Integer;
  Child: TComponent;
Begin
  For I := 0 To Owner.ComponentCount - 1 Do
    Begin
      Child := Owner.Components[I];
      If Child.Name <> '' Then
        AddMember(Found, Child.Name, Child.ClassName);
      CollectComponents(Child, Found);
    End;
End;

Procedure CompareLists(Const Title: String; Left, Right: TStringList);
Var
  I: Integer;
  Name: String;
Begin
  Check(Title + ' count', Left.Count = Right.Count);
  For I := 0 To Left.Count - 1 Do
    Begin
      Name := Left.Names[I];
      Check(Title + ' ' + Name, Right.Values[Name] = Left.Values[Name]);
    End;
End;

Type
  TFeedbackForm = Class(TAssistantMonitorForm)
  Public
    FailGeneration: Boolean;
    Function ListenerRunning: Boolean; Override;
    Function GeneratePairCode(Out Code: String): Boolean; Override;
  End;

Function TFeedbackForm.ListenerRunning: Boolean;
Begin
  Result := True;
End;

Function TFeedbackForm.GeneratePairCode(Out Code: String): Boolean;
Begin
  Code := '';
  Result := Not FailGeneration And Inherited GeneratePairCode(Code);
End;

Procedure TestPairFeedback;
Var
  Form: TFeedbackForm;
  Feedback, Status, Code: String;
Begin
  BeginMonitorPairFixture(True);
  Try
    Form := TFeedbackForm.Create(Nil);
    Try
      Status := Form.StatusMemo.Text;
      Form.FailGeneration := True;
      Form.PairAction.Execute;
      Feedback := Form.FeedbackLabel.Caption;
      Check('generation failure is visible', Pos('Could not generate', Feedback) = 1);
      NoteMonitorPulseAnswered('192.0.2.1', 'test', 100);
      Form.StatusTimerTimer(Nil);
      Check('first client shown', Pos('192.0.2.1', Form.LinkLabel.Caption) > 0);
      NoteMonitorPulseAnswered('192.0.2.2', 'test', 200);
      Form.StatusTimerTimer(Nil);
      Check('second client shown', Pos('192.0.2.2', Form.LinkLabel.Caption) > 0);
      Check('failure persists across refresh', Form.FeedbackLabel.Caption = Feedback);
      Check('listener status stays independent', Form.StatusMemo.Text = Status);
      Form.FailGeneration := False;
      Form.PairAction.Execute;
      Feedback := Form.FeedbackLabel.Caption;
      Code := Form.PairCodeEdit.Text;
      Check('retry replaces failure', Pos('Pairing code ready', Feedback) = 1);
      Check('generated code shown', (Code <> '') And (Code = MonitorPairCodeText));
      Form.StatusTimerTimer(Nil);
      Form.StatusTimerTimer(Nil);
      Check('success survives refresh', (Form.FeedbackLabel.Caption = Feedback) And (Form.PairCodeEdit.Text = Code));
      ExpireMonitorPairCode;
      Form.StatusTimerTimer(Nil);
      Check('expired code no longer advertised', (Form.FeedbackLabel.Caption = '') And (Form.PairCodeEdit.Text <> Code));
    Finally
      Form.Free;
    End;
  Finally
    EndMonitorPairFixture;
  End;
End;

Procedure TestFingerprintRefresh(Form: TAssistantMonitorForm);
Var
  InitialCaption, Expected, Fingerprint, ErrorText, KeyPath: String;
Begin
  InitialCaption := Form.FingerprintLabel.Caption;
  KeyPath := MonitorKeyFile;
  If Not MonitorHostFingerprint(Fingerprint, ErrorText) Then
    Begin
      Check('initial host identity available: ' + ErrorText, False);
      Exit;
    End;
  Check('initial fingerprint matches certificate', InitialCaption = 'Fingerprint  ' + MonitorFingerprintText(Fingerprint));
  Form.StatusTimerTimer(Nil);
  Check('unchanged identity stays visible', Form.FingerprintLabel.Caption = InitialCaption);
  Check('temporarily remove key', RenameFile(KeyPath, KeyPath + '.saved'));
  Form.StatusTimerTimer(Nil);
  Check('incomplete identity hides cached fingerprint', Form.FingerprintLabel.Caption <> InitialCaption);
  Check('restore key', RenameFile(KeyPath + '.saved', KeyPath));
  Form.StatusTimerTimer(Nil);
  Check('retry restores fingerprint on next tick', Form.FingerprintLabel.Caption = InitialCaption);
  { Rotate both files inside the isolated settings directory. }
  Check('remove old identity', DeleteFile(MonitorCertificateFile) And DeleteFile(KeyPath));
  Check('mint replacement identity', MonitorHostFingerprint(Fingerprint, ErrorText));
  Expected := 'Fingerprint  ' + MonitorFingerprintText(Fingerprint);
  Form.StatusTimerTimer(Nil);
  Check('changed identity appears on first tick', (Expected <> InitialCaption) And (Form.FingerprintLabel.Caption = Expected));
  AdvanceMonitorCommandGeneration;
  Form.StatusTimerTimer(Nil);
  Check('listener restart retains correct fingerprint', Form.FingerprintLabel.Caption = Expected);
End;

Procedure TestStreamedFields;
Const
  Kept: Array[0..7] Of String = (
    'AddressEdit', 'PortEdit', 'PairCodeEdit', 'RequirePairCodeCheck', 'RemoteApprovalCheck',
    'EndpointLabel', 'FingerprintLabel', 'FeedbackLabel');
Var
  Root, TempRoot: String;
  Fields, Objects, Streamed: TStringList;
  Form: TAssistantMonitorForm;
  I: Integer;
Begin
  Root := RepositoryRoot;
  Check('repository root', Root <> '');
  If Root = '' Then
    Exit;
  Fields := TStringList.Create;
  Objects := TStringList.Create;
  Streamed := TStringList.Create;
  Form := Nil;
  TempRoot := '';
  Try
    ForceDirectories(IncludeTrailingPathDelimiter(Root) + 'Temporary');
    TempRoot := GetTempFileName(IncludeTrailingPathDelimiter(Root) + 'Temporary', 'monitor-form-');
    DeleteFile(TempRoot);
    If Not CreateDir(TempRoot) Then
      Raise Exception.Create('Could not create the settings directory.');
    ReadPascalFields(FormPath(Root, 'pas'), Fields);
    ReadLfmObjects(FormPath(Root, 'lfm'), Objects);
    Check('fields were read', Fields.Count > 0);
    CompareLists('pas field matches lfm object', Fields, Objects);
    CompareLists('lfm object matches pas field', Objects, Fields);
    For I := 0 To High(Kept) Do
      Check('kept ' + Kept[I], (Fields.Values[Kept[I]] <> '') And (Objects.Values[Kept[I]] = Fields.Values[Kept[I]]));
    SetWorkflowSettingsDirectory(TempRoot);
    Application.Initialize;
    Form := TAssistantMonitorForm.Create(Nil);
    CollectComponents(Form, Streamed);
    CompareLists('streamed component matches lfm object', Streamed, Objects);
    CompareLists('lfm object matches streamed component', Objects, Streamed);
    Check('endpoint is shown', Form.EndpointLabel.Caption <> '');
    Check('fingerprint is shown', Pos('Fingerprint', Form.FingerprintLabel.Caption) = 1);
    Check('listener status is the server, not a frame counter',
      (Pos('Listener ', Form.StatusMemo.Text) = 1) And (Pos('Frames sent', Form.StatusMemo.Text) = 0) And
      (Pos('Seconds since frame', Form.StatusMemo.Text) = 0));
    Check('pairing code control is present', Form.PairCodeEdit.Text <> '');
    Check('pairing code is not required by default', Not Form.RequirePairCodeCheck.Checked);
    TestFingerprintRefresh(Form);
    TestPairFeedback;
  Finally
    Form.Free;
    SetWorkflowSettingsDirectory('');
    If TempRoot <> '' Then
      DeleteDirectory(TempRoot, False, True);
    Streamed.Free;
    Objects.Free;
    Fields.Free;
  End;
End;

Begin
  FailCount := 0;
  Try
    TestStreamedFields;
  Except
    On E: Exception Do
      Begin
        WriteLn('FAIL exception ', E.ClassName, ': ', E.Message);
        Inc(FailCount);
      End;
  End;
  If FailCount = 0 Then
    WriteLn('AssistantMonitorFormLoadTest passed')
  Else
    Begin
      WriteLn(FailCount, ' check(s) failed');
      Halt(1);
    End;
End.
