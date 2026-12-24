Unit SpeechInstaller;

{ Downloads the Vosk library and its model into the speech folder (c) 2026 Michell Computing.

  Every part is downloaded, checked and unpacked in a temporary folder inside the speech folder before any part is moved into
  place. A failure or a cancel therefore leaves the speech folder as it was. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils;

Type
  TSpeechPartKind = (sptLibrary, sptModel);

  TSpeechDownload = Record
    TargetSystem, TargetProcessor: String; { as the compiler names them }
    Kind: TSpeechPartKind;
    Title: String;
    WebAddress: String;
    Size: Int64; { of the archive, in bytes }
    SHA256: String; { of the archive, in lower case }
    Licence: String;
    { The file in the archive to keep or, with / at the end, the folder. It is installed under its own last name. }
    KeepPath: String;
  End;
  TSpeechDownloadArray = Array Of TSpeechDownload;

  { The message is a complete reason for the user. }
  ESpeechInstall = Class(Exception);

  { Fetches one address into Target, on the worker thread, and raises an exception on failure. Target raises one itself on cancel
    or when it receives too much, and the routine must let that through. }
  TSpeechDownloadRoutine = Procedure(Const WebAddress: String; Target: TStream);

  TSpeechInstallOutcome = (sioRunning, sioInstalled, sioCancelled, sioFailed);

  { Installs what is missing. Create it, set its events and free it on the main thread. Terminate cancels without waiting, but a
    stalled network can keep the thread busy until its timeout, so wait for Finished before freeing it. }
  TSpeechInstaller = Class(TThread)
  Private
    Folder, TemporaryFolder: String;
    Downloads: TSpeechDownloadArray;
    DownloadRoutine: TSpeechDownloadRoutine;
    StatusLock: TRTLCriticalSection;
    CurrentStatus: String;
    CurrentTitle: String;
    FOutcome: TSpeechInstallOutcome;
    FReason: String;
    FOnProgress: TNotifyEvent;
    FOnDone: TNotifyEvent;
    Function GetStatusText: String;
    Procedure SetStatus(Const NewStatus: String);
    Procedure DeliverProgress;
    Procedure DeliverDone;
    Procedure CheckCancelled;
    Procedure ReportReceived(ReceivedBytes, ExpectedBytes: Int64);
    Procedure UnpackProgress(Sender: TObject; Const Percent: Double);
    Function StagedPath(Index: Integer): String;
    Function InstalledPath(Index: Integer): String;
    Procedure Fetch(Index: Integer);
    Procedure Unpack(Index: Integer);
    Procedure MoveIntoPlace;
    Procedure Install;
  Protected
    Procedure Execute; Override;
  Public
    /// Starts at once. Parts that are already there are left out.
    Constructor Create(Const SpeechFolder: String; Const NewDownloads: TSpeechDownloadArray);
    Destructor Destroy; Override;
    /// May be read at any time.
    Property StatusText: String Read GetStatusText;
    /// These two are final once OnDone is called.
    Property Outcome: TSpeechInstallOutcome Read FOutcome;
    /// Why it failed, otherwise empty.
    Property Reason: String Read FReason;
    /// Both events are called on the main thread.
    Property OnProgress: TNotifyEvent Read FOnProgress Write FOnProgress;
    Property OnDone: TNotifyEvent Read FOnDone Write FOnDone;
  End;

/// The downloads for a platform. False and a reason when there are none.
Function FindSpeechDownloads(Const TargetSystem, TargetProcessor: String; Out Found: TSpeechDownloadArray; Out Reason: String): Boolean;
/// The same for the platform that this program was built for.
Function FindSpeechDownloads(Out Found: TSpeechDownloadArray; Out Reason: String): Boolean;
/// Those of the downloads whose part is not in the speech folder. Any model there counts, also one that is not complete.
Function MissingSpeechDownloads(Const SpeechFolder: String; Const Downloads: TSpeechDownloadArray): TSpeechDownloadArray;
/// Where a redirect leads, with a relative address completed. False when that is not an HTTPS address.
Function ResolveSpeechRedirect(Const SourceAddress, Location: String; Out Resolved: String): Boolean;
/// Fetches over HTTPS. The certificate is not checked, so the caller must check what was received.
Procedure DownloadSpeechFile(Const WebAddress: String; Target: TStream);

Var
  { What each new installer uses. A test supplies its own. }
  SpeechDownloadRoutine: TSpeechDownloadRoutine = @DownloadSpeechFile;

Implementation

Uses
  fphttpclient, opensslsockets, openssl, URIParser, fpsha256, fphashutils, zipper, SafeFileAccess, SpeechEngineVosk;

Const
  { The publishers list no hashes. We computed these SHA-256 values from the files that we downloaded and tested on 24 December
    2026. They show that a user gets the same files, not that the publisher vouches for them. }
  DownloadTable: Array[0..1] Of TSpeechDownload = (
    (TargetSystem: 'Linux'; TargetProcessor: 'x86_64'; Kind: sptLibrary; Title: 'Vosk 0.3.45';
      WebAddress: 'https://github.com/alphacep/vosk-api/releases/download/v0.3.45/vosk-linux-x86_64-0.3.45.zip';
      Size: 7185065; SHA256: 'bbdc8ed85c43979f6443142889770ea95cbfbc56cffb5c5dcd73afa875c5fbb2';
      Licence: 'Apache 2.0'; KeepPath: 'vosk-linux-x86_64-0.3.45/libvosk.so'),
    (TargetSystem: 'Linux'; TargetProcessor: 'x86_64'; Kind: sptModel; Title: 'vosk-model-small-en-us-0.15';
      WebAddress: 'https://alphacephei.com/vosk/models/vosk-model-small-en-us-0.15.zip';
      Size: 41205931; SHA256: '30f26242c4eb449f948e42cb302dd7a686cb29a3423a8367f99ff41780942498';
      Licence: 'Apache 2.0'; KeepPath: 'vosk-model-small-en-us-0.15/'));

  ConnectTimeoutMs = 15000;
  ReadTimeoutMs = 30000;

Type
  TReceivedEvent = Procedure(ReceivedBytes, ExpectedBytes: Int64) Of Object;

  { Refuses more than the expected size, so that a wrong address cannot fill the disk. }
  TDownloadFile = Class(TFileStream)
  Private
    ExpectedBytes: Int64;
    ReceivedBytes: Int64;
    OnReceived: TReceivedEvent;
  Public
    Function Write(Const Buffer; Count: LongInt): LongInt; Override;
  End;

  TSpeechHttpClient = Class(TFPHTTPClient)
  Private
    Procedure CheckRedirect(Sender: TObject; Const SourceAddress: String; Var Destination: String);
  End;

Function FindSpeechDownloads(Const TargetSystem, TargetProcessor: String; Out Found: TSpeechDownloadArray; Out Reason: String): Boolean;
Var
  Row: TSpeechDownload;
Begin
  Found := Nil;
  Reason := '';
  For Row In DownloadTable Do
    If SameText(Row.TargetSystem, TargetSystem) And SameText(Row.TargetProcessor, TargetProcessor) Then
      Begin
        SetLength(Found, Length(Found) + 1);
        Found[High(Found)] := Row;
      End;
  Result := Length(Found) > 0;
  If Not Result Then
    Reason := 'Automatic installation of Vosk is not available for ' + TargetSystem + ' on ' + TargetProcessor + '.';
End;

Function FindSpeechDownloads(Out Found: TSpeechDownloadArray; Out Reason: String): Boolean;
Begin
  Result := FindSpeechDownloads({$I %FPCTARGETOS%}, {$I %FPCTARGETCPU%}, Found, Reason);
End;

{ The last name in KeepPath, which is also the name in the speech folder. }
Function InstalledName(Const Download: TSpeechDownload): String;
Begin
  Result := ExtractFileName(ExcludeTrailingPathDelimiter(SetDirSeparators(Download.KeepPath)));
End;

Function PartIsMissing(Const Folder: String; Const Download: TSpeechDownload): Boolean;
Var
  FoundFolder: String;
Begin
  If Download.Kind = sptModel Then
    Result := CountVoskModels(Folder, FoundFolder) = 0
  Else
    Result := Not PathEntryExists(Folder + InstalledName(Download));
End;

Function MissingSpeechDownloads(Const SpeechFolder: String; Const Downloads: TSpeechDownloadArray): TSpeechDownloadArray;
Var
  Download: TSpeechDownload;
Begin
  Result := Nil;
  For Download In Downloads Do
    If PartIsMissing(IncludeTrailingPathDelimiter(SpeechFolder), Download) Then
      Begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := Download;
      End;
End;

Function IsHttpsAddress(Const WebAddress: String): Boolean;
Begin
  Result := SameText(Copy(WebAddress, 1, 8), 'https://');
End;

Function ResolveSpeechRedirect(Const SourceAddress, Location: String; Out Resolved: String): Boolean;
Begin
  Resolved := Trim(Location);
  { The result must not be the variable that is passed in, because an Out string is cleared first. }
  If Not IsAbsoluteURI(Resolved) Then
    If Not ResolveRelativeURI(SourceAddress, Trim(Location), Resolved) Then
      Resolved := '';
  Result := IsHttpsAddress(Resolved);
End;

Procedure TSpeechHttpClient.CheckRedirect(Sender: TObject; Const SourceAddress: String; Var Destination: String);
Var
  Resolved: String;
Begin
  If Not ResolveSpeechRedirect(SourceAddress, Destination, Resolved) Then
    Raise ESpeechInstall.Create('The download was stopped, because the server sent it on to an address that is not HTTPS.');
  Destination := Resolved;
End;

Function OpenSSLIsReady: Boolean;
Begin
  Try
    Result := IsSSLloaded Or InitSSLInterface;
  Except
    On Exception Do
      Result := False;
  End;
End;

Procedure DownloadSpeechFile(Const WebAddress: String; Target: TStream);
Var
  Client: TSpeechHttpClient;
Begin
  If Not IsHttpsAddress(WebAddress) Then
    Raise ESpeechInstall.Create('Only HTTPS addresses can be downloaded.');
  If Not OpenSSLIsReady Then
    Raise ESpeechInstall.Create('OpenSSL was not found. It is needed for the download. Install OpenSSL 3, then try again.');
  Client := TSpeechHttpClient.Create(Nil);
  Try
    Client.ConnectTimeout := ConnectTimeoutMs;
    Client.IOTimeout := ReadTimeoutMs;
    Client.AllowRedirect := True;
    Client.OnRedirect := @Client.CheckRedirect;
    Client.Get(WebAddress, Target);
  Finally
    Client.Free;
  End;
End;

Function TDownloadFile.Write(Const Buffer; Count: LongInt): LongInt;
Begin
  { Reported first, because that is where a cancel is noticed. }
  OnReceived(ReceivedBytes, ExpectedBytes);
  If ReceivedBytes + Count > ExpectedBytes Then
    Raise ESpeechInstall.Create('The download is larger than expected, so it was stopped. The file on the server may have changed.');
  Result := Inherited Write(Buffer, Count);
  { The HTTP client does not look at a short count. }
  If Result <> Count Then
    Raise EWriteError.Create('The disk may be full.');
  Inc(ReceivedBytes, Count);
End;

Function HashOfFile(Const FileName: String): String;
Const
  BlockSize = 65536;
Var
  Stream: TFileStream;
  Hash: TSHA256;
  Block, Digest: TBytes;
  Count: LongInt;
Begin
  Block := Nil;
  SetLength(Block, BlockSize);
  Hash.Init;
  Stream := TFileStream.Create(FileName, fmOpenRead Or fmShareDenyWrite);
  Try
    Repeat
      Count := Stream.Read(Block[0], BlockSize);
      If Count > 0 Then
        Hash.Update(@Block[0], Count);
    Until Count <= 0;
  Finally
    Stream.Free;
  End;
  Hash.Final;
  Digest := Nil;
  SetLength(Digest, SizeOf(Hash.Digest));
  Move(Hash.Digest, Digest[0], SizeOf(Hash.Digest));
  Result := LowerCase(BytesToHexStr(Digest));
End;

{ A name with a backslash or a colon is refused too, because Windows would read it as a path. }
Function IsSafeEntryName(Const EntryName: String): Boolean;
Begin
  Result := (EntryName <> '') And (EntryName[1] <> '/') And (Pos('\', EntryName) = 0) And (Pos(':', EntryName) = 0) And
    (Pos(#0, EntryName) = 0) And (Pos('/../', '/' + EntryName + '/') = 0);
End;

Function FileLength(Const FileName: String): Int64;
Var
  Search: TSearchRec;
Begin
  Result := -1;
  If FindFirst(FileName, faAnyFile, Search) = 0 Then
    Begin
      Result := Search.Size;
      FindClose(Search);
    End;
End;

{ A symbolic link is deleted, not followed. }
Procedure RemoveTree(Const Folder: String);
Var
  Search: TSearchRec;
  EntryPath: String;
Begin
  If FindFirst(IncludeTrailingPathDelimiter(Folder) + AllFilesMask, faAnyFile Or faSymLink, Search) = 0 Then
    Try
      Repeat
        If (Search.Name = '.') Or (Search.Name = '..') Then
          Continue;
        EntryPath := IncludeTrailingPathDelimiter(Folder) + Search.Name;
        If ((Search.Attr And faDirectory) <> 0) And ((Search.Attr And faSymLink) = 0) Then
          RemoveTree(EntryPath)
        Else
          DeleteFile(EntryPath);
      Until FindNext(Search) <> 0;
    Finally
      FindClose(Search);
    End;
  RemoveDir(Folder);
End;

Constructor TSpeechInstaller.Create(Const SpeechFolder: String; Const NewDownloads: TSpeechDownloadArray);
Begin
  InitCriticalSection(StatusLock);
  If Trim(SpeechFolder) <> '' Then
    Folder := IncludeTrailingPathDelimiter(ExpandFileName(Trim(SpeechFolder)));
  Downloads := Copy(NewDownloads);
  DownloadRoutine := SpeechDownloadRoutine;
  FreeOnTerminate := False;
  Inherited Create(False);
End;

Destructor TSpeechInstaller.Destroy;
Begin
  { Waiting on the main thread runs queued calls, and the owner must not hear from an object that it is freeing. }
  FOnProgress := Nil;
  FOnDone := Nil;
  Terminate;
  WaitFor;
  RemoveQueuedEvents(Self);
  DoneCriticalSection(StatusLock);
  Inherited Destroy;
End;

Function TSpeechInstaller.GetStatusText: String;
Begin
  EnterCriticalSection(StatusLock);
  Try
    Result := CurrentStatus;
    UniqueString(Result);
  Finally
    LeaveCriticalSection(StatusLock);
  End;
End;

Procedure TSpeechInstaller.SetStatus(Const NewStatus: String);
Begin
  { Only this thread writes the status, so it may compare without the lock. }
  If NewStatus = CurrentStatus Then
    Exit;
  EnterCriticalSection(StatusLock);
  Try
    CurrentStatus := NewStatus;
  Finally
    LeaveCriticalSection(StatusLock);
  End;
  Queue(@DeliverProgress);
End;

Procedure TSpeechInstaller.DeliverProgress;
Begin
  If Assigned(FOnProgress) Then
    FOnProgress(Self);
End;

Procedure TSpeechInstaller.DeliverDone;
Begin
  If Assigned(FOnDone) Then
    FOnDone(Self);
End;

Procedure TSpeechInstaller.CheckCancelled;
Begin
  If Terminated Then
    Raise EAbort.Create('Cancelled');
End;

Procedure TSpeechInstaller.ReportReceived(ReceivedBytes, ExpectedBytes: Int64);
Begin
  CheckCancelled;
  SetStatus('Downloading ' + CurrentTitle + ': ' + IntToStr(ReceivedBytes * 100 Div ExpectedBytes) + '%');
End;

Procedure TSpeechInstaller.UnpackProgress(Sender: TObject; Const Percent: Double);
Begin
  CheckCancelled;
End;

Function TSpeechInstaller.StagedPath(Index: Integer): String;
Begin
  Result := TemporaryFolder + IntToStr(Index) + PathDelim + ExcludeTrailingPathDelimiter(SetDirSeparators(Downloads[Index].KeepPath));
End;

Function TSpeechInstaller.InstalledPath(Index: Integer): String;
Begin
  Result := Folder + InstalledName(Downloads[Index]);
End;

Procedure TSpeechInstaller.Fetch(Index: Integer);
Var
  Target: TDownloadFile;
  ArchiveName: String;
Begin
  CurrentTitle := Downloads[Index].Title;
  ArchiveName := TemporaryFolder + IntToStr(Index) + '.zip';
  Target := TDownloadFile.Create(ArchiveName, fmCreate);
  Try
    Target.ExpectedBytes := Downloads[Index].Size;
    Target.OnReceived := @ReportReceived;
    ReportReceived(0, Target.ExpectedBytes);
    Try
      DownloadRoutine(Downloads[Index].WebAddress, Target);
    Except
      On ESpeechInstall Do
        Raise;
      On Error: Exception Do
        Raise ESpeechInstall.Create(CurrentTitle + ' could not be downloaded: ' + Error.Message);
    End;
    CheckCancelled;
    If Target.ReceivedBytes <> Target.ExpectedBytes Then
      Raise ESpeechInstall.Create('The download of ' + CurrentTitle + ' is not complete. Try again.');
  Finally
    Target.Free;
  End;
  SetStatus('Checking ' + CurrentTitle + '…');
  If HashOfFile(ArchiveName) <> Downloads[Index].SHA256 Then
    Raise ESpeechInstall.Create('The download of ' + CurrentTitle + ' is not the expected file, so it was not opened. ' +
      'Its SHA-256 value is different.');
  CheckCancelled;
  SetStatus('Unpacking ' + CurrentTitle + '…');
  Try
    Unpack(Index);
  Except
    On ESpeechInstall Do
      Raise;
    On Error: Exception Do
      Raise ESpeechInstall.Create(CurrentTitle + ' could not be unpacked: ' + Error.Message);
  End;
  DeleteFile(ArchiveName);
End;

Procedure TSpeechInstaller.Unpack(Index: Integer);
Var
  Archive: TUnZipper;
  Entry: TFullZipFileEntry;
  Names: TStringList;
  OutputFolder, KeepPath: String;
  EntryIndex: Integer;
  KeepsFolder: Boolean;
Begin
  KeepPath := Downloads[Index].KeepPath;
  KeepsFolder := KeepPath[Length(KeepPath)] = '/';
  OutputFolder := TemporaryFolder + IntToStr(Index);
  Names := TStringList.Create;
  Archive := TUnZipper.Create;
  Try
    Archive.FileName := OutputFolder + '.zip';
    Archive.OutputPath := OutputFolder;
    Archive.OnProgress := @UnpackProgress;
    Archive.Examine;
    { Every entry is checked before any is written, also those that are not kept. }
    For EntryIndex := 0 To Archive.Entries.Count - 1 Do
      Begin
        Entry := Archive.Entries.FullEntries[EntryIndex];
        If Entry.IsLink Or Not IsSafeEntryName(Entry.ArchiveFileName) Then
          Raise ESpeechInstall.Create('The archive of ' + CurrentTitle + ' has an unsafe entry, so it was not unpacked.');
        If Entry.IsDirectory Or (Entry.ArchiveFileName[Length(Entry.ArchiveFileName)] = '/') Then
          Continue;
        If (Entry.ArchiveFileName = KeepPath) Or (KeepsFolder And (Pos(KeepPath, Entry.ArchiveFileName) = 1)) Then
          Names.Add(Entry.ArchiveFileName);
      End;
    If Names.Count = 0 Then
      Raise ESpeechInstall.Create('The archive of ' + CurrentTitle + ' does not have the expected files.');
    If Not ForceDirectories(OutputFolder) Then
      Raise ESpeechInstall.Create('The folder could not be written: ' + Folder);
    Archive.UnZipFiles(Names);
    For EntryIndex := 0 To Archive.Entries.Count - 1 Do
      Begin
        Entry := Archive.Entries.FullEntries[EntryIndex];
        If (Names.IndexOf(Entry.ArchiveFileName) >= 0) And
          (FileLength(IncludeTrailingPathDelimiter(OutputFolder) + SetDirSeparators(Entry.ArchiveFileName)) <> Entry.Size) Then
          Raise ESpeechInstall.Create(CurrentTitle + ' was not unpacked completely. The disk may be full.');
      End;
  Finally
    Archive.Free;
    Names.Free;
  End;
End;

Procedure TSpeechInstaller.MoveIntoPlace;
Var
  Index, MovedCount: Integer;
Begin
  MovedCount := 0;
  Try
    For Index := 0 To High(Downloads) Do
      Begin
        { Someone may have installed it by hand meanwhile. A rename would replace a file. }
        If PathEntryExists(InstalledPath(Index)) Or Not PartIsMissing(Folder, Downloads[Index]) Then
          Raise ESpeechInstall.Create(Downloads[Index].Title + ' was not installed, because the speech folder has changed. Try again.');
        If Not RenameFile(StagedPath(Index), InstalledPath(Index)) Then
          Raise ESpeechInstall.Create(Downloads[Index].Title + ' could not be moved to ' + InstalledPath(Index) + '.');
        Inc(MovedCount);
      End;
  Except
    { The parts moved so far go back, to be deleted with the temporary folder. }
    For Index := MovedCount - 1 DownTo 0 Do
      RenameFile(InstalledPath(Index), StagedPath(Index));
    Raise;
  End;
End;

Procedure TSpeechInstaller.Install;
Var
  Index: Integer;
  MadeFolder: Boolean;
  Guid: TGuid;
Begin
  CheckCancelled;
  If Folder = '' Then
    Raise ESpeechInstall.Create('The speech folder is not known, so nothing can be installed.');
  Downloads := MissingSpeechDownloads(Folder, Downloads);
  If Length(Downloads) = 0 Then
    Exit;
  For Index := 0 To High(Downloads) Do
    If PathEntryExists(InstalledPath(Index)) Then
      Raise ESpeechInstall.Create(InstalledPath(Index) + ' is there, but it is not a speech model. Remove or rename it, then try again.');
  CreateGUID(Guid);
  TemporaryFolder := Folder + '.installing-' + GUIDToString(Guid) + PathDelim;
  MadeFolder := Not DirectoryExists(Folder);
  Try
    If Not ForceDirectories(TemporaryFolder) Then
      Raise ESpeechInstall.Create('The folder could not be written: ' + Folder);
    For Index := 0 To High(Downloads) Do
      Fetch(Index);
    CheckCancelled;
    MoveIntoPlace;
  Finally
    RemoveTree(ExcludeTrailingPathDelimiter(TemporaryFolder));
    { This removes only an empty folder, so nothing happens after success. }
    If MadeFolder Then
      RemoveDir(Folder);
  End;
End;

Procedure TSpeechInstaller.Execute;
Begin
  Try
    Install;
    FOutcome := sioInstalled;
  Except
    On Error: Exception Do
      If Terminated Then
        FOutcome := sioCancelled
      Else
        Begin
          FReason := Error.Message;
          FOutcome := sioFailed;
        End;
  End;
  Queue(@DeliverDone);
End;

End.
