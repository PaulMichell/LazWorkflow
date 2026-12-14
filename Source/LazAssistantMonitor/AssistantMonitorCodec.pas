Unit AssistantMonitorCodec;

{ Version 4 JSON encoders for the monitor contract (c) 2026 Michell Computing.

  The listener and the fixture test both call these functions. A golden file
  that changes without a matching encoder change fails that test.

  A live item carries text unless the phone already holds all of it: either
  its held cursor ends at the item's last byte, or the pulse it acknowledged
  delivered the whole item at the same revision and length. Delivered lists
  the items this answer completes, for the caller to remember by revision. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, AssistantMonitorSnapshot;

Const
  MonitorPulseTextCap = 16384;

Type
  { A live item the phone holds in full once it has applied one pulse. }
  TMonitorPulseHeld = Record
    Id: AnsiString;
    Revision: QWord;
    Bytes: Integer;
  End;
  TMonitorPulseHeldArray = Array Of TMonitorPulseHeld;

Function MonitorJsonQuote(Const Value: String): String;
Function MonitorErrorJson(Const Reason, MessageText: String): String;
Function MonitorDoneJson(Const State, TurnId: String): String;
Function MonitorPairJson(Const Token, HostName, Fingerprint: String): String;
Function MonitorHelloJson(Const Epoch: String; Rev: Int64; Capabilities: TStrings): String;
Function MonitorPulseJson(Snap: TMonitorSnapshot; Const Epoch, ServerTime: String; NilStopPending: Boolean = False): String;
{ Nothing acknowledged: every live item with a body is sent, as a suffix when the held cursor matches. }
Function MonitorPulseJson(Snap: TMonitorSnapshot; Const Epoch, ServerTime: String; NilStopPending: Boolean;
  Const HeldId: String; HeldBytes: Integer; Const HeldCheck, ClosedTurn: String): String;
{ Acked is what the phone holds after applying the pulse named by its after. Empty means unknown. }
Function MonitorPulseJson(Snap: TMonitorSnapshot; Const Epoch, ServerTime: String; NilStopPending: Boolean;
  Const HeldId: String; HeldBytes: Integer; Const HeldCheck, ClosedTurn: String;
  Const Acked: TMonitorPulseHeldArray; Out Delivered: TMonitorPulseHeldArray): String;
Function MonitorApprovalBody(Const ToolId, ToolName, Summary, ModeCaption: String; DecisionsAccepted: Boolean): String;
Function MonitorPlanJson(Const Path, Title, ETag: String; Running: Boolean; Const RowsJson: String): String;
{ The plan etag covers the file and the rows served from it. The rows come from the form's parsed copy, which can
  lag the file, so a hash of the file alone would let stale rows keep a current etag. Empty when FileHash is. }
Function MonitorPlanEtag(Const FileHash, RowsJson: String): String;
{ Where the in-flight turn sits among the stored turns: after them, or on the last one once it is recorded under the
  same id. Never negative. The phone places and keys turns by this index. }
Function MonitorInFlightTurnIndex(StoredCount: Integer; Const LastStoredId, TurnId: String): Integer;
Function MonitorChoiceListJson(Const Kind, BodyJson: String): String;
Function MonitorPlanDocumentContentType: String;
Function MonitorImageMetaJson(Const ContentType, CacheControl: String; MaxBytes: Integer): String;
Function MonitorCommandRequestJson(Const CommandId, Kind, ArgsJson: String): String;
Function MonitorConversationJson(Const Id, Title, CreatedAt, ETag: String; TurnCount: Integer; Current: Boolean): String;
Function MonitorTurnsPageJson(Const Id, ETag: String; FromIndex, NextIndex, TurnCount: Integer; Const TurnsJson: String): String;
Function MonitorTurnJson(Const Id, ETag, Mode, Prompt, CreatedAt, ErrorText, ItemsJson: String; Live: Boolean): String;
Function MonitorItemJson(Const Id, State, Text: String; Rev: Int64; TotalBytes, StartAt: Integer): String;

Implementation

Uses
  SysUtils;

Const
  { Same FNV-1a 64 as AssistantPlanHashFold, so a pulse check matches ServeItem. }
  PulseHashBasis = UInt64(14695981039346656037);
  PulseHashPrime = UInt64(1099511628211);

Function MonitorJsonQuote(Const Value: String): String;
Const
  HexDigits = '0123456789ABCDEF';
Var
  Index, RunStart, Destination, EncodedSize: SizeInt;
  C: Char;
Begin
  { Include both quotes and check every expansion before allocating. }
  {$PUSH}{$Q+}
  EncodedSize := Length(Value) + 2;
  For Index := 1 To Length(Value) Do
    Case Value[Index] Of
      '"', '\', #8, #9, #10, #13: Inc(EncodedSize);
      #0..#7, #11, #12, #14..#31: Inc(EncodedSize, 5);
    Else
      Continue;
    End;
  {$POP}
  SetLength(Result, EncodedSize);
  Result[1] := '"';
  Result[EncodedSize] := '"';
  If EncodedSize - 2 = Length(Value) Then
    Begin
      If Value <> '' Then
        Move(Value[1], Result[2], Length(Value));
      Exit;
    End;
  Destination := 2;
  RunStart := 1;
  For Index := 1 To Length(Value) Do
    Begin
      C := Value[Index];
      If Not (C In [#0..#31, '"', '\']) Then
        Continue;
      If Index > RunStart Then
        Begin
          Move(Value[RunStart], Result[Destination], Index - RunStart);
          Inc(Destination, Index - RunStart);
        End;
      Result[Destination] := '\';
      Inc(Destination);
      Case C Of
        '"', '\': Result[Destination] := C;
        #8: Result[Destination] := 'b';
        #9: Result[Destination] := 't';
        #10: Result[Destination] := 'n';
        #13: Result[Destination] := 'r';
      Else
        Begin
          Result[Destination] := 'u';
          Result[Destination + 1] := '0';
          Result[Destination + 2] := '0';
          Result[Destination + 3] := HexDigits[1 + (Ord(C) Shr 4)];
          Result[Destination + 4] := HexDigits[1 + (Ord(C) And 15)];
          Inc(Destination, 4);
        End;
      End;
      Inc(Destination);
      RunStart := Index + 1;
    End;
  If RunStart <= Length(Value) Then
    Move(Value[RunStart], Result[Destination], Length(Value) - RunStart + 1);
End;

Function BoolText(Value: Boolean): String;
Begin
  If Value Then
    Result := 'true'
  Else
    Result := 'false';
End;

Function MonitorErrorJson(Const Reason, MessageText: String): String;
Begin
  Result := '{"reason":' + MonitorJsonQuote(Reason) + ',"message":' + MonitorJsonQuote(MessageText) + '}';
End;

Function MonitorDoneJson(Const State, TurnId: String): String;
Begin
  Result := '{"state":' + MonitorJsonQuote(State);
  If TurnId <> '' Then
    Result := Result + ',"turn_id":' + MonitorJsonQuote(TurnId);
  Result := Result + '}';
End;

Function MonitorPairJson(Const Token, HostName, Fingerprint: String): String;
Begin
  Result := '{"token":' + MonitorJsonQuote(Token) + ',"host_name":' + MonitorJsonQuote(HostName) +
    ',"fingerprint":' + MonitorJsonQuote(Fingerprint) + '}';
End;

Function MonitorHelloJson(Const Epoch: String; Rev: Int64; Capabilities: TStrings): String;
Var
  Index: Integer;
  List: String;
Begin
  List := '';
  If Assigned(Capabilities) Then
    For Index := 0 To Capabilities.Count - 1 Do
      Begin
        If List <> '' Then
          List := List + ',';
        List := List + MonitorJsonQuote(Capabilities[Index]);
      End;
  Result := '{"epoch":' + MonitorJsonQuote(Epoch) + ',"rev":' + IntToStr(Rev) + ',"capabilities":[' + List + ']}';
End;

Function PulseHashRange(Const Text: AnsiString; StartAt, Count: Integer): String;
Var
  Hash: UInt64;
  Index: Integer;
Begin
  Hash := PulseHashBasis;
  If (Count > 0) And (StartAt >= 1) And (StartAt + Count - 1 <= Length(Text)) Then
    Begin
      {$PUSH}{$Q-}{$R-}
      For Index := 0 To Count - 1 Do
        Begin
          Hash := Hash Xor Ord(Text[StartAt + Index]);
          Hash := Hash * PulseHashPrime;
        End;
      {$POP}
    End;
  Result := LowerCase(IntToHex(Hash, 16));
End;

{ Same retreat as ServeItem. Offset is 0-based. }
Function PulseUtf8Start(Const Text: AnsiString; Offset: Integer): Integer;
Begin
  Result := Offset;
  If Result < 0 Then
    Exit(0);
  If Result >= Length(Text) Then
    Exit(Length(Text));
  While (Result > 0) And ((Ord(Text[Result + 1]) And $C0) = $80) Do
    Dec(Result);
End;

{ True when the acknowledged pulse completed this item and it has not changed since. }
Function AckedCurrent(Const Acked: TMonitorPulseHeldArray; Const Item: TMonitorSnapshotItem): Boolean;
Var
  Index: Integer;
Begin
  Result := False;
  For Index := 0 To High(Acked) Do
    If (Acked[Index].Id = Item.Id) And (Acked[Index].Revision = Item.Revision) And
      (Acked[Index].Bytes = Length(Item.Body)) Then
      Exit(True);
End;

Procedure AddDelivered(Var Delivered: TMonitorPulseHeldArray; Const Item: TMonitorSnapshotItem);
Var
  Count: Integer;
Begin
  Count := Length(Delivered);
  SetLength(Delivered, Count + 1);
  Delivered[Count].Id := Item.Id;
  Delivered[Count].Revision := Item.Revision;
  Delivered[Count].Bytes := Length(Item.Body);
End;

Function PhoneHoldsEnd(Const Body: AnsiString; Const ItemId, HeldId, HeldCheck: String; HeldBytes: Integer): Boolean;
Begin
  Result := (HeldId <> '') And (HeldId = String(ItemId)) And (HeldBytes = Length(Body)) And (HeldBytes >= 64) And
    (HeldCheck <> '') And SameText(PulseHashRange(Body, HeldBytes - 63, 64), HeldCheck);
End;

Function HeldGrew(Const Body: AnsiString; Const ItemId, HeldId, HeldCheck: String; HeldBytes: Integer;
  Out StartAt: Integer): Boolean;
Begin
  Result := False;
  StartAt := 0;
  If (HeldId = '') Or (HeldId <> String(ItemId)) Or (HeldBytes < 64) Or (HeldBytes >= Length(Body)) Or (HeldCheck = '') Then
    Exit;
  If Not SameText(PulseHashRange(Body, HeldBytes - 63, 64), HeldCheck) Then
    Exit;
  StartAt := PulseUtf8Start(Body, HeldBytes);
  Result := True;
End;

Function ItemNeedsText(Const Item: TMonitorSnapshotItem; Const HeldId, HeldCheck: String; HeldBytes: Integer;
  Const Acked: TMonitorPulseHeldArray): Boolean;
Begin
  If Length(Item.Body) = 0 Then
    Exit(False);
  If PhoneHoldsEnd(Item.Body, Item.Id, HeldId, HeldCheck, HeldBytes) Then
    Exit(False);
  Result := Not AckedCurrent(Acked, Item);
End;

Function OutlineItem(Const Item: TMonitorSnapshotItem): String;
Begin
  Result := '{"id":' + MonitorJsonQuote(String(Item.Id)) +
    ',"kind":' + MonitorJsonQuote(String(Item.Kind)) +
    ',"state":' + MonitorJsonQuote(String(Item.State)) +
    ',"title":' + MonitorJsonQuote(String(Item.Title)) +
    ',"tool_name":' + MonitorJsonQuote(String(Item.ToolName)) +
    ',"revision":' + IntToStr(Item.Revision) +
    ',"bytes":' + IntToStr(Length(Item.Body));
End;

{ Complete is true when the phone holds the whole body after applying this entry. }
Function DirtyItem(Const Item: TMonitorSnapshotItem; Const HeldId, HeldCheck: String; HeldBytes: Integer;
  Var Budget: Integer; Out Complete: Boolean): String;
Var
  StartAt, PieceBytes: Integer;
  Remaining: SizeInt;
  Piece: AnsiString;
  More, Gap: Boolean;
Begin
  Result := OutlineItem(Item);
  If HeldGrew(Item.Body, Item.Id, HeldId, HeldCheck, HeldBytes, StartAt) Then
    Begin
      Gap := False;
      Remaining := Length(Item.Body) - StartAt;
      If Remaining > Budget Then
        PieceBytes := PulseUtf8Start(Item.Body, StartAt + Budget) - StartAt
      Else
        PieceBytes := Remaining;
      Piece := Copy(Item.Body, StartAt + 1, PieceBytes);
      More := PieceBytes < Remaining;
      Budget := Budget - PieceBytes;
      Complete := Not More;
    End
  Else
    Begin
      Gap := True;
      StartAt := 0;
      More := False;
      If (Length(Item.Body) <= Budget) And (Length(Item.Body) <= MonitorPulseTextCap) Then
        Begin
          Piece := Item.Body;
          Budget := Budget - Length(Piece);
        End
      Else
        Piece := '';
      Complete := Piece <> '';
    End;
  Result := Result + ',"start":' + IntToStr(StartAt) + ',"text":' + MonitorJsonQuote(String(Piece)) +
    ',"more":' + BoolText(More) + ',"gap":' + BoolText(Gap) + '}';
End;

Function RunningIndex(Snap: TMonitorSnapshot): Integer;
Var
  Index: Integer;
Begin
  Result := -1;
  For Index := 0 To High(Snap.Items) Do
    If Snap.Items[Index].State = 'running' Then
      Result := Index;
  If (Result < 0) And (Length(Snap.Items) > 0) Then
    Result := High(Snap.Items);
End;

Function ItemsJson(Snap: TMonitorSnapshot; Const HeldId, HeldCheck: String; HeldBytes: Integer;
  Const Acked: TMonitorPulseHeldArray; Var Delivered: TMonitorPulseHeldArray): String;
Var
  Chosen, Index, Budget: Integer;
  Listed: String;

  Procedure AppendItem(ItemIndex: Integer);
  Var
    One: String;
    Complete: Boolean;
  Begin
    If ItemNeedsText(Snap.Items[ItemIndex], HeldId, HeldCheck, HeldBytes, Acked) Then
      One := DirtyItem(Snap.Items[ItemIndex], HeldId, HeldCheck, HeldBytes, Budget, Complete)
    Else
      Begin
        One := OutlineItem(Snap.Items[ItemIndex]) + '}';
        Complete := True;
      End;
    If Complete Then
      AddDelivered(Delivered, Snap.Items[ItemIndex]);
    If Listed <> '' Then
      Listed := Listed + ',';
    Listed := Listed + One;
  End;

Begin
  Listed := '';
  Budget := MonitorPulseTextCap;
  Chosen := RunningIndex(Snap);
  If Chosen >= 0 Then
    AppendItem(Chosen);
  For Index := 0 To High(Snap.Items) Do
    If Index <> Chosen Then
      AppendItem(Index);
  Result := '[' + Listed + ']';
End;

Function LiveJson(Snap: TMonitorSnapshot; Const HeldId, HeldCheck: String; HeldBytes: Integer;
  Const Acked: TMonitorPulseHeldArray; Var Delivered: TMonitorPulseHeldArray): String;
Var
  Chosen: Integer;
  Item: String;
Begin
  If Not Assigned(Snap) Or (Not Snap.HasLive) Or (Not Snap.Sending) Or (Snap.LiveTurnId = '') Then
    Exit('null');
  Chosen := RunningIndex(Snap);
  If Chosen < 0 Then
    Item := 'null'
  Else
    Item := '{"id":' + MonitorJsonQuote(String(Snap.Items[Chosen].Id)) +
      ',"kind":' + MonitorJsonQuote(String(Snap.Items[Chosen].Kind)) +
      ',"state":' + MonitorJsonQuote(String(Snap.Items[Chosen].State)) +
      ',"rev":' + IntToStr(Snap.Items[Chosen].Revision) +
      ',"bytes":' + IntToStr(Length(Snap.Items[Chosen].Body)) + '}';
  Result := '{"turn_id":' + MonitorJsonQuote(String(Snap.LiveTurnId)) +
    ',"turn_index":' + IntToStr(Snap.LiveTurnIndex) +
    ',"rev":' + IntToStr(Snap.LiveRev);
  If Snap.ClientCommandId <> '' Then
    Result := Result + ',"client_command_id":' + MonitorJsonQuote(String(Snap.ClientCommandId));
  Result := Result + ',"item":' + Item +
    ',"items":' + ItemsJson(Snap, HeldId, HeldCheck, HeldBytes, Acked, Delivered) + '}';
End;

Function ClosedTurnJson(Const ClosedTurn: String): String;
Begin
  If ClosedTurn = '' Then
    Result := 'null'
  Else
    Result := MonitorJsonQuote(ClosedTurn);
End;

Function MonitorPulseJson(Snap: TMonitorSnapshot; Const Epoch, ServerTime: String; NilStopPending: Boolean = False): String;
Begin
  Result := MonitorPulseJson(Snap, Epoch, ServerTime, NilStopPending, '', 0, '', '');
End;

Function MonitorPulseJson(Snap: TMonitorSnapshot; Const Epoch, ServerTime: String; NilStopPending: Boolean;
  Const HeldId: String; HeldBytes: Integer; Const HeldCheck, ClosedTurn: String): String;
Var
  Delivered: TMonitorPulseHeldArray;
Begin
  Result := MonitorPulseJson(Snap, Epoch, ServerTime, NilStopPending, HeldId, HeldBytes, HeldCheck, ClosedTurn, Nil,
    Delivered);
End;

Function MonitorPulseJson(Snap: TMonitorSnapshot; Const Epoch, ServerTime: String; NilStopPending: Boolean;
  Const HeldId: String; HeldBytes: Integer; Const HeldCheck, ClosedTurn: String;
  Const Acked: TMonitorPulseHeldArray; Out Delivered: TMonitorPulseHeldArray): String;
Var
  Status, Conversation, Plan, Lists, Approval, Live, Closed: String;
Begin
  Delivered := Nil;
  Live := LiveJson(Snap, HeldId, HeldCheck, HeldBytes, Acked, Delivered);
  Closed := ClosedTurnJson(ClosedTurn);
  If Assigned(Snap) Then
    Begin
      Status := '{"available":' + BoolText(Snap.Available) + ',"busy":' + BoolText(Snap.Busy) +
        ',"sending":' + BoolText(Snap.Sending) + ',"plan_running":' + BoolText(Snap.PlanRunning) +
        ',"mode":' + MonitorJsonQuote(String(Snap.Mode)) + ',"phase":' + MonitorJsonQuote(String(Snap.Phase)) +
        ',"status_text":' + MonitorJsonQuote(String(Snap.StatusText)) +
        ',"activity":' + MonitorJsonQuote(String(Snap.Activity)) +
        ',"activity_since":' + MonitorJsonQuote(String(Snap.ActivitySince)) +
        ',"turn_started_at":' + MonitorJsonQuote(String(Snap.TurnStartedAt)) +
        ',"can_send":' + BoolText(Snap.CanSend) + ',"can_steer":' + BoolText(Snap.CanSteer) +
        ',"can_stop":' + BoolText(Snap.CanStop) + ',"can_change_mode":' + BoolText(Snap.CanChangeMode) +
        ',"stop_pending":' + BoolText(Snap.StopPending Or NilStopPending) + ',"remote_approval":' + BoolText(Snap.RemoteApproval) +
        ',"error_text":' + MonitorJsonQuote(String(Snap.ErrorText)) +
        ',"usage_caption":' + MonitorJsonQuote(String(Snap.UsageCaption)) +
        ',"usage_hint":' + MonitorJsonQuote(String(Snap.UsageHint)) + '}';
      Conversation := '{"id":' + MonitorJsonQuote(String(Snap.ConversationId)) +
        ',"title":' + MonitorJsonQuote(String(Snap.ConversationTitle)) +
        ',"etag":' + MonitorJsonQuote(String(Snap.ConversationEtag)) +
        ',"turn_count":' + IntToStr(Snap.TurnCount) + '}';
      Plan := '{"path":' + MonitorJsonQuote(String(Snap.PlanPath)) +
        ',"etag":' + MonitorJsonQuote(String(Snap.PlanEtag)) +
        ',"running":' + BoolText(Snap.PlanItemRunning) +
        ',"item":' + MonitorJsonQuote(String(Snap.PlanItem)) + '}';
      Lists := '{"conversations":' + MonitorJsonQuote(String(Snap.ListConversations)) +
        ',"plans":' + MonitorJsonQuote(String(Snap.ListPlans)) +
        ',"tasks":' + MonitorJsonQuote(String(Snap.ListTasks)) + '}';
      If Snap.ApprovalActive Then
        Approval := '{"id":' + MonitorJsonQuote(String(Snap.ApprovalId)) +
          ',"tool_name":' + MonitorJsonQuote(String(Snap.ApprovalTool)) +
          ',"summary":' + MonitorJsonQuote(String(Snap.ApprovalSummary)) +
          ',"mode":' + MonitorJsonQuote(String(Snap.ApprovalMode)) +
          ',"decisions":' + BoolText(Snap.ApprovalDecisions) + '}'
      Else
        Approval := 'null';
    End
  Else
    Begin
      Status := '{"stop_pending":' + BoolText(NilStopPending) + '}';
      Conversation := '{"id":"","title":"","etag":"","turn_count":0}';
      Plan := '{"path":"","etag":"","running":false,"item":""}';
      Lists := '{"conversations":"","plans":"","tasks":""}';
      Approval := 'null';
    End;
  { published_ms is on the server_time clock, so the phone can tell how long ago the encoded snapshot was published. }
  Result := '{"epoch":' + MonitorJsonQuote(Epoch) + ',"rev":' + IntToStr(0) + ',"server_time":' +
    MonitorJsonQuote(ServerTime) + ',"published_ms":0,"status":' + Status + ',"conversation":' + Conversation +
    ',"live":' + Live + ',"closed_turn":' + Closed + ',"plan":' + Plan + ',"lists":' + Lists +
    ',"approval":' + Approval + '}';
  If Assigned(Snap) Then
    Result := '{"epoch":' + MonitorJsonQuote(Epoch) + ',"rev":' + IntToStr(Snap.Rev) + ',"server_time":' +
      MonitorJsonQuote(ServerTime) + ',"published_ms":' + IntToStr(Snap.PublishedMs) + ',"status":' + Status +
      ',"conversation":' + Conversation + ',"live":' + Live + ',"closed_turn":' + Closed + ',"plan":' + Plan +
      ',"lists":' + Lists + ',"approval":' + Approval + '}';
End;

Function MonitorApprovalBody(Const ToolId, ToolName, Summary, ModeCaption: String; DecisionsAccepted: Boolean): String;
Begin
  Result := '{"id":' + MonitorJsonQuote(ToolId) + ',"tool_name":' + MonitorJsonQuote(ToolName) +
    ',"summary":' + MonitorJsonQuote(Summary) + ',"mode_caption":' + MonitorJsonQuote(ModeCaption) +
    ',"decisions_accepted":' + BoolText(DecisionsAccepted) + '}';
End;

Function MonitorPlanJson(Const Path, Title, ETag: String; Running: Boolean; Const RowsJson: String): String;
Begin
  Result := '{"path":' + MonitorJsonQuote(Path) + ',"title":' + MonitorJsonQuote(Title) +
    ',"etag":' + MonitorJsonQuote(ETag) + ',"running":' + BoolText(Running) + ',"rows":' + RowsJson + '}';
End;

Function MonitorPlanEtag(Const FileHash, RowsJson: String): String;
Var
  Joined: AnsiString;
Begin
  Result := '';
  If FileHash = '' Then
    Exit;
  Joined := AnsiString(FileHash + #10 + RowsJson);
  Result := PulseHashRange(Joined, 1, Length(Joined));
End;

Function MonitorInFlightTurnIndex(StoredCount: Integer; Const LastStoredId, TurnId: String): Integer;
Begin
  Result := StoredCount;
  If Result < 0 Then
    Result := 0;
  If (Result > 0) And (TurnId <> '') And (LastStoredId = TurnId) Then
    Dec(Result);
End;

Function MonitorChoiceListJson(Const Kind, BodyJson: String): String;
Begin
  Result := '{"kind":' + MonitorJsonQuote(Kind) + ',"items":' + BodyJson + '}';
End;

Function MonitorPlanDocumentContentType: String;
Begin
  Result := 'text/markdown; charset=utf-8';
End;

Function MonitorImageMetaJson(Const ContentType, CacheControl: String; MaxBytes: Integer): String;
Begin
  Result := '{"content_type":' + MonitorJsonQuote(ContentType) + ',"cache_control":' + MonitorJsonQuote(CacheControl) +
    ',"max_bytes":' + IntToStr(MaxBytes) + '}';
End;

Function MonitorCommandRequestJson(Const CommandId, Kind, ArgsJson: String): String;
Begin
  Result := '{"id":' + MonitorJsonQuote(CommandId) + ',"type":' + MonitorJsonQuote(Kind) + ',"args":' + ArgsJson + '}';
End;

Function MonitorConversationJson(Const Id, Title, CreatedAt, ETag: String; TurnCount: Integer; Current: Boolean): String;
Begin
  Result := '{"id":' + MonitorJsonQuote(Id) + ',"title":' + MonitorJsonQuote(Title) +
    ',"created_at":' + MonitorJsonQuote(CreatedAt) + ',"turn_count":' + IntToStr(TurnCount) +
    ',"etag":' + MonitorJsonQuote(ETag) + ',"current":' + BoolText(Current) + '}';
End;

Function MonitorTurnsPageJson(Const Id, ETag: String; FromIndex, NextIndex, TurnCount: Integer; Const TurnsJson: String): String;
Var
  NextText: String;
Begin
  If NextIndex >= TurnCount Then
    NextText := 'null'
  Else
    NextText := IntToStr(NextIndex);
  Result := '{"id":' + MonitorJsonQuote(Id) + ',"etag":' + MonitorJsonQuote(ETag) +
    ',"from":' + IntToStr(FromIndex) + ',"turns":' + TurnsJson + ',"next":' + NextText + '}';
End;

Function MonitorTurnJson(Const Id, ETag, Mode, Prompt, CreatedAt, ErrorText, ItemsJson: String; Live: Boolean): String;
Begin
  Result := '{"id":' + MonitorJsonQuote(Id) + ',"etag":' + MonitorJsonQuote(ETag) + ',"live":' + BoolText(Live) +
    ',"mode":' + MonitorJsonQuote(Mode) + ',"prompt":' + MonitorJsonQuote(Prompt) +
    ',"created_at":' + MonitorJsonQuote(CreatedAt) + ',"error":' + MonitorJsonQuote(ErrorText) +
    ',"items":' + ItemsJson + '}';
End;

Function MonitorItemJson(Const Id, State, Text: String; Rev: Int64; TotalBytes, StartAt: Integer): String;
Begin
  Result := '{"id":' + MonitorJsonQuote(Id) + ',"rev":' + IntToStr(Rev) + ',"state":' + MonitorJsonQuote(State) +
    ',"total_bytes":' + IntToStr(TotalBytes) + ',"start":' + IntToStr(StartAt) + ',"text":' + MonitorJsonQuote(Text) + '}';
End;

End.
