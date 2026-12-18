Unit AssistantSampler;

{ Pure SSE transform for Responses and Chat Completions streams (c) 2026 Michell Computing.

  HTTP POST stays with the session actor. This unit is the grok-build sampler
  analogue: bytes in, TSamplerEvent out, no LCL. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, AssistantProtocol, AssistantEvents;

Type
  TSamplerTextItem = Record
    Id, Text: String;
    Thinking: Boolean;
  End;

  TAssistantSseParser = Class
  Private
    FWire: TSamplerWireKind;
    FWireKnown: Boolean;
    FBuffer: String;
    FEvents: TSamplerEventArray;
    FTextItems: Array Of TSamplerTextItem;
    FThinking: String;
    FContent, FReportedModel: String;
    FOutputJson: String;
    FEncryptedContent: String;
    FEncryptedId: String;
    FTools: TSamplerToolCallArray;
    FInputTokens: Integer;
    FOutputTokens: Integer;
    FReasoningTokens: Integer;
    FUsageReported: Boolean;
    FHasReasoning: Boolean;
    FUsage: TAssistantTurnUsage;
    FFailed: Boolean;
    FIncomplete: Boolean;
    FCompleted: Boolean;
    FErrorText: String;
    FReasoningItemId: String;
    FMessageItemId: String;
    Procedure UpdateText(Thinking: Boolean; Const Id, Text: String; Snapshot: Boolean);
    Function ValidateToolCalls: Boolean;
    Procedure Emit(Const Event: TSamplerEvent);
    Procedure CompactEmptyTools;
    Procedure EnsureToolIndex(Index: Integer);
    Procedure FillToolAtIndex(Index: Integer; Const Id, Name, Arguments: String);
    Procedure ProcessLine(Const Line: String);
    Procedure ParsePayload(Const Payload: String);
    Procedure ParseResponsesEvent(Obj: TObject);
    Procedure ParseChatCompletionsChunk(Obj: TObject);
    Procedure HarvestCompletedOutput(ResponseObj: TObject);
    Procedure ApplyUsage(ResponseObj: TObject);
    Procedure MergeMessageItemText(Item: TObject);
    Procedure NoteOutputItem(Item: TObject);
  Public
    Constructor Create;
    Procedure Reset;
    { Append raw SSE bytes; may emit zero or more events. }
    Procedure Feed(Const Chunk: String);
    Procedure ReadErrorUsage(Const Body: String; WireKind: TSamplerWireKind);
    Function EventCount: Integer;
    Function GetEvent(Index: Integer): TSamplerEvent;
    Property Wire: TSamplerWireKind Read FWire;
    Property Thinking: String Read FThinking;
    Property Content: String Read FContent;
    Property ReportedModel: String Read FReportedModel;
    Property OutputJson: String Read FOutputJson;
    Property EncryptedContent: String Read FEncryptedContent;
    Property EncryptedId: String Read FEncryptedId;
    Property ToolCalls: TSamplerToolCallArray Read FTools;
    Property InputTokens: Integer Read FInputTokens;
    Property OutputTokens: Integer Read FOutputTokens;
    Property ReasoningTokens: Integer Read FReasoningTokens;
    Property Usage: TAssistantTurnUsage Read FUsage;
    Property UsageReported: Boolean Read FUsageReported;
    Property HasReasoning: Boolean Read FHasReasoning;
    Property Completed: Boolean Read FCompleted;
    Property Failed: Boolean Read FFailed;
    Property Incomplete: Boolean Read FIncomplete;
    Property ErrorText: String Read FErrorText;
  End;

Implementation

Uses
  fpjson, jsonparser;

Function JsonStringField(Obj: TJSONObject; Const FieldName: String): String;
Var
  Node: TJSONData;
Begin
  Result := '';
  If Not Assigned(Obj) Then
    Exit;
  Node := Obj.Find(FieldName);
  If Not Assigned(Node) Then
    Exit;
  If Node.JSONType = jtNull Then
    Exit;
  Result := Node.AsString;
End;

Function JsonIntField(Obj: TJSONObject; Const FieldName: String): Integer;
Var
  Node: TJSONData;
Begin
  Result := 0;
  If Not Assigned(Obj) Then
    Exit;
  Node := Obj.Find(FieldName);
  If Not Assigned(Node) Then
    Exit;
  If Node.JSONType In [jtNumber, jtString] Then
    Result := Node.AsInteger;
End;

Function EmptySamplerEvent: TSamplerEvent;
Begin
  Result := Default(TSamplerEvent);
  Result.Kind := sekNone;
  Result.ToolIndex := -1;
End;

Constructor TAssistantSseParser.Create;
Begin
  Inherited Create;
  Reset;
End;

Procedure TAssistantSseParser.Reset;
Begin
  FWire := swkResponses;
  FWireKnown := False;
  FBuffer := '';
  SetLength(FEvents, 0);
  SetLength(FTextItems, 0);
  FThinking := '';
  FContent := '';
  FReportedModel := '';
  FOutputJson := '';
  FEncryptedContent := '';
  FEncryptedId := '';
  SetLength(FTools, 0);
  FInputTokens := 0;
  FOutputTokens := 0;
  FReasoningTokens := 0;
  FUsage := Default(TAssistantTurnUsage);
  FUsageReported := False;
  FHasReasoning := False;
  FFailed := False;
  FIncomplete := False;
  FCompleted := False;
  FErrorText := '';
  FReasoningItemId := '';
  FMessageItemId := '';
End;

Function TAssistantSseParser.ValidateToolCalls: Boolean;
Var I, J: Integer; Data: TJSONData;
Begin
  Result := False;
  For I := 0 To High(FTools) Do
    Begin
      If (FTools[I].Name = '') And (FTools[I].Id = '') And
        (FTools[I].Arguments = '') Then Continue;
      If (FTools[I].Name = '') Or (FTools[I].Id = '') Then
        Begin
          FErrorText := 'Incomplete tool identity in response.';
          Exit;
        End;
      If FTools[I].Arguments = '' Then
        FTools[I].Arguments := '{}';
      For J := 0 To I - 1 Do
        If FTools[J].Id = FTools[I].Id Then
          Begin
            FErrorText := 'Duplicate tool call ID in response.';
            Exit;
          End;
      Data := Nil;
      Try
        Try
          Data := GetJSON(FTools[I].Arguments);
          If Not (Data Is TJSONObject) Then
            Begin
              FErrorText := 'Tool arguments must be a JSON object.';
              Exit;
            End;
        Except
          On E: Exception Do
            Begin
              FErrorText := 'Invalid JSON tool arguments in response.';
              Exit;
            End;
        End;
      Finally
        Data.Free;
      End;
    End;
  Result := True;
End;

Procedure TAssistantSseParser.Emit(Const Event: TSamplerEvent);
Var
  N: Integer;
  Failure: TSamplerEvent;
Begin
  If Event.Kind = sekNone Then
    Exit;
  If Event.Kind = sekCompleted Then
    Begin
      If FCompleted Or FFailed Then Exit;
      If Not ValidateToolCalls Then
        Begin
          FFailed := True;
          Failure := EmptySamplerEvent;
          Failure.Kind := sekFailed;
          Failure.ErrorText := FErrorText;
          Emit(Failure);
          Exit;
        End;
      FCompleted := True;
    End;
  N := Length(FEvents);
  SetLength(FEvents, N + 1);
  FEvents[N] := Event;
End;

Function TAssistantSseParser.EventCount: Integer;
Begin
  Result := Length(FEvents);
End;

Function TAssistantSseParser.GetEvent(Index: Integer): TSamplerEvent;
Begin
  Result := EmptySamplerEvent;
  If (Index < 0) Or (Index >= Length(FEvents)) Then
    Exit;
  Result := FEvents[Index];
End;

Procedure TAssistantSseParser.EnsureToolIndex(Index: Integer);
Begin
  If (Index < 0) Or (Index > 4095) Then
    Raise Exception.Create('Invalid tool output index');
  If Index >= Length(FTools) Then
    SetLength(FTools, Index + 1);
End;

Procedure TAssistantSseParser.FillToolAtIndex(Index: Integer; Const Id, Name, Arguments: String);
Begin
  EnsureToolIndex(Index);
  If Index < 0 Then
    Exit;
  If Id <> '' Then
    FTools[Index].Id := Id;
  If Name <> '' Then
    FTools[Index].Name := Name;
  If Arguments <> '' Then
    FTools[Index].Arguments := Arguments;
End;

Procedure TAssistantSseParser.CompactEmptyTools;
Var
  I, N: Integer;
Begin
  N := 0;
  For I := 0 To High(FTools) Do
    If (FTools[I].Name <> '') Or (FTools[I].Id <> '') Or (FTools[I].Arguments <> '') Then
      Begin
        If N <> I Then
          FTools[N] := FTools[I];
        Inc(N);
      End;
  SetLength(FTools, N);
End;

Procedure TAssistantSseParser.Feed(Const Chunk: String);
Var
  P: Integer;
  Line: String;
Begin
  If (Chunk = '') Or FFailed Then
    Exit;
  FBuffer := FBuffer + Chunk;
  FBuffer := StringReplace(FBuffer, #13#10, #10, [rfReplaceAll]);
  FBuffer := StringReplace(FBuffer, #13, #10, [rfReplaceAll]);
  Repeat
    P := Pos(#10, FBuffer);
    If P < 1 Then
      Break;
    Line := Copy(FBuffer, 1, P - 1);
    Delete(FBuffer, 1, P);
    ProcessLine(Line);
  Until False;
End;

Procedure TAssistantSseParser.ProcessLine(Const Line: String);
Var
  Trimmed, Payload: String;
  Event: TSamplerEvent;
Begin
  If FFailed Or (FCompleted And (FWire = swkResponses)) Then
    Exit;
  Trimmed := Trim(Line);
  If Trimmed = '' Then
    Exit;
  If Copy(Trimmed, 1, 5) <> 'data:' Then
    Exit;
  Payload := Trim(Copy(Trimmed, 6, MaxInt));
  If Payload = '' Then
    Exit;
  If Payload = '[DONE]' Then
    Begin
      If (Not FCompleted) And (Not FFailed) Then
        Begin
          CompactEmptyTools;
          Event := EmptySamplerEvent;
          Event.Kind := sekCompleted;
          Event.Text := FContent;
          Event.InputTokens := FInputTokens;
          Event.OutputTokens := FOutputTokens;
          Event.ReasoningTokens := FReasoningTokens;
          Emit(Event);
        End;
      Exit;
    End;
  ParsePayload(Payload);
End;

Procedure TAssistantSseParser.ParsePayload(Const Payload: String);
Var
  Data: TJSONData;
  Obj: TJSONObject;
  TypeText: String;
  Event: TSamplerEvent;
Begin
  Data := Nil;
  Try
    Try
      Data := GetJSON(Payload);
      If Not (Data Is TJSONObject) Then
        Exit;
      Obj := TJSONObject(Data);
      TypeText := JsonStringField(Obj, 'type');
      If Not FWireKnown Then
        Begin
          If (Copy(TypeText, 1, 9) = 'response.') Or (Obj.Find('output') <> Nil) Then
            FWire := swkResponses
          Else If Assigned(Obj.Find('choices')) Then
            FWire := swkChatCompletions
          Else If TypeText <> '' Then
            FWire := swkResponses
          Else
            FWire := swkChatCompletions;
          FWireKnown := True;
        End;
      If FWire = swkResponses Then
        ParseResponsesEvent(Obj)
      Else
        ParseChatCompletionsChunk(Obj);
    Except
      On E: Exception Do
        Begin
          FFailed := True;
          FErrorText := 'SSE JSON: ' + E.Message;
          Event := EmptySamplerEvent;
          Event.Kind := sekFailed;
          Event.ErrorText := FErrorText;
          Emit(Event);
        End;
    End;
  Finally
    Data.Free;
  End;
End;

Procedure TAssistantSseParser.ParseResponsesEvent(Obj: TObject);
Var
  Root, Item, UsageParent: TJSONObject;
  EventType, Delta, CallId, Name: String;
  Event: TSamplerEvent;
  OutputIndex: Integer;
Begin
  If Not (Obj Is TJSONObject) Then
    Exit;
  Root := TJSONObject(Obj);
  If Root.FindPath('response.model') Is TJSONString Then
    FReportedModel := Root.FindPath('response.model').AsString;
  EventType := JsonStringField(Root, 'type');
  Event := EmptySamplerEvent;
  If EventType = 'response.created' Then
    Begin
      Event.Kind := sekStreamStarted;
      Emit(Event);
      Exit;
    End;
  If (EventType = 'response.failed') Or (EventType = 'response.error') Then
    Begin
      ApplyUsage(Root);
      ApplyUsage(Root.FindPath('response'));
      FFailed := True;
      FErrorText := JsonStringField(Root, 'message');
      If FErrorText = '' Then
        Begin
          Item := Root.FindPath('response.error') As TJSONObject;
          If Assigned(Item) Then
            FErrorText := JsonStringField(Item, 'message');
        End;
      If FErrorText = '' Then
        FErrorText := EventType;
      Event.Kind := sekFailed;
      Event.ErrorText := FErrorText;
      Emit(Event);
      Exit;
    End;
  If EventType = 'response.reasoning_summary_text.delta' Then
    Begin
      Delta := JsonStringField(Root, 'delta');
      If Delta = '' Then
        Exit;
      UpdateText(True, JsonStringField(Root, 'item_id'), Delta, False);
      Event.Kind := sekThoughtDelta;
      Event.Text := Delta;
      Emit(Event);
      Exit;
    End;
  If EventType = 'response.reasoning_text.delta' Then
    Begin
      Delta := JsonStringField(Root, 'delta');
      If Delta = '' Then
        Exit;
      UpdateText(True, JsonStringField(Root, 'item_id'), Delta, False);
      Event.Kind := sekThoughtDelta;
      Event.Text := Delta;
      Emit(Event);
      Exit;
    End;
  If EventType = 'response.output_text.delta' Then
    Begin
      Delta := JsonStringField(Root, 'delta');
      If Delta = '' Then
        Exit;
      UpdateText(False, JsonStringField(Root, 'item_id'), Delta, False);
      Event.Kind := sekContentDelta;
      Event.Text := Delta;
      Emit(Event);
      Exit;
    End;
  If (EventType = 'response.output_item.added') Or
    (EventType = 'response.output_item.done') Then
    Begin
      Item := Root.FindPath('item') As TJSONObject;
      If Not Assigned(Item) Then
        Exit;
      NoteOutputItem(Item);
      If JsonStringField(Item, 'type') <> 'function_call' Then
        Exit;
      OutputIndex := JsonIntField(Root, 'output_index');
      CallId := JsonStringField(Item, 'call_id');
      Name := JsonStringField(Item, 'name');
      { Snapshots replace arguments; deltas below append bytes verbatim. }
      FillToolAtIndex(OutputIndex, CallId, Name, JsonStringField(Item, 'arguments'));
      FTools[OutputIndex].ItemId := JsonStringField(Item, 'id');
      Event.Kind := sekToolCallDelta;
      Event.ToolIndex := OutputIndex;
      Event.ToolId := CallId;
      Event.ToolItemId := FTools[OutputIndex].ItemId;
      Event.ToolName := Name;
      Emit(Event);
      Exit;
    End;
  If EventType = 'response.function_call_arguments.delta' Then
    Begin
      Delta := JsonStringField(Root, 'delta');
      If Delta = '' Then
        Exit;
      OutputIndex := JsonIntField(Root, 'output_index');
      EnsureToolIndex(OutputIndex);
      FTools[OutputIndex].Arguments := FTools[OutputIndex].Arguments + Delta;
      FTools[OutputIndex].ItemId := JsonStringField(Root, 'item_id');
      Event.Kind := sekToolCallDelta;
      Event.ToolIndex := OutputIndex;
      Event.ToolId := FTools[OutputIndex].Id;
      Event.ToolItemId := FTools[OutputIndex].ItemId;
      Event.ToolName := FTools[OutputIndex].Name;
      Event.Text := Delta;
      Emit(Event);
      Exit;
    End;
  If EventType = 'response.completed' Then
    Begin
      UsageParent := Root.FindPath('response') As TJSONObject;
      If Not Assigned(UsageParent) Then
        UsageParent := Root;
      HarvestCompletedOutput(UsageParent);
      ApplyUsage(UsageParent);
      CompactEmptyTools;
      Event.Kind := sekCompleted;
      Event.Text := FContent;
      Event.InputTokens := FInputTokens;
      Event.OutputTokens := FOutputTokens;
      Event.ReasoningTokens := FReasoningTokens;
      Emit(Event);
      Exit;
    End;
  If EventType = 'response.incomplete' Then
    Begin
      FIncomplete := True;
      UsageParent := Root.FindPath('response') As TJSONObject;
      If Assigned(UsageParent) Then
        Begin
          HarvestCompletedOutput(UsageParent);
          ApplyUsage(UsageParent);
          Item := UsageParent.FindPath('incomplete_details') As TJSONObject;
          If Assigned(Item) Then
            FErrorText := JsonStringField(Item, 'reason');
        End;
      If FErrorText = '' Then
        FErrorText := 'incomplete';
      Event.Kind := sekCompleted;
      Event.Text := FContent;
      Event.ErrorText := FErrorText;
      Emit(Event);
    End;
End;

Procedure TAssistantSseParser.UpdateText(Thinking: Boolean;
  Const Id, Text: String; Snapshot: Boolean);
Var
  ItemId, Combined: String;
  I, Index: Integer;
Begin
  ItemId := Id;
  If ItemId = '' Then
    If Thinking Then ItemId := FReasoningItemId Else ItemId := FMessageItemId;
  If Thinking Then FReasoningItemId := ItemId Else FMessageItemId := ItemId;
  Index := -1;
  For I := 0 To High(FTextItems) Do
    If (FTextItems[I].Thinking = Thinking) And (FTextItems[I].Id = ItemId) Then
      Begin
        Index := I;
        Break;
      End;
  If Index < 0 Then
    Begin
      Index := Length(FTextItems);
      SetLength(FTextItems, Index + 1);
      FTextItems[Index].Id := ItemId;
      FTextItems[Index].Thinking := Thinking;
    End;
  { Only explicit snapshots replace text. Every delta byte is significant,
    including repeated Markdown delimiters and whitespace. }
  If Snapshot Then FTextItems[Index].Text := Text
  Else FTextItems[Index].Text := FTextItems[Index].Text + Text;
  Combined := '';
  For I := 0 To High(FTextItems) Do
    If (FTextItems[I].Thinking = Thinking) And (FTextItems[I].Text <> '') Then
      Begin
        If Combined <> '' Then Combined := Combined + LineEnding + LineEnding;
        Combined := Combined + FTextItems[I].Text;
      End;
  If Thinking Then FThinking := Combined Else FContent := Combined;
End;

Procedure TAssistantSseParser.MergeMessageItemText(Item: TObject);
Var
  Root, Part: TJSONObject;
  ContentArr: TJSONArray;
  J: Integer;
  MessageText: String;
Begin
  If Not (Item Is TJSONObject) Then
    Exit;
  Root := TJSONObject(Item);
  ContentArr := Root.FindPath('content') As TJSONArray;
  If Not Assigned(ContentArr) Then
    Exit;
  MessageText := '';
  For J := 0 To ContentArr.Count - 1 Do
    If ContentArr.Items[J] Is TJSONObject Then
      Begin
        Part := TJSONObject(ContentArr.Items[J]);
        If JsonStringField(Part, 'type') = 'output_text' Then
          MessageText := MessageText + JsonStringField(Part, 'text')
        Else If JsonStringField(Part, 'text') <> '' Then
          MessageText := MessageText + JsonStringField(Part, 'text');
      End;
  UpdateText(False, JsonStringField(Root, 'id'), MessageText, True);
End;

Procedure TAssistantSseParser.NoteOutputItem(Item: TObject);
Var
  Root: TJSONObject;
  ItemType, ItemId, SummaryText: String;
  Summary: TJSONArray;
  J: Integer;
  Event: TSamplerEvent;
  Before: String;
Begin
  If Not (Item Is TJSONObject) Then
    Exit;
  Root := TJSONObject(Item);
  ItemType := JsonStringField(Root, 'type');
  ItemId := JsonStringField(Root, 'id');
  If ItemType = 'reasoning' Then
    Begin
      Before := FThinking;
      SummaryText := '';
      Summary := Root.FindPath('summary') As TJSONArray;
      If Assigned(Summary) Then
        Begin
          For J := 0 To Summary.Count - 1 Do
            If Summary.Items[J] Is TJSONObject Then
              SummaryText := SummaryText + JsonStringField(TJSONObject(Summary.Items[J]), 'text');
          UpdateText(True, ItemId, SummaryText, True);
        End;
      If FThinking <> Before Then
        Begin
          Event := EmptySamplerEvent;
          Event.Kind := sekThoughtDelta;
          Event.Text := FThinking;
          Emit(Event);
        End;
    End
  Else If ItemType = 'message' Then
    Begin
      Before := FContent;
      MergeMessageItemText(Root);
      If FContent <> Before Then
        Begin
          Event := EmptySamplerEvent;
          Event.Kind := sekContentDelta;
          Event.Text := FContent;
          Emit(Event);
        End;
    End;
End;

Procedure TAssistantSseParser.HarvestCompletedOutput(ResponseObj: TObject);
Var
  Root, Item, Part: TJSONObject;
  Arr, Summary, ContentArr: TJSONArray;
  I, J, ToolIndex: Integer;
  ItemType, SummaryText, MessageText, FinalThinking, FinalContent: String;
  HasMessage: Boolean;
Begin
  If Not (ResponseObj Is TJSONObject) Then
    Exit;
  Root := TJSONObject(ResponseObj);
  Arr := Root.FindPath('output') As TJSONArray;
  If Not Assigned(Arr) Then
    Exit;
  FOutputJson := Arr.AsJSON;
  FinalThinking := '';
  FinalContent := '';
  HasMessage := False;
  { Completed output is authoritative, including call IDs and full arguments. }
  SetLength(FTools, 0);
  For I := 0 To Arr.Count - 1 Do
    Begin
      If Not (Arr.Items[I] Is TJSONObject) Then
        Continue;
      Item := TJSONObject(Arr.Items[I]);
      ItemType := JsonStringField(Item, 'type');
      If ItemType = 'reasoning' Then
        Begin
          If JsonStringField(Item, 'id') <> '' Then
            FEncryptedId := JsonStringField(Item, 'id');
          If JsonStringField(Item, 'encrypted_content') <> '' Then
            FEncryptedContent := JsonStringField(Item, 'encrypted_content');
          SummaryText := '';
          Summary := Item.FindPath('summary') As TJSONArray;
          If Assigned(Summary) Then
            For J := 0 To Summary.Count - 1 Do
              If Summary.Items[J] Is TJSONObject Then
                SummaryText := SummaryText + JsonStringField(TJSONObject(Summary.Items[J]), 'text');
          If SummaryText <> '' Then
            Begin
              If FinalThinking <> '' Then FinalThinking := FinalThinking + LineEnding + LineEnding;
              FinalThinking := FinalThinking + SummaryText;
            End;
        End
      Else If ItemType = 'function_call' Then
        Begin
          ToolIndex := Length(FTools);
          FillToolAtIndex(ToolIndex, JsonStringField(Item, 'call_id'),
            JsonStringField(Item, 'name'), JsonStringField(Item, 'arguments'));
          FTools[ToolIndex].ItemId := JsonStringField(Item, 'id');
        End
      Else If ItemType = 'message' Then
        Begin
          HasMessage := True;
          ContentArr := Item.FindPath('content') As TJSONArray;
          If Not Assigned(ContentArr) Then
            Continue;
          MessageText := '';
          { Completed fixture parts are output_text with a text field. No image
            part type was observed, so this loop does not store a picture.
            Do not guess an output image field. }
          For J := 0 To ContentArr.Count - 1 Do
            If ContentArr.Items[J] Is TJSONObject Then
              Begin
                Part := TJSONObject(ContentArr.Items[J]);
                If JsonStringField(Part, 'type') = 'output_text' Then
                  MessageText := MessageText + JsonStringField(Part, 'text')
                Else If JsonStringField(Part, 'text') <> '' Then
                  MessageText := MessageText + JsonStringField(Part, 'text');
              End;
          If MessageText <> '' Then
            Begin
              If FinalContent <> '' Then FinalContent := FinalContent + LineEnding + LineEnding;
              FinalContent := FinalContent + MessageText;
            End;
        End;
    End;
  If HasMessage Then FContent := FinalContent;
  If FinalThinking <> '' Then FThinking := FinalThinking;
  ApplyUsage(Root);
End;

Procedure TAssistantSseParser.ReadErrorUsage(Const Body: String; WireKind: TSamplerWireKind);
Var
  Data: TJSONData;
Begin
  If Copy(TrimLeft(Body), 1, 1) <> '{' Then Exit;
  Try
    Data := GetJSON(Body);
  Except
    { The diagnostic prefix may contain only part of the error body. }
    Exit;
  End;
  Try
    If Not FWireKnown Then FWire := WireKind;
    ApplyUsage(Data);
    If Data Is TJSONObject Then ApplyUsage(TJSONObject(Data).Find('response'));
  Finally
    Data.Free;
  End;
End;

Procedure TAssistantSseParser.ApplyUsage(ResponseObj: TObject);
Var
  UsageObj: TJSONData;

  Procedure ReadCounter(Const Path: String; Var Count: Int64; Var Present: Boolean);
  Var
    Node: TJSONData;
    Value: Int64;
  Begin
    Node := UsageObj.FindPath(Path);
    If Assigned(Node) And (Node.JSONType = jtNumber) And TryStrToInt64(Node.AsJSON, Value) And (Value >= 0) Then
      Begin
        Count := Value;
        Present := True;
      End;
  End;

Begin
  If Not (ResponseObj Is TJSONObject) Then
    Exit;
  UsageObj := TJSONObject(ResponseObj).Find('usage');
  If Not (UsageObj Is TJSONObject) Then
    Exit;
  If FWire = swkResponses Then
    Begin
      ReadCounter('input_tokens', FUsage.InputTokens, FUsage.HasInput);
      ReadCounter('output_tokens', FUsage.OutputTokens, FUsage.HasOutput);
      ReadCounter('input_tokens_details.cached_tokens', FUsage.CachedInputTokens, FUsage.HasCached);
      ReadCounter('output_tokens_details.reasoning_tokens', FUsage.ReasoningTokens, FUsage.HasReasoning);
    End
  Else
    Begin
      ReadCounter('prompt_tokens', FUsage.InputTokens, FUsage.HasInput);
      ReadCounter('completion_tokens', FUsage.OutputTokens, FUsage.HasOutput);
      If Not FUsage.HasInput Then ReadCounter('input_tokens', FUsage.InputTokens, FUsage.HasInput);
      If Not FUsage.HasOutput Then ReadCounter('output_tokens', FUsage.OutputTokens, FUsage.HasOutput);
      ReadCounter('prompt_tokens_details.cached_tokens', FUsage.CachedInputTokens, FUsage.HasCached);
      ReadCounter('completion_tokens_details.reasoning_tokens', FUsage.ReasoningTokens, FUsage.HasReasoning);
    End;
  ReadCounter('total_tokens', FUsage.TotalTokens, FUsage.HasTotal);
  FUsage.Reported := FUsage.HasInput Or FUsage.HasOutput Or FUsage.HasCached Or FUsage.HasReasoning Or FUsage.HasTotal;
  FUsage.Partial := Not (FUsage.HasInput And FUsage.HasOutput);
  { Both Grok protocols include cached input in the reported input count. }
  FUsage.HasUncached := FUsage.HasInput And FUsage.HasCached And (FUsage.CachedInputTokens <= FUsage.InputTokens);
  If FUsage.HasUncached Then
    FUsage.UncachedInputTokens := FUsage.InputTokens - FUsage.CachedInputTokens
  Else
    FUsage.UncachedInputTokens := 0;
  FUsageReported := FUsage.Reported;
  FInputTokens := FUsage.InputTokens;
  FOutputTokens := FUsage.OutputTokens;
  FReasoningTokens := FUsage.ReasoningTokens;
  FHasReasoning := FUsage.HasReasoning;
End;

Procedure TAssistantSseParser.ParseChatCompletionsChunk(Obj: TObject);
Var
  Root, Choice, Delta, MessageObj, Func, ToolItem: TJSONObject;
  Arr, ToolArr: TJSONArray;
  Event: TSamplerEvent;
  ContentDelta, ThinkingDelta, Id, Name, Args: String;
  I, Idx: Integer;
  Finish: String;
Begin
  If Not (Obj Is TJSONObject) Then
    Exit;
  Root := TJSONObject(Obj);
  If Root.Find('model') Is TJSONString Then FReportedModel := Root.Get('model', '');
  ApplyUsage(Root);
  Arr := Root.FindPath('choices') As TJSONArray;
  If Assigned(Arr) And (Arr.Count > 0) And (Arr.Items[0] Is TJSONObject) Then
    Begin
      Choice := TJSONObject(Arr.Items[0]);
      Delta := Choice.FindPath('delta') As TJSONObject;
      If Assigned(Delta) Then
        Begin
          ContentDelta := JsonStringField(Delta, 'content');
          If ContentDelta = '' Then
            ContentDelta := JsonStringField(Delta, 'text');
          ThinkingDelta := JsonStringField(Delta, 'reasoning_content');
          If ThinkingDelta = '' Then
            ThinkingDelta := JsonStringField(Delta, 'reasoning');
          If ThinkingDelta <> '' Then
            Begin
              UpdateText(True, '', ThinkingDelta, False);
              Event := EmptySamplerEvent;
              Event.Kind := sekThoughtDelta;
              Event.Text := ThinkingDelta;
              Emit(Event);
            End;
          If ContentDelta <> '' Then
            Begin
              UpdateText(False, '', ContentDelta, False);
              Event := EmptySamplerEvent;
              Event.Kind := sekContentDelta;
              Event.Text := ContentDelta;
              Emit(Event);
            End;
          ToolArr := Delta.FindPath('tool_calls') As TJSONArray;
          If Assigned(ToolArr) Then
            For I := 0 To ToolArr.Count - 1 Do
              If ToolArr.Items[I] Is TJSONObject Then
                Begin
                  ToolItem := TJSONObject(ToolArr.Items[I]);
                  Idx := ToolItem.Get('index', I);
                  EnsureToolIndex(Idx);
                  Id := JsonStringField(ToolItem, 'id');
                  If Id <> '' Then
                    FTools[Idx].Id := Id;
                  Func := ToolItem.FindPath('function') As TJSONObject;
                  Name := '';
                  Args := '';
                  If Assigned(Func) Then
                    Begin
                      Name := JsonStringField(Func, 'name');
                      If Name <> '' Then
                        FTools[Idx].Name := Name;
                      Args := JsonStringField(Func, 'arguments');
                      If Args <> '' Then
                        FTools[Idx].Arguments := FTools[Idx].Arguments + Args;
                    End;
                  Event := EmptySamplerEvent;
                  Event.Kind := sekToolCallDelta;
                  Event.ToolIndex := Idx;
                  Event.ToolId := FTools[Idx].Id;
                  Event.ToolName := FTools[Idx].Name;
                  Event.Text := Args;
                  Emit(Event);
                End;
        End;
      MessageObj := Choice.FindPath('message') As TJSONObject;
      If Assigned(MessageObj) Then
        Begin
          ContentDelta := JsonStringField(MessageObj, 'content');
          ThinkingDelta := JsonStringField(MessageObj, 'reasoning_content');
          If ThinkingDelta = '' Then
            ThinkingDelta := JsonStringField(MessageObj, 'reasoning');
          If ThinkingDelta <> '' Then
            UpdateText(True, '', ThinkingDelta, True);
          If ContentDelta <> '' Then
            UpdateText(False, '', ContentDelta, True);
          ToolArr := MessageObj.Find('tool_calls') As TJSONArray;
          If Assigned(ToolArr) Then
            For I := 0 To ToolArr.Count - 1 Do
              If ToolArr.Items[I] Is TJSONObject Then
                Begin
                  ToolItem := TJSONObject(ToolArr.Items[I]);
                  Idx := ToolItem.Get('index', I);
                  EnsureToolIndex(Idx);
                  Id := JsonStringField(ToolItem, 'id');
                  If Id <> '' Then
                    FTools[Idx].Id := Id;
                  Func := ToolItem.Find('function') As TJSONObject;
                  If Assigned(Func) Then
                    Begin
                      Name := JsonStringField(Func, 'name');
                      If Name <> '' Then
                        FTools[Idx].Name := Name;
                      Args := JsonStringField(Func, 'arguments');
                      If Args <> '' Then
                        FTools[Idx].Arguments := Args;
                    End;
                End;
        End;
      Finish := JsonStringField(Choice, 'finish_reason');
      If Finish <> '' Then
        Begin
          If SameText(Finish, 'content_filter') Then
            Begin
              FFailed := True;
              FErrorText := Finish;
            End
          Else If SameText(Finish, 'length') Then
            Begin
              FIncomplete := True;
              FErrorText := Finish;
            End;
          Event := EmptySamplerEvent;
          If FFailed Then
            Event.Kind := sekFailed
          Else
            Event.Kind := sekCompleted;
          Event.Text := FContent;
          Event.ErrorText := Finish;
          Event.InputTokens := FInputTokens;
          Event.OutputTokens := FOutputTokens;
          Event.ReasoningTokens := FReasoningTokens;
          Emit(Event);
        End;
    End;
End;

End.
