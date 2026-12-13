Program AspellDiscoveryTest;

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads, BaseUnix,{$ENDIF}
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  {$IFDEF FRAME_TEST}Interfaces, Forms, SpellCheckerSettingsFrame, SpellCheckerOptions,{$ENDIF}
  Classes, SysUtils, SpellEngineAspell;

Const
  DictionaryCount = 1024;
  Padding = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789--';
  FinalDictionary = 'final-fixture-dictionary';

Type
  TObserver = Class
    Calls: Integer;
    Procedure Received(Sender: TObject);
  End;

  {$IFDEF FRAME_TEST}
  TTestFrame = Class(TSpellCheckerSettingsFrame)
  Protected
    Function AspellCommand: String; Override;
  End;

Function TTestFrame.AspellCommand: String;
Begin
  Result := ExpandFileName(ParamStr(0));
End;
  {$ENDIF}

Var
  Fixture, Marker, Executable: String;
  Observer: TObserver;

Procedure Check(Condition: Boolean; Const Detail: String);
Begin
  If Not Condition Then
    Raise Exception.Create(Detail);
End;

Procedure TObserver.Received(Sender: TObject);
Begin
  Check(GetCurrentThreadID = MainThreadID, 'Callback off main thread');
  Inc(Calls);
End;

Procedure SaveValue(Const FileName, Value: String);
Var
  Data: TStringList;
Begin
  Data := TStringList.Create;
  Try
    Data.Add(Value);
    Data.SaveToFile(FileName);
  Finally
    Data.Free;
  End;
End;

Function ReadValue(Const FileName: String): String;
Var
  Data: TStringList;
Begin
  Data := TStringList.Create;
  Try
    Data.LoadFromFile(FileName);
    Result := Trim(Data.Text);
  Finally
    Data.Free;
  End;
End;

Procedure EmitDictionaries;
Var
  Index: Integer;
  Scenario: String;
Begin
  Check(ParamStr(2) = 'dicts', 'Wrong arguments');
  Scenario := ReadValue(Fixture);
  If Scenario = 'empty' Then
    Exit;
  If Scenario = 'slow' Then
    Begin
      SaveValue(Marker, IntToStr(GetProcessID));
      Sleep(15000);
    End;
  If Scenario = 'delay' Then
    Sleep(150);
  For Index := 1 To DictionaryCount Do
    Begin
      WriteLn(Padding + 'dictionary-', Index);
      WriteLn(StdErr, Padding + 'diagnostic-', Index);
    End;
  WriteLn(FinalDictionary);
  WriteLn('  ' + FinalDictionary + ' ');
  WriteLn;
  If Scenario = 'fail' Then
    Halt(7);
End;

Procedure RunCase(Const Scenario, ExpectedError: String; Limit: Cardinal = 5000);
Var
  Worker: TAspellDiscovery;
  Command: String;
  Index: Integer;
  Started: QWord;
Begin
  SaveValue(Fixture, Scenario);
  Command := Executable;
  If Scenario = 'missing' Then
    Command := Command + '.missing';
  Observer.Calls := 0;
  Started := GetTickCount64;
  Worker := TAspellDiscovery.Create(@Observer.Received, Command, Limit);
  Try
    If Scenario = 'delay' Then
      Check(Not Worker.Finished, 'Blocked caller');
    While (Observer.Calls = 0) And (GetTickCount64 - Started < 7000) Do
      CheckSynchronize(10);
    Check(Observer.Calls = 1, Scenario + ' callback count');
    If ExpectedError <> '' Then
      Check(Pos(ExpectedError, Worker.ErrorMessage) > 0, Scenario + ' unexpected error ' + Worker.ErrorMessage)
    Else
      Check(Worker.ErrorMessage = '', Worker.ErrorMessage);
    If (ExpectedError <> '') Or (Scenario = 'empty') Then
      Check(Worker.Names.Count = 0, 'Published partial output')
    Else
      Begin
        Check(Worker.Names.Count = DictionaryCount + 1, 'Wrong dictionary count');
        For Index := 1 To DictionaryCount Do
          Check(Worker.Names[Index-1] = Padding + 'dictionary-' + IntToStr(Index), 'Unexpected dictionary');
        Check(Worker.Names[DictionaryCount] = FinalDictionary, 'Missing final dictionary');
      End;
  Finally
    Worker.Free;
  End;
  WriteLn('PASS ', Scenario);
