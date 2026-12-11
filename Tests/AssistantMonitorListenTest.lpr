Program AssistantMonitorListenTest;

{ An occupied port must be reported as in use, not as the port number alone.
  Two pulses on one TLS connection both answer, the first after a long poll: the
  phone does not send Connection: close, so the threaded listener must read a
  second request from the socket it has just answered.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, Sockets, fpjson, jsonparser, ssockets, sslsockets, fphttpclient, opensslsockets,
  AssistantSessionObserve, AssistantMonitorSnapshot, AssistantMonitorPulse, AssistantMonitorStore, AssistantMonitorPair,
  AssistantMonitorServer, WorkflowSettings;

Const
  KeepAlivePort = 56133;
  KeepAliveBase = 'https://127.0.0.1:56133';

Type
  TFakeSource = Class(TMonitorSnapshotSource)
    Text: String;
    Function Fill(Snap: TMonitorSnapshot): Boolean; Override;
  End;

  { One keep-alive client, two requests. The first waits for a change, the second
    answers at once. Each new socket asks OnGetSocketHandler for its TLS handler. }
  TKeepAliveThread = Class(TThread)
    Token, Epoch, Failure: String;
    AfterRev: Int64;
    Sockets: Integer;
    FirstStatus, SecondStatus: Integer;
    FirstBody, SecondBody: String;
    FirstCloses, SecondCloses: Boolean;
    Procedure CountSocket(Sender: TObject; Const UseSSL: Boolean; Out AHandler: TSocketHandler);
    Procedure Execute; Override;
  End;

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

Function TFakeSource.Fill(Snap: TMonitorSnapshot): Boolean;
Begin
  Snap.Available := True;
  Snap.StatusText := Text;
  Result := True;
End;

Procedure TestBindText;
Var
  Holder: TSocket;
  Addr: TInetSockAddr;
  Failure, FreeText: String;
Begin
  Holder := fpSocket(AF_INET, SOCK_STREAM, 0);
  If Holder < 0 Then
    Begin
      Check('could not create a socket', False);
      Exit;
    End;
  FillChar(Addr, SizeOf(Addr), 0);
  Addr.sin_family := AF_INET;
  Addr.sin_port := HToNS(56129);
  Addr.sin_addr := StrToNetAddr('127.0.0.1');
  If fpBind(Holder, @Addr, SizeOf(Addr)) <> 0 Then
    Begin
      Check('could not hold 127.0.0.1:56129 errno=' + IntToStr(SocketError), False);
      CloseSocket(Holder);
      Exit;
    End;
  If fpListen(Holder, 1) <> 0 Then
    Begin
      Check('could not listen errno=' + IntToStr(SocketError), False);
      CloseSocket(Holder);
      Exit;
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
End;

Procedure TKeepAliveThread.CountSocket(Sender: TObject; Const UseSSL: Boolean; Out AHandler: TSocketHandler);
Var
  Handler: TSSLSocketHandler;
Begin
  Inc(Sockets);
  AHandler := Nil;
  If Not UseSSL Then
    Exit;
  Handler := TSSLSocketHandler.GetDefaultHandler;
  Handler.VerifyPeerCert := False; // The fixture uses a self-signed loopback certificate.
  AHandler := Handler;
End;

Procedure TKeepAliveThread.Execute;
Var
  Client: TFPHTTPClient;
  Reply: TStringStream;
  Stage: String;
Begin
  Stage := 'first pulse';
  Client := TFPHTTPClient.Create(Nil);
  Reply := TStringStream.Create('');
  Try
    Try
      Client.KeepConnection := True;
      Client.IOTimeout := 15000;
      Client.OnGetSocketHandler := @CountSocket;
      Client.AddHeader('Authorization', 'Bearer ' + Token);
      Client.HTTPMethod('GET', KeepAliveBase + '/v4/pulse?after=' + IntToStr(AfterRev) + '&epoch=' + Epoch + '&interval=50',
        Reply, [200]);
      FirstStatus := Client.ResponseStatusCode;
      FirstBody := Reply.DataString;
      FirstCloses := SameText(Client.GetHeader(Client.ResponseHeaders, 'Connection'), 'close');
      Stage := 'second pulse';
      Reply.Size := 0;
      Reply.Position := 0;
      Client.HTTPMethod('GET', KeepAliveBase + '/v4/pulse?after=0&epoch=another-epoch&interval=50', Reply, [200]);
      SecondStatus := Client.ResponseStatusCode;
      SecondBody := Reply.DataString;
      SecondCloses := SameText(Client.GetHeader(Client.ResponseHeaders, 'Connection'), 'close');
    Except
      On E: Exception Do
        Failure := Stage + ': ' + E.ClassName + ': ' + E.Message;
    End;
  Finally
    Reply.Free;
    Client.Free;
  End;
End;

Function MakeRoot: String;
Begin
  Result := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-monitor-keepalive-' + FormatDateTime('hhnnsszzz', Now);
  ForceDirectories(Result + PathDelim + '.assistant' + PathDelim + 'images');
End;

Function Publish(Source: TFakeSource; Const Text: String; Previous: Int64): Int64;
Var
  Start: QWord;
Begin
  Source.Text := Text;
  TouchAssistantMirror;
  Start := GetTickCount64;
  Result := Previous;
  While (Result = Previous) And (GetTickCount64 - Start < 2000) Do
    Begin
      CheckSynchronize(10);
      Result := MonitorSnapshotRev;
    End;
End;

Function PairToken: String;
Var
  Status: Integer;
  Answer: String;
  Reply: TJSONData;
Begin
  Result := '';
  If Not ServeMonitorPair('{"client_id":"keep-alive-test"}', Status, Answer) Or (Status <> 200) Then
    Exit;
  Reply := GetJSON(Answer);
  Try
    If Reply Is TJSONObject Then
      Result := TJSONObject(Reply).Get('token', '');
  Finally
    Reply.Free;
  End;
End;

Procedure TestTwoPulsesOnOneConnection;
Var
  Source: TFakeSource;
  Worker: TKeepAliveThread;
  Rev: Int64;
  Start: QWord;
  ErrorText, Token: String;
Begin
  Worker := Nil;
  SetMonitorStoreRoot(ExcludeTrailingPathDelimiter(MakeRoot));
  SetWorkflowSettingsDirectory(MonitorAssistantDirectory);
  BeginMonitorPairFixture(False);
  Source := TFakeSource.Create;
  Source.Text := 'ready';
  StartMonitorSnapshot(Source);
  Try
    If Not StartMonitorHttps('127.0.0.1', KeepAlivePort, ErrorText) Then
      Begin
        Check('HTTPS listener starts: ' + ErrorText, False);
        Exit;
      End;
    Token := PairToken;
    Check('the keep-alive test pairs', Token <> '');
    If Token = '' Then
      Exit;
    Rev := Publish(Source, 'ready', 0);
    Worker := TKeepAliveThread.Create(True);
    Worker.FreeOnTerminate := False;
    Worker.Token := Token;
    Worker.Epoch := MonitorPulseEpoch;
    Worker.AfterRev := Rev;
    Worker.Start;
    Start := GetTickCount64;
    While (MonitorPulseWaiting(Token) < 1) And (Not Worker.Finished) And (GetTickCount64 - Start < 5000) Do
      CheckSynchronize(10);
    Check('the first pulse waits as a long poll', MonitorPulseWaiting(Token) = 1);
    Publish(Source, 'changed', Rev);
    Start := GetTickCount64;
    While (Not Worker.Finished) And (GetTickCount64 - Start < 15000) Do
      CheckSynchronize(10);
    Check('both pulses finish', Worker.Finished);
    Worker.WaitFor;
    Check('no transport failure: ' + Worker.Failure, Worker.Failure = '');
    Check('the long poll answers', (Worker.FirstStatus = 200) And (Pos('"epoch":', Worker.FirstBody) > 0));
    Check('the long-poll answer keeps the connection', Not Worker.FirstCloses);
    Check('the second pulse answers', (Worker.SecondStatus = 200) And (Pos('"epoch":', Worker.SecondBody) > 0));
    Check('the second answer keeps the connection', Not Worker.SecondCloses);
    Check('both pulses use one TLS connection (sockets=' + IntToStr(Worker.Sockets) + ')', Worker.Sockets = 1);
  Finally
    Worker.Free;
    StopMonitorHttps;
    StopMonitorSnapshot;
    ResetMonitorPulseClients;
    EndMonitorPairFixture;
    SetWorkflowSettingsDirectory('');
  End;
End;

Begin
  FailCount := 0;
  TestBindText;
  TestTwoPulsesOnOneConnection;
  If FailCount <> 0 Then
    Begin
      WriteLn(FailCount, ' check(s) failed');
      Halt(1);
    End;
  WriteLn('listen bind text ok');
  WriteLn('pulse keep-alive ok');
End.
