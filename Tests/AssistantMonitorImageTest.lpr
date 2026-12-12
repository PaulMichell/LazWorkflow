Program AssistantMonitorImageTest;

{ Image bytes are the display file, and a slow read does not hold the pulse or a command.
  The listener's gzip body for large item, turn and pulse answers inflates back to the text.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, FileUtil, SyncObjs, fpjson, jsonparser, AssistantSessionObserve, AssistantMonitorSnapshot,
  AssistantMonitorPulse, AssistantMonitorStore, AssistantMonitorImages, AssistantMonitorPair, AssistantMonitorServer,
  fphttpclient, opensslsockets, WorkflowSettings, zstream, crc;

Var
  FailCount: Integer;
  TempSerial: Integer;
  CommandTick: QWord;

Type
  TFakeSource = Class(TMonitorSnapshotSource)
    Text: String;
    Function Fill(Snap: TMonitorSnapshot): Boolean; Override;
  End;

  TPulseThread = Class(TThread)
    AfterRev: Int64;
    Status: Integer;
    Body: String;
    FinishedTick: QWord;
    Procedure Execute; Override;
  End;

  TImageThread = Class(TThread)
    ImageId: String;
    Status: Integer;
    Data: TBytes;
    Procedure Execute; Override;
  End;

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

Function ReadLittleEndian(Data: TMemoryStream; At: Int64): Cardinal;
Var
  Bytes: PByte;
Begin
  Bytes := PByte(Data.Memory) + At;
  Result := Cardinal(Bytes[0]) Or (Cardinal(Bytes[1]) Shl 8) Or (Cardinal(Bytes[2]) Shl 16) Or (Cardinal(Bytes[3]) Shl 24);
End;

{ The listener's gzip body is one RFC 1952 member that inflates back to the text. }
Procedure TestGzipBody;
Var
  Body, Inflated: String;
  Encoded: TMemoryStream;
  Middle: TMemoryStream;
  Inflater: TDecompressionStream;
  Header: PByte;
  Index, Got: Integer;
Begin
  Check('gzip accepted plainly', MonitorAcceptsGzip('gzip'));
  Check('gzip accepted among others', MonitorAcceptsGzip('deflate, gzip;q=0.8, br'));
  Check('gzip refused at q zero', Not MonitorAcceptsGzip('gzip;q=0, *'));
  Check('wildcard stands for gzip', MonitorAcceptsGzip('identity, *;q=0.5'));
  Check('no header means no gzip', Not MonitorAcceptsGzip(''));
  Check('identity alone means no gzip', Not MonitorAcceptsGzip('identity'));
  Check('short body stays plain', Not MonitorShouldGzip('gzip', 'short', MonitorGzipReadMinimum));
  Body := '';
  For Index := 1 To 400 Do
    Body := Body + '- Line ' + IntToStr(Index) + ' of **Markdown** with `code` and tool output, ünïcode.' + LineEnding;
  Check('long body is gzipped', MonitorShouldGzip('gzip', Body, MonitorGzipPulseMinimum));
  Encoded := TMemoryStream.Create;
  Middle := TMemoryStream.Create;
  Try
    WriteMonitorGzip(Body, Encoded);
    Check('gzip is at least four times smaller', Encoded.Size * 4 <= Length(Body));
    Header := PByte(Encoded.Memory);
    Check('gzip magic and deflate method', (Header[0] = $1F) And (Header[1] = $8B) And (Header[2] = 8) And (Header[3] = 0));
    Check('gzip trailer carries the CRC-32',
      ReadLittleEndian(Encoded, Encoded.Size - 8) = crc32(crc32(0, Nil, 0), PByte(@Body[1]), Length(Body)));
    Check('gzip trailer carries the length', ReadLittleEndian(Encoded, Encoded.Size - 4) = Cardinal(Length(Body)));
    Middle.WriteBuffer((PByte(Encoded.Memory) + 10)^, Encoded.Size - 18);
    Middle.Position := 0;
    SetLength(Inflated, Length(Body) + 16);
    Inflater := TDecompressionStream.Create(Middle, True);
    Try
      Got := Inflater.Read(Inflated[1], Length(Inflated));
    Finally
      Inflater.Free;
    End;
    SetLength(Inflated, Got);
    Check('gzip inflates back to the body', Inflated = Body);
    Encoded.Clear;
    WriteMonitorGzip('', Encoded);
    Check('empty body is a valid member', (Encoded.Size >= 20) And (ReadLittleEndian(Encoded, Encoded.Size - 4) = 0));
  Finally
    Middle.Free;
    Encoded.Free;
  End;
End;

Procedure TPulseThread.Execute;
Begin
  ServeMonitorPulse('image', 'epoch-a', AfterRev, 150, Status, Body);
  FinishedTick := GetTickCount64;
End;

Procedure TImageThread.Execute;
Var
  Mime, ErrorBody: String;
Begin
  ReadMonitorDisplayImage(ImageId, Status, Mime, Data, ErrorBody);
End;

Procedure PostedCommand;
Begin
  CommandTick := GetTickCount64;
End;

Function MakeRoot: String;
Begin
  Inc(TempSerial);
  Result := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-monitor-image-' +
    FormatDateTime('hhnnsszzz', Now) + '-' + IntToStr(TempSerial);
  ForceDirectories(Result + PathDelim + '.assistant' + PathDelim + 'images');
  SetMonitorStoreRoot(ExcludeTrailingPathDelimiter(Result));
End;

Procedure WriteBytes(Const Path: String; Const Data: TBytes);
Var
  Stream: TFileStream;
Begin
  Stream := TFileStream.Create(Path, fmCreate);
  Try
    If Length(Data) > 0 Then
      Stream.WriteBuffer(Data[0], Length(Data));
  Finally
    Stream.Free;
  End;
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

Procedure TestBytesAndMissing;
Var
  Root, ErrorBody, Mime: String;
  Status: Integer;
  Data, ReadBack: TBytes;
  Index: Integer;
Begin
  Root := MakeRoot;
  SetLength(Data, 8);
  For Index := 0 To 7 Do
    Data[Index] := Index + 1;
  WriteBytes(Root + PathDelim + '.assistant' + PathDelim + 'images' + PathDelim + '11111111-1111-1111-1111-111111111111.png', Data);
  Check('display file is served', ReadMonitorDisplayImage('11111111-1111-1111-1111-111111111111', Status, Mime, ReadBack,
    ErrorBody) And (Status = 200));
  Check('response bytes equal the display file', (Length(ReadBack) = Length(Data)) And CompareMem(@ReadBack[0], @Data[0],
    Length(Data)));
  Check('mime comes from the display file', Mime = 'image/png');
  Check('missing image is 404', (Not ReadMonitorDisplayImage('22222222-2222-2222-2222-222222222222', Status, Mime, ReadBack,
    ErrorBody)) And (Status = 404) And (Pos('not_found', ErrorBody) > 0));
  SetLength(Data, MonitorImageMaxBytes + 1);
  FillChar(Data[0], Length(Data), 9);
  WriteBytes(Root + PathDelim + '.assistant' + PathDelim + 'images' + PathDelim + '33333333-3333-3333-3333-333333333333.png', Data);
  Check('oversized image is 413', (Not ReadMonitorDisplayImage('33333333-3333-3333-3333-333333333333', Status, Mime, ReadBack,
    ErrorBody)) And (Status = 413) And (Pos('too_large', ErrorBody) > 0));
End;

Procedure TestDoesNotBlockPulseOrCommand;
Var
  Source: TFakeSource;
  Pulse: TPulseThread;
  Image: TImageThread;
  Entered, ReleaseGate: PRTLEvent;
  Rev: Int64;
  Root, NoticedTick: QWord;
  Data: TBytes;
Begin
  Root := 0;
  Source := TFakeSource.Create;
  Source.Text := 'ready';
  SetMonitorStoreRoot(ExcludeTrailingPathDelimiter(MakeRoot));
  SetLength(Data, 4);
  Data[0] := 1;
  Data[1] := 2;
  Data[2] := 3;
  Data[3] := 4;
  WriteBytes(MonitorAssistantDirectory + 'images' + PathDelim + '44444444-4444-4444-4444-444444444444.png', Data);
  StartMonitorSnapshot(Source);
  SetMonitorPulseEpoch('epoch-a');
  Rev := Publish(Source, 'ready', 0);
  Pulse := TPulseThread.Create(True);
  Pulse.FreeOnTerminate := False;
  Pulse.AfterRev := Rev;
  Pulse.Start;
  While (MonitorPulseWaiting('image') < 1) And (Root < 200) Do
    Begin
      CheckSynchronize(10);
      Inc(Root);
    End;
  Check('pulse is waiting', MonitorPulseWaiting('image') = 1);
  Entered := RTLEventCreate;
  ReleaseGate := RTLEventCreate;
  SetMonitorImageReadGate(Entered, ReleaseGate);
  Image := TImageThread.Create(True);
  Image.FreeOnTerminate := False;
  Image.ImageId := '44444444-4444-4444-4444-444444444444';
  Image.Start;
  RTLEventWaitFor(Entered, 2000);
  Rev := Publish(Source, 'changed', Rev);
  NoticedTick := GetTickCount64;
  While (Pulse.FinishedTick = 0) And (GetTickCount64 - NoticedTick < 50) Do
    CheckSynchronize(1);
  Check('pulse answered without waiting for the image', (Pulse.FinishedTick <> 0) And (Pulse.FinishedTick <= NoticedTick + 50));
  CommandTick := 0;
  TThread.Queue(Nil, @PostedCommand);
  Root := GetTickCount64;
  While (CommandTick = 0) And (GetTickCount64 - Root < 50) Do
    CheckSynchronize(1);
  Check('command posted without waiting for the image', CommandTick <> 0);
  RTLEventSetEvent(ReleaseGate);
  Image.WaitFor;
  Check('slow image still returns the display bytes', (Image.Status = 200) And (Length(Image.Data) = 4));
  Pulse.WaitFor;
  Pulse.Free;
  Image.Free;
  SetMonitorImageReadGate(Nil, Nil);
  RTLEventDestroy(Entered);
  RTLEventDestroy(ReleaseGate);
  StopMonitorSnapshot;
  ResetMonitorPulseClients;
End;

Procedure TestImageRoute;
Const
  ListenerPort = 56132;
  ImagePrefix = 'https://127.0.0.1:56132/v4/images/';
  DisplayId = '11111111-1111-1111-1111-111111111111';
  MissingId = '22222222-2222-2222-2222-222222222222';
  OversizedId = '33333333-3333-3333-3333-333333333333';
Var
  Client: TFPHTTPClient;
  Reply: TStringStream;
  PairReply: TJSONData;
  Status: Integer;
  ErrorText, Answer, Token: String;

  Procedure GetImage(Const Suffix: String);
  Begin
    Reply.Size := 0;
    Reply.Position := 0;
    Client.HTTPMethod('GET', ImagePrefix + Suffix, Reply, [200, 404, 413]);
  End;

Begin
  SetWorkflowSettingsDirectory(MonitorAssistantDirectory);
  BeginMonitorPairFixture(False);
  Try
    If Not StartMonitorHttps('127.0.0.1', ListenerPort, ErrorText) Then
      Begin
        Check('HTTPS listener starts: ' + ErrorText, False);
        Exit;
      End;
    If Not ServeMonitorPair('{"client_id":"image-route-test"}', Status, Answer) Or (Status <> 200) Then
      Begin
        Check('image route test pairs', False);
        Exit;
      End;
    PairReply := GetJSON(Answer);
    Try
      Token := TJSONObject(PairReply).Get('token', '');
    Finally
      PairReply.Free;
    End;
    Client := TFPHTTPClient.Create(Nil);
    Reply := TStringStream.Create('');
    Try
      Client.VerifySSLCertificate := False; // The fixture uses a self-signed loopback certificate.
      Client.IOTimeout := 5000;
      Client.AddHeader('Authorization', 'Bearer ' + Token);
      GetImage(DisplayId);
      Check('image route streams the display bytes', (Client.ResponseStatusCode = 200) And
        (Reply.DataString = #1#2#3#4#5#6#7#8));
      Check('image route sends image/png', Client.GetHeader(Client.ResponseHeaders, 'Content-Type') = 'image/png');
      GetImage(MissingId);
      Check('image route reports missing as 404', (Client.ResponseStatusCode = 404) And (Pos('not_found', Reply.DataString) > 0));
      GetImage(OversizedId);
      Check('image route reports oversized as 413', (Client.ResponseStatusCode = 413) And (Pos('too_large', Reply.DataString) > 0));
      GetImage('');
      Check('image route rejects an empty ID', Client.ResponseStatusCode = 404);
      GetImage(DisplayId + '/');
      Check('image route rejects a trailing slash', Client.ResponseStatusCode = 404);
      GetImage(DisplayId + '/nested');
      Check('image route rejects a nested ID', Client.ResponseStatusCode = 404);
    Finally
      Reply.Free;
      Client.Free;
    End;
  Finally
    StopMonitorHttps;
    EndMonitorPairFixture;
    SetWorkflowSettingsDirectory('');
  End;
End;

Begin
  FailCount := 0;
  TempSerial := 0;
  TestGzipBody;
  TestBytesAndMissing;
  If ParamStr(1) = '--https' Then
    TestImageRoute;
  TestDoesNotBlockPulseOrCommand;
  If FailCount = 0 Then
    WriteLn('AssistantMonitorImageTest passed')
  Else
    Begin
      WriteLn(FailCount, ' check(s) failed');
      Halt(1);
    End;
End.
