Program SpeechInstallerTest;

{ Installing the speech libraries and models (c) 2026 Michell Computing.

  Uses small archives that it makes itself, and no network. With LAZ_TEST_SPEECH_DOWNLOAD=1 it also installs the real libraries and
  the smallest models from their publishers into a scratch folder, which needs a network and about 350 MB of disk. With
  LAZ_TEST_SPEECH_DOWNLOAD=all it installs every file, which needs about 3 GB. Any other value installs the files whose title holds it,
  such as whisper. The option --download does the same as 1, and a folder after it is used instead and kept, so that
  SpeechEngineVoskTest and SpeechCaptureTest can use the files. An argument after the folder takes the place of the variable. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Classes, SysUtils, zipper, zstream, libtar, fpsha256, fphashutils, SpeechEngine, SpeechEngineVosk, SpeechDownloads, SpeechInstaller;

Const
  PackedAddress = 'https://example.invalid/packed.tar.gz';
  FirstFileAddress = 'https://example.invalid/first.onnx';
  SecondFileAddress = 'https://example.invalid/second.txt';
  FirstFileText = 'first file';
  SecondFileText = 'second';
  LibraryAddress = 'https://example.invalid/library.zip';
  ModelAddress = 'https://example.invalid/model.zip';
  LinkName = 'vosk-test/link';
  ModelFiles: Array[0..4] Of String = ('am/final.mdl', 'conf/mfcc.conf', 'conf/model.conf', 'graph/HCLr.fst', 'graph/Gr.fst');

Type
  TFakeFault = (ffNone, ffDamage, ffOversize, ffShort, ffFail, ffFailOnce, ffWait, ffAddLibrary);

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
  LibraryArchive, ModelArchive, PackedArchive: TBytes;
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
  Else If WebAddress = PackedAddress Then
    Data := Copy(PackedArchive)
  Else If WebAddress = FirstFileAddress Then
    Data := TEncoding.UTF8.GetBytes(FirstFileText)
  Else If WebAddress = SecondFileAddress Then
    Data := TEncoding.UTF8.GetBytes(SecondFileText)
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
    ffFailOnce:
      Begin
        { Only this thread uses the fault now, and the test waits for it. }
        Fault := ffNone;
        Raise Exception.Create('the line went dead');
      End;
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
    Result := StringReplace(Lines.Text, PathDelim, '/', [rfReplaceAll]);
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

{ Everything that can be chosen on the Speech page can be installed on this system. }
Procedure CheckPlatform(Const TargetSystem: String; Const TargetProcessor: String = 'x86_64');
Var
  Found: TSpeechDownloadArray;
  Row: TSpeechDownload;
  Reason, Names: String;
  Sound: Boolean;
  Corrector: TSpeechCorrectorKind;
  LibraryCount: Integer;
Begin
  Check(TargetSystem + ' ' + TargetProcessor + ' has downloads', FindSpeechDownloads(TargetSystem, TargetProcessor, Found, Reason) And
    (Length(Found) > 0) And (Reason = ''));
  For Corrector In TSpeechCorrectorKind Do
    Begin
      LibraryCount := 0;
      Names := '|';
      For Row In Found Do
        If (Row.Corrector = Corrector) And (Row.Kind = sptLibrary) Then
          Inc(LibraryCount)
        Else If (Row.Corrector = Corrector) And (Pos('|' + InstalledSpeechName(Row) + '|', Names) = 0) Then
          Names := Names + InstalledSpeechName(Row) + '|';
      WriteLn('     ', Corrector, ': ', Names);
      Check('one library and a choice of models', (LibraryCount = 1) And (Length(Names.Split(['|'])) >= 4));
    End;
  Sound := True;
  For Row In Found Do
    Sound := Sound And (Pos('https://', Row.WebAddress) = 1) And (Length(Row.SHA256) = 64) And (Row.SHA256 = LowerCase(Row.SHA256)) And
      (Row.Size > 0) And (Row.Licence <> '') And (Row.Title <> '') And (InstalledSpeechName(Row) <> '') And
      ((Row.Kind <> sptModel) Or (Row.Choice <> ''));
  Check('every row is complete', Sound);
End;

{ The files have the names that SpeechLibrary looks for on macOS. }
Procedure CheckMac(Const TargetProcessor: String);
Var
  Found: TSpeechDownloadArray;
  Row: TSpeechDownload;
  Reason, Names: String;
Begin
  CheckPlatform('Darwin', TargetProcessor);
  FindSpeechDownloads('Darwin', TargetProcessor, Found, Reason);
  Names := '|';
  For Row In Found Do
    If Row.Kind <> sptModel Then
      Names := Names + InstalledSpeechName(Row) + ':' + Row.KeepNames + '|';
  Check('Vosk and PortAudio, by the names that are looked for', (Pos('|libvosk.dylib:|', Names) > 0) And
    (Pos('|libportaudio.dylib:|', Names) > 0));
  Check('sherpa-onnx, with the ONNX Runtime beside it',
    Pos('|sherpa-onnx:libsherpa-onnx-c-api.dylib libonnxruntime.dylib|', Names) > 0);
  Check('whisper.cpp', Pos('|whisper.cpp:libwhisper.1.dylib|', Names) > 0);
End;

Procedure TestTable;
Var
  Found: TSpeechDownloadArray;
  Row: TSpeechDownload;
  Reason: String;
  CompanionCount, CaptureCount: Integer;
Begin
  CheckPlatform('Linux');
  CheckPlatform('Win64');
  CompanionCount := 0;
  CaptureCount := 0;
  { Found holds the rows of Windows again. }
  FindSpeechDownloads('Win64', 'x86_64', Found, Reason);
  For Row In Found Do
    Begin
      Inc(CompanionCount, Length(Row.Companions));
      If Row.Kind = sptCapture Then
        Inc(CaptureCount);
    End;
  Check('64-bit Windows also has PortAudio and the runtime files of Vosk', (CaptureCount = 1) And (CompanionCount = 3));
  CheckMac('x86_64');
  CheckMac('aarch64');
  Check('an unsupported platform is refused', (Not FindSpeechDownloads('Plan9', 'mips', Found, Reason)) And (Found = Nil));
  Check('and is named in the reason', (Pos('not available', Reason) > 0) And (Pos('Plan9', Reason) > 0) And (Pos('mips', Reason) > 0));
  Check('another processor is refused', Not FindSpeechDownloads('Linux', 'aarch64', Found, Reason));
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
  ResetFolder;
  Fault := ffFailOnce;
  FaultAddress := ModelAddress;
  Got := RunRows(BothRows);
  Check('a lost connection is tried again', (Got.Outcome = sioInstalled) And (FetchCount = 3) And (Snapshot(SpeechFolder) = Before));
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
  MakeFile(SpeechFolder + PathDelim + SetDirSeparators('my-model/am/final.mdl'), 'mine');
  Got := RunRows(BothRows);
  Check('another model is kept beside the new one', (Got.Outcome = sioInstalled) And (FetchCount = 2) And FileExists(LibraryName) And
    (Length(ListVoskModels(SpeechFolder)) = 2) And (ListVoskModels(SpeechFolder)[0] = 'model-test'));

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
  UnsafeNames: Array[0..4] Of String = ('../escaped.txt', '/escaped.txt', 'vosk-test/../../escaped.txt', '..\escaped.txt', 'C:escaped.txt');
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

{ Names and contents in pairs. A content that starts with > is a link to what follows. }
Function MakePacked(Const Items: Array Of String): TBytes;
Var
  Tar, Content: TMemoryStream;
  Writer: TTarWriter;
  Compressor: TGZFileStream;
  Stream: TFileStream;
  Index: Integer;
Begin
  Result := Nil;
  Tar := TMemoryStream.Create;
  Try
    Writer := TTarWriter.Create(Tar);
    Try
      For Index := 0 To Length(Items) Div 2 - 1 Do
        If Items[Index * 2 + 1].StartsWith('>') Then
          Writer.AddSymbolicLink(Items[Index * 2], Copy(Items[Index * 2 + 1], 2, MaxInt), Now)
        Else
          Begin
            Content := TMemoryStream.Create;
            Try
              Content.WriteBuffer(Items[Index * 2 + 1][1], Length(Items[Index * 2 + 1]));
              Content.Position := 0;
              Writer.AddStream(Content, Items[Index * 2], Now);
            Finally
              Content.Free;
            End;
          End;
      Writer.Finalize;
    Finally
      Writer.Free;
    End;
    Compressor := TGZFileStream.Create(Scratch + 'packed', gzOpenWrite);
    Try
      Compressor.WriteBuffer(Tar.Memory^, Tar.Size);
    Finally
      Compressor.Free;
    End;
  Finally
    Tar.Free;
  End;
  Stream := TFileStream.Create(Scratch + 'packed', fmOpenRead);
  Try
    SetLength(Result, Stream.Size);
    Stream.ReadBuffer(Result[0], Length(Result));
  Finally
    Stream.Free;
  End;
  DeleteFile(Scratch + 'packed');
End;

Function PackedRow: TSpeechDownloadArray;
Begin
  Result := Nil;
  SetLength(Result, 1);
  Result[0].Corrector := scoWhisper;
  Result[0].Packing := sapTarGz;
  Result[0].Title := 'Packed library';
  Result[0].InstallName := 'packed.cpp';
  Result[0].WebAddress := PackedAddress;
  Result[0].Size := Length(PackedArchive);
  Result[0].SHA256 := HashOf(PackedArchive);
  Result[0].KeepPath := 'pack/';
  Result[0].KeepNames := 'libmain.so.1 libcpu-*.so';
End;

Procedure TestPacked;
Const
  Main = 'pack/libmain.so.1.2';
Var
  Got: TRunResult;
Begin
  ResetFolder;
  PackedArchive := MakePacked(['pack/libmain.so', '>libmain.so.1', 'pack/libmain.so.1', '>libmain.so.1.2', 'pack/tool', 'tool', Main, 'main',
    'pack/libcpu-a.so', 'cpu a', 'pack/libcpu-b.so', 'cpu b', 'pack/deep/libcpu-c.so', 'deep']);
  Got := RunRows(PackedRow);
  Check('a packed library is installed', (Got.Outcome = sioInstalled) And (Got.Reason = ''));
  If Got.Reason <> '' Then
    WriteLn('     reason: ', Got.Reason);
  Check('with the wanted files only, and links as files', Snapshot(SpeechFolder) = 'packed.cpp/' + LineEnding +
    'packed.cpp/libcpu-a.so=cpu a' + LineEnding + 'packed.cpp/libcpu-b.so=cpu b' + LineEnding + 'packed.cpp/libmain.so.1=main' + LineEnding);
  Check('it is then not missing', MissingSpeechDownloads(SpeechFolder, PackedRow) = Nil);

  PackedArchive := MakePacked([Main, 'main', 'pack/libmain.so.1', '>../../escaped']);
  CheckFailure('a link that leaves the folder', ffNone, '', PackedRow, 'unsafe entry');
  PackedArchive := MakePacked([Main, 'main', 'pack/libmain.so.1', '>/etc/passwd']);
  CheckFailure('a link to the system', ffNone, '', PackedRow, 'unsafe entry');
  PackedArchive := MakePacked([Main, 'main', '../escaped.txt', 'bad']);
  CheckFailure('a packed entry outside the folder', ffNone, '', PackedRow, 'unsafe entry');
  PackedArchive := MakePacked([Main, 'main', 'pack/libmain.so.1', '>absent']);
  CheckFailure('a link that leads nowhere', ffNone, '', PackedRow, 'leads nowhere');
  PackedArchive := MakePacked(['pack/other', 'x']);
  CheckFailure('a packed archive without the library', ffNone, '', PackedRow, 'expected files');
End;

Function FileRows: TSpeechDownloadArray;
Begin
  Result := Nil;
  SetLength(Result, 2);
  Result[0].Corrector := scoSherpa;
  Result[0].Kind := sptModel;
  Result[0].Packing := sapFile;
  Result[0].Title := 'File model';
  Result[0].InstallName := 'file-model';
  Result[0].WebAddress := FirstFileAddress;
  Result[0].Size := Length(FirstFileText);
  Result[0].SHA256 := HashOf(TEncoding.UTF8.GetBytes(FirstFileText));
  Result[0].KeepPath := 'first.onnx';
  Result[1] := Result[0];
  Result[1].WebAddress := SecondFileAddress;
  Result[1].Size := Length(SecondFileText);
  Result[1].SHA256 := HashOf(TEncoding.UTF8.GetBytes(SecondFileText));
  Result[1].KeepPath := 'second.txt';
End;

Procedure TestPlainFiles;
Var
  Rows: TSpeechDownloadArray;
  Got: TRunResult;
Begin
  ResetFolder;
  Got := RunRows(FileRows);
  Check('a model of several files is one folder', (Got.Outcome = sioInstalled) And (FetchCount = 2) And (Snapshot(SpeechFolder) = 'file-model/' +
    LineEnding + 'file-model/first.onnx=' + FirstFileText + LineEnding + 'file-model/second.txt=' + SecondFileText + LineEnding));
  DeleteFile(SpeechFolder + PathDelim + SetDirSeparators('file-model/second.txt'));
  FetchCount := 0;
  Got := RunRows(FileRows);
  Check('an incomplete one is reported, not repaired', (Got.Outcome = sioFailed) And (FetchCount = 0) And (Pos('not complete', Got.Reason) > 0));
  CheckFailure('a wrong hash of a second file', ffDamage, SecondFileAddress, FileRows, 'SHA-256');

  ResetFolder;
  Rows := FileRows;
  SetLength(Rows, 1);
  Rows[0].KeepPath := '';
  Rows[0].InstallName := 'ggml-test.bin';
  Got := RunRows(Rows);
  Check('a model can be one file', (Got.Outcome = sioInstalled) And (Snapshot(SpeechFolder) = 'ggml-test.bin=' + FirstFileText + LineEnding));
End;

{ The archive of whisper.cpp for macOS has links beside the one file that is kept, and that file needs another name. }
Procedure TestLinksAndNewName;
Var
  SavedArchive: TBytes;
  Rows: TSpeechDownloadArray;
  Got: TRunResult;
Begin
  SavedArchive := LibraryArchive;
  LibraryArchive := MakeArchive(['vosk-test/libvosk.so', 'library', LinkName, '/etc/passwd']);
  Rows := BothRows;
  SetLength(Rows, 1);
  Rows[0].Companions := Nil;
  Rows[0].InstallName := 'named';
  Rows[0].KeepNames := 'libnew.so';
  ResetFolder;
  Got := RunRows(Rows);
  Check('one file is installed under a new name, and a link beside it is left out', (Got.Outcome = sioInstalled) And
    (Snapshot(SpeechFolder) = 'named/' + LineEnding + 'named/libnew.so=library' + LineEnding));
  If Got.Reason <> '' Then
    WriteLn('     reason: ', Got.Reason);
  Check('it is then not missing', MissingSpeechDownloads(SpeechFolder, Rows) = Nil);

  Rows[0].KeepPath := LinkName;
  CheckFailure('a link in place of the file', ffNone, '', Rows, 'unsafe entry');
  Rows[0].KeepPath := 'vosk-test/';
  Rows[0].KeepNames := '';
  CheckFailure('a link in a folder that is kept', ffNone, '', Rows, 'unsafe entry');
  LibraryArchive := SavedArchive;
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
  All, Found: TSpeechDownloadArray;
  Row: TSpeechDownload;
  Got: TRunResult;
  Recorder: TRecorder;
  FoundFolder, Reason, ModelName, Wanted: String;
  IsWanted: Boolean;
Begin
  ResetFolder;
  Wanted := LowerCase(ParamStr(3));
  If Wanted = '' Then
    Wanted := LowerCase(GetEnvironmentVariable('LAZ_TEST_SPEECH_DOWNLOAD'));
  If Wanted = '' Then
    Wanted := '1';
  If ParamStr(2) <> '' Then
    SpeechFolder := ExpandFileName(ParamStr(2));
  SpeechDownloadRoutine := @DownloadSpeechFile;
  SpeechRetryDelayMs := 3000;
  Recorder := TRecorder.Create;
  Try
    Check('this platform has downloads', FindSpeechDownloads(All, Reason));
    Found := Nil;
    For Row In All Do
      Begin
        Case Wanted Of
          'all':
            IsWanted := True;
          '1':
            IsWanted := (Row.Kind = sptLibrary) Or ((Row.Size < 60000000) And (Row.Corrector <> scoSherpa));
        Else
          IsWanted := Pos(Wanted, LowerCase(Row.Title)) > 0;
        End;
        If IsWanted Then
          Begin
            SetLength(Found, Length(Found) + 1);
            Found[High(Found)] := Row;
          End;
      End;
    Check('some downloads were chosen', Length(Found) > 0);
    Got := Run(Found, Recorder, 1800000);
    Check('the real files are installed', Got.Outcome = sioInstalled);
    WriteLn('     ', Length(Found), ' files, ', Recorder.ProgressCount, ' progress events; reason: ', Got.Reason);
    Check('nothing is missing afterwards', MissingSpeechDownloads(SpeechFolder, Found) = Nil);
    For ModelName In ListVoskModels(SpeechFolder) Do
      Check(ModelName + ' is complete', FindVoskModel(SpeechFolder + PathDelim + ModelName, SpeechFolder, FoundFolder, Reason));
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
  SpeechRetryDelayMs := 1;
  Try
    TestTable;
    TestRedirects;
    TestSuccess;
    TestPresentParts;
    TestRollback;
    TestFailures;
    TestPacked;
    TestPlainFiles;
    TestLinksAndNewName;
    TestFreeWhileRunning;
    If (GetEnvironmentVariable('LAZ_TEST_SPEECH_DOWNLOAD') <> '') Or (ParamStr(1) = '--download') Then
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