End;

Procedure CheckQueuedClose;
Var
  Worker: TAspellDiscovery;
  Started: QWord;
Begin
  SaveValue(Fixture, 'empty');
  Observer.Calls := 0;
  Started := GetTickCount64;
  Worker := TAspellDiscovery.Create(@Observer.Received, Executable);
  Try
    While Not Worker.Finished And (GetTickCount64 - Started < 3000) Do
      Sleep(5);
    Check(Worker.Finished, 'Completion was not queued');
  Finally
    Worker.Free;
  End;
  CheckSynchronize(50);
  Check(Observer.Calls = 0, 'Queued callback after close');
  WriteLn('PASS queued close');
End;

Procedure CheckClose(UseFrame: Boolean);
Var
  Requester: TObject;
  Started: QWord;
  ChildID: Integer;
  {$IFDEF WINDOWS}ChildHandle: THandle;{$ENDIF}
  {$IFDEF FRAME_TEST}
  Options: TSpellCheckerOptions;
  Frame: TTestFrame;
  {$ENDIF}
Begin
  DeleteFile(Marker);
  SaveValue(Fixture, 'slow');
  Observer.Calls := 0;
  Started := GetTickCount64;
  {$IFDEF FRAME_TEST}
  If UseFrame Then
    Begin
      Frame := TTestFrame.Create(Nil);
      Requester := Frame;
      Options := TSpellCheckerOptions.Create;
      Try
        Frame.OptionsToControls(Options);
      Finally
        Options.Free;
      End;
    End
  Else
  {$ENDIF}
    Requester := TAspellDiscovery.Create(@Observer.Received, Executable);
  Try
    While Not FileExists(Marker) And (GetTickCount64 - Started < 3000) Do
      Sleep(5);
    Check(FileExists(Marker), 'Child did not start');
    ChildID := StrToInt(ReadValue(Marker));
    {$IFDEF WINDOWS}
    ChildHandle := OpenProcess(SYNCHRONIZE, False, ChildID);
    Check(ChildHandle <> 0, 'Cannot observe child');
    {$ENDIF}
  Finally
    Requester.Free;
  End;
  CheckSynchronize(50);
  Check(Observer.Calls = 0, 'Stale callback');
  {$IFDEF WINDOWS}
  Try
    Check(WaitForSingleObject(ChildHandle, 500) = WAIT_OBJECT_0, 'Child still running');
  Finally
    CloseHandle(ChildHandle);
  End;
  {$ELSE}
  Check(fpKill(ChildID, 0) <> 0, 'Child still running');
  {$ENDIF}
  Check(GetTickCount64 - Started < 4000, 'Close waited for timeout');
  WriteLn('PASS cancel, settings frame = ', UseFrame);
End;

Begin
  Executable := ExpandFileName(ParamStr(0));
  Fixture := Executable + '.scenario';
  Marker := Executable + '.pid';
  If ParamStr(1) = 'dump' Then
    Begin
      EmitDictionaries;
      Exit;
    End;
  {$IFDEF FRAME_TEST}Application.Initialize;{$ENDIF}
  Observer := TObserver.Create;
  Try
    RunCase('missing', '.missing');
    RunCase('fail', 'code 7');
    RunCase('empty', '');
    RunCase('delay', '');
    RunCase('slow', 'timed out', 250);
    CheckQueuedClose;
    CheckClose(False);
    {$IFDEF FRAME_TEST}CheckClose(True);{$ENDIF}
  Finally
    Observer.Free;
    DeleteFile(Fixture);
    DeleteFile(Marker);
  End;
End.
