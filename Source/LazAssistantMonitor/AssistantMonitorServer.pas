Unit AssistantMonitorServer;

{ HTTPS listener for the remote monitor (c) 2026 Michell Computing.

  TFPHttpServer, threaded, with the minted DER certificate. Active blocks the
  caller, so the accept loop runs on its own thread. On Unix, SIGPIPE is ignored
  before listen: fphttpserver does not do that, and a dropped phone would
  otherwise kill the IDE. Stop closes the listening socket before the accept
  thread is joined. TThread.WaitFor pumps the IDE message loop and can crash
  shutdown while the port is still held. fphttpserver reports a failed bind as
  the port number, so the operating-system error is read before listen. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils;

Function StartMonitorHttps(Const Address: String; Port: Integer; Out ErrorText: String): Boolean;
Procedure StopMonitorHttps;
Function MonitorHttpsRunning: Boolean;
Function MonitorHttpsAddress: String;
Function MonitorHttpsPort: Integer;
{ Empty when a listening socket can be created. Otherwise the reason bind would fail. }
Function MonitorBindFailureText(Const Address: String; Port: Integer): String;

Implementation

Uses
  {$IFDEF UNIX}
  BaseUnix, cthreads,
  {$ENDIF}
  {$IFDEF WINDOWS}
  Windows,
  {$ENDIF}
  Classes, SyncObjs, fpjson, fphttpserver, ssockets, Sockets, openssl, AssistantHttps, AssistantMonitorSettings, AssistantMonitorTls, WorkflowLog,
  AssistantMonitorPulse, AssistantMonitorStore, AssistantMonitorImages, AssistantMonitorCommands, AssistantMonitorPair,
  AssistantMonitorCodec, AssistantMonitorSnapshot,
  AssistantMonitorApproval;

Type
  TMonitorListenThread = Class(TThread)
    Server: TFPHttpServer;
    ReadyEvent: TEvent;
    Listening: Boolean;
    StartupError: String;
    Procedure AcceptIdle(Sender: TObject);
    Procedure Execute; Override;
  End;

  TMonitorHttps = Class
    Server: TFPHttpServer;
    Listen: TMonitorListenThread;
    Address: String;
    Port: Integer;
    Epoch: String;
    CommandGeneration: QWord;
    Stopping: Boolean;
    Procedure HandleRequest(Sender: TObject; Var ARequest: TFPHTTPConnectionRequest;
      Var AResponse: TFPHTTPConnectionResponse);
  End;

  { Static call on a TInetServer. Close is protected and clears the descriptor after
    closesocket, so the destructor does not close a number Windows may have reused. }
  TListenSocketAccess = Class(TInetServer)
  Public
    Procedure ReleaseListen;
  End;

  TMonitorHttpServer = Class(TFPHttpServer)
  Public
    Procedure ReleaseListen;
  Protected
    Procedure CreateServerSocket; Override;
  End;

Var
  Live: TMonitorHttps;

Function MonitorHttpsRunning: Boolean;
Begin
  Result := Assigned(Live) And Assigned(Live.Listen) And (Not Live.Listen.Finished);
End;

Function MonitorHttpsAddress: String;
Begin
  If Assigned(Live) Then
    Result := Live.Address
  Else
    Result := '';
End;

Function MonitorHttpsPort: Integer;
Begin
  If Assigned(Live) Then
    Result := Live.Port
  Else
    Result := 0;
End;

Function ErrorJson(Const Reason, MessageText: String): String;
Begin
  Result := MonitorErrorJson(Reason, MessageText);
End;

Procedure WriteError(Var AResponse: TFPHTTPConnectionResponse; Status: Integer; Const Reason, MessageText: String);
Begin
  AResponse.Code := Status;
  AResponse.ContentType := 'application/json; charset=utf-8';
  AResponse.Content := ErrorJson(Reason, MessageText);
End;

Function RequestPath(Const Uri: String): String;
Var
  QueryAt: Integer;
Begin
  QueryAt := Pos('?', Uri);
  If QueryAt > 0 Then
    Result := Copy(Uri, 1, QueryAt - 1)
  Else
    Result := Uri;
End;

Function BearerToken(ARequest: TFPHTTPConnectionRequest): String;
Var
  Header: String;
Begin
  Result := '';
  Header := Trim(ARequest.GetFieldByName('Authorization'));
  If Header = '' Then
    Exit;
  If Not SameText(Copy(Header, 1, 7), 'Bearer ') Then
    Exit;
  Result := Trim(Copy(Header, 8, MaxInt));
End;

Function TokenAccepted(Const Token: String): Boolean;
Var
  Status: Integer;
  Body: String;
Begin
  Result := MonitorAuthorize(Token, Status, Body) = maAccepted;
End;

Function NewEpoch: String;
Var
  Guid: TGuid;
Begin
  CreateGUID(Guid);
  Result := LowerCase(GUIDToString(Guid));
  Result := StringReplace(Result, '{', '', []);
  Result := StringReplace(Result, '}', '', []);
  Result := StringReplace(Result, '-', '', [rfReplaceAll]);
End;

Function AddressInUse(Err: Integer): Boolean;
Begin
  {$IFDEF UNIX}
  Result := Err = ESysEADDRINUSE;
  {$ELSE}
  { 10048 is WSAEADDRINUSE. 10013 is WSAEACCES, which Windows returns when this
    socket sets SO_REUSEADDR and another program already holds the address. }
  Result := (Err = 10048) Or (Err = 10013);
  {$ENDIF}
End;

Function AddressNotLocal(Err: Integer): Boolean;
Begin
  {$IFDEF UNIX}
  Result := Err = ESysEADDRNOTAVAIL;
  {$ELSE}
  Result := Err = 10049;
  {$ENDIF}
End;

Function MonitorBindFailureText(Const Address: String; Port: Integer): String;
Var
  Sock: TSocket;
  Addr: TInetSockAddr;
  Reuse, Err: Integer;
Begin
  Result := '';
  If (Address = '') Or (Port <= 0) Or (Port > 65535) Then
    Begin
      Result := 'The monitor bind address or port is not valid.';
      Exit;
    End;
  Sock := fpSocket(AF_INET, SOCK_STREAM, 0);
  If Sock < 0 Then
    Begin
      Result := 'Could not create a socket for ' + Address + ':' + IntToStr(Port) + '.';
      Exit;
    End;
  Try
    Reuse := 1;
    fpSetSockOpt(Sock, SOL_SOCKET, SO_REUSEADDR, @Reuse, SizeOf(Reuse));
    Addr.sin_family := AF_INET;
    FillChar(Addr, SizeOf(Addr), 0);
    Addr.sin_family := AF_INET;
    Addr.sin_port := HToNS(Port);
    Addr.sin_addr := StrToNetAddr(Address);
    If fpBind(Sock, @Addr, SizeOf(Addr)) = 0 Then
      Exit;
    Err := SocketError;
    If AddressInUse(Err) Then
      Result := Address + ':' + IntToStr(Port) + ' is already in use (socket error ' + IntToStr(Err) +
        '). Another program still holds that address, often a previous Lazarus that did not release the listener.'
    Else If AddressNotLocal(Err) Then
      Result := Address + ' is not an address of this computer (socket error ' + IntToStr(Err) + ').'
    Else
      Result := 'Binding ' + Address + ':' + IntToStr(Port) + ' failed. Socket error ' + IntToStr(Err) + '.';
  Finally
    CloseSocket(Sock);
  End;
End;

Procedure TListenSocketAccess.ReleaseListen;
Begin
  StopAccepting(False);
  Inherited Close;
End;

Procedure TMonitorHttpServer.CreateServerSocket;
Var
  Reuse: Integer;
Begin
  Inherited CreateServerSocket;
  If Not Assigned(Server) Then
    Exit;
  Reuse := 1;
  fpSetSockOpt(Server.FPSocket.FD, SOL_SOCKET, SO_REUSEADDR, @Reuse, SizeOf(Reuse));
  {$IFDEF WINDOWS}
  { A restarted IDE must not inherit the listening socket and keep the port. }
  SetHandleInformation(Server.FPSocket.FD, HANDLE_FLAG_INHERIT, 0);
  {$ENDIF}
End;

Procedure TMonitorHttpServer.ReleaseListen;
Begin
  If Assigned(Server) Then
    TListenSocketAccess(Server).ReleaseListen;
End;

Procedure ReleaseListenSocket(HttpServer: TFPHttpServer);
Begin
  If HttpServer Is TMonitorHttpServer Then
    TMonitorHttpServer(HttpServer).ReleaseListen;
End;

Function ListenThreadStopped(Thread: TThread; TimeoutMs: Integer): Boolean;
Var
  Started: QWord;
Begin
  Result := False;
  If Not Assigned(Thread) Then
    Exit(True);
  Started := GetTickCount64;
  While Not Thread.Finished Do
    Begin
      If GetTickCount64 - Started >= TimeoutMs Then
        Exit;
      Sleep(10);
    End;
  Result := True;
End;

Procedure TMonitorListenThread.AcceptIdle(Sender: TObject);
Begin
  If Listening Then
    Exit;
  Listening := True;
  ReadyEvent.SetEvent;
End;

Procedure TMonitorListenThread.Execute;
Begin
  Try
    Try
      Server.Active := True;
    Except
      On Error: Exception Do
        If Listening Then
          WorkflowLogger.Warning('AssistantMonitor', 'listener accept ended: ' + Error.Message)
        Else
          StartupError := Error.Message;
    End;
  Finally
    ReadyEvent.SetEvent;
  End;
End;

Function QueryValue(Const Uri, Name: String): String;
Var
  Query, Part, Key: String;
  At, Amp: Integer;
Begin
  Result := '';
  At := Pos('?', Uri);
  If At = 0 Then
    Exit;
  Query := Copy(Uri, At + 1, MaxInt);
  While Query <> '' Do
    Begin
      Amp := Pos('&', Query);
      If Amp = 0 Then
        Begin
          Part := Query;
          Query := '';
        End
      Else
        Begin
          Part := Copy(Query, 1, Amp - 1);
          Delete(Query, 1, Amp);
        End;
      At := Pos('=', Part);
      If At = 0 Then
        Continue;
      Key := Copy(Part, 1, At - 1);
      If SameText(Key, Name) Then
        Exit(Copy(Part, At + 1, MaxInt));
    End;
End;

Procedure TMonitorHttps.HandleRequest(Sender: TObject; Var ARequest: TFPHTTPConnectionRequest;
  Var AResponse: TFPHTTPConnectionResponse);
Const
  ImagePrefix = '/v4/images/';
Var
  Path, Method, PulseBody, ReadBody, ReadETag, ImageId, ImageMime, ImageError, CommandBody: String;
  Hello: TJSONObject;
  ImageStream: TStream;
  Capabilities: TStringList;
  PulseStatus, ReadStatus, ImageStatus, CommandStatus, CapabilityIndex, AuthStatus: Integer;
  AuthBody: String;
Begin
  Path := RequestPath(ARequest.URI);
  If (Length(Path) > 1) And (Path[Length(Path)] = '/') And (Copy(Path, 1, Length(ImagePrefix)) <> ImagePrefix) Then
    Delete(Path, Length(Path), 1);
  Method := UpperCase(ARequest.Method);
  If Stopping Then
    Begin
      WriteError(AResponse, 503, 'no_session', 'The listener is stopping.');
      Exit;
    End;
  If Path <> '/v4/pair' Then
    Begin
      MonitorAuthorize(BearerToken(ARequest), AuthStatus, AuthBody);
      If AuthStatus <> 200 Then
        Begin
          AResponse.Code := AuthStatus;
          AResponse.ContentType := 'application/json; charset=utf-8';
          AResponse.Content := AuthBody;
          Exit;
        End;
    End;
  If (Path = '/v4/pair') And (Method = 'POST') Then
    Begin
      ServeMonitorPair(ARequest.Content, AuthStatus, AuthBody);
      AResponse.Code := AuthStatus;
      AResponse.ContentType := 'application/json; charset=utf-8';
      AResponse.Content := AuthBody;
      Exit;
    End;
  If (Path = '/v4/pulse') And (Method = 'GET') Then
    Begin
      ServeMonitorPulse(BearerToken(ARequest), QueryValue(ARequest.URI, 'epoch'),
        StrToInt64Def(QueryValue(ARequest.URI, 'after'), 0),
        StrToIntDef(QueryValue(ARequest.URI, 'interval'), -1),
        QueryValue(ARequest.URI, 'held_id'),
        StrToIntDef(QueryValue(ARequest.URI, 'held_bytes'), 0),
        QueryValue(ARequest.URI, 'held_check'), QueryValue(ARequest.URI, 'applied') = '1', PulseStatus, PulseBody);
      If PulseStatus = 200 Then
        NoteMonitorPulseAnswered(ARequest.RemoteAddress, ARequest.UserAgent, Length(PulseBody));
      AResponse.Code := PulseStatus;
      AResponse.ContentType := 'application/json; charset=utf-8';
      AResponse.Content := PulseBody;
      Exit;
    End;
  If (Method = 'GET') And (Copy(Path, 1, Length(ImagePrefix)) = ImagePrefix) Then
    Begin
      ImageId := Copy(Path, Length(ImagePrefix) + 1, MaxInt);
      If (ImageId = '') Or (Pos('/', ImageId) > 0) Then
        Begin
          WriteError(AResponse, 404, 'not_found', 'That monitor path is not available.');
          Exit;
        End;
      ImageStream := Nil;
      If OpenMonitorDisplayImage(ImageId, ImageStream, ImageMime, ImageStatus, ImageError) Then
        Begin
          AResponse.Code := 200;
          AResponse.ContentType := ImageMime;
          AResponse.SetCustomHeader('Cache-Control', 'immutable');
          AResponse.ContentStream := ImageStream;
          AResponse.FreeContentStream := True;
        End
      Else
        Begin
          AResponse.Code := ImageStatus;
          AResponse.ContentType := 'application/json; charset=utf-8';
          AResponse.Content := ImageError;
        End;
      Exit;
    End;
  If (Method = 'GET') And (Path = '/v4/approval') Then
    Begin
      AResponse.Code := 200;
      AResponse.ContentType := 'application/json; charset=utf-8';
      AResponse.Content := MonitorApprovalJson;
      Exit;
    End;
  If (Method = 'GET') And ServeMonitorRead(Path, ARequest.URI, ARequest.GetFieldByName('If-None-Match'),
    ReadStatus, ReadETag, ReadBody) Then
    Begin
      AResponse.Code := ReadStatus;
      If ReadETag <> '' Then
        AResponse.SetCustomHeader('ETag', '"' + ReadETag + '"');
      If ReadStatus <> 304 Then
        Begin
          If SameText(Path, '/v4/plan/document') Then
            AResponse.ContentType := MonitorPlanDocumentContentType
          Else
            AResponse.ContentType := 'application/json; charset=utf-8';
          AResponse.Content := ReadBody;
        End;
      Exit;
    End;
  If (Path = '/v4/commands') And (Method = 'POST') Then
    Begin
      ServeMonitorCommand(ARequest.Content, CommandStatus, CommandBody, CommandGeneration);
      AResponse.Code := CommandStatus;
      AResponse.ContentType := 'application/json; charset=utf-8';
      AResponse.Content := CommandBody;
      Exit;
    End;
  If (Path = '/v4/hello') And (Method = 'GET') Then
    Begin
      Capabilities := TStringList.Create;
      Try
        AddMonitorCommandCapabilities(Capabilities);
        AResponse.Code := 200;
        AResponse.ContentType := 'application/json; charset=utf-8';
        AResponse.Content := MonitorHelloJson(Epoch, MonitorSnapshotRev, Capabilities);
      Finally
        Capabilities.Free;
      End;
      Exit;
    End;
  WriteError(AResponse, 404, 'not_found', 'That monitor path is not available.');
End;

Function StartMonitorHttps(Const Address: String; Port: Integer; Out ErrorText: String): Boolean;
Var
  CertificateDer, KeyDer: TBytes;
  Host: TMonitorHttps;
  Context: PSSL_CTX;
Begin
  Result := False;
  ErrorText := '';
  CertificateDer := Nil;
  KeyDer := Nil;
  If MonitorHttpsRunning Then
    Begin
      Result := True;
      Exit;
    End;
  If (Address = '') Or (Port <= 0) Or (Port > 65535) Then
    Begin
      ErrorText := 'The monitor bind address or port is not valid.';
      Exit;
    End;
  {$IFDEF UNIX}
  fpSignal(SIGPIPE, SignalHandler(SIG_IGN));
  {$ENDIF}
  If Not EnsureOpenSSLReady(ErrorText) Or
    Not EnsureMonitorHostCertificate(ErrorText) Or
    Not LoadMonitorDerFile(MonitorCertificateFile, CertificateDer, ErrorText) Or
    Not LoadMonitorDerFile(MonitorKeyFile, KeyDer, ErrorText) Then
    Begin
      ErrorText := 'TLS setup: ' + ErrorText;
      Exit;
    End;
  Context := SslCtxNew(SslTLSMethod);
  If Not Assigned(Context) Then
    Begin
      ErrorText := 'TLS setup: could not create the OpenSSL context.';
      Exit;
    End;
  Try
    If (SslCtxUseCertificateASN1(Context, Length(CertificateDer), CertificateDer) <> 1) Or
      (SslCtxUsePrivateKeyASN1(EVP_PKEY_RSA, Context, KeyDer, Length(KeyDer)) <> 1) Or
      (SslCtxCheckPrivateKeyFile(Context) <> 1) Then
      Begin
        ErrorText := 'TLS setup: the monitor certificate or private key is invalid, or they do not match.';
        Exit;
      End;
  Finally
    SslCtxFree(Context);
  End;
  ErrorText := MonitorBindFailureText(Address, Port);
  If ErrorText <> '' Then
    Begin
      ErrorText := 'Bind/listen: ' + ErrorText;
      Exit;
    End;
  Host := TMonitorHttps.Create;
  Host.Address := Address;
  Host.Port := Port;
  Host.Epoch := NewEpoch;
  Host.CommandGeneration := MonitorCommandGeneration;
  SetMonitorPulseEpoch(Host.Epoch);
  Host.Server := TMonitorHttpServer.Create(Nil);
  Host.Server.Threaded := True;
  Host.Server.UseSSL := True;
  { KeepConnections defaults to False, and a threaded listener only waits for another
    request when KeepConnectionTimeout is greater than zero. Without both, every
    response closes the socket and does not say so. The phone's OkHttp lanes then
    reuse that socket and read zero bytes. Hold the connection a minute longer than
    OkHttp's five-minute pool, so the phone closes an idle lane first. }
  Host.Server.KeepConnections := True;
  Host.Server.KeepConnectionTimeout := 360000;
  Host.Server.Address := Address;
  Host.Server.Port := Port;
  Host.Server.CertificateData.Certificate.Value := Copy(CertificateDer);
  Host.Server.CertificateData.PrivateKey.Value := Copy(KeyDer);
  Host.Server.OnRequest := @Host.HandleRequest;
  Host.Listen := TMonitorListenThread.Create(True);
  Host.Listen.FreeOnTerminate := False;
  Host.Listen.Server := Host.Server;
  Host.Listen.ReadyEvent := TEvent.Create(Nil, True, False, '');
  Host.Server.AcceptIdleTimeOut := 50;
  Host.Server.OnAcceptIdle := @Host.Listen.AcceptIdle;
  Live := Host;
  Host.Listen.Start;
  If Host.Listen.ReadyEvent.WaitFor(5000) <> wrSignaled Then
    ErrorText := 'Bind/listen: timed out waiting for ' + Address + ':' + IntToStr(Port)
  Else If Not Host.Listen.Listening Then
    Begin
      ErrorText := MonitorBindFailureText(Address, Port);
      If ErrorText = '' Then
        ErrorText := Host.Listen.StartupError;
      If ErrorText = '' Then
        ErrorText := 'The listener stopped before it accepted a connection.';
      ErrorText := 'Bind/listen: ' + ErrorText;
    End;
  If ErrorText <> '' Then
    Begin
      StopMonitorHttps;
      Exit;
    End;
  Result := True;
  WorkflowLogger.Info('AssistantMonitor', 'listen start bind=' + Address + ' port=' + IntToStr(Port));
End;

Procedure StopMonitorHttps;
Var
  Host: TMonitorHttps;
Begin
  Host := Live;
  If Assigned(Host) And Host.Stopping Then
    Exit;
  If Assigned(Host) Then
    Begin
      Host.Stopping := True;
      AdvanceMonitorCommandGeneration;
    End;
  ReleaseMonitorSlot;
  If Not Assigned(Host) Then
    Exit;
  CancelMonitorPulses;
  WaitMonitorPulses;
  { Close the port before joining. A later access violation must not leave it held.
    Do not call TThread.WaitFor: it pumps the IDE loop during shutdown. }
  ReleaseListenSocket(Host.Server);
  Try
    If Assigned(Host.Server) Then
      Host.Server.Active := False;
    If (Not Assigned(Host.Listen)) Or ListenThreadStopped(Host.Listen, 3000) Then
      Begin
        If Assigned(Host.Listen) Then
          Begin
            FreeAndNil(Host.Listen.ReadyEvent);
            FreeAndNil(Host.Listen);
          End;
        FreeAndNil(Host.Server);
      End
    Else If Assigned(WorkflowLogger) Then
      WorkflowLogger.Warning('AssistantMonitor', 'listener thread did not stop; the port was closed');
  Finally
    Live := Nil;
    If Not Assigned(Host.Listen) Then
      Host.Free;
  End;
  WorkflowLogger.Info('AssistantMonitor', 'listen stop');
End;

End.