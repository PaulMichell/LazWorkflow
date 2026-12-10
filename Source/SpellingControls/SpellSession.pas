Unit SpellSession;

{ Spell settings and engine loader for TSpellMemo (c) 2026 Michell Computing.

  Language, library path, and dictionary directory live here. A host may
  attach checker events; the memo never reads that host's config. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, SpellEngine, SpellCheckerOptions;

Type
  TSpellReadyEvent = Function: Boolean Of Object;
  TSpellCheckEvent = Function(Const WordText: String): Boolean Of Object;
  TSpellSuggestEvent = Function(Const WordText: String; MaxCount: Integer): TSpellStringArray Of Object;
  TSpellAddEvent = Function(Const WordText: String): Boolean Of Object;
  TSpellIgnoreEvent = Procedure(Const WordText: String) Of Object;

  TSpellSession = Class
  Private
    FEngineKind: TSpellEngineKind;
    FLanguage: String;
    FLibraryPath: String;
    FDictionaryDirectory: String;
    FPersonalFileName: String;
    FEngine: TSpellEngine;
    FPersonal: TSpellWordSet;
    FSessionIgnore: TSpellWordSet;
    FLastStatus: String;
    FListeners: Array Of TMethod;
    FOnReady: TSpellReadyEvent;
    FOnCheckWord: TSpellCheckEvent;
    FOnSuggest: TSpellSuggestEvent;
    FOnAddToPersonal: TSpellAddEvent;
    FOnIgnoreWord: TSpellIgnoreEvent;
  Public
    Constructor Create;
    Destructor Destroy; Override;
    Procedure Apply;
    Procedure ReleaseOwnEngine;
    Function UsesHostChecker: Boolean;
    Function IsReady: Boolean;
    Function IsWordCorrect(Const WordText: String): Boolean;
    Function GetSuggestions(Const WordText: String; MaxCount: Integer): TSpellStringArray;
    Function AddToPersonal(Const WordText: String): Boolean;
    Procedure IgnoreWord(Const WordText: String);
    Procedure RegisterChangedHandler(Handler: TNotifyEvent);
    Procedure UnregisterChangedHandler(Handler: TNotifyEvent);
    Procedure NotifyChanged;
    Property EngineKind: TSpellEngineKind Read FEngineKind Write FEngineKind;
    Property Language: String Read FLanguage Write FLanguage;
    Property LibraryPath: String Read FLibraryPath Write FLibraryPath;
    Property DictionaryDirectory: String Read FDictionaryDirectory Write FDictionaryDirectory;
    Property PersonalFileName: String Read FPersonalFileName Write FPersonalFileName;
    Property LastStatus: String Read FLastStatus Write FLastStatus;
    Property OnReady: TSpellReadyEvent Read FOnReady Write FOnReady;
    Property OnCheckWord: TSpellCheckEvent Read FOnCheckWord Write FOnCheckWord;
    Property OnSuggest: TSpellSuggestEvent Read FOnSuggest Write FOnSuggest;
    Property OnAddToPersonal: TSpellAddEvent Read FOnAddToPersonal Write FOnAddToPersonal;
    Property OnIgnoreWord: TSpellIgnoreEvent Read FOnIgnoreWord Write FOnIgnoreWord;
  End;

Function SharedSpellSession: TSpellSession;
Function LoadSpellEngine(Kind: TSpellEngineKind; Const Language, LibraryPath, DictionaryDirectory: String;
  Out Status: String): TSpellEngine;

Implementation

Uses
  SpellEngineHunspell, SpellEngineAspell, SpellEngineWindows{$IFDEF DARWIN}, SpellEngineMacOS{$ENDIF};

Var
  SharedSession: TSpellSession;

Function SharedSpellSession: TSpellSession;
Begin
  If Not Assigned(SharedSession) Then
    SharedSession := TSpellSession.Create;
  Result := SharedSession;
End;

Function LoadSpellEngine(Kind: TSpellEngineKind; Const Language, LibraryPath, DictionaryDirectory: String;
  Out Status: String): TSpellEngine;

  Function TryKind(LoadKind: TSpellEngineKind): TSpellEngine;
  Begin
    Result := Nil;
    Case LoadKind Of
      {$IFDEF DARWIN}
      sekMacOS: Result := TMacSpellEngine.Create(Language);
      {$ENDIF}
      sekWindows:
        Result := TWindowsSpellEngine.Create(Language, LibraryPath, DictionaryDirectory);
      sekHunspell:
        Result := THunspellEngine.Create(Language, LibraryPath, DictionaryDirectory);
      sekAspell:
        Result := TAspellEngine.Create(Language, LibraryPath, DictionaryDirectory);
    Else
      Exit;
    End;
    If Result.Load Then
      Exit;
    Status := Result.LastError;
    FreeAndNil(Result);
  End;

Var
  Kinds: TSpellEngineKindArray;
  Index: Integer;
Begin
  Result := Nil;
  Status := '';
  If Kind = sekNone Then
    Status := 'No engine loaded — memo only'
  Else If Kind = sekAuto Then
    Begin
      Kinds := AvailableEngineKinds;
      For Index := 0 To High(Kinds) Do
        Begin
          Result := TryKind(Kinds[Index]);
          If Assigned(Result) Then
            Break;
        End;
    End
  Else
    Result := TryKind(Kind);
  If Assigned(Result) And Result.IsReady Then
    Status := SpellEngineKindToText(Result.EngineKind) + ' ready (' + Result.ResolvedLanguage + ')'
  Else If Status = '' Then
    Status := 'No engine loaded — memo only';
End;

Constructor TSpellSession.Create;
Begin
  Inherited Create;
  FEngineKind := sekAuto;
  FLanguage := '';
  FLibraryPath := '';
  FDictionaryDirectory := '';
  FPersonalFileName := '';
  FEngine := Nil;
  FPersonal := TSpellWordSet.Create;
  FSessionIgnore := TSpellWordSet.Create;
  FLastStatus := 'No engine loaded — memo only';
  FListeners := Nil;
  FOnReady := Nil;
  FOnCheckWord := Nil;
  FOnSuggest := Nil;
  FOnAddToPersonal := Nil;
  FOnIgnoreWord := Nil;
End;

Destructor TSpellSession.Destroy;
Begin
  FOnReady := Nil;
  FOnCheckWord := Nil;
  FOnSuggest := Nil;
  FOnAddToPersonal := Nil;
  FOnIgnoreWord := Nil;
  FreeAndNil(FEngine);
  FreeAndNil(FSessionIgnore);
  FreeAndNil(FPersonal);
  Inherited Destroy;
End;

Function TSpellSession.UsesHostChecker: Boolean;
Begin
  Result := Assigned(FOnCheckWord) Or Assigned(FOnReady);
End;

Procedure TSpellSession.ReleaseOwnEngine;
Begin
  FreeAndNil(FEngine);
End;

Procedure TSpellSession.Apply;
Var
  Status: String;
Begin
  If UsesHostChecker Then
    Exit;
  FreeAndNil(FEngine);
  FPersonal.LoadFromFile(FPersonalFileName);
  FEngine := LoadSpellEngine(FEngineKind, FLanguage, FLibraryPath, FDictionaryDirectory, Status);
  FLastStatus := Status;
  NotifyChanged;
End;

Function TSpellSession.IsReady: Boolean;
Begin
  If Assigned(FOnReady) Then
    Exit(FOnReady());
  Result := Assigned(FEngine) And FEngine.IsReady;
End;

Function TSpellSession.IsWordCorrect(Const WordText: String): Boolean;
Begin
  If Assigned(FOnCheckWord) Then
    Exit(FOnCheckWord(WordText));
  Result := True;
  If Trim(WordText) = '' Then
    Exit;
  If FPersonal.Contains(WordText) Or FSessionIgnore.Contains(WordText) Then
    Exit;
  If Assigned(FEngine) And FEngine.IsReady Then
    Result := FEngine.CheckWord(WordText);
End;

Function TSpellSession.GetSuggestions(Const WordText: String; MaxCount: Integer): TSpellStringArray;
Begin
  If Assigned(FOnSuggest) Then
    Exit(FOnSuggest(WordText, MaxCount));
  Result := EmptySpellSuggestions;
  If Assigned(FEngine) And FEngine.IsReady Then
    Result := FEngine.GetSuggestions(WordText, MaxCount);
End;

Function TSpellSession.AddToPersonal(Const WordText: String): Boolean;
Var
  ErrorText: String;
Begin
  If Assigned(FOnAddToPersonal) Then
    Exit(FOnAddToPersonal(WordText));
  Result := True;
  If FPersonal.Contains(WordText) Then
    Exit;
  FPersonal.Add(WordText);
  If (Trim(FPersonalFileName) <> '') And (Not FPersonal.SaveToFile(FPersonalFileName, ErrorText)) Then
    Begin
      FPersonal.Remove(WordText);
      FLastStatus := 'Could not save personal dictionary: ' + ErrorText;
      Result := False;
      Exit;
    End;
  If Assigned(FEngine) And FEngine.IsReady Then
    FEngine.AddToSession(WordText);
  NotifyChanged;
End;

Procedure TSpellSession.IgnoreWord(Const WordText: String);
Begin
  If Assigned(FOnIgnoreWord) Then
    Begin
      FOnIgnoreWord(WordText);
      Exit;
    End;
  FSessionIgnore.Add(WordText);
  NotifyChanged;
End;

Procedure TSpellSession.RegisterChangedHandler(Handler: TNotifyEvent);
Var
  Method: TMethod;
  Index: Integer;
Begin
  Method := TMethod(Handler);
  For Index := 0 To High(FListeners) Do
    If (FListeners[Index].Code = Method.Code) And (FListeners[Index].Data = Method.Data) Then
      Exit;
  SetLength(FListeners, Length(FListeners) + 1);
  FListeners[High(FListeners)] := Method;
End;

Procedure TSpellSession.UnregisterChangedHandler(Handler: TNotifyEvent);
Var
  Method: TMethod;
  Index, Last: Integer;
Begin
  Method := TMethod(Handler);
  Last := High(FListeners);
  For Index := 0 To Last Do
    If (FListeners[Index].Code = Method.Code) And (FListeners[Index].Data = Method.Data) Then
      Begin
        FListeners[Index] := FListeners[Last];
        SetLength(FListeners, Last);
        Exit;
      End;
End;

Procedure TSpellSession.NotifyChanged;
Var
  Index: Integer;
  Handler: TNotifyEvent;
  Snapshot: Array Of TMethod;
Begin
  Snapshot := Nil;
  SetLength(Snapshot, Length(FListeners));
  For Index := 0 To High(FListeners) Do
    Snapshot[Index] := FListeners[Index];
  For Index := 0 To High(Snapshot) Do
    Begin
      Handler := TNotifyEvent(Snapshot[Index]);
      If Assigned(Handler) Then
        Handler(Self);
    End;
End;

Initialization

SharedSession := TSpellSession.Create;

Finalization

FreeAndNil(SharedSession);

End.
