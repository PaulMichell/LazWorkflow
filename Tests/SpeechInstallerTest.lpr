Program SpeechInstallerTest;

{ Installing the Vosk library and model (c) 2026 Michell Computing.

  Uses small archives that it makes itself, and no network. With LAZ_TEST_SPEECH_DOWNLOAD=1 it also installs the real files
  from their publishers into a scratch folder, which needs a network and about 200 MB of disk. The option --download does the
  same, and a folder after it is used instead and kept, so that SpeechEngineVoskTest and SpeechCaptureTest can use the files. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Classes, SysUtils, zipper, fpsha256, fphashutils, SpeechEngineVosk, SpeechInstaller;

Const
  LibraryAddress = 'https://example.invalid/library.zip';
  ModelAddress = 'https://example.invalid/model.zip';
  LinkName = 'vosk-test/link';
  ModelFiles: Array[0..4] Of String = ('am/final.mdl', 'conf/mfcc.conf', 'conf/model.conf', 'graph/HCLr.fst', 'graph/Gr.fst');

Type
  TFakeFault = (ffNone, ffDamage, ffOversize, ffShort, ffFail, ffWait, ffAddLibrary);

  TRecorder = Class
    DoneCount, ProgressCount: Integer;
    CancelOn: String; { cancels when the status contains this }
    OffMainThread: Boolean;
    LastStatus: String;
    Procedure Progress(Sender: TObject);
    Procedure Done(Sender: TObject);
  End;

  TRunResult = Record
    Outcome: TSpeechInstallOutcome;
    Reason: String;
  End;

Var
  FailureCount: Integer;
  Scratch, SpeechFolder: String;
  LibraryArchive, ModelArchive: TBytes;
  { What the fake download does, and to which address. Set only while no installer runs. }
  Fault: TFakeFault;
  FaultAddress: String;
  FetchCount: LongInt;
  Waiting: LongInt;

Procedure Check(Const Note: String; Passed: Boolean);
Begin
  If Passed Then
    WriteLn('ok   ', Note)
  Else
    Begin
      WriteLn('FAIL ', Note);
      Inc(FailureCount);
    End;
End;

Procedure TRecorder.Progress(Sender: TObject);
Begin
  Inc(ProgressCount);
  If GetCurrentThreadId <> MainThreadID Then
    OffMainThread := True;
  LastStatus := TSpeechInstaller(Sender).StatusText;
  If (CancelOn <> '') And (Pos(CancelOn, LastStatus) > 0) Then
    TSpeechInstaller(Sender).Terminate;
End;

Procedure TRecorder.Done(Sender: TObject);
Begin
  Inc(DoneCount);
  If GetCurrentThreadId <> MainThreadID Then
    OffMainThread := True;
End;

Procedure FakeDownload(Const WebAddress: String; Target: TStream);
Const
  Extra: Array[0..3] Of Byte = (1, 2, 3, 4);
Var
  Data: TBytes;
  Applied: TFakeFault;
  Half: Integer;
Begin
  InterlockedIncrement(FetchCount);
  If WebAddress = LibraryAddress Then
    Data := Copy(LibraryArchive)
  Else If WebAddress = ModelAddress Then
    Data := Copy(ModelArchive)
  Else
    Raise Exception.Create('unknown address');
  Applied := ffNone;
  If WebAddress = FaultAddress Then
    Applied := Fault;
  Half := Length(Data) Div 2;
  If Applied = ffDamage Then
    Data[Half] := Data[Half] Xor $FF;
  Target.WriteBuffer(Data[0], Half);
  Case Applied Of
    ffFail: Raise Exception.Create('the line went dead');
    ffShort: Exit;
    ffWait:
      Begin
        InterlockedIncrement(Waiting);
        { Only a cancel ends this: an empty write is where it is noticed. }
        While True Do
          Begin
            Sleep(5);
            Target.Write(Data[0], 0);
          End;
      End;
  Else
    { The other faults come later, or do not concern the transfer. }
  End;
  Target.WriteBuffer(Data[Half], Length(Data) - Half);
  If Applied = ffOversize Then
    Target.WriteBuffer(Extra, SizeOf(Extra));
  If Applied = ffAddLibrary Then
    FileClose(FileCreate(SpeechFolder + PathDelim + 'libvosk.so'));
End;

Procedure MakeFile(Const FileName, Content: String);
Var
  Stream: TFileStream;
Begin
  ForceDirectories(ExtractFilePath(FileName));
  Stream := TFileStream.Create(FileName, fmCreate);
  Try
    If Content <> '' Then
      Stream.WriteBuffer(Content[1], Length(Content));
  Finally
    Stream.Free;
  End;
End;

{ Names and contents in pairs. }
Function MakeArchive(Const Items: Array Of String): TBytes;
Var
  Archive: TZipper;
  Sources: TList;
  Output: TMemoryStream;
  Source: TStringStream;
  Entry: TZipFileEntry;
  Index: Integer;
Begin
  Result := Nil;
  Archive := TZipper.Create;
  Sources := TList.Create;
  Output := TMemoryStream.Create;
  Try
    For Index := 0 To Length(Items) Div 2 - 1 Do
      Begin
        Source := TStringStream.Create(Items[Index * 2 + 1]);
        Sources.Add(Source);
        Entry := Archive.Entries.AddFileEntry(Source, Items[Index * 2]);
        { A symbolic link, whose content is where it leads. }
        If Items[Index * 2] = LinkName Then
          Begin
            { The zip writer always names the system that it runs on, and the attributes must suit that. }
            {$IFDEF WINDOWS}
            Entry.Attributes := faSymLink;
            {$ELSE}
            Entry.OS := OS_UNIX;
            Entry.Attributes := UNIX_LINK Or UNIX_RUSR Or UNIX_WUSR;
            {$ENDIF}
          End;
      End;
    Archive.SaveToStream(Output);
    SetLength(Result, Output.Size);
    Move(Output.Memory^, Result[0], Output.Size);
  Finally
    For Index := 0 To Sources.Count - 1 Do
      TObject(Sources[Index]).Free;
    Sources.Free;
    Output.Free;
    Archive.Free;
  End;
End;

Function HashOf(Const Data: TBytes): String;
Var
  Digest: TBytes;
Begin
  Digest := Nil;
  TSHA256.DigestBytes(Data, Digest);
  Result := LowerCase(BytesToHexStr(Digest));
End;

Function LibraryRow: TSpeechDownload;
Begin
  Result := Default(TSpeechDownload);
  Result.Kind := sptLibrary;
  Result.Title := 'Test library';
  Result.WebAddress := LibraryAddress;
  Result.Size := Length(LibraryArchive);
  Result.SHA256 := HashOf(LibraryArchive);
  Result.KeepPath := 'vosk-test/libvosk.so';
  Result.Companions := ['vosk-test/helper.so'];
End;

Function ModelRow: TSpeechDownload;
Begin
  Result := Default(TSpeechDownload);
  Result.Kind := sptModel;
  Result.Title := 'Test model';
  Result.WebAddress := ModelAddress;
  Result.Size := Length(ModelArchive);
  Result.SHA256 := HashOf(ModelArchive);
  Result.KeepPath := 'model-test/';
End;

Function BothRows: TSpeechDownloadArray;
Begin
  Result := Nil;
  SetLength(Result, 2);
  Result[0] := LibraryRow;
  Result[1] := ModelRow;
End;

{ Every file and folder below a folder with its content, for comparing before and after. }
Function Snapshot(Const Folder: String): String;
Var
  Lines: TStringList;

  Procedure Add(Const Prefix: String);
  Var
    Search: TSearchRec;
    Stream: TStringStream;
  Begin
    If FindFirst(Folder + PathDelim + Prefix + AllFilesMask, faAnyFile, Search) <> 0 Then
      Exit;
    Repeat
      If (Search.Name = '.') Or (Search.Name = '..') Then
        Continue;
      If (Search.Attr And faDirectory) <> 0 Then
        Begin
          Lines.Add(Prefix + Search.Name + '/');
          Add(Prefix + Search.Name + PathDelim);
        End
      Else
        Begin
          Stream := TStringStream.Create('');
          Try
            Stream.LoadFromFile(Folder + PathDelim + Prefix + Search.Name);
            Lines.Add(Prefix + Search.Name + '=' + Stream.DataString);
          Finally
            Stream.Free;
          End;
        End;
    Until FindNext(Search) <> 0;
    FindClose(Search);
  End;

Begin
  If Not DirectoryExists(Folder) Then
    Exit('absent');
  Lines := TStringList.Create;
  Try
    Add('');
    Lines.Sort;
    Result := Lines.Text;
  Finally
    Lines.Free;
  End;
End;

Procedure RemoveFolder(Const Folder: String);
Var
  Search: TSearchRec;
Begin
  If FindFirst(Folder + PathDelim + AllFilesMask, faAnyFile Or faSymLink, Search) = 0 Then
    Begin
      Repeat
        If (Search.Name = '.') Or (Search.Name = '..') Then
          Continue;
        If ((Search.Attr And faDirectory) <> 0) And ((Search.Attr And faSymLink) = 0) Then
          RemoveFolder(Folder + PathDelim + Search.Name)
        Else
          DeleteFile(Folder + PathDelim + Search.Name);
      Until FindNext(Search) <> 0;
      FindClose(Search);
    End;
  RemoveDir(Folder);
End;

Procedure ResetFolder;
Begin
  RemoveFolder(SpeechFolder);
  Fault := ffNone;
  FaultAddress := '';
  FetchCount := 0;
  Waiting := 0;
End;

Function Run(Const Rows: TSpeechDownloadArray; Recorder: TRecorder; TimeoutMs: Integer = 20000): TRunResult;
Var
  Installer: TSpeechInstaller;
  StartTick: QWord;
Begin
  Installer := TSpeechInstaller.Create(SpeechFolder, Rows);
  Try
    Installer.OnProgress := @Recorder.Progress;
    Installer.OnDone := @Recorder.Done;
    StartTick := GetTickCount64;
    While (Recorder.DoneCount = 0) And (GetTickCount64 - StartTick < QWord(TimeoutMs)) Do
      CheckSynchronize(5);
    If Recorder.DoneCount = 0 Then
      Check('the installer finished in time', False);
    Result.Outcome := Installer.Outcome;
    Result.Reason := Installer.Reason;
  Finally
    Installer.Free;
  End;
End;

Function RunRows(Const Rows: TSpeechDownloadArray; Const CancelOn: String = ''): TRunResult;
Var
  Recorder: TRecorder;
Begin
  Recorder := TRecorder.Create;
  Try
    Recorder.CancelOn := CancelOn;
    Result := Run(Rows, Recorder);
  Finally
    Recorder.Free;
  End;
End;

{ Runs a failure with an absent folder, and again with one that has a file of the user's. }
Procedure CheckFailure(Const Note: String; NewFault: TFakeFault; Const Address: String; Const Rows: TSpeechDownloadArray;
  Const Expected: String; Const CancelOn: String = '');
Var
  Round: Integer;
  Before: String;
  Got: TRunResult;
Begin
  For Round := 0 To 1 Do
    Begin
      ResetFolder;
      If Round = 1 Then
        MakeFile(SpeechFolder + PathDelim + 'notes.txt', 'mine');
      Before := Snapshot(SpeechFolder);
      Fault := NewFault;
      FaultAddress := Address;
      Got := RunRows(Rows, CancelOn);
      If CancelOn <> '' Then
        Check(Note + ' is reported', (Got.Outcome = sioCancelled) And (Got.Reason = ''))
      Else
        Check(Note + ' is reported', (Got.Outcome = sioFailed) And (Pos(Expected, Got.Reason) > 0));
      If (CancelOn = '') And (Pos(Expected, Got.Reason) = 0) Then
        WriteLn('     reason: ', Got.Reason);
      Check(Note + ' leaves the folder as it was', Snapshot(SpeechFolder) = Before);
    End;
End;

Procedure TestTable;
Var
  Found: TSpeechDownloadArray;
  Row: TSpeechDownload;
  Reason: String;
  Sound: Boolean;
Begin
  Check('Linux x86-64 has a library and a model', FindSpeechDownloads('Linux', 'x86_64', Found, Reason) And (Length(Found) = 2) And
    (Found[0].Kind = sptLibrary) And (Found[1].Kind = sptModel) And (Reason = ''));
  Sound := True;
  For Row In Found Do
    Sound := Sound And (Pos('https://', Row.WebAddress) = 1) And (Length(Row.SHA256) = 64) And (Row.SHA256 = LowerCase(Row.SHA256)) And
      (Row.Size > 0) And (Row.Licence <> '') And (Row.Title <> '');
  Check('every row is complete', Sound);
  Check('an unsupported platform is refused', (Not FindSpeechDownloads('Plan9', 'mips', Found, Reason)) And (Found = Nil));
  Check('and is named in the reason', (Pos('not available', Reason) > 0) And (Pos('Plan9', Reason) > 0) And (Pos('mips', Reason) > 0));
  Check('another processor is refused', Not FindSpeechDownloads('Linux', 'aarch64', Found, Reason));
  Check('64-bit Windows has Vosk with its runtime files, PortAudio and a model', FindSpeechDownloads('Win64', 'x86_64', Found, Reason) And
    (Length(Found) = 3) And (Found[0].Kind = sptLibrary) And (Length(Found[0].Companions) = 3) And (Found[1].Kind = sptCapture) And
    (Found[2].Kind = sptModel));
End;

Procedure TestRedirects;
Const
  Source = 'https://example.invalid/a/b.zip';
Var
  Resolved: String;
Begin
  Check('a redirect to HTTPS', ResolveSpeechRedirect(Source, 'https://other.invalid/c.zip', Resolved) And
    (Resolved = 'https://other.invalid/c.zip'));
  Check('a relative redirect', ResolveSpeechRedirect(Source, '/c.zip', Resolved) And (Resolved = 'https://example.invalid/c.zip'));
  Check('a redirect to HTTP is refused', Not ResolveSpeechRedirect(Source, 'http://other.invalid/c.zip', Resolved));
  Check('a redirect to a file is refused', Not ResolveSpeechRedirect(Source, 'file:///etc/passwd', Resolved));
End;

Procedure TestSuccess;
Var
  Recorder: TRecorder;
  Got: TRunResult;
  FoundFolder, Reason, Before: String;
Begin
  ResetFolder;
  Recorder := TRecorder.Create;
  Try
    Got := Run(BothRows, Recorder);
    Check('both parts are installed', (Got.Outcome = sioInstalled) And (Got.Reason = '') And (FetchCount = 2));
    If Got.Reason <> '' Then
      WriteLn('     reason: ', Got.Reason);
    Check('progress was reported', (Recorder.ProgressCount > 0) And (Pos('Test model', Recorder.LastStatus) > 0));
    Check('events came once and on the main thread', (Recorder.DoneCount = 1) And Not Recorder.OffMainThread);
  Finally
    Recorder.Free;
  End;
  Before := Snapshot(SpeechFolder);
  Check('the library is in the speech folder', Pos('libvosk.so=library' + LineEnding, Before) > 0);
  Check('its companion is beside it', Pos('helper.so=helper' + LineEnding, Before) = 1);
  Check('nothing else is', (Pos('vosk_api.h', Before) = 0) And (Pos('.installing', Before) = 0) And (Pos('.zip', Before) = 0));
  Check('Vosk finds the model', FindVoskModel('', SpeechFolder, FoundFolder, Reason) And
    (FoundFolder = SpeechFolder + PathDelim + 'model-test'));
  FetchCount := 0;
  Got := RunRows(BothRows);
  Check('a second run downloads nothing', (Got.Outcome = sioInstalled) And (FetchCount = 0) And (Snapshot(SpeechFolder) = Before));
End;

Procedure TestPresentParts;
Var
  Got: TRunResult;
  Missing: TSpeechDownloadArray;
  LibraryName, Before: String;
Begin
  ResetFolder;
  LibraryName := SpeechFolder + PathDelim + 'libvosk.so';
  MakeFile(LibraryName, 'older');
  Missing := MissingSpeechDownloads(SpeechFolder, BothRows);
  Check('only the model is missing', (Length(Missing) = 1) And (Missing[0].Kind = sptModel));
  Got := RunRows(BothRows);
  Check('an older library is kept', (Got.Outcome = sioInstalled) And (FetchCount = 1) And
    (Pos('libvosk.so=older' + LineEnding, Snapshot(SpeechFolder)) > 0) And DirectoryExists(SpeechFolder + PathDelim + 'model-test'));

  ResetFolder;
  { Not complete, but another model beside it would make two. }
  MakeFile(SpeechFolder + PathDelim + SetDirSeparators('my-model/am/final.mdl'), 'mine');
  Got := RunRows(BothRows);
  Check('another model is kept and none is added', (Got.Outcome = sioInstalled) And (FetchCount = 1) And FileExists(LibraryName) And
    Not DirectoryExists(SpeechFolder + PathDelim + 'model-test'));

  ResetFolder;
  MakeFile(SpeechFolder + PathDelim + SetDirSeparators('model-test/readme'), 'mine');
  Before := Snapshot(SpeechFolder);
  Got := RunRows(BothRows);
  Check('a folder in the way stops it before any download', (Got.Outcome = sioFailed) And (FetchCount = 0) And
    (Pos('Remove or rename it', Got.Reason) > 0) And (Snapshot(SpeechFolder) = Before));

  ResetFolder;
  Fault := ffAddLibrary;
  FaultAddress := ModelAddress;
  Got := RunRows(BothRows);
  Check('a library that appears meanwhile is not replaced', (Got.Outcome = sioFailed) And (Pos('has changed', Got.Reason) > 0) And
    (Snapshot(SpeechFolder) = 'libvosk.so=' + LineEnding));
End;

Procedure TestRollback;
Var
  Rows: TSpeechDownloadArray;
  Swapped: TSpeechDownload;
  Got: TRunResult;
Begin
  ResetFolder;
  MakeFile(SpeechFolder + PathDelim + 'helper.so', 'mine');
  Got := RunRows(BothRows);
  Check('a companion in the way stops it before any download', (Got.Outcome = sioFailed) And (FetchCount = 0) And
    (Pos('Remove or rename it', Got.Reason) > 0) And (Snapshot(SpeechFolder) = 'helper.so=mine' + LineEnding));

  { The model moves first, then the library cannot, because it appeared during the last download. }
  ResetFolder;
  Rows := BothRows;
  Swapped := Rows[0];
  Rows[0] := Rows[1];
  Rows[1] := Swapped;
  Fault := ffAddLibrary;
  FaultAddress := LibraryAddress;
  Got := RunRows(Rows);
  Check('a part that was already moved is taken back', (Got.Outcome = sioFailed) And
    (Snapshot(SpeechFolder) = 'libvosk.so=' + LineEnding));
End;

Procedure TestFailures;
Const
  UnsafeNames: Array[0..5] Of String = ('../escaped.txt', '/escaped.txt', 'vosk-test/../../escaped.txt', '..\escaped.txt', 'C:escaped.txt',
    LinkName);
Var
  SavedArchive: TBytes;
  UnsafeName: String;
  Rows: TSpeechDownloadArray;
Begin
  CheckFailure('a wrong hash', ffDamage, LibraryAddress, BothRows, 'SHA-256');
  CheckFailure('a wrong hash of the second part', ffDamage, ModelAddress, BothRows, 'SHA-256');
  CheckFailure('an oversized download', ffOversize, ModelAddress, BothRows, 'larger than expected');
  CheckFailure('a short download', ffShort, ModelAddress, BothRows, 'not complete');
  CheckFailure('a failed download', ffFail, ModelAddress, BothRows, 'the line went dead');
  CheckFailure('a cancel during the download', ffWait, ModelAddress, BothRows, '', 'Downloading Test model');
  CheckFailure('a cancel after the first part', ffNone, '', BothRows, '', 'Checking Test library');

  SavedArchive := LibraryArchive;
  For UnsafeName In UnsafeNames Do
    Begin
      LibraryArchive := MakeArchive(['vosk-test/libvosk.so', 'library', UnsafeName, 'bad']);
      CheckFailure('the unsafe entry ' + UnsafeName, ffNone, '', BothRows, 'unsafe entry');
    End;
  Check('no entry escaped', Not (FileExists(Scratch + 'escaped.txt') Or FileExists('/escaped.txt')));
  LibraryArchive := MakeArchive(['vosk-test/other.txt', 'x']);
  CheckFailure('an archive without the library', ffNone, '', BothRows, 'expected files');
  LibraryArchive := MakeArchive(['vosk-test/libvosk.so', 'library']);
  CheckFailure('an archive without a companion', ffNone, '', BothRows, 'expected files');
  LibraryArchive := TEncoding.UTF8.GetBytes('this is not an archive');
  CheckFailure('a file that is not an archive', ffNone, '', BothRows, 'could not be unpacked');
  LibraryArchive := SavedArchive;

  Rows := BothRows;
  SpeechFolder := '';
  Check('no speech folder is refused', RunRows(Rows).Outcome = sioFailed);
  SpeechFolder := Scratch + 'speech';
End;

{ What closing Settings does: cancel, then free without waiting for an event. }
Procedure TestFreeWhileRunning;
Var
  Installer: TSpeechInstaller;
  Recorder: TRecorder;
  StartTick: QWord;
Begin
  ResetFolder;
  Fault := ffWait;
  FaultAddress := LibraryAddress;
  Recorder := TRecorder.Create;
  Try
    Installer := TSpeechInstaller.Create(SpeechFolder, BothRows);
    Installer.OnProgress := @Recorder.Progress;
    Installer.OnDone := @Recorder.Done;
    StartTick := GetTickCount64;
    While (InterlockedCompareExchange(Waiting, 0, 0) = 0) And (GetTickCount64 - StartTick < 20000) Do
      Sleep(5);
    Installer.Free;
    CheckSynchronize(20);
    Check('freeing it cancels and sends no event', (Recorder.DoneCount = 0) And (Recorder.ProgressCount = 0));
    Check('and leaves no folder', Snapshot(SpeechFolder) = 'absent');
  Finally
    Recorder.Free;
  End;
End;

Procedure TestRealDownload;
Var
  Found: TSpeechDownloadArray;
  Got: TRunResult;
  Recorder: TRecorder;
  FoundFolder, Reason: String;
Begin
  ResetFolder;
  If ParamStr(2) <> '' Then
    SpeechFolder := ExpandFileName(ParamStr(2));
  SpeechDownloadRoutine := @DownloadSpeechFile;
  Recorder := TRecorder.Create;
  Try
    Check('this platform has downloads', FindSpeechDownloads(Found, Reason));
    Got := Run(Found, Recorder, 600000);
    Check('the real files are installed', Got.Outcome = sioInstalled);
    WriteLn('     ', Recorder.ProgressCount, ' progress events; reason: ', Got.Reason);
    Check('the real library is there', FileExists(SpeechFolder + PathDelim + ExtractFileName(Found[0].KeepPath)));
    Check('nothing is missing', Length(MissingSpeechDownloads(SpeechFolder, Found)) = 0);
    Check('the real model is complete', FindVoskModel('', SpeechFolder, FoundFolder, Reason));
  Finally
    Recorder.Free;
  End;
End;

Var
  Guid: TGuid;
  Items: Array Of String;
  Index: Integer;
Begin
  CreateGUID(Guid);
  Scratch := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-speech-installer-' + GUIDToString(Guid) + PathDelim;
  ForceDirectories(Scratch);
  SpeechFolder := Scratch + 'speech';
  LibraryArchive := MakeArchive(['vosk-test/vosk_api.h', 'header', 'vosk-test/libvosk.so', 'library', 'vosk-test/helper.so', 'helper']);
  Items := Nil;
  SetLength(Items, Length(ModelFiles) * 2);
  For Index := 0 To High(ModelFiles) Do
    Begin
      Items[Index * 2] := 'model-test/' + ModelFiles[Index];
      Items[Index * 2 + 1] := 'content of ' + ModelFiles[Index];
    End;
  ModelArchive := MakeArchive(Items);
  SpeechDownloadRoutine := @FakeDownload;
  Try
    TestTable;
    TestRedirects;
    TestSuccess;
    TestPresentParts;
    TestRollback;
    TestFailures;
    TestFreeWhileRunning;
    If (GetEnvironmentVariable('LAZ_TEST_SPEECH_DOWNLOAD') = '1') Or (ParamStr(1) = '--download') Then
      TestRealDownload;
  Finally
    RemoveFolder(ExcludeTrailingPathDelimiter(Scratch));
  End;
  If FailureCount > 0 Then
    Begin
      WriteLn(FailureCount, ' failures');
      Halt(1);
    End;
  WriteLn('ok   speech installer');
End.
