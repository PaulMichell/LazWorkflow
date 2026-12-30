Unit SpeechInstaller;

{ Downloads the speech libraries and models into the speech folder (c) 2026 Michell Computing.

  Every part is downloaded, checked and unpacked in a temporary folder inside the speech folder before any part is moved into
  place. A failure or a cancel therefore leaves the speech folder as it was. SpeechDownloads lists the files. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, SpeechDownloads;

Type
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
    Function DownloadPath(Index: Integer): String;
    Function StagedPath(Const InstalledName: String): String;
    Function InstalledPath(Const InstalledName: String): String;
    Function IsFirstOfPart(Index: Integer): Boolean;
    Procedure Receive(Const WebAddress: String; Target: TStream);
    Procedure Fetch(Index: Integer);
    Procedure Unpack(Index: Integer);
    Procedure UnpackZip(Index: Integer; Const OutputFolder: String);
    Procedure Expand(Const PackedName, TarName: String);
    Procedure UnpackTar(Index: Integer; Const OutputFolder: String);
    Procedure RefuseUnsafeEntry;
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

/// Where a redirect leads, with a relative address completed. False when that is not an HTTPS address.
Function ResolveSpeechRedirect(Const SourceAddress, Location: String; Out Resolved: String): Boolean;
/// Fetches over HTTPS. Only Windows and macOS check the certificate, so the caller must check what was received.
Procedure DownloadSpeechFile(Const WebAddress: String; Target: TStream);

Var
  { What each new installer uses. A test supplies its own. }
  SpeechDownloadRoutine: TSpeechDownloadRoutine = @DownloadSpeechFile;
  SpeechRetryDelayMs: Integer = 3000;

Implementation

{ Windows and macOS have HTTPS of their own, so that a user there need not install OpenSSL. }
Uses
  {$IF DEFINED(WINDOWS)}
  WinInet,
  {$ELSEIF DEFINED(DARWIN)}
  SpeechTransferMacOS,
  {$ELSE}
  fphttpclient, opensslsockets, openssl,
  {$ENDIF}
  Masks, URIParser, fpsha256, fphashutils, zipper, zstream, libtar, SafeFileAccess;

Const
  ConnectTimeoutMs = 15000;
  ReadTimeoutMs = 30000;
  CopyBlockSize = 65536;
  MaxAttempts = 4;
  RetryPollMs = 50;
  RedirectRefused = 'The download was stopped, because the server sent it on to an address that is not HTTPS.';

  { A virus scanner may still be reading a new file. Windows then refuses to move it, or the folder that it is in. }
  MoveAttempts = {$IFDEF WINDOWS}20{$ELSE}1{$ENDIF};
  MoveRetryMs = 250;

Type
  TReceivedEvent = Procedure(ReceivedBytes, ExpectedBytes: Int64) Of Object;

  { Refuses more than the expected size, so that a wrong address cannot fill the disk. }
  TDownloadFile = Class(TFileStream)
  Private
    ExpectedBytes: Int64;
    ReceivedBytes: Int64;
    OnReceived: TReceivedEvent;
  Public
    /// Forgets what was received.
    Procedure Restart;
    Function Write(Const Buffer; Count: LongInt): LongInt; Override;
  End;

{ Every file or folder that a row puts in the speech folder: the part itself, then its companions. }
Function InstalledNames(Const Download: TSpeechDownload): TStringArray;
Var
  Index: Integer;
Begin
  Result := Nil;
  SetLength(Result, Length(Download.Companions) + 1);
  Result[0] := InstalledSpeechName(Download);
  For Index := 0 To High(Download.Companions) Do
    Result[Index + 1] := ExtractFileName(SetDirSeparators(Download.Companions[Index]));
End;

{ Whether a file of an archive belongs to the part. }
Function KeepsEntry(Const Download: TSpeechDownload; Const EntryName: String): Boolean;
Var
  KeptName, Mask, Companion: String;
Begin
  For Companion In Download.Companions Do
    If EntryName = Companion Then
      Exit(True);
  Result := EntryName = Download.KeepPath;
  If Result Or Not Download.KeepPath.EndsWith('/') Or Not EntryName.StartsWith(Download.KeepPath) Then
    Exit;
  KeptName := Copy(EntryName, Length(Download.KeepPath) + 1, MaxInt);
  Result := Download.KeepNames = '';
  If Result Then
    Exit;
  For Mask In Download.KeepNames.Split([' ']) Do
    If (Pos('/', KeptName) = 0) And MatchesMask(KeptName, Mask, True) Then
      Exit(True);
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

{$IFDEF WINDOWS}
{ Call it at once, before anything else changes the last error. }
Procedure RaiseNetworkError;
Var
  Code: LongInt;
  Explanation: String;
Begin
  Code := GetLastOSError;
  Case Code Of
    ERROR_INTERNET_TIMEOUT: Explanation := 'the server did not answer in time';
    ERROR_INTERNET_NAME_NOT_RESOLVED, ERROR_INTERNET_CANNOT_CONNECT, ERROR_INTERNET_DISCONNECTED:
      Explanation := 'there is no connection to the server';
    ERROR_INTERNET_CONNECTION_ABORTED, ERROR_INTERNET_CONNECTION_RESET: Explanation := 'the connection was lost';
    ERROR_INTERNET_SEC_CERT_DATE_INVALID, ERROR_INTERNET_SEC_CERT_CN_INVALID, ERROR_INTERNET_INVALID_CA:
      Explanation := 'Windows does not accept the server''s certificate';
  Else
    Explanation := 'the network reported an error';
  End;
  Raise Exception.Create(Explanation + ' (Windows error ' + IntToStr(Code) + ').');
End;

Function ResponseHeader(Request: HINTERNET; Which: LongWord): String;
Var
  Buffer: Array[0..4095] Of AnsiChar;
  Size, Index: LongWord;
Begin
  Result := '';
  Buffer[0] := #0;
  Size := SizeOf(Buffer);
  Index := 0;
  If HttpQueryInfoA(Request, Which, @Buffer[0], Size, Index) Then
    SetString(Result, PAnsiChar(@Buffer[0]), Size);
End;

Procedure ReceiveBody(Request: HINTERNET; Target: TStream);
Var
  Buffer: Array[0..16383] Of Byte;
  Count: LongWord;
Begin
  Repeat
    Count := 0;
    If Not InternetReadFile(Request, @Buffer[0], SizeOf(Buffer), Count) Then
      RaiseNetworkError;
    If Count > 0 Then
      Target.WriteBuffer(Buffer[0], Count);
  Until Count = 0;
End;

Procedure DownloadSpeechFile(Const WebAddress: String; Target: TStream);
Const
  AgentName = 'Mozilla/5.0 (compatible; WinINet)';
  MaximumRedirects = 10;
Var
  Session, Request: HINTERNET;
  Address, NextAddress: String;
  Redirects, Status: Integer;
  Setting: LongWord;
Begin
  If Not IsHttpsAddress(WebAddress) Then
    Raise ESpeechInstall.Create('Only HTTPS addresses can be downloaded.');
  Address := WebAddress;
  Session := InternetOpenA(AgentName, INTERNET_OPEN_TYPE_PRECONFIG, Nil, Nil, 0);
  If Not Assigned(Session) Then
    RaiseNetworkError;
  Try
    Setting := ConnectTimeoutMs;
    InternetSetOptionA(Session, INTERNET_OPTION_CONNECT_TIMEOUT, @Setting, SizeOf(Setting));
    Setting := ReadTimeoutMs;
    InternetSetOptionA(Session, INTERNET_OPTION_RECEIVE_TIMEOUT, @Setting, SizeOf(Setting));
    { Redirects are followed here, so that each one is checked. }
    For Redirects := 0 To MaximumRedirects Do
      Begin
        Request := InternetOpenUrlA(Session, PAnsiChar(Address), Nil, 0, INTERNET_FLAG_SECURE Or INTERNET_FLAG_RELOAD Or
          INTERNET_FLAG_NO_CACHE_WRITE Or INTERNET_FLAG_NO_COOKIES Or INTERNET_FLAG_NO_UI Or INTERNET_FLAG_NO_AUTO_REDIRECT, 0);
        If Not Assigned(Request) Then
          RaiseNetworkError;
        Try
          Status := StrToIntDef(ResponseHeader(Request, HTTP_QUERY_STATUS_CODE), 0);
          Case Status Of
            200:
              Begin
                ReceiveBody(Request, Target);
                Exit;
              End;
            301, 302, 303, 307, 308:
              If Not ResolveSpeechRedirect(Address, ResponseHeader(Request, HTTP_QUERY_LOCATION), NextAddress) Then
                Raise ESpeechInstall.Create(RedirectRefused);
          Else
            Raise Exception.Create('the server answered with status ' + IntToStr(Status) + '.');
          End;
        Finally
          InternetCloseHandle(Request);
        End;
        Address := NextAddress;
      End;
    Raise Exception.Create('the server redirected it too many times.');
  Finally
    InternetCloseHandle(Session);
  End;
End;
{$ELSEIF DEFINED(DARWIN)}
Procedure DownloadSpeechFile(Const WebAddress: String; Target: TStream);
Const
  MaximumRedirects = 10;
Var
  Address, NextAddress, Location: String;
  Redirects, Status: Integer;
Begin
  If Not IsHttpsAddress(WebAddress) Then
    Raise ESpeechInstall.Create('Only HTTPS addresses can be downloaded.');
  Address := WebAddress;
  { Redirects are followed here, so that each one is checked. }
  For Redirects := 0 To MaximumRedirects Do
    Begin
      Status := FetchMacAddress(Address, Target, ReadTimeoutMs, Location);
      Case Status Of
        200: Exit;
        301, 302, 303, 307, 308:
          If Not ResolveSpeechRedirect(Address, Location, NextAddress) Then
            Raise ESpeechInstall.Create(RedirectRefused);
      Else
        Raise Exception.Create('the server answered with status ' + IntToStr(Status) + '.');
      End;
      Address := NextAddress;
    End;
  Raise Exception.Create('the server redirected it too many times.');
End;
{$ELSE}
Type
  TSpeechHttpClient = Class(TFPHTTPClient)
  Private
    Procedure CheckRedirect(Sender: TObject; Const SourceAddress: String; Var Destination: String);
  End;

Procedure TSpeechHttpClient.CheckRedirect(Sender: TObject; Const SourceAddress: String; Var Destination: String);
Var
  Resolved: String;
Begin
  If Not ResolveSpeechRedirect(SourceAddress, Destination, Resolved) Then
    Raise ESpeechInstall.Create(RedirectRefused);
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
{$ENDIF}

Procedure TDownloadFile.Restart;
Begin
  Size := 0;
  ReceivedBytes := 0;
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

Function MoveEntry(Const Source, Target: String): Boolean;
Var
  Attempt: Integer;
Begin
  Result := RenameFile(Source, Target);
  For Attempt := 2 To MoveAttempts Do
    Begin
      If Result Or PathEntryExists(Target) Then
        Exit;
      Sleep(MoveRetryMs);
      Result := RenameFile(Source, Target);
    End;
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

Function TSpeechInstaller.DownloadPath(Index: Integer): String;
Begin
  Result := TemporaryFolder + IntToStr(Index) + '.download';
End;

{ Where a part is put together. All rows of one part give the same path. }
Function TSpeechInstaller.StagedPath(Const InstalledName: String): String;
Begin
  Result := TemporaryFolder + 'parts' + PathDelim + InstalledName;
End;

Function TSpeechInstaller.InstalledPath(Const InstalledName: String): String;
Begin
  Result := Folder + InstalledName;
End;

Function TSpeechInstaller.IsFirstOfPart(Index: Integer): Boolean;
Var
  Earlier: Integer;
Begin
  Result := True;
  For Earlier := 0 To Index - 1 Do
    If InstalledSpeechName(Downloads[Earlier]) = InstalledSpeechName(Downloads[Index]) Then
      Exit(False);
End;

Procedure TSpeechInstaller.RefuseUnsafeEntry;
Begin
  Raise ESpeechInstall.Create('The archive of ' + CurrentTitle + ' has an unsafe entry, so it was not unpacked.');
End;

{ Tries again after a network failure. All the files are installed together, so one lost connection would waste every download before
  it. }
Procedure TSpeechInstaller.Receive(Const WebAddress: String; Target: TStream);
Var
  Attempt: Integer;
  RetryTime: QWord;
Begin
  For Attempt := 1 To MaxAttempts Do
    Begin
      TDownloadFile(Target).Restart;
      ReportReceived(0, TDownloadFile(Target).ExpectedBytes);
      Try
        DownloadRoutine(WebAddress, Target);
        Exit;
      Except
        On ESpeechInstall Do
          Raise;
        On Error: Exception Do
          If Terminated Or (Attempt = MaxAttempts) Then
            Raise ESpeechInstall.Create(CurrentTitle + ' could not be downloaded: ' + Error.Message);
      End;
      SetStatus('The connection was lost. Trying ' + CurrentTitle + ' again…');
      RetryTime := GetTickCount64 + QWord(SpeechRetryDelayMs);
      While (GetTickCount64 < RetryTime) And Not Terminated Do
        Sleep(RetryPollMs);
    End;
End;

Procedure TSpeechInstaller.Fetch(Index: Integer);
Var
  Target: TDownloadFile;
  ArchiveName: String;
Begin
  CurrentTitle := Downloads[Index].Title;
  { A part of several files is downloaded one by one. }
  If (Downloads[Index].Packing = sapFile) And (Downloads[Index].KeepPath <> '') Then
    CurrentTitle := CurrentTitle + ' (' + Downloads[Index].KeepPath + ')';
  ArchiveName := DownloadPath(Index);
  Target := TDownloadFile.Create(ArchiveName, fmCreate);
  Try
    Target.ExpectedBytes := Downloads[Index].Size;
    Target.OnReceived := @ReportReceived;
    Receive(Downloads[Index].WebAddress, Target);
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

{ Unpacks one download and puts it where its part is put together. }
Procedure TSpeechInstaller.Unpack(Index: Integer);
Var
  OutputFolder, Unpacked, Staged, Companion: String;

  Procedure Stage(Const Source, Target: String);
  Begin
    If Not PathEntryExists(Source) Then
      Raise ESpeechInstall.Create('The archive of ' + CurrentTitle + ' does not have the expected files.');
    If Not ForceDirectories(ExtractFileDir(Target)) Or Not MoveEntry(Source, Target) Then
      Raise ESpeechInstall.Create('The folder could not be written: ' + Folder);
  End;

Begin
  OutputFolder := TemporaryFolder + IntToStr(Index);
  Unpacked := OutputFolder + PathDelim + ExcludeTrailingPathDelimiter(SetDirSeparators(Downloads[Index].KeepPath));
  Staged := StagedPath(InstalledSpeechName(Downloads[Index]));
  { One file of an archive, under a new name in a folder of its own. }
  If (Downloads[Index].KeepNames <> '') And Not Downloads[Index].KeepPath.EndsWith('/') Then
    Staged := Staged + PathDelim + Downloads[Index].KeepNames;
  If Not ForceDirectories(OutputFolder) Then
    Raise ESpeechInstall.Create('The folder could not be written: ' + Folder);
  Case Downloads[Index].Packing Of
    sapZip: UnpackZip(Index, OutputFolder);
    sapTarGz: UnpackTar(Index, OutputFolder);
  Else
    Unpacked := DownloadPath(Index);
    If Downloads[Index].KeepPath <> '' Then
      Staged := Staged + PathDelim + Downloads[Index].KeepPath;
  End;
  Stage(Unpacked, Staged);
  For Companion In Downloads[Index].Companions Do
    Stage(OutputFolder + PathDelim + SetDirSeparators(Companion), StagedPath(ExtractFileName(SetDirSeparators(Companion))));
End;

Procedure TSpeechInstaller.Expand(Const PackedName, TarName: String);
Var
  Source: TGZFileStream;
  Target: TFileStream;
  Block: TBytes;
  Count: LongInt;
Begin
  Block := Nil;
  SetLength(Block, CopyBlockSize);
  Source := TGZFileStream.Create(PackedName, gzOpenRead);
  Try
    Target := TFileStream.Create(TarName, fmCreate);
    Try
      Repeat
        CheckCancelled;
        Count := Source.Read(Block[0], CopyBlockSize);
        If Count > 0 Then
          Target.WriteBuffer(Block[0], Count);
      Until Count <= 0;
    Finally
      Target.Free;
    End;
  Finally
    Source.Free;
  End;
End;

{ A library often has links to its own name with a version. Those are replaced by the file that they lead to, so that a link never
  has to be made. Any other link is refused. }
Procedure TSpeechInstaller.UnpackTar(Index: Integer; Const OutputFolder: String);
Var
  Source: TFileStream;
  Content: TMemoryStream; { of one file; the libraries are small }
  Archive: TTarArchive;
  Entry: TTarDirRec;
  Wanted: TStringList; { name in the archive = name to write; one file can have several }
  TarName, TargetName: String;
  WantedIndex, WrittenCount: Integer;

  Function Folded(Const EntryName: String): String;
  Begin
    Result := EntryName;
    If Result.StartsWith('./') Then
      Delete(Result, 1, 2);
  End;

Begin
  TarName := DownloadPath(Index) + '.tar';
  Expand(DownloadPath(Index), TarName);
  WrittenCount := 0;
  Source := TFileStream.Create(TarName, fmOpenRead Or fmShareDenyWrite);
  Wanted := TStringList.Create;
  Wanted.CaseSensitive := True;
  Content := TMemoryStream.Create;
  Try
    { Every entry is checked before any is written, also those that are not kept. }
    Archive := TTarArchive.Create(Source);
    Try
      While Archive.FindNext(Entry) Do
        Begin
          If Not IsSafeEntryName(Entry.Name) Or Not (Entry.FileType In [ftNormal, ftDirectory, ftSymbolicLink]) Then
            RefuseUnsafeEntry;
          If (Entry.FileType = ftSymbolicLink) And (Not IsSafeEntryName(Entry.LinkName) Or (Pos('/', Entry.LinkName) > 0)) Then
            RefuseUnsafeEntry;
          If (Entry.FileType = ftDirectory) Or Not KeepsEntry(Downloads[Index], Folded(Entry.Name)) Then
            Continue;
          If Entry.FileType = ftSymbolicLink Then
            Wanted.Add(Copy(Folded(Entry.Name), 1, LastDelimiter('/', Folded(Entry.Name))) + Entry.LinkName + '=' + Folded(Entry.Name))
          Else
            Wanted.Add(Folded(Entry.Name) + '=' + Folded(Entry.Name));
        End;
    Finally
      Archive.Free;
    End;
    If Wanted.Count = 0 Then
      Raise ESpeechInstall.Create('The archive of ' + CurrentTitle + ' does not have the expected files.');
    Source.Position := 0;
    Archive := TTarArchive.Create(Source);
    Try
      While Archive.FindNext(Entry) Do
        If (Entry.FileType = ftNormal) And (Wanted.IndexOfName(Folded(Entry.Name)) >= 0) Then
          Begin
            CheckCancelled;
            Content.Clear;
            Archive.ReadFile(Content);
            If Content.Size <> Entry.Size Then
              Raise ESpeechInstall.Create('The archive of ' + CurrentTitle + ' is damaged.');
            For WantedIndex := 0 To Wanted.Count - 1 Do
              If Wanted.Names[WantedIndex] = Folded(Entry.Name) Then
                Begin
                  TargetName := OutputFolder + PathDelim + SetDirSeparators(Wanted.ValueFromIndex[WantedIndex]);
                  If Not ForceDirectories(ExtractFileDir(TargetName)) Then
                    Raise ESpeechInstall.Create('The folder could not be written: ' + Folder);
                  Content.SaveToFile(TargetName);
                  Inc(WrittenCount);
                End;
          End;
    Finally
      Archive.Free;
    End;
    If WrittenCount <> Wanted.Count Then
      Raise ESpeechInstall.Create('The archive of ' + CurrentTitle + ' has a link that leads nowhere.');
  Finally
    Content.Free;
    Wanted.Free;
    Source.Free;
  End;
  DeleteFile(TarName);
End;

Procedure TSpeechInstaller.UnpackZip(Index: Integer; Const OutputFolder: String);
Var
  Archive: TUnZipper;
  Entry: TFullZipFileEntry;
  Names: TStringList;
  EntryIndex: Integer;
Begin
  Names := TStringList.Create;
  Archive := TUnZipper.Create;
  Try
    Archive.FileName := DownloadPath(Index);
    Archive.OutputPath := OutputFolder;
    Archive.OnProgress := @UnpackProgress;
    Archive.Examine;
    { Every entry is checked before any is written, also those that are not kept. }
    For EntryIndex := 0 To Archive.Entries.Count - 1 Do
      Begin
        Entry := Archive.Entries.FullEntries[EntryIndex];
        If Not IsSafeEntryName(Entry.ArchiveFileName) Then
          RefuseUnsafeEntry;
        If Entry.IsDirectory Or Entry.ArchiveFileName.EndsWith('/') Then
          Continue;
        If KeepsEntry(Downloads[Index], Entry.ArchiveFileName) Then
          Names.Add(Entry.ArchiveFileName);
      End;
    { Only the files in Names are written, so another link does no harm. The list ignores case, as the unpacker may. }
    For EntryIndex := 0 To Archive.Entries.Count - 1 Do
      Begin
        Entry := Archive.Entries.FullEntries[EntryIndex];
        If Entry.IsLink And (Names.IndexOf(Entry.ArchiveFileName) >= 0) Then
          RefuseUnsafeEntry;
      End;
    { No names would mean every file. }
    If Names.Count = 0 Then
      Raise ESpeechInstall.Create('The archive of ' + CurrentTitle + ' does not have the expected files.');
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
  Moved: TStringList; { the installed names, in the order of moving }
  Index: Integer;
  InstalledName: String;
Begin
  Moved := TStringList.Create;
  Try
    Try
      For Index := 0 To High(Downloads) Do
        If IsFirstOfPart(Index) Then
          For InstalledName In InstalledNames(Downloads[Index]) Do
            Begin
              { Someone may have installed it by hand meanwhile. A rename would replace a file. }
              If PathEntryExists(InstalledPath(InstalledName)) Then
                Raise ESpeechInstall.Create(Downloads[Index].Title + ' was not installed, because the speech folder has changed. Try again.');
              If Not MoveEntry(StagedPath(InstalledName), InstalledPath(InstalledName)) Then
                Raise ESpeechInstall.Create(Downloads[Index].Title + ' could not be moved to ' + InstalledPath(InstalledName) + '.');
              Moved.Add(InstalledName);
            End;
    Except
      { What was moved so far goes back, to be deleted with the temporary folder. }
      For Index := Moved.Count - 1 DownTo 0 Do
        MoveEntry(InstalledPath(Moved[Index]), StagedPath(Moved[Index]));
      Raise;
    End;
  Finally
    Moved.Free;
  End;
End;

Procedure TSpeechInstaller.Install;
Var
  Index: Integer;
  InstalledName: String;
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
    For InstalledName In InstalledNames(Downloads[Index]) Do
      If PathEntryExists(InstalledPath(InstalledName)) Then
        Raise ESpeechInstall.Create(InstalledPath(InstalledName) + ' is already there, but ' + Downloads[Index].Title +
          ' is not complete. Remove or rename it, then try again.');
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
