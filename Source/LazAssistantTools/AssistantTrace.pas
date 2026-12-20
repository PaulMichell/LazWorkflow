Unit AssistantTrace;

{ In-memory current-turn block list for the Project Assistant trace (c) 2026 Michell Computing.

  Size note: exceeds the 1000 line preference. Replay, markdown export, JSON
  load/save, and plan-item usage lines are one trace surface. Reviewed 2026-12-14.
  Live and replayed cards share the same block identity and rendering rules. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, Contnrs, AssistantEvents, AssistantConversation;

Type
  TTraceBlockKind = (tbkUser, tbkThinking, tbkTool, tbkAnswer, tbkNote, tbkSteer, tbkSubagent, tbkWorked);

  { Id, name, and display path. Never pixel bytes. Meaningful on tbkUser. }
  TTraceImageRef = Record
    Id: String;
    Name: String;
    DisplayPath: String;
    Width: Integer;
    Height: Integer;
    Missing: Boolean;
  End;
  TTraceImageRefArray = Array Of TTraceImageRef;

  TTraceBlock = Class
  Private
    FBody: String;
    FRevision: QWord;
    FPromptOrigin: TAssistantPromptOrigin;
    Procedure SetPromptOrigin(Value: TAssistantPromptOrigin);
    Procedure SetBody(Const Value: String);
  Public
    ID: String;
    Kind: TTraceBlockKind;
    Title: String;
    ToolName: String;
    ToolId: String;
    ToolArgs: String;
    LoopIndex: Integer;
    Running: Boolean;
    Ok: Boolean;
    Collapsed: Boolean;
    StartedAt: TDateTime;
    FinishedAt: TDateTime;
    DurationMs: Integer;
    Footer: String;
    ImageRefs: TTraceImageRefArray;
    Constructor Create;
    Property PromptOrigin: TAssistantPromptOrigin Read FPromptOrigin Write SetPromptOrigin;
    Property Revision: QWord Read FRevision;
    Property Body: String Read FBody Write SetBody;
  End;

  TAssistantTrace = Class
  Private
    FBlocks: TObjectList;
    Procedure ApplyRecordedIdentity;
    Function GetCount: Integer;
    Function GetBlock(Index: Integer): TTraceBlock;
    Function AddBlock(Kind: TTraceBlockKind): TTraceBlock;
    Procedure FinishThinkingBlock(Block: TTraceBlock);
  Public
    Attribution: TAssistantAttribution;
    PromptOrigins: TAssistantPromptOrigins;
    Constructor Create;
    Destructor Destroy; Override;
    Procedure Clear;
    Procedure SetTurnIdentity(Const Identity: TAssistantAttribution; Const Origins: TAssistantPromptOrigins);
    Function AddUser(Const Text: String; Origin: TAssistantPromptOrigin = poManual): TTraceBlock;
    Function EnsureUser(Const Text: String; AllowEmpty: Boolean = False): TTraceBlock;
    { Store ids and names on the user block, creating that block when the prompt is empty. }
    Procedure SetUserImages(Const Ids, Names: Array Of String);
    Procedure SetUserImageRefs(Const Refs: TTraceImageRefArray);
    { A picture the user attached to a steer. Not a model image. }
    Procedure AppendUserImages(Const ImagesJson: String; Origin: TAssistantPromptOrigin = poManual);
    { Model pictures stay on the tool that returned them. They are not a user prompt. }
    Procedure AttachBlockImages(Block: TTraceBlock; Const ImagesJson: String);
    { Saved traces used to store those pictures as empty user cards. Fold them back. }
    Procedure FoldModelImageCards;
    Function AddNote(Const Text: String): TTraceBlock;
    Function AddSteer(Const Text: String): TTraceBlock;
    Function FindLatestSteer: TTraceBlock;
    Function StartThinking(LoopIndex: Integer): TTraceBlock;
    Function CurrentThinking: TTraceBlock;
    Function CurrentRunningThinking: TTraceBlock;
    { Latest block of Kind after the last tool (or from the start). Nil if a tool is newer. }
    Function LatestBlockSinceLastTool(Kind: TTraceBlockKind): TTraceBlock;
    Function AddTool(Const ToolId, ToolName, Args: String): TTraceBlock;
    Function FindTool(Const ToolId: String): TTraceBlock;
    Function AddSubagent(Const SubId, KindName, Title: String): TTraceBlock;
    Function FindSubagent(Const SubId: String): TTraceBlock;
    Function FindRunningSubagentByKind(Const KindName: String): TTraceBlock;
    Function HasRunningSubagentOlderThan(BudgetMs: Integer): Boolean;
    { Reuse this sample's answer (after the last tool). Growing snapshots update it in place. }
    Function EnsureAnswer: TTraceBlock;
    Procedure FinishCurrentThinking;
    Procedure FinishCurrentAnswer;
    Procedure CollapseThinking(HideBody: Boolean = True);
    Procedure TickElapsed;
    Procedure ApplyWorkedFooter(DurationMs: Integer);
    Function ThinkingDurationMs: Integer;
    Function JoinedThinking: String;
    Function JoinedAnswers: String;
    { Markdown for export. IncludeUser False when the caller already wrote ### User. }
    Function FormatMarkdown(IncludeUser: Boolean): String;
    Function SaveToJson: String;
    /// Restore saved cards, an event stream or legacy text without consulting live settings.
    Procedure RestoreTurn(Const Turn: TConversationTurn; Const ProjectRoot: String);
    Procedure LoadFromJson(Const Json: String);
    Procedure ApplyEvent(Const Event: TAssistantEvent);
    Procedure FinishReplay;
    Function ReplayEvents(Const Prompt: String; Const Events: TAssistantEventArray;
      Const ThinkingText, ResponseText: String): Boolean;
    Function ReplayFromEventsFile(Const FileName, Prompt, ThinkingText, ResponseText: String): Boolean;
    Property Count: Integer Read GetCount;
    Property Blocks[Index: Integer]: TTraceBlock Read GetBlock; Default;
  End;

Function TracePromptTitle(Origin: TAssistantPromptOrigin): String;

{ True when Slice contains a letter or digit — reject a lone "." after a tool. }
Function SliceLooksLikeAnswer(Const Slice: String): Boolean;
{ Slice LiveText from 1-based StartAt. Past-the-end yields '' and leaves StartAt
  so the same loop cannot reopen an answer under a tool. After a tool, set
  StartAt to High(Integer); the next loop must set StartAt := 1. }
Function SliceLiveChannel(Const LiveText: String; Var StartAt: Integer): String;

Function MissingImageTileHeight(PixelsPerInch: Integer): Integer;
Function MissingImageTileCaption(Const Ref: TTraceImageRef): String;
{ Device-pixel size inside the bubble. Not enlarged past 1:1 at PixelsPerInch.
  False when the source size is unknown. }
Function ScaledImageExtent(ImageWidth, ImageHeight, ContentWidth, PixelsPerInch: Integer;
  Out DisplayWidth, DisplayHeight: Integer): Boolean;
{ One picture slot, including the gap before the next slot or the words.
  A missing file, or a present file with no known size, uses the fixed tile height. }
Function UserImageSlotHeight(Const Ref: TTraceImageRef; ContentWidth, PixelsPerInch: Integer): Integer;
Function UserImageRowHeight(Const Refs: TTraceImageRefArray; ContentWidth, PixelsPerInch: Integer): Integer;
{ LocalY is measured from the top of the image row. -1 when it is not in a slot. }
Function ImageIndexInRow(Const Refs: TTraceImageRefArray; ContentWidth, PixelsPerInch: Integer; LocalY: Int64): Integer;
Function FormatThoughtElapsed(DurationMs: Integer): String;
Function FormatThinkingClock(DurationMs: Integer): String;
Function FormatThoughtFooter(DurationMs: Integer): String;
Function FormatWorkedFooter(DurationMs: Integer): String;
Function ThinkingCardTitle(DurationMs: Integer; Running: Boolean): String;
Function ToolCardCaption(Const ToolName, Args: String): String;
{ The card footnote is not part of the prompt. Note is empty when Text has none. }
Function StripIdeContextCardNote(Const Text: String; Out Note: String): String;
{ Tokens from a result event. False when the text has no usage object with input and output counts.
  Cached is set only when the event reports a cache field. Accepts Claude input_tokens and native prompt_tokens. }
Function PlanItemUsageFromResultEvent(Const EventJson: String; Out InputTokens, OutputTokens, CachedInputTokens: Int64;
  Out HasCached: Boolean): Boolean;
{ One plan-item trace line. Cached is omitted when the backend did not report it. }
Function PlanItemUsageLine(Const Backend, Heading: String; InputTokens, OutputTokens, CachedInputTokens: Int64;
  HasCached: Boolean; WallMs: Integer): String;
{ Adds the plan-item lines. Headings are not summed. }
Function PlanRunUsageSummary(Const ItemLines: String): String;
{ Writes one plan-item line into Notes and the live trace. Claude input may include cache; cached
  tokens are then subtracted so the line's in and cached fields do not overlap. }
Procedure RememberPlanItemUsage(Var Notes: String; Trace: TAssistantTrace; Const Heading: String;
  UseClaude, UseCodex, ClaudeReported, ClaudeHasCached, NativeReported: Boolean;
  ClaudeIn, ClaudeOut, ClaudeCached: Int64; NativeIn, NativeOut, WallMs: Integer);
{ True when the viewport is following the tail: everything fits, or Position is
  within Slop of max (ContentHeight - Page). Live updates should then keep the
  tail in view; otherwise they must not move Position. }
Function ScrollShouldFollowTail(Position, ContentHeight, Page: Integer; Slop: Integer = 24): Boolean;

Implementation

Uses
  DateUtils, Math, fpjson, jsonparser;

Function BlockKindName(Kind: TTraceBlockKind): String;
Begin
  Case Kind Of
    tbkThinking: Result := 'thinking';
    tbkTool: Result := 'tool';
    tbkAnswer: Result := 'answer';
    tbkNote: Result := 'note';
    tbkSteer: Result := 'steer';
    tbkSubagent: Result := 'subagent';
    tbkWorked: Result := 'worked';
  Else
    Result := 'user';
  End;
End;

Function NameToBlockKind(Const Name: String): TTraceBlockKind;
Var
  N: String;
Begin
  N := LowerCase(Trim(Name));
  If N = 'thinking' Then
    Result := tbkThinking
  Else If N = 'tool' Then
    Result := tbkTool
  Else If N = 'answer' Then
    Result := tbkAnswer
  Else If N = 'note' Then
    Result := tbkNote
  Else If N = 'steer' Then
    Result := tbkSteer
  Else If N = 'subagent' Then
    Result := tbkSubagent
  Else If N = 'worked' Then
    Result := tbkWorked
  Else
    Result := tbkUser;
End;

Constructor TTraceBlock.Create;
Var Guid: TGuid;
Begin
  Inherited Create;
  CreateGUID(Guid);
  ID := GUIDToString(Guid);
End;
Function TracePromptTitle(Origin: TAssistantPromptOrigin): String;
Begin
  If Origin = poHarness Then Result := 'Assistant' Else Result := 'User';
End;

Procedure TTraceBlock.SetPromptOrigin(Value: TAssistantPromptOrigin);
Begin
  FPromptOrigin := Value;
  If Kind = tbkUser Then Title := TracePromptTitle(Value);
End;

Procedure TTraceBlock.SetBody(Const Value: String);
Begin
  If FBody = Value Then Exit;
  FBody := Value;
  Inc(FRevision);
End;

Constructor TAssistantTrace.Create;
Begin
  Inherited Create;
  FBlocks := TObjectList.Create(True);
End;

Destructor TAssistantTrace.Destroy;
Begin
  FreeAndNil(FBlocks);
  Inherited Destroy;
End;

Procedure TAssistantTrace.Clear;
Begin
  FBlocks.Clear;
  Attribution := Default(TAssistantAttribution);
  PromptOrigins := Nil;
End;



Function TAssistantTrace.GetCount: Integer;
Begin
  Result := FBlocks.Count;
End;

Function TAssistantTrace.GetBlock(Index: Integer): TTraceBlock;
Begin
  Result := Nil;
  If (Index < 0) Or (Index >= FBlocks.Count) Then
    Exit;
  Result := TTraceBlock(FBlocks[Index]);
End;

Function TAssistantTrace.AddBlock(Kind: TTraceBlockKind): TTraceBlock;
Var
  InsertAt: Integer;
Begin
  Result := TTraceBlock.Create;
  Result.Kind := Kind;
  Result.LoopIndex := 0;
  Result.Running := False;
  Result.Ok := True;
  Result.Collapsed := False;
  Result.StartedAt := 0;
  Result.FinishedAt := 0;
  Result.DurationMs := 0;
  Result.Footer := '';
  InsertAt := FBlocks.Count;
  If (Kind <> tbkWorked) And (InsertAt > 0) And (TTraceBlock(FBlocks[InsertAt - 1]).Kind = tbkWorked) Then
    FBlocks.Insert(InsertAt - 1, Result)
  Else
    FBlocks.Add(Result);
End;

Function TAssistantTrace.AddUser(Const Text: String; Origin: TAssistantPromptOrigin): TTraceBlock;
Begin
  Result := AddBlock(tbkUser);
  Result.PromptOrigin := Origin;
  Result.Body := Text;
End;

Function TAssistantTrace.EnsureUser(Const Text: String; AllowEmpty: Boolean): TTraceBlock;
Var
  First: TTraceBlock;
Begin
  If FBlocks.Count > 0 Then
    Begin
      First := TTraceBlock(FBlocks[0]);
      If First.Kind = tbkUser Then
        Begin
          Result := First;
          If Length(PromptOrigins) > 0 Then Result.PromptOrigin := PromptOrigins[0];
          If Text <> '' Then
            Result.Body := Text;
          Exit;
        End;
    End;
  If (Text = '') And Not AllowEmpty Then Exit(Nil);
  Result := AddUser(Text, OpeningPromptOrigin(PromptOrigins));
  If FBlocks.Count > 1 Then
    FBlocks.Move(FBlocks.Count - 1, 0);
End;

Function CleanTraceLabel(Const Value: String): String;
Var
  Lower: String;
Begin
  Result := Trim(Value);
  Result := StringReplace(Result, #10, ' ', [rfReplaceAll]);
  Result := StringReplace(Result, #13, ' ', [rfReplaceAll]);
  Lower := LowerCase(Result);
  If (Length(Result) > 240) Or (Pos('data:', Lower) > 0) Or (Pos('base64', Lower) > 0) Then
    Result := '';
End;

Function TraceImageFileName(Const Ref: TTraceImageRef): String;
Begin
  Result := CleanTraceLabel(Ref.Name);
  If Result = '' Then Result := CleanTraceLabel(Ref.Id);
  If Result = '' Then Result := 'Image';
End;

Function TraceImagesToJson(Const Refs: TTraceImageRefArray): TJSONArray;
Var
  I: Integer;
  Obj: TJSONObject;
Begin
  Result := TJSONArray.Create;
  For I := 0 To High(Refs) Do
    Begin
      Obj := TJSONObject.Create;
      Obj.Add('id', CleanTraceLabel(Refs[I].Id));
      Obj.Add('name', CleanTraceLabel(Refs[I].Name));
      Obj.Add('display', CleanTraceLabel(Refs[I].DisplayPath));
      Obj.Add('width', Refs[I].Width);
      Obj.Add('height', Refs[I].Height);
      Result.Add(Obj);
    End;
End;

Function TraceImagesFromJson(Data: TJSONData): TTraceImageRefArray;
Var
  Arr: TJSONArray;
  Obj: TJSONObject;
  I, Kept: Integer;
Begin
  Result := Nil;
  SetLength(Result, 0);
  If Not (Data Is TJSONArray) Then Exit;
  Arr := TJSONArray(Data);
  SetLength(Result, Arr.Count);
  Kept := 0;
  For I := 0 To Arr.Count - 1 Do
    If Arr.Items[I] Is TJSONObject Then
      Begin
        Obj := TJSONObject(Arr.Items[I]);
        Result[Kept].Id := CleanTraceLabel(Obj.Get('id', ''));
        Result[Kept].Name := CleanTraceLabel(Obj.Get('name', ''));
        Result[Kept].DisplayPath := CleanTraceLabel(Obj.Get('display', ''));
        Result[Kept].Width := Obj.Get('width', 0);
        Result[Kept].Height := Obj.Get('height', 0);
        Result[Kept].Missing := False;
        If (Result[Kept].Id <> '') Or (Result[Kept].Name <> '') Or (Result[Kept].DisplayPath <> '') Then Inc(Kept);
      End;
  SetLength(Result, Kept);
End;

Procedure TAssistantTrace.SetUserImages(Const Ids, Names: Array Of String);
Var
  Block: TTraceBlock;
  I, RefCount: Integer;
Begin
  RefCount := Length(Ids);
  If Length(Names) > RefCount Then RefCount := Length(Names);
  If RefCount < 1 Then Exit;
  Block := EnsureUser('', True);
  SetLength(Block.ImageRefs, RefCount);
  For I := 0 To RefCount - 1 Do
    Begin
      If I < Length(Ids) Then Block.ImageRefs[I].Id := CleanTraceLabel(Ids[I]) Else Block.ImageRefs[I].Id := '';
      If I < Length(Names) Then Block.ImageRefs[I].Name := CleanTraceLabel(Names[I]) Else Block.ImageRefs[I].Name := '';
      Block.ImageRefs[I].DisplayPath := '';
      Block.ImageRefs[I].Width := 0;
      Block.ImageRefs[I].Height := 0;
      Block.ImageRefs[I].Missing := False;
    End;
End;

Procedure TAssistantTrace.SetUserImageRefs(Const Refs: TTraceImageRefArray);
Var
  Block: TTraceBlock;
  I: Integer;
Begin
  If Length(Refs) < 1 Then Exit;
  Block := EnsureUser('', True);
  SetLength(Block.ImageRefs, Length(Refs));
  For I := 0 To High(Refs) Do
    Begin
      Block.ImageRefs[I].Id := CleanTraceLabel(Refs[I].Id);
      Block.ImageRefs[I].Name := CleanTraceLabel(Refs[I].Name);
      Block.ImageRefs[I].DisplayPath := CleanTraceLabel(Refs[I].DisplayPath);
      Block.ImageRefs[I].Width := Refs[I].Width;
      Block.ImageRefs[I].Height := Refs[I].Height;
      If (Block.ImageRefs[I].Width < 0) Or (Block.ImageRefs[I].Width > 16384) Then Block.ImageRefs[I].Width := 0;
      If (Block.ImageRefs[I].Height < 0) Or (Block.ImageRefs[I].Height > 16384) Then Block.ImageRefs[I].Height := 0;
      Block.ImageRefs[I].Missing := Refs[I].Missing;
    End;
End;

Function ImageRefsFromJsonText(Const ImagesJson: String): TTraceImageRefArray;
Var
  Data: TJSONData;
Begin
  Result := Nil;
  If Trim(ImagesJson) = '' Then Exit;
  Data := Nil;
  Try
    Try
      Data := GetJSON(ImagesJson);
    Except
      Exit;
    End;
    Result := TraceImagesFromJson(Data);
  Finally
    Data.Free;
  End;
End;

Procedure AppendImageRefs(Block: TTraceBlock; Const Refs: TTraceImageRefArray);
Var
  Base, I: Integer;
Begin
  If (Not Assigned(Block)) Or (Length(Refs) = 0) Then Exit;
  Base := Length(Block.ImageRefs);
  SetLength(Block.ImageRefs, Base + Length(Refs));
  For I := 0 To High(Refs) Do
    Block.ImageRefs[Base + I] := Refs[I];
End;

Procedure TAssistantTrace.AppendUserImages(Const ImagesJson: String; Origin: TAssistantPromptOrigin);
Var
  Block: TTraceBlock;
  Refs: TTraceImageRefArray;
Begin
  Refs := ImageRefsFromJsonText(ImagesJson);
  If Length(Refs) = 0 Then Exit;
  Block := AddUser('', Origin);
  Block.ImageRefs := Refs;
End;

Procedure TAssistantTrace.AttachBlockImages(Block: TTraceBlock; Const ImagesJson: String);
Begin
  AppendImageRefs(Block, ImageRefsFromJsonText(ImagesJson));
End;

Procedure TAssistantTrace.FoldModelImageCards;
Var
  I: Integer;
  Block, Previous: TTraceBlock;
Begin
  I := 0;
  While I < FBlocks.Count Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If (Block.Kind <> tbkUser) Or (Trim(Block.Body) <> '') Or (Length(Block.ImageRefs) = 0) Then
        Begin
          Inc(I);
          Continue;
        End;
      Previous := Nil;
      If I > 0 Then
        Previous := TTraceBlock(FBlocks[I - 1]);
      { A steer picture is a prompt the user sent. A tool picture is not. }
      If Assigned(Previous) And (Previous.Kind = tbkSteer) Then
        Begin
          Inc(I);
          Continue;
        End;
      If Assigned(Previous) And (Previous.Kind = tbkTool) Then
        AppendImageRefs(Previous, Block.ImageRefs)
      Else
        Begin
          Block.Kind := tbkNote;
          Block.Title := 'Image';
          If Length(Block.ImageRefs) > 0 Then
            Block.Title := TraceImageFileName(Block.ImageRefs[0]);
          Inc(I);
          Continue;
        End;
      FBlocks.Delete(I);
    End;
End;

Function TAssistantTrace.AddNote(Const Text: String): TTraceBlock;
Begin
  Result := AddBlock(tbkNote);
  Result.Title := 'Note';
  Result.Body := Text;
End;

Function TAssistantTrace.AddSteer(Const Text: String): TTraceBlock;
Begin
  Result := AddBlock(tbkSteer);
  Result.Title := 'Steer';
  Result.Body := Text;
  Result.Running := True;
End;

Function TAssistantTrace.FindLatestSteer: TTraceBlock;
Var
  I: Integer;
Begin
  Result := Nil;
  For I := FBlocks.Count - 1 DownTo 0 Do
    If TTraceBlock(FBlocks[I]).Kind = tbkSteer Then
      Begin
        Result := TTraceBlock(FBlocks[I]);
        Exit;
      End;
End;

Function TAssistantTrace.StartThinking(LoopIndex: Integer): TTraceBlock;
Begin
  FinishCurrentThinking;
  Result := AddBlock(tbkThinking);
  Result.Title := ThinkingCardTitle(0, True);
  Result.LoopIndex := LoopIndex;
  Result.Running := True;
  Result.StartedAt := Now;
  Result.Collapsed := True;
End;

Function TAssistantTrace.CurrentThinking: TTraceBlock;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  Result := Nil;
  For I := FBlocks.Count - 1 DownTo 0 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If Block.Kind = tbkThinking Then
        Begin
          Result := Block;
          Exit;
        End;
    End;
End;

Function TAssistantTrace.CurrentRunningThinking: TTraceBlock;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  Result := Nil;
  For I := FBlocks.Count - 1 DownTo 0 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If (Block.Kind = tbkThinking) And Block.Running Then
        Begin
          Result := Block;
          Exit;
        End;
    End;
End;

Function TAssistantTrace.LatestBlockSinceLastTool(Kind: TTraceBlockKind): TTraceBlock;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  Result := Nil;
  For I := FBlocks.Count - 1 DownTo 0 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If Block.Kind = tbkTool Then
        Exit;
      If Block.Kind = Kind Then
        Begin
          Result := Block;
          Exit;
        End;
    End;
End;

Function TAssistantTrace.AddTool(Const ToolId, ToolName, Args: String): TTraceBlock;
Begin
  FinishCurrentThinking;
  FinishCurrentAnswer;
  Result := FindTool(ToolId);
  If Assigned(Result) Then
    Begin
      Result.ToolName := ToolName;
      Result.ToolArgs := Args;
      Result.Running := True;
      Result.Title := ToolCardCaption(ToolName, Args);
      Exit;
    End;
  Result := AddBlock(tbkTool);
  Result.ToolId := ToolId;
  Result.ToolName := ToolName;
  Result.ToolArgs := Args;
  Result.Running := True;
  Result.Collapsed := True;
  Result.StartedAt := Now;
  Result.Title := ToolCardCaption(ToolName, Args);
End;

Function TAssistantTrace.AddSubagent(Const SubId, KindName, Title: String): TTraceBlock;
Begin
  Result := FindSubagent(SubId);
  If Assigned(Result) Then
    Begin
      If KindName <> '' Then
        Result.ToolName := KindName;
      If Title <> '' Then
        Result.Title := Title;
      Result.Running := True;
      Exit;
    End;
  Result := AddBlock(tbkSubagent);
  Result.ToolId := SubId;
  Result.ToolName := KindName;
  Result.Title := Title;
  Result.Running := True;
  Result.StartedAt := Now;
End;

Function TAssistantTrace.FindSubagent(Const SubId: String): TTraceBlock;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  Result := Nil;
  If SubId = '' Then
    Exit;
  For I := 0 To FBlocks.Count - 1 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If (Block.Kind = tbkSubagent) And (Block.ToolId = SubId) Then
        Begin
          Result := Block;
          Exit;
        End;
    End;
End;

Function TAssistantTrace.HasRunningSubagentOlderThan(BudgetMs: Integer): Boolean;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  Result := False;
  If BudgetMs < 0 Then
    Exit;
  For I := 0 To FBlocks.Count - 1 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If Assigned(Block) And (Block.Kind = tbkSubagent) And Block.Running And
        (Block.DurationMs >= BudgetMs) Then
        Begin
          Result := True;
          Exit;
        End;
    End;
End;

Function TAssistantTrace.FindRunningSubagentByKind(Const KindName: String): TTraceBlock;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  Result := Nil;
  If Trim(KindName) = '' Then
    Exit;
  For I := FBlocks.Count - 1 DownTo 0 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If (Block.Kind = tbkSubagent) And Block.Running And SameText(Block.ToolName, KindName) Then
        Begin
          Result := Block;
          Exit;
        End;
    End;
End;

Function TAssistantTrace.FindTool(Const ToolId: String): TTraceBlock;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  Result := Nil;
  If ToolId = '' Then
    Exit;
  For I := 0 To FBlocks.Count - 1 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If (Block.Kind = tbkTool) And (Block.ToolId = ToolId) Then
        Begin
          Result := Block;
          Exit;
        End;
    End;
End;

Function TAssistantTrace.EnsureAnswer: TTraceBlock;
Begin
  { Same sample: update the existing answer. A new card only after a tool (new model loop).
    Do not finish thinking here — grok-4.6 still streams CoT while the message grows. }
  Result := LatestBlockSinceLastTool(tbkAnswer);
  If Not Assigned(Result) Then
    Begin
      Result := AddBlock(tbkAnswer);
      Result.Running := True;
    End;
  Result.Title := RecordedReplyName(Attribution);
End;

Procedure TAssistantTrace.FinishThinkingBlock(Block: TTraceBlock);
Begin
  If Not Assigned(Block) Then
    Exit;
  Block.Running := False;
  If (Block.StartedAt > 0) And (Block.DurationMs = 0) Then
    Block.DurationMs := MilliSecondsBetween(Now, Block.StartedAt);
  Block.FinishedAt := Now;
  Block.Title := ThinkingCardTitle(Block.DurationMs, False);
  If Block.DurationMs > 0 Then
    Block.Footer := FormatThoughtFooter(Block.DurationMs)
  Else
    Block.Footer := '';
End;

Procedure TAssistantTrace.FinishCurrentThinking;
Begin
  FinishThinkingBlock(CurrentRunningThinking);
End;

Procedure TAssistantTrace.FinishCurrentAnswer;
Var
  Block: TTraceBlock;
Begin
  Block := LatestBlockSinceLastTool(tbkAnswer);
  If Assigned(Block) Then
    Block.Running := False;
End;

Procedure TAssistantTrace.CollapseThinking(HideBody: Boolean);
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  For I := 0 To FBlocks.Count - 1 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If Block.Kind = tbkThinking Then
        Begin
          Block.Collapsed := HideBody;
          FinishThinkingBlock(Block);
        End;
    End;
End;

Procedure TAssistantTrace.TickElapsed;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  For I := 0 To FBlocks.Count - 1 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If (Block.Kind = tbkThinking) And Block.Running And (Block.StartedAt > 0) Then
        Begin
          Block.DurationMs := MilliSecondsBetween(Now, Block.StartedAt);
          Block.Title := ThinkingCardTitle(Block.DurationMs, True);
        End;
      If ((Block.Kind = tbkTool) Or (Block.Kind = tbkSubagent)) And Block.Running And
        (Block.StartedAt > 0) Then
        Block.DurationMs := MilliSecondsBetween(Now, Block.StartedAt);
    End;
End;

Procedure TAssistantTrace.ApplyWorkedFooter(DurationMs: Integer);
Var
  I, Index: Integer;
  Block, Worked: TTraceBlock;
Begin
  Worked := Nil;
  For I := FBlocks.Count - 1 DownTo 0 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If Block.Kind = tbkWorked Then
        Begin
          Worked := Block;
          Break;
        End;
      If (Copy(Block.Footer, 1, 10) = 'Worked for') Then
        Block.Footer := '';
    End;
  If DurationMs <= 0 Then
    Begin
      If Assigned(Worked) Then
        FBlocks.Remove(Worked);
      Exit;
    End;
  If Not Assigned(Worked) Then
    Begin
      Worked := AddBlock(tbkWorked);
      Worked.Title := '';
    End;
  Worked.Body := FormatWorkedFooter(DurationMs);
  Worked.DurationMs := DurationMs;
  Worked.Running := False;
  Index := FBlocks.IndexOf(Worked);
  If (Index >= 0) And (Index <> FBlocks.Count - 1) Then
    FBlocks.Move(Index, FBlocks.Count - 1);
End;

Function TAssistantTrace.ThinkingDurationMs: Integer;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  Result := 0;
  For I := 0 To FBlocks.Count - 1 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If Block.Kind = tbkThinking Then
        Result := Result + Block.DurationMs;
    End;
End;

Function TAssistantTrace.JoinedThinking: String;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  Result := '';
  For I := 0 To FBlocks.Count - 1 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If (Block.Kind = tbkThinking) And (Trim(Block.Body) <> '') Then
        Begin
          If Result <> '' Then
            Result := Result + LineEnding + LineEnding;
          Result := Result + Block.Body;
        End;
    End;
End;

Function TAssistantTrace.FormatMarkdown(IncludeUser: Boolean): String;
Var
  I: Integer;
  Block: TTraceBlock;
  Parts: TStringList;
  Heading, Body: String;
  J: Integer;
Begin
  Parts := TStringList.Create;
  Try
    For I := 0 To FBlocks.Count - 1 Do
      Begin
        Block := TTraceBlock(FBlocks[I]);
        If Not Assigned(Block) Then
          Continue;
        Heading := '';
        Body := Trim(Block.Body);
        Case Block.Kind Of
          tbkUser:
            If IncludeUser Then
              Heading := '### ' + Block.Title;
          tbkThinking:
            If Body <> '' Then
              Heading := '### Thinking';
          tbkTool:
            Begin
              Heading := '### Tool';
              If Trim(Block.Title) <> '' Then
                Heading := Heading + ': ' + Trim(Block.Title);
            End;
          tbkSubagent:
            Begin
              If Trim(Block.Title) <> '' Then
                Heading := '### ' + Trim(Block.Title)
              Else
                Heading := '### Subagent';
            End;
          tbkAnswer:
            If SliceLooksLikeAnswer(Body) Or (Block.Footer <> '') Then
              Heading := '### ' + Block.Title;
          tbkSteer:
            Heading := '### Steer';
          tbkNote:
            Heading := '### Note';
          tbkWorked:
            Begin
              If Body <> '' Then
                Begin
                  If Parts.Count > 0 Then
                    Parts.Add('');
                  Parts.Add('*' + Body + '*');
                End;
              Continue;
            End;
        End;
        If Heading = '' Then
          Continue;
        If Parts.Count > 0 Then
          Parts.Add('');
        Parts.Add(Heading);
        Parts.Add('');
        If Body <> '' Then
          Parts.Add(Body)
        Else If Block.Kind = tbkTool Then
          Parts.Add('*(no result)*')
        Else If Block.Kind = tbkSubagent Then
          Parts.Add('*(no summary)*');
        If (Block.Kind = tbkUser) And IncludeUser Then
          For J := 0 To High(Block.ImageRefs) Do
            Parts.Add(TraceImageFileName(Block.ImageRefs[J]));
        If (Block.Footer <> '') And (Block.Kind In [tbkSubagent, tbkAnswer, tbkNote, tbkThinking]) Then
          Begin
            Parts.Add('');
            Parts.Add('*' + Block.Footer + '*');
          End;
      End;
    Result := TrimRight(Parts.Text);
  Finally
    Parts.Free;
  End;
End;

Function TAssistantTrace.JoinedAnswers: String;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  Result := '';
  For I := 0 To FBlocks.Count - 1 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      If (Block.Kind = tbkAnswer) And SliceLooksLikeAnswer(Block.Body) Then
        Begin
          If Result <> '' Then
            Result := Result + LineEnding + LineEnding;
          Result := Result + Block.Body;
        End;
    End;
End;

Function TAssistantTrace.SaveToJson: String;
Var
  Arr: TJSONArray;
  Obj: TJSONObject;
  I: Integer;
  Block: TTraceBlock;
Begin
  Arr := TJSONArray.Create;
  Try
    For I := 0 To FBlocks.Count - 1 Do
      Begin
        Block := TTraceBlock(FBlocks[I]);
        If (Block.Kind = tbkThinking) And (Trim(Block.Body) = '') Then Continue;
        Obj := TJSONObject.Create;
        Obj.Add('id', Block.ID);
        Obj.Add('kind', BlockKindName(Block.Kind));
        Obj.Add('title', Block.Title);
      If Block.Kind In [tbkUser, tbkSteer] Then Obj.Add('prompt_origin', PromptOriginName(Block.PromptOrigin));
        Obj.Add('body', Block.Body);
        Obj.Add('footer', Block.Footer);
        Obj.Add('tool', Block.ToolName);
        Obj.Add('tool_id', Block.ToolId);
        Obj.Add('tool_args', Block.ToolArgs);
        Obj.Add('loop', Block.LoopIndex);
        Obj.Add('ok', Block.Ok);
        Obj.Add('duration_ms', Block.DurationMs);
        If Length(Block.ImageRefs) > 0 Then
          Obj.Add('images', TraceImagesToJson(Block.ImageRefs));
        Arr.Add(Obj);
      End;
    Result := StringReplace(Arr.AsJSON, #13#10, '', [rfReplaceAll]);
    Result := StringReplace(Result, #10, '', [rfReplaceAll]);
    Result := StringReplace(Result, #13, '', [rfReplaceAll]);
  Finally
    Arr.Free;
  End;
End;

Procedure TAssistantTrace.ApplyEvent(Const Event: TAssistantEvent);
Var
  Block: TTraceBlock;
Begin
  Case Event.Kind Of
    aekAttribution:
      SetTurnIdentity(Event.Attribution, Event.PromptOrigins);
    aekTurnStarted:
      If Length(PromptOrigins) = 0 Then
        Begin
          PromptOrigins := [Event.PromptOrigin];
          Attribution := MergeAttribution(Attribution, Event.Attribution);
          If Attribution.RequestedModel = '' Then Attribution.RequestedModel := Event.Text;
          ApplyRecordedIdentity;
        End;
    aekLoopStarted:
      Begin
        FinishCurrentThinking;
        FinishCurrentAnswer;
        StartThinking(Event.LoopIndex);
      End;
    aekToolStarted:
      AddTool(Event.ToolId, Event.ToolName, Event.Text);
    aekToolCompleted:
      Begin
        Block := FindTool(Event.ToolId);
        If Not Assigned(Block) Then
          Block := AddTool(Event.ToolId, Event.ToolName, '');
        Block.Running := False;
        Block.Ok := Event.Ok;
        If Event.DurationMs > 0 Then
          Block.DurationMs := Event.DurationMs;
        If Event.Text <> '' Then
          Block.Body := Event.Text;
        If Event.AttachmentsJson <> '' Then
          AttachBlockImages(Block, Event.AttachmentsJson);
        If Not Event.Ok Then
          Begin
            Block.Collapsed := False;
            If Pos('failed', LowerCase(Block.Title)) < 1 Then
              Block.Title := Block.Title + '  failed';
          End;
      End;
    aekSubagentStarted:
      Begin
        Block := AddSubagent(Event.ToolId, Event.ToolName, Event.Text);
        Block.Running := True;
        Block.Ok := Event.Ok;
        If Event.Text <> '' Then
          Block.Title := Event.Text
        Else If Event.ToolName <> '' Then
          Block.Title := 'Subagent · ' + Event.ToolName;
      End;
    aekSubagentProgress:
      Begin
        Block := FindSubagent(Event.ToolId);
        If Not Assigned(Block) Then
          Block := FindRunningSubagentByKind(Event.ToolName);
        If Not Assigned(Block) Then
          Begin
            If Event.ToolId = '' Then
              Exit;
            Block := AddSubagent(Event.ToolId, Event.ToolName, Event.Text);
          End;
        Block.Running := True;
        If Event.Text <> '' Then
          Block.Title := Event.Text;
      End;
    aekSubagentCompleted:
      Begin
        Block := FindSubagent(Event.ToolId);
        If Not Assigned(Block) Then
          Block := FindRunningSubagentByKind(Event.ToolName);
        If Not Assigned(Block) Then
          Begin
            If Event.ToolId = '' Then
              Exit;
            Block := AddSubagent(Event.ToolId, Event.ToolName, Event.Text);
          End;
        Block.Running := False;
        Block.Ok := Event.Ok;
        If Event.DurationMs > 0 Then
          Block.DurationMs := Event.DurationMs;
        If Event.Text <> '' Then
          Block.Body := Event.Text;
        If Event.ToolName <> '' Then
          Block.Title := 'Subagent · ' + Event.ToolName;
        If Not Event.Ok Then
          Block.Footer := 'failed'
        Else If Event.DurationMs > 0 Then
          Block.Footer := FormatThoughtElapsed(Event.DurationMs);
      End;
    aekSteerQueued:
      Begin
        AddSteer(Event.Text).PromptOrigin := Event.PromptOrigin;
        If Event.AttachmentsJson <> '' Then
          AppendUserImages(Event.AttachmentsJson, Event.PromptOrigin);
      End;
    aekInterjected:
      Begin
        Block := FindLatestSteer;
        If Assigned(Block) Then
          Begin
            Block.Running := False;
            Block.Title := 'Steer · applied';
            If Event.Text <> '' Then
              Block.Body := Event.Text;
          End
        Else
          Begin
            Block := AddSteer(Event.Text);
            Block.Running := False;
            Block.Title := 'Steer · applied';
          End;
      End;
    aekError:
      If Trim(Event.Text) <> '' Then
        AddNote('**Error:** ' + Event.Text);
    aekRecovery:
      If Trim(Event.Text) <> '' Then
        AddNote(Event.Text);
    aekTurnEnded:
      Begin
        FinishCurrentThinking;
        FinishCurrentAnswer;
      End;
  Else
    { turn_started / phase / deltas are structure-only or live snapshots. }
  End;
End;

Procedure TAssistantTrace.FinishReplay;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  FinishCurrentThinking;
  FinishCurrentAnswer;
  For I := 0 To FBlocks.Count - 1 Do
    Begin
      Block := TTraceBlock(FBlocks[I]);
      Block.Running := False;
    End;
End;

Procedure TAssistantTrace.SetTurnIdentity(Const Identity: TAssistantAttribution; Const Origins: TAssistantPromptOrigins);
Var
  RefreshTitles: Boolean;
  Merged: TAssistantAttribution;
  KeptOrigins: TAssistantPromptOrigins;
Begin
  { A suspended or resumed snapshot often arrives without the connection. Do not let that blank the card. }
  Merged := MergeAttribution(Attribution, Identity);
  If Length(Origins) = 0 Then KeptOrigins := PromptOrigins Else KeptOrigins := Origins;
  RefreshTitles := (RecordedReplyName(Merged) <> RecordedReplyName(Attribution)) Or
    (OpeningPromptOrigin(KeptOrigins) <> OpeningPromptOrigin(PromptOrigins)) Or
    ((Length(PromptOrigins) = 0) And (Length(KeptOrigins) > 0));
  Attribution := Merged;
  PromptOrigins := KeptOrigins;
  If RefreshTitles Then ApplyRecordedIdentity;
End;

Procedure TAssistantTrace.ApplyRecordedIdentity;
Var
  Index: Integer;
  Block: TTraceBlock;
Begin
  For Index := 0 To Count - 1 Do
    Begin
      Block := GetBlock(Index);
      If Block.Kind = tbkAnswer Then
        Block.Title := RecordedReplyName(Attribution)
      Else If (Block.Kind = tbkUser) And (Index = 0) And (Length(PromptOrigins) > 0) Then
        Block.PromptOrigin := PromptOrigins[0];
    End;
End;

Procedure TAssistantTrace.RestoreTurn(Const Turn: TConversationTurn; Const ProjectRoot: String);
Begin
  LoadFromJson(Turn.TraceJson);
  If (Count = 0) And (Turn.EventsFile <> '') Then
    ReplayFromEventsFile(AssistantEventsAbsolutePath(Turn.EventsFile, ProjectRoot), Turn.Prompt, Turn.Thinking, Turn.Response);
  If Count = 0 Then
    Begin
      EnsureUser(Turn.Prompt);
      If Trim(Turn.Thinking) <> '' Then
        Begin
          StartThinking(0).Body := Turn.Thinking;
          FinishCurrentThinking;
        End;
      If Turn.Response <> '' Then EnsureAnswer.Body := Turn.Response;
      If Turn.ErrorText <> '' Then AddNote('**Error:** ' + Turn.ErrorText);
    End;
  If (Turn.AttachmentsJson <> '') And (Turn.AttachmentsJson <> '[]') And ((Count = 0) Or (GetBlock(0).Kind <> tbkUser)) Then
    EnsureUser(Turn.Prompt, True);
  If Turn.Attribution.ConnectionName <> '' Then Attribution.ConnectionName := Turn.Attribution.ConnectionName;
  If Turn.Attribution.ConnectionId <> '' Then Attribution.ConnectionId := Turn.Attribution.ConnectionId;
  If Turn.Attribution.RequestedModel <> '' Then Attribution.RequestedModel := Turn.Attribution.RequestedModel;
  If Turn.Attribution.ReportedModel <> '' Then Attribution.ReportedModel := Turn.Attribution.ReportedModel;
  If Attribution.RequestedModel = '' Then Attribution.RequestedModel := Turn.Model;
  If Length(Turn.PromptOrigins) > 0 Then PromptOrigins := Copy(Turn.PromptOrigins);
  ApplyRecordedIdentity;
End;

Function TAssistantTrace.ReplayEvents(Const Prompt: String; Const Events: TAssistantEventArray;
  Const ThinkingText, ResponseText: String): Boolean;
Var
  I: Integer;
  Block: TTraceBlock;
Begin
  Clear;
  If Trim(Prompt) <> '' Then
    AddUser(Prompt);
  StartThinking(0);
  For I := 0 To High(Events) Do
    ApplyEvent(Events[I]);
  FinishReplay;
  If (Trim(ThinkingText) <> '') And (JoinedThinking = '') Then
    Begin
      Block := CurrentThinking;
      If Not Assigned(Block) Then
        Block := StartThinking(0);
      Block.Body := ThinkingText;
      FinishReplay;
    End;
  If (Trim(ResponseText) <> '') And (JoinedAnswers = '') Then
    EnsureAnswer.Body := ResponseText;
  FinishReplay;
  FoldModelImageCards;
  ApplyRecordedIdentity;
  Result := Count > 0;
End;

Function TAssistantTrace.ReplayFromEventsFile(Const FileName, Prompt, ThinkingText, ResponseText: String): Boolean;
Var
  Events: TAssistantEventArray;
Begin
  Result := False;
  If Not LoadAssistantEventsFile(FileName, Events) Then
    Exit;
  Result := ReplayEvents(Prompt, Events, ThinkingText, ResponseText);
End;

Procedure TAssistantTrace.LoadFromJson(Const Json: String);
Var
  Data: TJSONData;
  Arr: TJSONArray;
  Obj: TJSONObject;
  I: Integer;
  Block: TTraceBlock;
  HasOpeningOrigin: Boolean;
Begin
  Clear;
  HasOpeningOrigin := False;
  If Trim(Json) = '' Then
    Exit;
  Data := Nil;
  Try
    Try
      Data := GetJSON(Json);
    Except
      Exit;
    End;
    If Not (Data Is TJSONArray) Then
      Exit;
    Arr := TJSONArray(Data);
    For I := 0 To Arr.Count - 1 Do
      Begin
        If Not (Arr.Items[I] Is TJSONObject) Then
          Continue;
        Obj := TJSONObject(Arr.Items[I]);
        Block := AddBlock(NameToBlockKind(Obj.Get('kind', 'user')));
        Block.ID := Obj.Get('id', Block.ID);
        Block.Title := Obj.Get('title', '');
        If Count = 1 Then HasOpeningOrigin := Assigned(Obj.Find('prompt_origin'));
        Block.PromptOrigin := ReadPromptOrigin(Obj.Get('prompt_origin', ''));
        Block.Body := Obj.Get('body', '');
        Block.Footer := Obj.Get('footer', '');
        Block.ToolName := Obj.Get('tool', '');
        Block.ToolId := Obj.Get('tool_id', '');
        Block.ToolArgs := Obj.Get('tool_args', '');
        Block.LoopIndex := Obj.Get('loop', 0);
        Block.Ok := Obj.Get('ok', True);
        Block.DurationMs := Obj.Get('duration_ms', 0);
        Block.Running := False;
        Block.ImageRefs := TraceImagesFromJson(Obj.Find('images'));
      End;
    { Older plan runs recorded a dedicated usage note before prompt origins existed.
      A pasted instruction alone cannot establish who submitted it. }
    If Not HasOpeningOrigin And (Count > 0) And (GetBlock(0).Kind = tbkUser) Then
      For I := 1 To Count - 1 Do
        If (GetBlock(I).Kind = tbkNote) And (Pos('Plan item | ', GetBlock(I).Body) = 1) Then
          Begin
            GetBlock(0).PromptOrigin := poHarness;
            Break;
          End;
    FoldModelImageCards;
  Finally
    Data.Free;
  End;
End;

Function SliceLooksLikeAnswer(Const Slice: String): Boolean;
Var
  I: Integer;
Begin
  Result := False;
  For I := 1 To Length(Slice) Do
    If Slice[I] In ['A'..'Z', 'a'..'z', '0'..'9'] Then
      Begin
        Result := True;
        Exit;
      End;
End;

Function SliceLiveChannel(Const LiveText: String; Var StartAt: Integer): String;
Begin
  If StartAt < 1 Then
    StartAt := 1;
  If Length(LiveText) >= StartAt Then
    Result := Copy(LiveText, StartAt, MaxInt)
  Else
    Result := '';
End;

Function MissingImageTileHeight(PixelsPerInch: Integer): Integer;
Begin
  If PixelsPerInch < 1 Then PixelsPerInch := 96;
  Result := Round(32 * PixelsPerInch / 96);
  If Result < 24 Then Result := 24;
End;

Function MissingImageTileCaption(Const Ref: TTraceImageRef): String;
Begin
  Result := Trim(Ref.Name);
  If Result = '' Then Result := Trim(Ref.Id);
  If Result = '' Then Result := 'Image';
  If (Ref.Width > 0) And (Ref.Height > 0) Then
    Result := Result + ', ' + IntToStr(Ref.Width) + ' x ' + IntToStr(Ref.Height);
  Result := Result + ', unavailable';
End;

Function ImageSlotGap(PixelsPerInch: Integer): Integer;
Begin
  If PixelsPerInch < 1 Then PixelsPerInch := 96;
  Result := Round(6 * PixelsPerInch / 96);
  If Result < 4 Then Result := 4;
End;

Function ScaledImageExtent(ImageWidth, ImageHeight, ContentWidth, PixelsPerInch: Integer;
  Out DisplayWidth, DisplayHeight: Integer): Boolean;
Var
  NativeW, NativeH: Integer;
Begin
  DisplayWidth := 0;
  DisplayHeight := 0;
  Result := False;
  If PixelsPerInch < 1 Then PixelsPerInch := 96;
  If ContentWidth < 1 Then ContentWidth := 1;
  If (ImageWidth < 1) Or (ImageHeight < 1) Then Exit;
  { 1:1 is one image pixel per logical pixel. Device pixels follow the surface DPI. }
  NativeW := Round(Int64(ImageWidth) * PixelsPerInch / 96);
  NativeH := Round(Int64(ImageHeight) * PixelsPerInch / 96);
  If NativeW < 1 Then NativeW := 1;
  If NativeH < 1 Then NativeH := 1;
  If NativeW > ContentWidth Then
    Begin
      DisplayWidth := ContentWidth;
      DisplayHeight := Max(1, Round(Int64(NativeH) * ContentWidth / NativeW));
    End
  Else
    Begin
      DisplayWidth := NativeW;
      DisplayHeight := NativeH;
    End;
  Result := True;
End;

Function UserImageSlotHeight(Const Ref: TTraceImageRef; ContentWidth, PixelsPerInch: Integer): Integer;
Var
  DisplayWidth, DisplayHeight: Integer;
Begin
  If PixelsPerInch < 1 Then PixelsPerInch := 96;
  If Ref.Missing Or Not ScaledImageExtent(Ref.Width, Ref.Height, ContentWidth, PixelsPerInch, DisplayWidth, DisplayHeight) Then
    Result := MissingImageTileHeight(PixelsPerInch)
  Else
    Result := DisplayHeight + ImageSlotGap(PixelsPerInch);
End;

Function UserImageRowHeight(Const Refs: TTraceImageRefArray; ContentWidth, PixelsPerInch: Integer): Integer;
Var
  I: Integer;
Begin
  Result := 0;
  For I := 0 To High(Refs) Do
    Inc(Result, UserImageSlotHeight(Refs[I], ContentWidth, PixelsPerInch));
End;

Function ImageIndexInRow(Const Refs: TTraceImageRefArray; ContentWidth, PixelsPerInch: Integer; LocalY: Int64): Integer;
Var
  I: Integer;
  TopY, SlotH: Int64;
Begin
  Result := -1;
  If LocalY < 0 Then Exit;
  TopY := 0;
  For I := 0 To High(Refs) Do
    Begin
      SlotH := UserImageSlotHeight(Refs[I], ContentWidth, PixelsPerInch);
      If LocalY < TopY + SlotH Then Exit(I);
      Inc(TopY, SlotH);
    End;
End;

Function FormatThoughtElapsed(DurationMs: Integer): String;
Var
  Secs: Double;
Begin
  If DurationMs < 0 Then
    DurationMs := 0;
  Secs := DurationMs / 1000.0;
  If DurationMs < 60000 Then
    Result := Format('%.1fs', [Secs])
  Else
    Result := Format('%d:%2.2d', [DurationMs Div 60000, (DurationMs Div 1000) Mod 60]);
End;

Function FormatThinkingClock(DurationMs: Integer): String;
Var
  TotalSec: Integer;
Begin
  If DurationMs < 0 Then
    DurationMs := 0;
  TotalSec := DurationMs Div 1000;
  Result := Format('%d:%2.2d', [TotalSec Div 60, TotalSec Mod 60]);
End;

Function FormatThoughtFooter(DurationMs: Integer): String;
Begin
  Result := 'Thought for ' + FormatThinkingClock(DurationMs);
End;

Function FormatWorkedFooter(DurationMs: Integer): String;
Var
  TotalSec, Hours, Mins, Secs: Integer;
Begin
  If DurationMs < 0 Then
    DurationMs := 0;
  TotalSec := DurationMs Div 1000;
  Hours := TotalSec Div 3600;
  Mins := (TotalSec Div 60) Mod 60;
  Secs := TotalSec Mod 60;
  If Hours > 0 Then
    Result := Format('Worked for %d:%2.2d:%2.2d', [Hours, Mins, Secs])
  Else
    Result := Format('Worked for %d:%2.2d', [Mins, Secs]);
End;

Function ThinkingCardTitle(DurationMs: Integer; Running: Boolean): String;
Begin
  If Running Then
    Result := 'Thinking… ' + FormatThinkingClock(DurationMs)
  Else
    Result := 'Thinking';
End;

Function JsonStringHint(Const Args, FieldName: String): String;
Var
  Data: TJSONData;
  Obj: TJSONObject;
Begin
  Result := '';
  If (Args = '') Or (Args[1] <> '{') Then
    Exit;
  Data := Nil;
  Try
    Try
      Data := GetJSON(Args);
      If Data Is TJSONObject Then
        Begin
          Obj := TJSONObject(Data);
          Result := Trim(Obj.Get(FieldName, ''));
        End;
    Except
      Result := '';
    End;
  Finally
    Data.Free;
  End;
End;

Function ScrollShouldFollowTail(Position, ContentHeight, Page: Integer; Slop: Integer): Boolean;
Var
  MaxPos: Integer;
Begin
  If Page < 1 Then
    Page := 1;
  If Slop < 0 Then
    Slop := 0;
  MaxPos := ContentHeight - Page;
  If MaxPos < 0 Then
    MaxPos := 0;
  If Position < 0 Then
    Position := 0;
  If MaxPos = 0 Then
    Result := True
  Else
    Result := Position >= MaxPos - Slop;
End;

Function StripIdeContextCardNote(Const Text: String; Out Note: String): String;
Const
  Marker = '*(IDE context attached for the model: selected target + relevant editor.)*';
  Plain = '(IDE context attached for the model: selected target + relevant editor.)';
Var
  At: Integer;
  Found: String;
Begin
  Note := '';
  Result := Text;
  Found := Marker;
  At := Pos(Marker, Result);
  If At = 0 Then
    Begin
      Found := Plain;
      At := Pos(Plain, Result);
    End;
  If At = 0 Then
    Exit;
  Note := 'IDE context attached for the model: selected target + relevant editor.';
  Delete(Result, At, Length(Found));
  While (Result <> '') And (Result[Length(Result)] In [#10, #13, ' ']) Do
    Delete(Result, Length(Result), 1);
End;

Function ToolCardCaption(Const ToolName, Args: String): String;
Var
  Path, Pattern, Preview, Name: String;
Begin
  Name := LowerCase(Trim(ToolName));
  Path := JsonStringHint(Args, 'path');
  If Path = '' Then
    Path := JsonStringHint(Args, 'file');
  { grep/search need the query on the one-line card. replace_in_file old_text
    used to dump a source snippet into the title and made the row unreadable. }
  Pattern := '';
  If (Name = 'grep') Or (Name = 'search_in_project') Then
    Begin
      Pattern := JsonStringHint(Args, 'query');
      If Pattern = '' Then
        Pattern := JsonStringHint(Args, 'pattern');
    End;
  Result := ToolName;
  If Path <> '' Then
    Result := Result + '  ' + ExtractFileName(Path);
  If Pattern <> '' Then
    Begin
      Preview := Pattern;
      If Length(Preview) > 40 Then
        Preview := Copy(Preview, 1, 37) + '…';
      Result := Result + '  ' + Preview;
    End;
End;

Function UsageObject(Root: TJSONObject): TJSONObject;
Var
  Node: TJSONData;
Begin
  Result := Nil;
  If Not Assigned(Root) Then
    Exit;
  Node := Root.Find('usage');
  If Node Is TJSONObject Then
    Exit(TJSONObject(Node));
  Node := Root.Find('response');
  If Node Is TJSONObject Then
    Begin
      Node := TJSONObject(Node).Find('usage');
      If Node Is TJSONObject Then
        Exit(TJSONObject(Node));
    End;
End;

Procedure AddCacheField(Usage: TJSONObject; Const Name: String; Var Total: Int64; Var Reported: Boolean);
Var
  Node: TJSONData;
Begin
  If Not Assigned(Usage) Then
    Exit;
  Node := Usage.Find(Name);
  If Not Assigned(Node) Then
    Exit;
  Reported := True;
  If Node Is TJSONNumber Then
    Total := Total + Node.AsInt64;
End;

Function PlanItemUsageFromResultEvent(Const EventJson: String; Out InputTokens, OutputTokens, CachedInputTokens: Int64;
  Out HasCached: Boolean): Boolean;
Var
  Data: TJSONData;
  Usage, Details: TJSONObject;
  InputNode, OutputNode: TJSONData;
Begin
  Result := False;
  InputTokens := 0;
  OutputTokens := 0;
  CachedInputTokens := 0;
  HasCached := False;
  Data := Nil;
  Try
    Try
      Data := GetJSON(EventJson);
    Except
      Exit;
    End;
    If Not (Data Is TJSONObject) Then
      Exit;
    Usage := UsageObject(TJSONObject(Data));
    If Not Assigned(Usage) Then
      Exit;
    InputNode := Usage.Find('input_tokens');
    If Not (InputNode Is TJSONNumber) Then
      InputNode := Usage.Find('prompt_tokens');
    OutputNode := Usage.Find('output_tokens');
    If Not (OutputNode Is TJSONNumber) Then
      OutputNode := Usage.Find('completion_tokens');
    If Not (InputNode Is TJSONNumber) Or Not (OutputNode Is TJSONNumber) Then
      Exit;
    InputTokens := InputNode.AsInt64;
    OutputTokens := OutputNode.AsInt64;
    AddCacheField(Usage, 'cache_read_input_tokens', CachedInputTokens, HasCached);
    AddCacheField(Usage, 'cache_creation_input_tokens', CachedInputTokens, HasCached);
    AddCacheField(Usage, 'cached_tokens', CachedInputTokens, HasCached);
    If Usage.Find('input_tokens_details') Is TJSONObject Then
      Begin
        Details := TJSONObject(Usage.Find('input_tokens_details'));
        AddCacheField(Details, 'cached_tokens', CachedInputTokens, HasCached);
      End;
    If Usage.Find('prompt_tokens_details') Is TJSONObject Then
      Begin
        Details := TJSONObject(Usage.Find('prompt_tokens_details'));
        AddCacheField(Details, 'cached_tokens', CachedInputTokens, HasCached);
      End;
    Result := True;
  Finally
    Data.Free;
  End;
End;

Function PlanItemHeading(Const Heading: String): String;
Begin
  Result := StringReplace(Trim(Heading), '|', '/', [rfReplaceAll]);
  Result := StringReplace(Result, LineEnding, ' ', [rfReplaceAll]);
  If Result = '' Then
    Result := '(untitled)';
End;

Function PlanItemUsageLine(Const Backend, Heading: String; InputTokens, OutputTokens, CachedInputTokens: Int64;
  HasCached: Boolean; WallMs: Integer): String;
Begin
  If WallMs < 0 Then
    WallMs := 0;
  Result := 'Plan item | ' + Trim(Backend) + ' | ' + PlanItemHeading(Heading) + ' | in ' + IntToStr(InputTokens) +
    ' | out ' + IntToStr(OutputTokens);
  If HasCached Then
    Result := Result + ' | cached ' + IntToStr(CachedInputTokens);
  Result := Result + ' | wall ' + IntToStr(WallMs) + 'ms';
End;

Function MarkedInt(Const Line, Mark: String; Out Value: Int64): Boolean;
Var
  Start: Integer;
  Digits: String;
Begin
  Result := False;
  Value := 0;
  Start := Pos(Mark, Line);
  If Start < 1 Then
    Exit;
  Start := Start + Length(Mark);
  Digits := '';
  While (Start <= Length(Line)) And (Line[Start] In ['0'..'9']) Do
    Begin
      Digits := Digits + Line[Start];
      Inc(Start);
    End;
  If Digits = '' Then
    Exit;
  Value := StrToInt64Def(Digits, 0);
  Result := True;
End;

Function PlanRunUsageSummary(Const ItemLines: String): String;
Var
  Lines: TStringList;
  Index, Count: Integer;
  InSum, OutSum, CachedSum, WallSum, Value: Int64;
  AnyCached: Boolean;
Begin
  Count := 0;
  InSum := 0;
  OutSum := 0;
  CachedSum := 0;
  WallSum := 0;
  AnyCached := False;
  Lines := TStringList.Create;
  Try
    Lines.Text := ItemLines;
    For Index := 0 To Lines.Count - 1 Do
      Begin
        If Copy(Lines[Index], 1, 12) <> 'Plan item | ' Then
          Continue;
        If Not MarkedInt(Lines[Index], ' | in ', Value) Then
          Continue;
        InSum := InSum + Value;
        If MarkedInt(Lines[Index], ' | out ', Value) Then
          OutSum := OutSum + Value;
        If MarkedInt(Lines[Index], ' | cached ', Value) Then
          Begin
            AnyCached := True;
            CachedSum := CachedSum + Value;
          End;
        If MarkedInt(Lines[Index], ' | wall ', Value) Then
          WallSum := WallSum + Value;
        Inc(Count);
      End;
  Finally
    Lines.Free;
  End;
  Result := 'Plan run summary | ' + IntToStr(Count) + ' items | in ' + IntToStr(InSum) + ' | out ' + IntToStr(OutSum);
  If AnyCached Then
    Result := Result + ' | cached ' + IntToStr(CachedSum);
  Result := Result + ' | wall ' + IntToStr(WallSum) + 'ms';
End;

Procedure RememberPlanItemUsage(Var Notes: String; Trace: TAssistantTrace; Const Heading: String;
  UseClaude, UseCodex, ClaudeReported, ClaudeHasCached, NativeReported: Boolean;
  ClaudeIn, ClaudeOut, ClaudeCached: Int64; NativeIn, NativeOut, WallMs: Integer);
Var
  Backend, Line: String;
  InTok, OutTok, Cached: Int64;
  HasCached: Boolean;
Begin
  If Trim(Heading) = '' Then
    Exit;
  If UseClaude Then
    Backend := 'claude'
  Else If UseCodex Then
    Backend := 'codex'
  Else
    Backend := 'grok';
  InTok := 0;
  OutTok := 0;
  Cached := 0;
  HasCached := False;
  If UseClaude And ClaudeReported Then
    Begin
      HasCached := ClaudeHasCached;
      Cached := ClaudeCached;
      InTok := ClaudeIn;
      If HasCached And (InTok >= Cached) Then
        InTok := InTok - Cached;
      OutTok := ClaudeOut;
    End
  Else If NativeReported Then
    Begin
      InTok := NativeIn;
      OutTok := NativeOut;
    End;
  Line := PlanItemUsageLine(Backend, Heading, InTok, OutTok, Cached, HasCached, WallMs);
  Notes := Notes + Line + LineEnding;
  If Assigned(Trace) Then
    Trace.AddNote(Line);
End;

End.
