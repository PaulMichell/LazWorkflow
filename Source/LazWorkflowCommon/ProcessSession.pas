Unit ProcessSession;

{ Process session control the LCL process class does not provide (c) 2026 Michell Computing.

  Unix and Darwin share one arm. Windows uses TProcess options and Terminate,
  and an overlapped named-pipe write so a poll does not block. TProcess.ExitCode
  on FPC 3.3.1 is already wexitstatus, and is 0 when the child was signalled, so
  only the signal test is wrapped. SpawnDetached stays here because poDetached
  does not orphan a Unix child and conflicts with a new Windows console. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, Process;

/// Installs setsid on Unix, or poNewProcessGroup on Windows, before Execute.
Function StartInOwnSession(Process: TProcess): Boolean;
/// Call before Execute. The child, and processes it starts, run below the desktop.
Procedure PreferBackgroundPriority(Process: TProcess);
/// Set by Stop. A running child must end; it must not keep the machine busy.
Procedure RequestProcessStop;
Procedure ClearProcessStop;
Function ProcessStopRequested: Boolean;
/// Term, a short wait, then kill. Unix signals the process group. Windows ends the process and every process it
/// started, found by parent id and started after it, so a stopped turn leaves no ripgrep or build child behind.
/// Callers do not kill again.
Procedure TerminateSession(Process: TProcess);
/// True when the child died by signal. ExitCode is then 0 and is not a status.
Function ProcessWasSignalled(Process: TProcess): Boolean;

Const
  { CreateProcessW's limit, including the terminating null. }
  WindowsCommandLineMaxChars = 32767;

/// One argument quoted so the Microsoft C runtime (CommandLineToArgvW) reads it back unchanged: backslashes are
/// doubled only before a quote, embedded quotes are escaped, and an empty argument or one with white space is quoted.
Function QuoteWindowsArgument(Const Argument: String): String;
/// Executable and arguments as one Windows command line, each quoted by QuoteWindowsArgument.
Function WindowsCommandLine(Const Executable: String; Args: TStrings): String;
/// Standard input read from FileName. Call after Options, which resets every descriptor. On Windows the file is
/// opened here as an inheritable handle that Process closes after Execute: a child given FPC 3.3.1's iotFile
/// descriptor on Windows reads no input. Other hosts use iotFile.
Function UseFileAsChildInput(Process: TProcess; Const FileName: String; Out ErrorText: String): Boolean;
/// Gives Process its arguments. On Windows they are quoted here and TProcess's own quoting, which does not escape
/// quotes, is switched off; a command line over WindowsCommandLineMaxChars is refused. Other hosts copy Args.
Function AssignProcessArguments(Process: TProcess; Args: TStrings; Out ErrorText: String): Boolean;
/// Sets O_NONBLOCK on a Unix pipe handle. Other hosts return false.
Function SetPipeNonBlocking(Handle: THandle): Boolean;
/// Asks Darwin not to raise SIGPIPE for writes to a pipe this process created. Other hosts return false.
Function SetPipeNoSignal(Handle: THandle): Boolean;
/// Writes without delivering SIGPIPE to this process. False means the mask could not be set.
Function WritePipeNoSignal(Handle: THandle; Const Buf; Count: Integer; Out Written: Integer; Out Closed, Again: Boolean; Out ErrorText: String): Boolean;

Type
  { One outstanding nonblocking write. Unix leaves it empty. Windows keeps the overlapped operation here so the
    caller's buffer must stay alive until Pending is false. }
  TPipeWriteSlot = Record
    Event: THandle;
    Pending: Boolean;
    State: Pointer;
  End;

/// Windows: an inheritable blocking read end for the child, and an overlapped write end for the parent.
/// Anonymous pipes cannot set overlapped mode on one end only, and PIPE_NOWAIT would make the child reads return
/// immediately. Other hosts return false.
Function CreateChildInputPipe(Out WriteHandle, ReadHandle: THandle; BufferBytes: Cardinal; Out ErrorText: String): Boolean;
/// Prepares Slot for WritePipeNoBlock. Unix does nothing.
Procedure PreparePipeWrite(Var Slot: TPipeWriteSlot);
/// Cancels a pending write and releases Slot. Handle may be 0.
Procedure ReleasePipeWrite(Handle: THandle; Var Slot: TPipeWriteSlot);
/// Closes Handle when it is not 0.
Procedure ClosePipeHandle(Var Handle: THandle);
/// Nonblocking write. Unix is WritePipeNoSignal. Windows uses Slot and never waits for the child to read.
Function WritePipeNoBlock(Handle: THandle; Const Buf; Count: Integer; Var Slot: TPipeWriteSlot; Out Written: Integer;
  Out Closed, Again: Boolean; Out ErrorText: String): Boolean;
Function SpawnDetached(Const Executable: String; Const Args: Array Of String; Out ErrorText: String): Boolean;

/// Folders searched for a program after PATH. A macOS program started from Finder has a PATH without the compiler or
/// Homebrew. Folders that do not exist are left out. Empty, the default, changes nothing. Any thread may read them.
Procedure SetProgramFolders(Const Folders: Array Of String);
/// ProgramName in the first of those folders that has it, or an empty string.
Function FindInProgramFolders(Const ProgramName: String): String;
/// Adds those folders to the end of PATH for Process and the programs it starts. Call before Execute.
Procedure AddProgramFoldersToPath(Process: TProcess);

Implementation

{$IFDEF WINDOWS}
Uses
  Windows, UTF8Process;
{$ENDIF}
{$IFDEF UNIX}
Uses
  BaseUnix, Unix{$IFDEF LINUX}, Syscall{$ENDIF};
{$ENDIF}

{$IFDEF DARWIN}
{ macOS has no sigtimedwait. BaseUnix imports sigpending without Darwin's leading
  underscore, so these libc imports are used instead. The set is sigset_t. }
Function DarwinSigPending(SigSet: PSigSet): cint; CDecl; External 'c' Name 'sigpending';
Function DarwinSigWait(SigSet: PSigSet; Var Signo: cint): cint; CDecl; External 'c' Name 'sigwait';

{ macOS 10.13 and later: a write to a descriptor with this flag returns EPIPE and raises no signal. }
Const
  DarwinSetNoSigPipe = 73;
  DarwinGetNoSigPipe = 74;
{$ENDIF}

{$IFDEF UNIX}
Type
  TSessionStarter = Class
    Procedure ChildFork(Sender: TObject);
  End;

Var
  SessionStarter: TSessionStarter;

Procedure TSessionStarter.ChildFork(Sender: TObject);
Begin
  If Sender = Nil Then
    Exit;
  If fpSetsid < 0 Then
    fpExit(126);
End;
{$ENDIF}

{$IFDEF WINDOWS}
Var
  PipeSerial: Integer;
{$ENDIF}

Var
  GProcessStop: LongInt;

Procedure RequestProcessStop;
Begin
  InterlockedExchange(GProcessStop, 1);
End;

Procedure ClearProcessStop;
Begin
  InterlockedExchange(GProcessStop, 0);
End;

Function ProcessStopRequested: Boolean;
Begin
  Result := InterlockedCompareExchange(GProcessStop, 0, 0) <> 0;
End;

Procedure PreferBackgroundPriority(Process: TProcess);
Begin
  If Not Assigned(Process) Then
    Exit;
  { Inherited by compilers this process starts. The desktop must stay scheduled. }
  Process.Priority := ppBelowNormal;
End;

Function StartInOwnSession(Process: TProcess): Boolean;
Begin
  Result := False;
  If Not Assigned(Process) Then
    Exit;
  {$IFDEF UNIX}
  If Not Assigned(SessionStarter) Then
    SessionStarter := TSessionStarter.Create;
  Process.OnForkEvent := @SessionStarter.ChildFork;
  Result := True;
  {$ELSE}
    {$IFDEF WINDOWS}
    Process.Options := Process.Options + [poNewProcessGroup];
    Result := True;
    {$ENDIF}
  {$ENDIF}
End;

{$IFDEF WINDOWS}
Type
  {$PACKRECORDS C}
  { PROCESSENTRY32W. Declared here so the Windows unit's own copy, if any, cannot differ. }
  TSessionProcessEntry = Record
    Size, Usage, ProcessId: DWORD;
    DefaultHeapId: PtrUInt;
    ModuleId, Threads, ParentProcessId: DWORD;
    PriorityClassBase: LongInt;
    Flags: DWORD;
    ExeFile: Array[0..MAX_PATH - 1] Of WideChar;
  End;
  {$PACKRECORDS DEFAULT}

Const
  SessionSnapProcess = 2;
  SessionQueryLimited = $1000;

Function SessionSnapshot(Flags, ProcessId: DWORD): THandle; StdCall; External 'kernel32' Name 'CreateToolhelp32Snapshot';
Function SessionFirstProcess(Snapshot: THandle; Var Entry: TSessionProcessEntry): BOOL; StdCall;
  External 'kernel32' Name 'Process32FirstW';
Function SessionNextProcess(Snapshot: THandle; Var Entry: TSessionProcessEntry): BOOL; StdCall;
  External 'kernel32' Name 'Process32NextW';

{ Creation time as a FILETIME count, or 0 when it cannot be read. }
Function SessionProcessStarted(Handle: THandle): QWord;
Var
  Created, Exited, KernelTime, UserTime: TFileTime;
Begin
  Result := 0;
  If (Handle <> 0) And GetProcessTimes(Handle, Created, Exited, KernelTime, UserTime) Then
    Result := (QWord(Created.dwHighDateTime) Shl 32) Or Created.dwLowDateTime;
End;

{ Every process under RootPid, collected before anything is ended so the parent links are still there. A process
  started before the root has a reused parent id and is not the root's child. The handles are opened for ending. }
Function CollectSessionDescendants(RootPid: DWORD; RootStarted: QWord): TList;
Var
  Snapshot, Handle: THandle;
  Entry: TSessionProcessEntry;
  Pids, Parents: Array Of DWORD;
  Tree: Array Of DWORD;
  Count, I, J: Integer;
  Grew, InTree, ParentInTree: Boolean;
Begin
  Result := TList.Create;
  Snapshot := SessionSnapshot(SessionSnapProcess, 0);
  If Snapshot = INVALID_HANDLE_VALUE Then
    Exit;
  Count := 0;
  Pids := Nil;
  Parents := Nil;
  Try
    Entry := Default(TSessionProcessEntry);
    Entry.Size := SizeOf(Entry);
    If SessionFirstProcess(Snapshot, Entry) Then
      Repeat
        SetLength(Pids, Count + 1);
        SetLength(Parents, Count + 1);
        Pids[Count] := Entry.ProcessId;
        Parents[Count] := Entry.ParentProcessId;
        Inc(Count);
        Entry.Size := SizeOf(Entry);
      Until Not SessionNextProcess(Snapshot, Entry);
  Finally
    CloseHandle(Snapshot);
  End;
  SetLength(Tree, 1);
  Tree[0] := RootPid;
  Repeat
    Grew := False;
    For I := 0 To Count - 1 Do
      Begin
        InTree := False;
        ParentInTree := False;
        For J := 0 To High(Tree) Do
          Begin
            If Tree[J] = Pids[I] Then
              InTree := True;
            If Tree[J] = Parents[I] Then
              ParentInTree := True;
          End;
        If InTree Or (Not ParentInTree) Or (Pids[I] = 0) Then
          Continue;
        Handle := OpenProcess(PROCESS_TERMINATE Or SessionQueryLimited, False, Pids[I]);
        If Handle = 0 Then
          Continue;
        If (RootStarted <> 0) And (SessionProcessStarted(Handle) < RootStarted) Then
          Begin
            CloseHandle(Handle);
            Continue;
          End;
        SetLength(Tree, Length(Tree) + 1);
        Tree[High(Tree)] := Pids[I];
        Result.Add(Pointer(Handle));
        Grew := True;
      End;
  Until Not Grew;
End;
{$ENDIF}

Procedure TerminateSession(Process: TProcess);
{$IFDEF UNIX}
Var
  Deadline: QWord;
  Pid: Integer;
{$ENDIF}
{$IFDEF WINDOWS}
Var
  Descendants: TList;
  I: Integer;
  Handle: THandle;
{$ENDIF}
Begin
  If Not Assigned(Process) Then
    Exit;
  {$IFDEF UNIX}
  Pid := Process.ProcessID;
  If Pid <= 0 Then
    Exit;
  If Process.Running Then
    Begin
      If fpKill(-Pid, SIGTERM) <> 0 Then
        fpKill(Pid, SIGTERM);
      Deadline := GetTickCount64 + 100;
      While Process.Running And (GetTickCount64 < Deadline) Do
        Sleep(1);
      fpKill(-Pid, SIGKILL);
      If Process.Running Then
        fpKill(Pid, SIGKILL);
      { Do not call TProcess.Terminate: it waits without a bound and misses the group. }
      Process.WaitOnExit(500);
    End;
  fpKill(-Pid, SIGKILL);
  {$ELSE}
    {$IFDEF WINDOWS}
    { Children outlive a parent that has already exited, so they are collected whether or not it still runs. }
    If Process.ProcessID = 0 Then
      Exit;
    Descendants := CollectSessionDescendants(Process.ProcessID, SessionProcessStarted(Process.ProcessHandle));
    Try
      If Process.Running Then
        Process.Terminate(1);
      For I := 0 To Descendants.Count - 1 Do
        Begin
          Handle := THandle(Descendants[I]);
          TerminateProcess(Handle, 1);
          CloseHandle(Handle);
        End;
    Finally
      Descendants.Free;
    End;
    {$ENDIF}
  {$ENDIF}
End;

Function ProcessWasSignalled(Process: TProcess): Boolean;
Begin
  Result := False;
  If Not Assigned(Process) Or Process.Running Then
    Exit;
  {$IFDEF UNIX}
  Result := Not WIFEXITED(Process.ExitStatus);
  {$ENDIF}
End;

Function QuoteWindowsArgument(Const Argument: String): String;
Var
  I, Backslashes: Integer;
  NeedsQuotes: Boolean;
Begin
  NeedsQuotes := Argument = '';
  For I := 1 To Length(Argument) Do
    If Argument[I] In [' ', #9, #10, #11, #13, '"'] Then
      NeedsQuotes := True;
  If Not NeedsQuotes Then
    Exit(Argument);
  Result := '"';
  Backslashes := 0;
  For I := 1 To Length(Argument) Do
    Case Argument[I] Of
      '\':
        Inc(Backslashes);
      '"':
        Begin
          { Each backslash before a quote is doubled, and one more escapes the quote itself. }
          Result := Result + StringOfChar('\', Backslashes * 2 + 1) + '"';
          Backslashes := 0;
        End;
    Else
      Begin
        Result := Result + StringOfChar('\', Backslashes) + Argument[I];
        Backslashes := 0;
      End;
    End;
  { Backslashes before the closing quote are doubled so the quote still closes the argument. }
  Result := Result + StringOfChar('\', Backslashes * 2) + '"';
End;

Function WindowsCommandLine(Const Executable: String; Args: TStrings): String;
Var
  I: Integer;
Begin
  Result := QuoteWindowsArgument(Executable);
  If Assigned(Args) Then
    For I := 0 To Args.Count - 1 Do
      Result := Result + ' ' + QuoteWindowsArgument(Args[I]);
End;

Function UseFileAsChildInput(Process: TProcess; Const FileName: String; Out ErrorText: String): Boolean;
{$IFDEF WINDOWS}
Var
  Inherit: TSecurityAttributes;
  Handle: THandle;
{$ENDIF}
Begin
  Result := False;
  ErrorText := '';
  If Not Assigned(Process) Then
    Exit;
  {$IFDEF WINDOWS}
  Inherit := Default(TSecurityAttributes);
  Inherit.nLength := SizeOf(Inherit);
  Inherit.bInheritHandle := True;
  Handle := CreateFileW(PWideChar(UnicodeString(FileName)), GENERIC_READ, FILE_SHARE_READ Or FILE_SHARE_DELETE,
    @Inherit, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0);
  If Handle = INVALID_HANDLE_VALUE Then
    Begin
      ErrorText := 'Could not open ' + FileName + ' for the program''s input (error ' + IntToStr(GetLastError) + ').';
      Exit;
    End;
  Process.InputDescriptor.IOType := iotHandle;
  Process.InputDescriptor.CustomHandle := Handle;
  Process.InputDescriptor.CustomHandleIsInheritable := True;
  Process.InputDescriptor.AutoCloseCustomHandle := True;
  {$ELSE}
  Process.InputDescriptor.IOType := iotFile;
  Process.InputDescriptor.FileName := FileName;
  {$ENDIF}
  Result := True;
End;

Function AssignProcessArguments(Process: TProcess; Args: TStrings; Out ErrorText: String): Boolean;
{$IFDEF WINDOWS}
Var
  I, Chars: Integer;
{$ENDIF}
Begin
  Result := False;
  ErrorText := '';
  If Not Assigned(Process) Then
    Exit;
  Process.Parameters.Clear;
  {$IFDEF WINDOWS}
  { CreateProcessW counts UTF-16 units. }
  Chars := Length(UnicodeString(WindowsCommandLine(Process.Executable, Args)));
  If Chars >= WindowsCommandLineMaxChars Then
    Begin
      ErrorText := 'The command line is ' + IntToStr(Chars) + ' characters. Windows allows at most ' +
        IntToStr(WindowsCommandLineMaxChars - 1) + '.';
      Exit;
    End;
  { TProcess quotes an argument with a space only when it has no quote, and never escapes one. }
  Process.SkipCommandLineQuotes := True;
  Process.Executable := QuoteWindowsArgument(Process.Executable);
  If Assigned(Args) Then
    For I := 0 To Args.Count - 1 Do
      Process.Parameters.Add(QuoteWindowsArgument(Args[I]));
  {$ELSE}
  If Assigned(Args) Then
    Process.Parameters.Assign(Args);
  {$ENDIF}
  Result := True;
End;

Function SetPipeNonBlocking(Handle: THandle): Boolean;
{$IFDEF UNIX}
Var
  Flags: cint;
{$ENDIF}
Begin
  Result := False;
  {$IFDEF UNIX}
  Flags := fpFcntl(cint(Handle), F_GETFL);
  If Flags < 0 Then
    Exit;
  Result := fpFcntl(cint(Handle), F_SETFL, Flags Or O_NONBLOCK) >= 0;
  {$ENDIF}
End;

Function SetPipeNoSignal(Handle: THandle): Boolean;
Begin
  Result := False;
  {$IFDEF DARWIN}
  Result := fpFcntl(cint(Handle), DarwinSetNoSigPipe, 1) >= 0;
  {$ENDIF}
End;

Function WritePipeNoSignal(Handle: THandle; Const Buf; Count: Integer; Out Written: Integer; Out Closed, Again: Boolean; Out ErrorText: String): Boolean;
{$IFDEF UNIX}
Var
  Blocked, Previous, Pending: TSigSet;
  {$IFNDEF DARWIN}
  WaitTime: TTimespec;
  {$ENDIF}
  HadPending: Boolean;
  Err: cint;
  {$IFDEF DARWIN}
  Signo: cint;
  {$ENDIF}
{$ENDIF}
Begin
  Written := -1;
  Closed := False;
  Again := False;
  ErrorText := '';
  Result := False;
  {$IFDEF DARWIN}
  { One fcntl in place of the mask, pending check and sigwait. The flag is read rather than remembered, so a
    reused descriptor number, or a handle that SetPipeNoSignal did not mark, still takes the masked path. }
  If fpFcntl(cint(Handle), DarwinGetNoSigPipe) > 0 Then
    Begin
      Written := fpWrite(cint(Handle), Buf, Count);
      Err := fpGetErrno;
      Closed := (Written < 0) And Not (Err In [ESysEAGAIN, ESysEINTR]);
      If Closed Then ErrorText := 'Pipe write failed with errno ' + IntToStr(Err) + '.';
      Again := (Written < 0) And (Err In [ESysEAGAIN, ESysEINTR]);
      Result := True;
      Exit;
    End;
  {$ENDIF}
  {$IFDEF UNIX}
  fpSigEmptySet(Blocked);
  fpSigAddSet(Blocked, SIGPIPE);
  If fpSigProcMask(SIG_BLOCK, @Blocked, @Previous) <> 0 Then
    Begin
      ErrorText := 'Unable to protect the pipe write.';
      Exit;
    End;
  fpSigEmptySet(Pending);
  {$IFDEF LINUX}
  { fpSigPending omits Linux's required sigset-size argument. }
  If do_syscall(syscall_nr_rt_sigpending, TSysParam(@Pending), TSysParam(8)) <> 0 Then
  {$ELSEIF DEFINED(DARWIN)}
  If DarwinSigPending(@Pending) <> 0 Then
  {$ELSE}
  If fpSigPending(Pending) <> 0 Then
  {$ENDIF}
    Begin
      fpSigProcMask(SIG_SETMASK, @Previous, Nil);
      ErrorText := 'Unable to inspect pending pipe signals.';
      Exit;
    End;
  HadPending := fpSigIsMember(Pending, SIGPIPE) = 1;
  Written := fpWrite(cint(Handle), Buf, Count);
  Err := fpGetErrno;
  If (Written < 0) And (Err = ESysEPIPE) And Not HadPending Then
    Begin
      {$IFDEF DARWIN}
      { sigwait returns at once when SIGPIPE is already pending, and would block if it is not. }
      Signo := 0;
      If (DarwinSigPending(@Pending) = 0) And (fpSigIsMember(Pending, SIGPIPE) = 1) Then
        DarwinSigWait(@Blocked, Signo);
      {$ELSE}
      WaitTime.tv_sec := 0;
      WaitTime.tv_nsec := 0;
      fpSigTimedWait(Blocked, Nil, @WaitTime);
      {$ENDIF}
    End;
  fpSigProcMask(SIG_SETMASK, @Previous, Nil);
  Closed := (Written < 0) And Not (Err In [ESysEAGAIN, ESysEINTR]);
  If Closed Then ErrorText := 'Pipe write failed with errno ' + IntToStr(Err) + '.';
  Again := (Written < 0) And (Err In [ESysEAGAIN, ESysEINTR]);
  Result := True;
  {$ELSE}
  ErrorText := 'Pipe write is not available on this host.';
  {$ENDIF}
End;

Procedure ClosePipeHandle(Var Handle: THandle);
Begin
  If Handle = 0 Then Exit;
  FileClose(Handle);
  Handle := 0;
End;

{$IFDEF WINDOWS}
Type
  PPipeOverlapped = ^TOverlapped;

Function PipeIsClosed(Err: DWORD): Boolean;
Begin
  Result := (Err = ERROR_BROKEN_PIPE) Or (Err = ERROR_NO_DATA) Or (Err = ERROR_PIPE_NOT_CONNECTED);
End;

Function CreateChildInputPipe(Out WriteHandle, ReadHandle: THandle; BufferBytes: Cardinal; Out ErrorText: String): Boolean;
Const
  MaxPipeAttempts = 4;
Var
  Attempt, SerialNumber: Integer;
  PipeName: UnicodeString;
  Inherit: TSecurityAttributes;
  Connect: TOverlapped;
  ConnectEvent: THandle;
  Err, WaitResult: DWORD;

  { Begin startup diagnostics. Capture codes before cleanup changes GetLastError. }
  Procedure PipeFailure(Const Operation: String; Code: DWORD);
  Begin
    ErrorText := Operation + ' failed with Windows error ' + IntToStr(Code) + '.';
  End;
  { End startup diagnostics. }

Begin
  Result := False;
  WriteHandle := 0;
  ReadHandle := 0;
  ErrorText := '';
  ConnectEvent := 0;
  If BufferBytes < 4096 Then BufferBytes := 4096;
  For Attempt := 1 To MaxPipeAttempts Do
    Begin
      SerialNumber := AtomicIncrement(PipeSerial);
      PipeName := '\\.\pipe\lazworkflow-codex-' + IntToStr(GetCurrentProcessId) + '-' + IntToStr(SerialNumber);
      WriteHandle := CreateNamedPipeW(PWideChar(PipeName), PIPE_ACCESS_OUTBOUND Or FILE_FLAG_OVERLAPPED,
        PIPE_TYPE_BYTE Or PIPE_READMODE_BYTE Or PIPE_WAIT, 1, BufferBytes, BufferBytes, 0, Nil);
      If WriteHandle <> INVALID_HANDLE_VALUE Then Break;
      Err := GetLastError;
      If Err <> ERROR_PIPE_BUSY Then Break;
    End;
  If WriteHandle = INVALID_HANDLE_VALUE Then
    Begin
      PipeFailure('CreateNamedPipeW', Err);
      WriteHandle := 0;
      Exit;
    End;
  FillChar(Inherit, SizeOf(Inherit), 0);
  Inherit.nLength := SizeOf(Inherit);
  Inherit.bInheritHandle := True;
  ReadHandle := CreateFileW(PWideChar(PipeName), GENERIC_READ, 0, @Inherit, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0);
  If ReadHandle = INVALID_HANDLE_VALUE Then
    Begin
      PipeFailure('CreateFileW', GetLastError);
      ClosePipeHandle(WriteHandle);
      ReadHandle := 0;
      Exit;
    End;
  { The client CreateFile already connected the pipe. ConnectNamedPipe records that on an overlapped server. }
  ConnectEvent := CreateEvent(Nil, True, False, Nil);
  If ConnectEvent = 0 Then
    Begin
      PipeFailure('CreateEvent', GetLastError);
      ClosePipeHandle(ReadHandle);
      ClosePipeHandle(WriteHandle);
      Exit;
    End;
  FillChar(Connect, SizeOf(Connect), 0);
  Connect.hEvent := ConnectEvent;
  If Not ConnectNamedPipe(WriteHandle, @Connect) Then
    Begin
      Err := GetLastError;
      If Err = ERROR_IO_PENDING Then
        Begin
          WaitResult := WaitForSingleObject(ConnectEvent, 1000);
          If WaitResult <> WAIT_OBJECT_0 Then
            Begin
              If WaitResult = WAIT_TIMEOUT Then
                ErrorText := 'Input pipe connection timed out after 1000 ms.'
              Else
                PipeFailure('WaitForSingleObject', GetLastError);
              CancelIo(WriteHandle);
              WaitForSingleObject(ConnectEvent, 1000);
              CloseHandle(ConnectEvent);
              ClosePipeHandle(ReadHandle);
              ClosePipeHandle(WriteHandle);
              Exit;
            End;
        End
      Else If Err <> ERROR_PIPE_CONNECTED Then
        Begin
          PipeFailure('ConnectNamedPipe', Err);
          CloseHandle(ConnectEvent);
          ClosePipeHandle(ReadHandle);
          ClosePipeHandle(WriteHandle);
          Exit;
        End;
    End;
  CloseHandle(ConnectEvent);
  Result := True;
End;

Procedure PreparePipeWrite(Var Slot: TPipeWriteSlot);
Var
  Overlapped: PPipeOverlapped;
Begin
  If Slot.Event <> 0 Then Exit;
  Slot.Event := CreateEvent(Nil, True, False, Nil);
  If Slot.Event = 0 Then Exit;
  New(Overlapped);
  FillChar(Overlapped^, SizeOf(TOverlapped), 0);
  Slot.State := Overlapped;
  Slot.Pending := False;
End;

Procedure ReleasePipeWrite(Handle: THandle; Var Slot: TPipeWriteSlot);
Var
  Overlapped: PPipeOverlapped;
Begin
  If Slot.Pending And (Handle <> 0) And (Slot.Event <> 0) Then
    Begin
      CancelIo(Handle);
      WaitForSingleObject(Slot.Event, 5000);
      Slot.Pending := False;
    End;
  If Slot.Event <> 0 Then
    Begin
      CloseHandle(Slot.Event);
      Slot.Event := 0;
    End;
  If Assigned(Slot.State) Then
    Begin
      Overlapped := PPipeOverlapped(Slot.State);
      Dispose(Overlapped);
      Slot.State := Nil;
    End;
End;

Function WritePipeNoBlock(Handle: THandle; Const Buf; Count: Integer; Var Slot: TPipeWriteSlot; Out Written: Integer;
  Out Closed, Again: Boolean; Out ErrorText: String): Boolean;
Var
  Overlapped: PPipeOverlapped;
  Transferred: DWORD;
  Err: DWORD;
Begin
  Written := 0;
  Closed := False;
  Again := False;
  ErrorText := '';
  Result := False;
  If (Handle = 0) Or (Count < 1) Or (Slot.Event = 0) Or Not Assigned(Slot.State) Then
    Begin
      ErrorText := 'Unable to write the Codex pipe.';
      Exit;
    End;
  Overlapped := PPipeOverlapped(Slot.State);
  If Slot.Pending Then
    Begin
      If WaitForSingleObject(Slot.Event, 0) <> WAIT_OBJECT_0 Then
        Begin
          Again := True;
          Result := True;
          Exit;
        End;
      If Not GetOverlappedResult(Handle, Overlapped^, Transferred, False) Then
        Begin
          Err := GetLastError;
          Slot.Pending := False;
          Closed := PipeIsClosed(Err);
          ErrorText := 'Pipe write failed with Windows error ' + IntToStr(Err) + '.';
          Result := Closed;
          Exit;
        End;
      Slot.Pending := False;
      Written := Transferred;
      Result := True;
      Exit;
    End;
  ResetEvent(Slot.Event);
  FillChar(Overlapped^, SizeOf(TOverlapped), 0);
  Overlapped^.hEvent := Slot.Event;
  If WriteFile(Handle, Buf, DWORD(Count), Transferred, POverlapped(Overlapped)) Then
    Begin
      Written := Transferred;
      Result := True;
      Exit;
    End;
  Err := GetLastError;
  If Err = ERROR_IO_PENDING Then
    Begin
      Slot.Pending := True;
      Again := True;
      Result := True;
      Exit;
    End;
  Closed := PipeIsClosed(Err);
  ErrorText := 'Pipe write failed with Windows error ' + IntToStr(Err) + '.';
  Result := Closed;
End;
{$ELSE}
Function CreateChildInputPipe(Out WriteHandle, ReadHandle: THandle; BufferBytes: Cardinal; Out ErrorText: String): Boolean;
Begin
  WriteHandle := 0;
  ReadHandle := 0;
  ErrorText := '';
  Result := False;
  If BufferBytes = 0 Then Exit;
End;

Procedure PreparePipeWrite(Var Slot: TPipeWriteSlot);
Begin
  Slot.Event := 0;
  Slot.Pending := False;
  Slot.State := Nil;
End;

Procedure ReleasePipeWrite(Handle: THandle; Var Slot: TPipeWriteSlot);
Begin
  If Handle = 0 Then Slot.Pending := False;
  Slot.Event := 0;
  Slot.Pending := False;
  Slot.State := Nil;
End;

Function WritePipeNoBlock(Handle: THandle; Const Buf; Count: Integer; Var Slot: TPipeWriteSlot; Out Written: Integer;
  Out Closed, Again: Boolean; Out ErrorText: String): Boolean;
Begin
  Result := WritePipeNoSignal(Handle, Buf, Count, Written, Closed, Again, ErrorText);
  If Slot.Pending Then Slot.Pending := False;
End;
{$ENDIF}

{$IFDEF WINDOWS}
Function SpawnDetached(Const Executable: String; Const Args: Array Of String; Out ErrorText: String): Boolean;
Var
  Proc: TProcessUTF8;
  I: Integer;
Begin
  Result := False;
  ErrorText := '';
  Proc := TProcessUTF8.Create(Nil);
  Try
    Proc.Executable := Executable;
    Proc.InheritHandles := False;
    Proc.Options := [poNewConsole];
    For I := 0 To High(Args) Do
      Proc.Parameters.Add(Args[I]);
    Try
      Proc.Execute;
      Result := True;
    Except
      On E: Exception Do
        ErrorText := 'Could not start Claude Code sign-in.';
    End;
  Finally
    Proc.Free;
  End;
End;
{$ENDIF}

{$IFDEF UNIX}
Function SpawnDetached(Const Executable: String; Const Args: Array Of String; Out ErrorText: String): Boolean;
Var
  Pid: TPid;
  Status: cint;
  Argv: PPChar;
  Owned: Array Of AnsiString;
  I, Count: Integer;
Begin
  Result := False;
  ErrorText := '';
  Status := 0;
  Owned := Nil;
  Pid := FpFork;
  If Pid < 0 Then
    Begin
      ErrorText := 'Could not start Claude Code sign-in.';
      Exit;
    End;
  If Pid = 0 Then
    Begin
      If FpFork = 0 Then
        Begin
          Count := Length(Args) + 2;
          SetLength(Owned, Count - 1);
          GetMem(Argv, Count * SizeOf(PChar));
          Owned[0] := Executable;
          Argv[0] := PChar(Owned[0]);
          For I := 0 To High(Args) Do
            Begin
              Owned[I + 1] := Args[I];
              Argv[I + 1] := PChar(Owned[I + 1]);
            End;
          Argv[Count - 1] := Nil;
          FpExecv(PChar(Executable), Argv);
          FpExit(127);
        End;
      FpExit(0);
    End;
  FpWaitPid(Pid, Status, 0);
  Result := True;
End;
{$ENDIF}

{$IF NOT DEFINED(UNIX) AND NOT DEFINED(WINDOWS)}
Function SpawnDetached(Const Executable: String; Const Args: Array Of String; Out ErrorText: String): Boolean;
Begin
  Result := False;
  ErrorText := 'Could not start Claude Code sign-in.';
End;
{$ENDIF}

Type
  TProgramFolderList = Array Of String;

Var
  { The IDE thread sets the list; a worker can read it while it starts a process. }
  ProgramFoldersLock: System.TRTLCriticalSection;
  ProgramFolders: TProgramFolderList;

Function ProgramFolderList: TProgramFolderList;
Begin
  Result := Nil;
  System.EnterCriticalSection(ProgramFoldersLock);
  Try
    Result := Copy(ProgramFolders);
  Finally
    System.LeaveCriticalSection(ProgramFoldersLock);
  End;
End;

Procedure SetProgramFolders(Const Folders: Array Of String);
Var
  Found: TProgramFolderList;
  I: Integer;
Begin
  Found := Nil;
  For I := 0 To High(Folders) Do
    If (Folders[I] <> '') And (Pos(PathSeparator, Folders[I]) = 0) And SysUtils.DirectoryExists(Folders[I]) Then
      Begin
        SetLength(Found, Length(Found) + 1);
        Found[High(Found)] := ExcludeTrailingPathDelimiter(Folders[I]);
      End;
  System.EnterCriticalSection(ProgramFoldersLock);
  Try
    ProgramFolders := Found;
  Finally
    System.LeaveCriticalSection(ProgramFoldersLock);
  End;
End;

Function FindInProgramFolders(Const ProgramName: String): String;
Var
  Folders: TProgramFolderList;
  Candidate: String;
  I: Integer;
Begin
  Result := '';
  If ProgramName = '' Then
    Exit;
  Folders := ProgramFolderList;
  For I := 0 To High(Folders) Do
    Begin
      Candidate := IncludeTrailingPathDelimiter(Folders[I]) + ProgramName;
      If SysUtils.FileExists(Candidate) And Not SysUtils.DirectoryExists(Candidate) Then
        Exit(Candidate);
    End;
End;

Procedure AddProgramFoldersToPath(Process: TProcess);
Var
  Folders: TProgramFolderList;
  PathText: String;
  I: Integer;
Begin
  If Not Assigned(Process) Then
    Exit;
  Folders := ProgramFolderList;
  If Length(Folders) = 0 Then
    Exit;
  { An empty Environment means the child inherits ours. Once it has one entry it has to have them all. }
  If Process.Environment.Count = 0 Then
    For I := 1 To SysUtils.GetEnvironmentVariableCount Do
      Process.Environment.Add(SysUtils.GetEnvironmentString(I));
  PathText := Process.Environment.Values['PATH'];
  For I := 0 To High(Folders) Do
    If Pos(PathSeparator + Folders[I] + PathSeparator, PathSeparator + PathText + PathSeparator) = 0 Then
      Begin
        If PathText <> '' Then
          PathText := PathText + PathSeparator;
        PathText := PathText + Folders[I];
      End;
  Process.Environment.Values['PATH'] := PathText;
End;

Initialization

System.InitCriticalSection(ProgramFoldersLock);

Finalization

{$IFDEF UNIX}
FreeAndNil(SessionStarter);
{$ENDIF}
System.DoneCriticalSection(ProgramFoldersLock);

End.
