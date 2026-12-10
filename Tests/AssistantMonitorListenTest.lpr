Program AssistantMonitorListenTest;

{ An occupied port must be reported as in use, not as the port number alone.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, SysUtils, Sockets, AssistantMonitorServer;

Var
  FailCount: Integer;
  Holder: TSocket;
  Addr: TInetSockAddr;
  Failure, FreeText: String;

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

Begin
  FailCount := 0;
  Holder := fpSocket(AF_INET, SOCK_STREAM, 0);
  If Holder < 0 Then
    Begin
      WriteLn('FAIL could not create a socket');
      Halt(1);
    End;
  FillChar(Addr, SizeOf(Addr), 0);
  Addr.sin_family := AF_INET;
  Addr.sin_port := HToNS(56129);
  Addr.sin_addr := StrToNetAddr('127.0.0.1');
  If fpBind(Holder, @Addr, SizeOf(Addr)) <> 0 Then
    Begin
      WriteLn('FAIL could not hold 127.0.0.1:56129 errno=', SocketError);
      Halt(1);
    End;
  If fpListen(Holder, 1) <> 0 Then
    Begin
      WriteLn('FAIL could not listen errno=', SocketError);
      Halt(1);
    End;
  Try
    Failure := MonitorBindFailureText('127.0.0.1', 56129);
    Check('occupied port names the address', Pos('127.0.0.1:56129', Failure) > 0);
    Check('occupied port says it is in use', Pos('already in use', Failure) > 0);
    Check('occupied port does not use the port as the only reason', Failure <> '56129');
  Finally
    CloseSocket(Holder);
  End;
  FreeText := MonitorBindFailureText('127.0.0.1', 56129);
  Check('free port has no bind failure', FreeText = '');
  If FailCount <> 0 Then
    Halt(1);
  WriteLn('listen bind text ok');
End.
