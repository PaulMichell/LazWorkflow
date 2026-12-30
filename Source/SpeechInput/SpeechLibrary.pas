Unit SpeechLibrary;

{ Finds and loads the speech and audio libraries on each platform (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils, DynLibs;

Type
  TSpeechLibraryKind = (slkPortAudio, slkVosk, slkSherpa, slkWhisper);

  { In order of how much each tells the user. When every place fails, the greatest state is the one reported. }
  TSpeechLibraryState = (slsMissing, slsUnusable, slsOtherProcessor, slsLoaded);

  TSpeechLibrary = Record
    State: TSpeechLibraryState;
    Handle: TLibHandle;
    FileName: String;
    Reason: String; { empty when loaded }
  End;

/// The places to try, in order: the saved path, the speech folder, then the system. Either of the first two may be empty.
Function SpeechLibraryCandidates(Kind: TSpeechLibraryKind; Const SavedPath, SpeechFolder: String): TStringArray;

{ A loaded library is never unloaded. Audio and recognition libraries start threads and register exit handlers that do not
  survive it, and loading the same file again only adds a reference. }
Function LoadSpeechLibrary(Kind: TSpeechLibraryKind; Const SavedPath, SpeechFolder: String): TSpeechLibrary;
/// Tries exactly these files. A name without a folder is looked up by the system.
Function LoadSpeechLibraryFrom(Kind: TSpeechLibraryKind; Const FileNames: TStringArray): TSpeechLibrary;

/// False and Nil when the library has no such function.
Function BindSpeechFunction(Const Loaded: TSpeechLibrary; Const FunctionName: String; Out Address: Pointer): Boolean;

/// The same for a function of another library, which Loaded needs and which lies beside it. Only Windows uses CompanionName, a file name
/// without a folder. Other systems search the libraries that Loaded needs by themselves.
Function BindCompanionFunction(Const Loaded: TSpeechLibrary; Const CompanionName, FunctionName: String; Out Address: Pointer): Boolean;

/// The path of an existing file or folder in the bytes that a C library opens it by. False when Windows has no such bytes for it.
Function NativePathBytes(Const Path: String; Out PathBytes: RawByteString): Boolean;

/// False only when the file's header names another processor. An unreadable or unknown file is left for the loader to judge.
Function LibraryFitsProcessor(Const FileName: String): Boolean;

Implementation

Uses
  {$IFDEF WINDOWS}
  Windows,
  {$ENDIF}
  Classes;

Const
  DisplayNames: Array[TSpeechLibraryKind] Of String = ('PortAudio', 'Vosk', 'sherpa-onnx', 'whisper.cpp');
  { In the speech folder. These two consist of several files, so each has a folder of its own. }
  LibraryFolders: Array[TSpeechLibraryKind] Of String = ('', '', 'sherpa-onnx', 'whisper.cpp');

  { Several names for one library are separated by spaces. }
  {$IF DEFINED(WINDOWS)}
  { PortAudio has no official Windows binary, and builds differ in name. The first is the one that SpeechInstaller installs. }
  LibraryNames: Array[TSpeechLibraryKind] Of String = ('libportaudio64bit.dll libportaudio.dll portaudio_x64.dll portaudio.dll',
    'libvosk.dll', 'sherpa-onnx-c-api.dll', 'whisper.dll');
  {$ELSEIF DEFINED(DARWIN)}
  LibraryNames: Array[TSpeechLibraryKind] Of String = ('libportaudio.dylib', 'libvosk.dylib', 'libsherpa-onnx-c-api.dylib',
    'libwhisper.1.dylib');
  {$ELSE}
  LibraryNames: Array[TSpeechLibraryKind] Of String = ('libportaudio.so.2', 'libvosk.so', 'libsherpa-onnx-c-api.so', 'libwhisper.so.1');
  {$ENDIF}

  { This processor in ELF, Mach-O and PE headers. Zero turns the check off. }
  {$IF DEFINED(CPUX86_64)}
  ElfProcessor = 62;
  MachProcessor = $01000007;
  PEProcessor = $8664;
  {$ELSEIF DEFINED(CPUAARCH64)}
  ElfProcessor = 183;
  MachProcessor = $0100000C;
  PEProcessor = $AA64;
  {$ELSEIF DEFINED(CPUI386)}
  ElfProcessor = 3;
  MachProcessor = 7;
  PEProcessor = $014C;
  {$ELSE}
  ElfProcessor = 0;
  MachProcessor = 0;
  PEProcessor = 0;
  {$ENDIF}

  HeaderSize = 4096;

Function HasFolder(Const FileName: String): Boolean;
Begin
  Result := ExtractFileName(FileName) <> FileName;
End;

Function SpeechLibraryCandidates(Kind: TSpeechLibraryKind; Const SavedPath, SpeechFolder: String): TStringArray;

  Procedure Add(Const FileName: String);
  Begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := FileName;
  End;

  Procedure AddNames(Const Folder: String);
  Var
    LibraryName: String;
  Begin
    For LibraryName In LibraryNames[Kind].Split([' ']) Do
      Add(Folder + LibraryName);
  End;

Begin
  Result := Nil;
  If Trim(SavedPath) <> '' Then
    Add(ExpandFileName(Trim(SavedPath)));
  If Trim(SpeechFolder) <> '' Then
    AddNames(IncludeTrailingPathDelimiter(IncludeTrailingPathDelimiter(ExpandFileName(Trim(SpeechFolder))) + LibraryFolders[Kind]));
  AddNames('');
End;

Function LibraryFitsProcessor(Const FileName: String): Boolean;
Var
  Header: TBytes;
  Stream: TFileStream;
  Count, Index, Offset: Integer;

  { Zero past the end of what was read. }
  Function Number(Position, Size: Integer; BigEndian: Boolean): LongWord;
  Var
    Step: Integer;
  Begin
    Result := 0;
    If (Position < 0) Or (Position > Count - Size) Then
      Exit;
    For Step := 0 To Size - 1 Do
      If BigEndian Then
        Result := (Result Shl 8) Or Header[Position + Step]
      Else
        Result := Result Or (LongWord(Header[Position + Step]) Shl (8 * Step));
  End;

Begin
  Result := True;
  If ElfProcessor = 0 Then
    Exit;
  Header := Nil;
  SetLength(Header, HeaderSize);
  Try
    Stream := TFileStream.Create(FileName, fmOpenRead Or fmShareDenyNone);
    Try
      Count := Stream.Read(Header[0], HeaderSize);
    Finally
      Stream.Free;
    End;
  Except
    On EStreamError Do
      Exit;
  End;
  If Number(0, 4, True) = $7F454C46 Then
    Result := Number(18, 2, Header[5] = 2) = ElfProcessor
  Else If (Number(0, 4, False) = $FEEDFACF) Or (Number(0, 4, False) = $FEEDFACE) Then
    Result := Number(4, 4, False) = MachProcessor
  Else If Number(0, 4, True) = $CAFEBABE Then
    Begin
      { A universal file lists several processors. }
      Result := False;
      For Index := 0 To Integer(Number(4, 4, True) And $FF) - 1 Do
        If Number(8 + Index * 20, 4, True) = MachProcessor Then
          Result := True;
    End
  Else If Number(0, 2, True) = $4D5A Then
    Begin
      Offset := Integer(Number(60, 4, False) And $FFFFFF);
      If Number(Offset, 4, True) = $50450000 Then
        Result := Number(Offset + 4, 2, False) = PEProcessor;
    End;
End;

{$IFDEF WINDOWS}
Function OpenLibrary(Const FileName: String; Out Handle: TLibHandle; Out ErrorText: String): TSpeechLibraryState;
Const
  { The program's folder and System32. Leaves out the current folder, which in the IDE can be any project. }
  SearchDefaultFolders = $00001000;
Var
  Flags, ErrorCode: DWORD;
  OldMode: UINT;
Begin
  ErrorText := '';
  Result := slsLoaded;
  Flags := SearchDefaultFolders;
  If HasFolder(FileName) Then
    Flags := LOAD_WITH_ALTERED_SEARCH_PATH;
  OldMode := SetErrorMode(SEM_FAILCRITICALERRORS Or SEM_NOOPENFILEERRORBOX);
  Handle := TLibHandle(LoadLibraryExW(PWideChar(UTF8Decode(FileName)), 0, Flags));
  ErrorCode := GetLastError;
  SetErrorMode(OldMode);
  If Handle <> NilHandle Then
    Exit;
  ErrorText := SysErrorMessage(ErrorCode) + ' (Windows error ' + IntToStr(ErrorCode) + ')';
  { With a folder the file itself is there, so this is about another one that it needs. Windows does not say which. }
  If ErrorCode = ERROR_MOD_NOT_FOUND Then
    ErrorText := ErrorText + '. Another file that it needs is missing. Installing the Microsoft Visual C++ Redistributable may help.';
  { Windows gives this for a damaged file too. With a folder, the header has already shown that the processor is right. }
  If (ErrorCode = ERROR_BAD_EXE_FORMAT) And Not HasFolder(FileName) Then
    Result := slsOtherProcessor
  Else If (ErrorCode = ERROR_MOD_NOT_FOUND) And Not HasFolder(FileName) Then
    Result := slsMissing
  Else
    Result := slsUnusable;
End;
{$ELSE}
Function OpenLibrary(Const FileName: String; Out Handle: TLibHandle; Out ErrorText: String): TSpeechLibraryState;
Begin
  ErrorText := '';
  Result := slsLoaded;
  Handle := DynLibs.LoadLibrary(FileName);
  If Handle <> NilHandle Then
    Exit;
  ErrorText := GetLoadErrorStr;
  { The rest of the message may be translated, so only its fixed parts are read. }
  If (Pos('ELFCLASS', ErrorText) > 0) Or (Pos('incompatible architecture', ErrorText) > 0) Then
    Result := slsOtherProcessor
  Else If HasFolder(FileName) Then
    Result := slsUnusable
  {$IFDEF DARWIN}
  Else If Pos('Library not loaded', ErrorText) = 0 Then
    Result := slsMissing
  {$ELSE}
  { The message starts with the file that was not found: this library, or one that it needs. }
  Else If Pos(FileName + ':', ErrorText) = 1 Then
    Result := slsMissing
  {$ENDIF}
  Else
    Result := slsUnusable;
End;
{$ENDIF}

{$IFDEF WINDOWS}
{ C file functions read a path in the system's code page, not in UTF-8 as the LCL gives it. False when a letter is not in it. }
Function ToSystemCodePage(Const WidePath: UnicodeString; Out PathBytes: RawByteString): Boolean;
Const
  NoSimilarLetters = $00000400; { a similar letter would name another file }
Var
  Size: Integer;
  Replaced: BOOL;
Begin
  PathBytes := '';
  If GetACP = CP_UTF8 Then
    Begin
      PathBytes := UTF8Encode(WidePath);
      Exit(True);
    End;
  Replaced := False;
  Size := WideCharToMultiByte(CP_ACP, NoSimilarLetters, PWideChar(WidePath), Length(WidePath), Nil, 0, Nil, @Replaced);
  Result := (Size > 0) And Not Replaced;
  If Not Result Then
    Exit;
  SetLength(PathBytes, Size);
  WideCharToMultiByte(CP_ACP, NoSimilarLetters, PWideChar(WidePath), Length(WidePath), PAnsiChar(PathBytes), Size, Nil, Nil);
End;

Function NativePathBytes(Const Path: String; Out PathBytes: RawByteString): Boolean;
Var
  WidePath, ShortPath: UnicodeString;
  Size: DWORD;
Begin
  WidePath := UnicodeString(Path);
  Result := ToSystemCodePage(WidePath, PathBytes);
  If Result Then
    Exit;
  { The short name has plain letters only. Not every disk has short names. }
  Size := GetShortPathNameW(PWideChar(WidePath), Nil, 0);
  If Size = 0 Then
    Exit;
  ShortPath := '';
  SetLength(ShortPath, Size);
  Size := GetShortPathNameW(PWideChar(WidePath), PWideChar(ShortPath), Size);
  SetLength(ShortPath, Size);
  Result := (Size > 0) And ToSystemCodePage(ShortPath, PathBytes);
End;
{$ELSE}
Function NativePathBytes(Const Path: String; Out PathBytes: RawByteString): Boolean;
Begin
  PathBytes := Path;
  Result := True;
End;
{$ENDIF}

Function TryLibrary(Kind: TSpeechLibraryKind; Const FileName: String): TSpeechLibrary;
Var
  ErrorText: String;
Begin
  Result := Default(TSpeechLibrary);
  Result.State := slsMissing;
  Result.Handle := NilHandle;
  Result.FileName := FileName;
  ErrorText := '';
  If HasFolder(FileName) And Not FileExists(FileName) Then
    Exit;
  If HasFolder(FileName) And Not LibraryFitsProcessor(FileName) Then
    Result.State := slsOtherProcessor
  Else
    Result.State := OpenLibrary(FileName, Result.Handle, ErrorText);
  Case Result.State Of
    slsOtherProcessor:
      Result.Reason := DisplayNames[Kind] + ' was found, but it is built for another processor: ' + FileName + '. This program needs the ' +
        {$I %FPCTARGETCPU%} + ' version.';
    slsUnusable:
      Result.Reason := DisplayNames[Kind] + ' was found but could not be loaded from ' + FileName + ': ' + ErrorText;
  Else
    { A missing file is described once, with every place that was tried. }
  End;
End;

Function LoadSpeechLibraryFrom(Kind: TSpeechLibraryKind; Const FileNames: TStringArray): TSpeechLibrary;
Var
  FileName, Places: String;
  Attempt: TSpeechLibrary;
Begin
  Result := Default(TSpeechLibrary);
  Result.State := slsMissing;
  Result.Handle := NilHandle;
  Places := '';
  For FileName In FileNames Do
    Begin
      Attempt := TryLibrary(Kind, FileName);
      If Attempt.State > Result.State Then
        Result := Attempt;
      If Result.State = slsLoaded Then
        Exit;
      If Places <> '' Then
        Places := Places + ', ';
      Places := Places + FileName;
    End;
  If Result.State = slsMissing Then
    Result.Reason := DisplayNames[Kind] + ' was not found. Install it, or choose its file in Settings. Looked for: ' + Places + '.';
End;

Function LoadSpeechLibrary(Kind: TSpeechLibraryKind; Const SavedPath, SpeechFolder: String): TSpeechLibrary;
Begin
  Result := LoadSpeechLibraryFrom(Kind, SpeechLibraryCandidates(Kind, SavedPath, SpeechFolder));
End;

Function BindSpeechFunction(Const Loaded: TSpeechLibrary; Const FunctionName: String; Out Address: Pointer): Boolean;
Begin
  Address := Nil;
  If Loaded.State = slsLoaded Then
    Address := GetProcedureAddress(Loaded.Handle, FunctionName);
  Result := Assigned(Address);
End;

{$IFDEF WINDOWS}
Function BindCompanionFunction(Const Loaded: TSpeechLibrary; Const CompanionName, FunctionName: String; Out Address: Pointer): Boolean;
Const
  LongestPath = 32767;
Var
  CompanionPath: UnicodeString;
  Companion: HMODULE;
Begin
  Result := BindSpeechFunction(Loaded, FunctionName, Address);
  If Result Or (Loaded.State <> slsLoaded) Then
    Exit;
  CompanionPath := '';
  SetLength(CompanionPath, LongestPath);
  SetLength(CompanionPath, GetModuleFileNameW(Loaded.Handle, PWideChar(CompanionPath), LongestPath));
  CompanionPath := ExtractFilePath(CompanionPath) + UnicodeString(CompanionName);
  { With its folder, so that a library of the same name from another folder is not taken. }
  Companion := GetModuleHandleW(PWideChar(CompanionPath));
  If Companion <> 0 Then
    Address := GetProcedureAddress(Companion, FunctionName);
  Result := Assigned(Address);
End;
{$ELSE}
{$PUSH}{$HINTS OFF}
Function BindCompanionFunction(Const Loaded: TSpeechLibrary; Const CompanionName, FunctionName: String; Out Address: Pointer): Boolean;
Begin
  Result := BindSpeechFunction(Loaded, FunctionName, Address);
End;
{$POP}
{$ENDIF}

End.
