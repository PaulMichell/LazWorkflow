Unit AssistantConversationLayout;

{ Data-only Markdown fragments and a single index of effective block heights. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
  {$CODEPAGE UTF8}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, Contnrs, Types, StyledTextTypes, StyledTextDocument,
  StyledCanvas, StyledMemoLayout, AssistantTrace, AssistantMarkdownWorker;

Type
  TConversationFragment = Class
  Public
    Document: TStyledDocument;
    Layout: TStyledMemoLayout;
    Width, NextMeasure: Integer;
    Generation: QWord;
    Constructor Create(Renderer: TStyledCanvas; Const Content: TStyledContent; AWidth: Integer);
    Constructor CreatePrepared(Renderer: TStyledCanvas; ADocument: TStyledDocument;
      ALayout: TStyledMemoLayout; AWidth: Integer);
    Destructor Destroy; Override;
    Function Height: Int64;
    Function Prepare(Top, Bottom: Int64; Finish: Boolean; BudgetEnd: QWord = 0): Boolean;
    Procedure Reflow(NewWidth, LineHeight: Integer; NewGeneration: QWord);
    Procedure EvictDrawings;
    Procedure RetainDrawings(First, Last: Integer);
  End;
  TConversationSection = Class
  Public
    Key, Title, Body, Footer, ContextNote: String;
    Kind: TTraceBlockKind;
    Collapsed, UserCollapsed, Running, OK, Visible: Boolean;
    Full, Short: TConversationFragment;
    FullHeight, ShortHeight: Int64;
    Left, OuterWidth, Padding: Integer;
    Seen, Identity, Version, ParsedVersion, FullVersion: QWord;
    ParsedBaseSize: Integer;
    BodyContent: TStyledContent;
    Images: TTraceImageRefArray;
    Destructor Destroy; Override;
    Procedure Invalidate(Placeholder: Integer = 0);
    Function Fragment: TConversationFragment;
  End;
  TConversationLayout = Class
  Private
    FSections: TFPList;
    Lookup: TStringList;
    Renderer: TStyledCanvas;
    FWidth, FBaseSize, FPixelsPerInch: Integer;
    FGeneration, SyncGeneration: QWord;
    FShowThinking, FShowTools, NeedsPreparation: Boolean;
    WorkDeadline: QWord;
    FParseCount, Epoch, NextIdentity: QWord;
    Worker: TAssistantMarkdownWorker;
    DeferPoll: Boolean;
    Function SectionNeedsWorkerParse(Section: TConversationSection): Boolean;
    Procedure ScheduleDeferredParse;
    Procedure PollParser;
    Procedure RequestParse(Section: TConversationSection; PrepareCached: Boolean = False);
    Procedure ConfigurePreparation(Job: TAssistantMarkdownJob; Section: TConversationSection);
    Function GetPendingWork: Boolean;
    Function GetSection(Index: Integer): TConversationSection;
    Function BuildContent(Section: TConversationSection; Short: Boolean; BodyReady: Boolean = True): TStyledContent;
    Function CurrentLineHeight: Integer;
    Procedure ApplyFrames;
    Procedure ReflowFragments;
  Public
    Heights: TStyledHeightIndex;
    Constructor Create(ARenderer: TStyledCanvas);
    Destructor Destroy; Override;
    Procedure BeginWorkSlice;
    Procedure Clear;
    Procedure BeginSync;
    Procedure Add(Const Key: String; Block: TTraceBlock);
    Procedure EndSync;
    Procedure Configure(Width, BaseSize: Integer; ShowThinking, ShowTools: Boolean; PixelsPerInch: Integer = 96);
    Procedure Reindex;
    Function PrepareSection(Index: Integer; Top, Bottom: Int64; Finish: Boolean = False): Boolean;
    Function PreparePosition(Index: Integer; Const Position: TStyledPosition): Boolean;
    Procedure TrimDrawings(FirstVisible, LastVisible: Integer; ViewTop, ViewBottom: Int64);
    Function IndexOf(Const Key: String): Integer;
    Function ImageContentWidth(Index: Integer): Integer;
    Function ImageRowHeight(Index: Integer): Integer;
    Function Count: Integer;
    Function TotalHeight: Int64;
    Function Top(Index: Integer): Int64;
    Function AtY(Y: Int64): Integer;
    Property Sections[Index: Integer]: TConversationSection Read GetSection; Default;
    Property PixelsPerInch: Integer Read FPixelsPerInch;
    Property LayoutIncomplete: Boolean Read NeedsPreparation;
    Property PendingWork: Boolean Read GetPendingWork;
    Property ParseCount: QWord Read FParseCount;
  End;

Implementation

Uses
  Math, Graphics, StyledMarkdown;

Function KeepsMarkdownFragment(Kind: TTraceBlockKind; Const Body: String; HasFull: Boolean): Boolean;
Begin
  Result := (Kind <> tbkTool) And (HasFull Or (Length(Body) >= 65536));
End;

{ A freshly parsed layout only knows one line per paragraph. Keep a taller
  measured row until the new wrap replaces it, so a turn update does not jump
  back to the line height cached when the view opened. }
Procedure KeepTallerRows(OldFragment, NewFragment: TConversationFragment);
Var
  I, Limit: Integer;
Begin
  If (Not Assigned(OldFragment)) Or (Not Assigned(NewFragment)) Or (Not Assigned(OldFragment.Layout)) Or
    (Not Assigned(NewFragment.Layout)) Then Exit;
  Limit := Min(Length(OldFragment.Layout.Heights.Values), Length(NewFragment.Layout.Heights.Values));
  For I := 0 To Limit - 1 Do
    If OldFragment.Layout.Heights.Values[I] > NewFragment.Layout.Heights.Values[I] Then
      SetHeight(NewFragment.Layout.Heights, I, OldFragment.Layout.Heights.Values[I]);
End;

Constructor TConversationFragment.Create(Renderer: TStyledCanvas; Const Content: TStyledContent; AWidth: Integer);
Begin
  Inherited Create;
  Document := TStyledDocument.Create;
  Document.Replace(StyledPosition(0, 0), Document.EndPosition, Content);
  Layout := TStyledMemoLayout.Create(Document, Renderer);
  Width := AWidth;
  Generation := Renderer.Generation;
  Layout.Reset(Width, True, Max(1, Renderer.LineHeight));
End;

Constructor TConversationFragment.CreatePrepared(Renderer: TStyledCanvas; ADocument: TStyledDocument;
    ALayout: TStyledMemoLayout; AWidth: Integer);
Begin
  Inherited Create;
  ALayout.AttachRenderer(Renderer);
  Document := ADocument;
  Layout := ALayout;
  Width := AWidth;
  Generation := Renderer.Generation;
End;

Procedure TConversationFragment.Reflow(NewWidth, LineHeight: Integer; NewGeneration: QWord);
Begin
  Width := Max(1, NewWidth);
  Generation := NewGeneration;
  NextMeasure := 0;
  If Assigned(Layout) Then Layout.Reflow(Width, LineHeight);
End;

Destructor TConversationFragment.Destroy;
Begin
  Layout.Free;
  Document.Free;
  Inherited Destroy;
End;

Function TConversationFragment.Height: Int64;
Begin
  Result := HeightBefore(Layout.Heights, Document.Count);
End;

Procedure TConversationFragment.EvictDrawings;
Begin
  RetainDrawings(-1, -1);
End;

Procedure TConversationFragment.RetainDrawings(First, Last: Integer);
Var
  I: Integer;
Begin
  For I := 0 To High(Layout.Paragraphs) Do
    If ((I < First) Or (I > Last)) And (I <> NextMeasure) Then FreeAndNil(Layout.Paragraphs[I]);
End;

Function TConversationFragment.Prepare(Top, Bottom: Int64; Finish: Boolean; BudgetEnd: QWord): Boolean;
Var
  I: Integer;
  Deadline: QWord;
Begin
  Deadline := GetTickCount64 + 8;
  If BudgetEnd > 0 Then Deadline := Min(Deadline, BudgetEnd);
  I := ItemAtHeight(Layout.Heights, Max(Int64(0), Top));
  While I < Document.Count Do
    Begin
      If (HeightBefore(Layout.Heights, I) > Bottom) And Not Finish Then Break;
      If Not Finish And (GetTickCount64 >= Deadline) Then Exit(False);
      Layout.Ensure(I, Finish, Max(Int64(1), Int64(Deadline) - Int64(GetTickCount64)));
      If Not Finish And (GetTickCount64 >= Deadline) Then Break;
      Inc(I);
    End;
  { Measure remaining paragraphs incrementally, including offscreen text in a
    tall block. Preserve measurements separately from disposable drawing runs. }
  While (NextMeasure < Document.Count) And (Finish Or (GetTickCount64 < Deadline)) Do
    Begin
      Layout.Ensure(NextMeasure, Finish, Max(Int64(1), Int64(Deadline) - Int64(GetTickCount64)));
      If Not Layout.Paragraphs[NextMeasure].Complete Then Break;
      Inc(NextMeasure);
    End;
  Result := NextMeasure >= Document.Count;
End;

Destructor TConversationSection.Destroy;
Begin
  Full.Free;
  Short.Free;
  Inherited Destroy;
End;

Procedure TConversationSection.Invalidate(Placeholder: Integer);
Begin
  FreeAndNil(Full);
  FreeAndNil(Short);
  If Placeholder < 1 Then Placeholder := 28;
  FullHeight := Placeholder;
  ShortHeight := Placeholder;
End;

Function TConversationSection.Fragment: TConversationFragment;
Begin
  If Collapsed Then Result := Short
  Else Result := Full;
End;

Constructor TConversationLayout.Create(ARenderer: TStyledCanvas);
Begin
  Inherited Create;
  Renderer := ARenderer;
  FSections := TFPList.Create;
  Lookup := TStringList.Create;
  Lookup.Sorted := True;
  Lookup.CaseSensitive := True;
  FWidth := 1;
  FBaseSize := 10;
  FPixelsPerInch := 96;
  FShowThinking := True;
  FShowTools := True;
End;

Destructor TConversationLayout.Destroy;
Begin
  Worker.Free;
  Worker := Nil;
  Clear;
  Lookup.Free;
  FSections.Free;
  Inherited Destroy;
End;

Procedure TConversationLayout.BeginWorkSlice;
Begin
  WorkDeadline := GetTickCount64 + 8;
  NeedsPreparation := False;
  DeferPoll := False;
End;

Procedure TConversationLayout.Clear;
Var
  I: Integer;
Begin
  Inc(Epoch);
  DeferPoll := False;
  If Assigned(Worker) Then Worker.Cancel;
  For I := 0 To Lookup.Count - 1 Do Lookup.Objects[I].Free;
  Lookup.Clear;
  FSections.Clear;
  ResetHeights(Heights, 0, 0);
End;

Procedure TConversationLayout.BeginSync;
Begin
  Inc(SyncGeneration);
  FSections.Clear;
End;

Procedure CopyUserImages(Block: TTraceBlock; Section: TConversationSection);
Var
  I: Integer;
Begin
  SetLength(Section.Images, 0);
  If (Not Assigned(Block)) Or (Length(Block.ImageRefs) = 0) Then Exit;
  If Not (Block.Kind In [tbkUser, tbkSteer, tbkTool, tbkNote]) Then Exit;
  SetLength(Section.Images, Length(Block.ImageRefs));
  For I := 0 To High(Block.ImageRefs) Do
    Section.Images[I] := Block.ImageRefs[I];
End;

Procedure TConversationLayout.Add(Const Key: String; Block: TTraceBlock);
Var
  I: Integer;
  Section: TConversationSection;
  DisplayTitle, DisplayBody, ContextNote: String;
  Procedure UpdateTitle(Fragment: TConversationFragment; IsShort: Boolean);
  Var
    Value: String;
    Style: Integer;
  Begin
    If Not Assigned(Fragment) Then Exit;
    Value := DisplayTitle;
    If Block.Kind In [tbkThinking, tbkTool, tbkSubagent] Then
      Begin
        If IsShort Then Value := UTF8String('▸ ') + Value
        Else Value := UTF8String('▾ ') + Value;
      End;
    Style := 0;
    If Length(Fragment.Document[0]^.Ranges) > 0 Then Style := Fragment.Document[0]^.Ranges[0].Style;
    Fragment.Document.ReplaceText(StyledPosition(0, 0), StyledPosition(0, Length(Fragment.Document[0]^.Text)), Value, Style);
    Fragment.Layout.DocumentChanged(0, 1, 1);
    Fragment.NextMeasure := 0;
  End;
Begin
  DisplayTitle := Block.Title;
  If Block.Kind In [tbkTool, tbkSubagent] Then
    Begin
      If Block.Running Then DisplayTitle += UTF8String(' …');
      If Block.DurationMs > 0 Then DisplayTitle += '  ' + FormatThoughtElapsed(Block.DurationMs);
      If Not Block.OK Then DisplayTitle += UTF8String(' — failed');
    End;
  I := Lookup.IndexOf(Key);
  If I < 0 Then
    Begin
      Section := TConversationSection.Create;
      Section.Key := Key;
      Section.Invalidate(CurrentLineHeight);
      Inc(NextIdentity);
      Section.Identity := NextIdentity;
      Section.Version := 1;
      Section.Collapsed := Block.Collapsed;
      Lookup.AddObject(Key, Section);
    End
  Else Section := TConversationSection(Lookup.Objects[I]);
  DisplayBody := Block.Body;
  ContextNote := '';
  If Block.Kind In [tbkUser, tbkSteer] Then
    DisplayBody := StripIdeContextCardNote(DisplayBody, ContextNote);
  If Section.Seen = SyncGeneration Then Exit;
  Section.Seen := SyncGeneration;
  If Section.Body <> DisplayBody Then Inc(Section.Version);
  If (Section.Kind <> Block.Kind) Or (Section.Footer <> Block.Footer) Or
    ((Section.Title = '') <> (DisplayTitle = '')) Then Section.Invalidate(CurrentLineHeight)
  Else If Section.Body <> DisplayBody Then
    Begin
      { Keep the last full document while a replacement parses. A first short
        message has no fragment yet. Collapsed thinking without one stays cheap.
        Tool blocks stay plain text. A steer is a user prompt. }
      If KeepsMarkdownFragment(Block.Kind, DisplayBody, Assigned(Section.Full)) Then
        Begin
          FreeAndNil(Section.Short);
          Section.ShortHeight := CurrentLineHeight;
        End
      Else Section.Invalidate(CurrentLineHeight);
    End;
  If Section.Title <> DisplayTitle Then
    Begin
      UpdateTitle(Section.Full, False);
      UpdateTitle(Section.Short, True);
    End;
  Section.Kind := Block.Kind;
  CopyUserImages(Block, Section);
  Section.Title := DisplayTitle;
  Section.Body := DisplayBody;
  Section.ContextNote := ContextNote;
  Section.Footer := Block.Footer;
  Section.Running := Block.Running;
  Section.OK := Block.OK;
  If Not Section.UserCollapsed Then
    Section.Collapsed := (Block.Kind In [tbkTool, tbkSubagent]) Or Block.Collapsed;
  FSections.Add(Section);
End;

Procedure TConversationLayout.EndSync;
Var
  I: Integer;
Begin
  For I := Lookup.Count - 1 DownTo 0 Do
    If TConversationSection(Lookup.Objects[I]).Seen <> SyncGeneration Then
      Begin
        Lookup.Objects[I].Free;
        Lookup.Delete(I);
      End;
  Reindex;
End;

Function TConversationLayout.CurrentLineHeight: Integer;
Begin
  Result := 24;
  If Assigned(Renderer) Then Result := Renderer.LineHeight;
  If Result < 1 Then Result := 24;
End;

Procedure TConversationLayout.ApplyFrames;
Var
  I: Integer;
  Section: TConversationSection;
Begin
  For I := 0 To Count - 1 Do
    Begin
      Section := Sections[I];
      Section.Left := 0;
      Section.OuterWidth := FWidth;
      Section.Padding := 0;
      If Section.Kind In [tbkUser, tbkSteer, tbkAnswer] Then
        Begin
          Section.Padding := Min(Round(12 * FPixelsPerInch / 96), Max(0, (FWidth - 1) Div 4));
          If Section.Kind In [tbkUser, tbkSteer] Then Section.OuterWidth := Max(1, FWidth * 85 Div 100)
          Else Section.OuterWidth := Max(1, FWidth * 95 Div 100);
          If Section.Kind In [tbkUser, tbkSteer] Then Section.Left := FWidth - Section.OuterWidth;
        End;
    End;
End;

Procedure TConversationLayout.ReflowFragments;
Var
  I, ContentW, LineH: Integer;
  Section: TConversationSection;
Begin
  LineH := CurrentLineHeight;
  For I := 0 To Count - 1 Do
    Begin
      Section := Sections[I];
      ContentW := Max(1, Section.OuterWidth - Section.Padding * 2);
      If Assigned(Section.Full) Then
        Begin
          Section.Full.Reflow(ContentW, LineH, Renderer.Generation);
          Section.FullHeight := Section.Full.Height;
        End;
      If Assigned(Section.Short) Then
        Begin
          Section.Short.Reflow(ContentW, LineH, Renderer.Generation);
          Section.ShortHeight := Section.Short.Height;
        End;
    End;
End;

Function KeepsMeasuredFragment(Section: TConversationSection): Boolean;
Begin
  Result := Assigned(Section) And Assigned(Section.Full) And (Length(Section.Body) >= 65536) And
    (Section.Kind <> tbkTool);
End;

Procedure TConversationLayout.Configure(Width, BaseSize: Integer; ShowThinking, ShowTools: Boolean; PixelsPerInch: Integer);
Var
  I, OldBase: Integer;
  Changed: Boolean;
Begin
  Width := Max(1, Width);
  PixelsPerInch := Max(1, PixelsPerInch);
  OldBase := FBaseSize;
  Changed := (FWidth <> Width) Or (OldBase <> BaseSize) Or (FGeneration <> Renderer.Generation) Or (FPixelsPerInch <> PixelsPerInch);
  If Changed Then
    Begin
      FWidth := Width;
      FBaseSize := BaseSize;
      FGeneration := Renderer.Generation;
      FPixelsPerInch := PixelsPerInch;
      ApplyFrames;
      { A point-size change bakes new styles into short messages. A large reply
        stays measured so a font or DPI change does not drop the reading point. }
      If OldBase <> BaseSize Then
        For I := 0 To Count - 1 Do
          If Not KeepsMeasuredFragment(Sections[I]) Then Sections[I].Invalidate(CurrentLineHeight);
      { Width and line height change the wrap, not the text. Keep measured
        block heights instead of the line height cached at first show. }
      ReflowFragments;
    End;
  FShowThinking := ShowThinking;
  FShowTools := ShowTools;
  Reindex;
End;

Procedure TConversationLayout.Reindex;
Var
  I, LastVisible: Integer;
  Section: TConversationSection;
  H: Int64;
Begin
  ResetHeights(Heights, Count, 0);
  LastVisible := -1;
  ApplyFrames;
  For I := 0 To Count - 1 Do
    Begin
      Section := Sections[I];
      Section.Visible := Not ((Section.Kind = tbkThinking) And ((Not FShowThinking) Or (Trim(Section.Body) = ''))) And
        Not ((Section.Kind In [tbkTool, tbkSubagent]) And Not FShowTools) And
        Not ((Section.Kind = tbkAnswer) And (Trim(Section.Body) = '') And (Section.Footer = ''));
      If Not Section.Visible Then Continue;
      If Section.Collapsed Then H := Section.ShortHeight
      Else H := Section.FullHeight;
      If Length(Section.Images) > 0 Then
        H := H + UserImageRowHeight(Section.Images, Max(1, Section.OuterWidth - Section.Padding * 2), FPixelsPerInch);
      SetHeight(Heights, I, Max(Int64(1), H) + Section.Padding * 2 + Round(10 * FPixelsPerInch / 96));
      LastVisible := I;
    End;
  If LastVisible >= 0 Then SetHeight(Heights, LastVisible, Heights.Values[LastVisible] - Round(10 * FPixelsPerInch / 96));
End;

Function TConversationLayout.BuildContent(Section: TConversationSection; Short: Boolean; BodyReady: Boolean): TStyledContent;
Var
  Part: TStyledContent;
  Style: TStyledStyle;
  N, I: Integer;
  Text: String;
  Procedure Append(Const Content: TStyledContent);
  Var
    J, Offset: Integer;
  Begin
    Offset := Length(Result);
    SetLength(Result, Offset + Length(Content));
    For J := 0 To High(Content) Do Result[Offset + J] := Content[J];
  End;
Begin
  Result := Nil;
  Style := DefaultStyledStyle;
  Style.Size := FBaseSize;
  If Section.Kind In [tbkThinking, tbkWorked] Then Style.Foreground := clGrayText;
  If Section.Title <> '' Then
    Begin
      Style.Styles := [fsBold];
      If Not Section.OK Then Style.Foreground := clMaroon;
      Text := Section.Title;
      If Section.Kind In [tbkThinking, tbkTool, tbkSubagent] Then
        Begin
          If Short Then Text := UTF8String('▸ ') + Text
          Else Text := UTF8String('▾ ') + Text;
        End;
      Part := StyledContentFromText(Text, Renderer.AddStyle(Style));
      Part[0].Box.Group := 1;
      Part[0].Box.Style := DefaultStyledBoxStyle;
      { Closed tools keep no margin under the grey header, or selection shows a white strip. }
      If Short And (Section.Kind In [tbkTool, tbkSubagent]) Then Part[0].Box.Style.Margin.Bottom := 0
      Else Part[0].Box.Style.Margin.Bottom := Round(6 * FPixelsPerInch / 96);
      If Section.Kind In [tbkTool, tbkSubagent] Then Part[0].Box.Style.Background := $F4F4F4;
      Append(Part);
      Style.Styles := [];
      Style.Foreground := clDefault;
    End;
  Text := Section.Body;
  If Not BodyReady Then Text := '';
  If Short And (Section.Kind In [tbkTool, tbkSubagent]) Then Text := ''
  Else If Short And (Section.Kind = tbkThinking) And (Length(Text) > 2000) Then Text := Copy(Text, Length(Text) - 1999, 2000);
  If Text <> '' Then
    Begin
      If Section.Kind = tbkTool Then Part := StyledContentFromText(Text, Renderer.AddStyle(Style))
      Else If Not Short And (Section.ParsedVersion > 0) And (Section.ParsedBaseSize = FBaseSize) Then
        Part := Copy(Section.BodyContent)
      Else
        Begin
          Part := BuildStyledMarkdown(Renderer, Text, FBaseSize);
          Inc(FParseCount);
        End;
      { Parser box groups are fragment-local. Shift them past the title. }
      For I := 0 To High(Part) Do If Part[I].Box.Group <> 0 Then Inc(Part[I].Box.Group);
      Append(Part);
    End;
  If (Section.Footer <> '') And Not Short Then
    Begin
      Style.Styles := [fsItalic];
      Style.Foreground := clGrayText;
      Append(StyledContentFromText(Section.Footer, Renderer.AddStyle(Style)));
    End;
  If Length(Result) = 0 Then Result := StyledContentFromText('');
  For N := 0 To High(Result) Do
    If Result[N].Box.Group = 0 Then Result[N].Box.Style.Margin.Bottom := Round(6 * FPixelsPerInch / 96);
End;

Function TConversationLayout.SectionNeedsWorkerParse(Section: TConversationSection): Boolean;
Begin
  Result := Assigned(Section) And Section.Visible And Not Section.Collapsed And
    KeepsMarkdownFragment(Section.Kind, Section.Body, Assigned(Section.Full)) And
    ((Section.ParsedVersion <> Section.Version) Or (Section.ParsedBaseSize <> FBaseSize));
End;

Procedure TConversationLayout.ScheduleDeferredParse;
Var
  I: Integer;
Begin
  { A job submitted in this slice stays queued so the caller can still see the
    previous fragment. The next idle poll publishes it and requests anything newer. }
  If DeferPoll Then Exit;
  For I := 0 To Count - 1 Do
    If SectionNeedsWorkerParse(Sections[I]) Then
      Begin
        NeedsPreparation := True;
        If Not Assigned(Worker) Or Not Worker.Busy Then RequestParse(Sections[I]);
        Exit;
      End;
End;

Function TConversationLayout.GetPendingWork: Boolean;
Var
  I: Integer;
Begin
  Result := Assigned(Worker) And Worker.Busy;
  If Result Then Exit;
  { RequestParse gives up while the worker is busy. Keep the timer alive until
    an idle poll can submit the source that moved during that job. }
  For I := 0 To Count - 1 Do
    If SectionNeedsWorkerParse(Sections[I]) Then Exit(True);
End;

Procedure TConversationLayout.RequestParse(Section: TConversationSection; PrepareCached: Boolean);
Var
  Job: TAssistantMarkdownJob;
Begin
  If Not Assigned(Worker) Then Worker := TAssistantMarkdownWorker.Create;
  If Worker.Busy Then Exit;
  Job := TAssistantMarkdownJob.Create;
  Job.Key := Section.Key;
  Job.Source := Section.Body;
  Job.Epoch := Epoch;
  Job.Identity := Section.Identity;
  Job.Version := Section.Version;
  Job.BaseSize := FBaseSize;
  Job.Kind := Ord(Section.Kind);
  Job.CountParse := Not PrepareCached;
  If PrepareCached Then
    Begin
      Job.BoundBody := Section.BodyContent;
      ConfigurePreparation(Job, Section);
    End;
  If Not Worker.Submit(Job) Then Job.Free
  Else DeferPoll := True;
End;

Procedure TConversationLayout.ConfigurePreparation(Job: TAssistantMarkdownJob; Section: TConversationSection);
Var
  Frame: TStyledContent;
Begin
  Job.PixelsPerInch := FPixelsPerInch;
  Job.LineHeight := CurrentLineHeight;
  Job.Title := Section.Title;
  Job.Footer := Section.Footer;
  Job.OK := Section.OK;
  Job.Width := Max(1, Section.OuterWidth - Section.Padding * 2);
  Frame := BuildContent(Section, False, False);
  Job.Prefix := Nil;
  Job.Suffix := Nil;
  If Section.Title <> '' Then Job.Prefix := Copy(Frame, 0, 1);
  If Section.Footer <> '' Then Job.Suffix := Copy(Frame, Length(Frame) - 1, 1);
  Job.Stage := amsPrepare;
End;

Procedure TConversationLayout.PollParser;
Var
  Job: TAssistantMarkdownJob;
  I, J: Integer;
  Section: TConversationSection;
  NewFragment: TConversationFragment;
  Procedure SubmitPreparation;
  Begin
    ConfigurePreparation(Job, Section);
    If Worker.Submit(Job) Then Job := Nil;
  End;
Begin
  If Not Assigned(Worker) Or DeferPoll Then Exit;
  Job := Worker.Take;
  If Not Assigned(Job) Then
    Begin
      ScheduleDeferredParse;
      Exit;
    End;
  Try
    If Job.Cancelled Or (Job.Epoch <> Epoch) Or (Job.BaseSize <> FBaseSize) Then Exit;
    I := Lookup.IndexOf(Job.Key);
    If I < 0 Then Exit;
    Section := TConversationSection(Lookup.Objects[I]);
    If (Section.Identity <> Job.Identity) Or (Ord(Section.Kind) <> Job.Kind) Or
      ((Job.BaseSize = Section.ParsedBaseSize) And ((Job.Version < Section.ParsedVersion) Or
      ((Job.Version = Section.ParsedVersion) And Assigned(Section.Full) And
      (Section.FullVersion = Job.Version) And (Section.Full.Width = Job.Width) And
      (Section.Full.Generation = Renderer.Generation)))) Then Exit;
    If Job.Stage = amsParse Then
      Begin
        If Assigned(Job.Parsed) Then
          Begin
            SetLength(Job.Mapping, Length(Job.Parsed.Styles));
            For J := 0 To High(Job.Mapping) Do Job.Mapping[J] := Renderer.AddStyle(Job.Parsed.Styles[J]);
          End;
        SubmitPreparation;
        Exit;
      End;
    If (Job.PixelsPerInch <> FPixelsPerInch) Or (Job.Title <> Section.Title) Or (Job.Footer <> Section.Footer) Or (Job.OK <> Section.OK) Or
      (Job.Width <> Max(1, Section.OuterWidth - Section.Padding * 2)) Or
      ((Job.LineHeight > 0) And (Job.LineHeight <> CurrentLineHeight)) Then
        Begin
          SubmitPreparation;
          Exit;
        End;
    If Not Assigned(Job.PreparedLayout) Then Exit;
    NewFragment := TConversationFragment.CreatePrepared(Renderer, Job.PreparedDocument, Job.PreparedLayout, Job.Width);
    Job.PreparedDocument := Nil;
    Job.PreparedLayout := Nil;
    KeepTallerRows(Section.Full, NewFragment);
    { Transfer the old value-only fragment to the worker for reclamation too.
      Its destruction does not access the borrowed renderer or a window handle. }
    Job.RetiredObject := Section.Full;
    Job.RetiredContent := Section.BodyContent;
    Section.Full := NewFragment;
    Section.FullHeight := NewFragment.Height;
    Section.BodyContent := Job.BoundBody;
    Job.BoundBody := Nil;
    Section.ParsedVersion := Job.Version;
    Section.FullVersion := Job.Version;
    Section.ParsedBaseSize := Job.BaseSize;
    If Job.CountParse Then Inc(FParseCount);
  Finally
    If Assigned(Job) Then
      Begin
        Job.Stage := amsRetire;
        If Not Worker.Submit(Job) Then Job.Free;
      End;
  End;
  ScheduleDeferredParse;
End;

Function TConversationLayout.PrepareSection(Index: Integer; Top, Bottom: Int64; Finish: Boolean): Boolean;
Var
  Section: TConversationSection;
  Fragment: TConversationFragment;
  MarkdownBody, LargeBody, BodyReady, Pending: Boolean;
Begin
  PollParser;
  Result := True;
  If (Index < 0) Or (Index >= Count) Then Exit;
  Section := Sections[Index];
  If Not Section.Visible Then Exit;
  MarkdownBody := Not Section.Collapsed And (Section.Kind <> tbkTool);
  LargeBody := MarkdownBody And (Length(Section.Body) >= 65536);
  Pending := False;
  If MarkdownBody And ((Section.ParsedVersion <> Section.Version) Or (Section.ParsedBaseSize <> FBaseSize)) Then
    Begin
      { Keep a fragment that is already on screen and parse the new body on the
        worker. The first short message has no fragment and still parses here.
        Finish must converge before it returns. }
      If Not Finish And (LargeBody Or Assigned(Section.Full)) Then
        Begin
          RequestParse(Section);
          Pending := True;
        End
      Else
        Begin
          Section.BodyContent := BuildStyledMarkdown(Renderer, Section.Body, FBaseSize);
          Section.ParsedVersion := Section.Version;
          Section.ParsedBaseSize := FBaseSize;
          Inc(FParseCount);
        End;
    End;
  If LargeBody And Not Finish And Not Pending And
    (Not Assigned(Section.Full) Or (Section.Full.Width <> Max(1, Section.OuterWidth - Section.Padding * 2)) Or
    (Section.Full.Generation <> Renderer.Generation)) Then
      Begin
        RequestParse(Section, True);
        Pending := True;
      End;
  BodyReady := Not MarkdownBody Or ((Section.ParsedVersion > 0) And (Section.ParsedBaseSize = FBaseSize));
  If MarkdownBody And Assigned(Section.Full) And BodyReady And
    ((Section.FullVersion <> Section.ParsedVersion) Or
    (Finish And ((Section.Full.Generation <> Renderer.Generation) Or
    (Section.Full.Width <> Max(1, Section.OuterWidth - Section.Padding * 2))))) Then FreeAndNil(Section.Full);
  Fragment := Section.Fragment;
  If Not Assigned(Fragment) Then
    Begin
      Fragment := TConversationFragment.Create(Renderer, BuildContent(Section, Section.Collapsed, BodyReady And Not Pending),
        Max(1, Section.OuterWidth - Section.Padding * 2));
      If Section.Collapsed Then Section.Short := Fragment
      Else
        Begin
          Section.Full := Fragment;
          If BodyReady And Not Pending Then Section.FullVersion := Section.ParsedVersion
          Else Section.FullVersion := 0;
        End;
    End;
  { Keep the previous measurements intact until the replacement is ready.
    Measuring against a new font here would mix two metric generations. }
  If Pending And (Fragment.Generation <> Renderer.Generation) Then Result := False
  Else Result := Fragment.Prepare(Top - Section.Padding - ImageRowHeight(Index),
    Bottom - Section.Padding - ImageRowHeight(Index), Finish, WorkDeadline) And Not Pending;
  If Not Result Then NeedsPreparation := True;
  If Section.Collapsed Then Section.ShortHeight := Fragment.Height
  Else Section.FullHeight := Fragment.Height;
End;

Function TConversationLayout.PreparePosition(Index: Integer; Const Position: TStyledPosition): Boolean;
Var
  Section: TConversationSection;
  Fragment: TConversationFragment;
  P, Offset: Integer;
  Function Reached: Boolean;
  Begin
    Result := Assigned(Fragment.Layout.Paragraphs[P]) And
      (Fragment.Layout.Paragraphs[P].LineCount > 0) And
      (Fragment.Layout.Paragraphs[P].Complete Or
      (Fragment.Layout.Paragraphs[P].NextOffset > Offset));
  End;
Begin
  Section := Sections[Index];
  Fragment := Section.Fragment;
  If Not Assigned(Fragment) Then
    Begin
      NeedsPreparation := True;
      Exit(False);
    End;
  P := EnsureRange(Position.Paragraph, 0, Fragment.Document.Count - 1);
  Offset := EnsureRange(Position.Offset, 0, Length(Fragment.Document[P]^.Text));
  Result := Reached;
  If Not Result And (Fragment.Generation = Renderer.Generation) And
    (GetTickCount64 < WorkDeadline) Then
      Begin
        Fragment.Layout.Ensure(P, False, Max(Int64(1), Int64(WorkDeadline) - Int64(GetTickCount64)));
        Result := Reached;
        If Section.Collapsed Then Section.ShortHeight := Fragment.Height
        Else Section.FullHeight := Fragment.Height;
      End;
  If Not Result Then NeedsPreparation := True;
End;

Procedure TConversationLayout.TrimDrawings(FirstVisible, LastVisible: Integer; ViewTop, ViewBottom: Int64);
Var
  I, A, B: Integer;
  Fragment: TConversationFragment;
Begin
  For I := 0 To Count - 1 Do
    Begin
      Fragment := Sections[I].Fragment;
      If Assigned(Sections[I].Full) And (Sections[I].Full <> Fragment) Then Sections[I].Full.EvictDrawings;
      If Assigned(Sections[I].Short) And (Sections[I].Short <> Fragment) Then Sections[I].Short.EvictDrawings;
      If Not Assigned(Fragment) Then Continue;
      If Not Sections[I].Visible Or (I < FirstVisible) Or (I > LastVisible) Then Fragment.EvictDrawings
      Else
        Begin
          A := ItemAtHeight(Fragment.Layout.Heights, Max(Int64(0), ViewTop - Top(I) - Sections[I].Padding - ImageRowHeight(I) - 200));
          B := ItemAtHeight(Fragment.Layout.Heights, Max(Int64(0), ViewBottom - Top(I) - Sections[I].Padding - ImageRowHeight(I) + 200));
          Fragment.RetainDrawings(Max(0, A - 2), Min(Fragment.Document.Count - 1, B + 2));
        End;
    End;
End;

Function TConversationLayout.IndexOf(Const Key: String): Integer;
Var
  I: Integer;
Begin
  Result := -1;
  For I := 0 To Count - 1 Do If Sections[I].Key = Key Then Exit(I);
End;

Function TConversationLayout.ImageContentWidth(Index: Integer): Integer;
Begin
  Result := 1;
  If (Index < 0) Or (Index >= Count) Then Exit;
  Result := Sections[Index].OuterWidth - Sections[Index].Padding * 2;
  If Result < 1 Then Result := 1;
End;

Function TConversationLayout.ImageRowHeight(Index: Integer): Integer;
Begin
  Result := 0;
  If (Index < 0) Or (Index >= Count) Then Exit;
  Result := UserImageRowHeight(Sections[Index].Images, ImageContentWidth(Index), FPixelsPerInch);
End;

Function TConversationLayout.GetSection(Index: Integer): TConversationSection;
Begin
  Result := TConversationSection(FSections[Index]);
End;

Function TConversationLayout.Count: Integer;
Begin
  Result := FSections.Count;
End;

Function TConversationLayout.TotalHeight: Int64;
Begin
  Result := HeightBefore(Heights, Count);
End;

Function TConversationLayout.Top(Index: Integer): Int64;
Begin
  Result := HeightBefore(Heights, Index);
End;

Function TConversationLayout.AtY(Y: Int64): Integer;
Begin
  Result := ItemAtHeight(Heights, Max(Int64(0), Y));
  While (Result < Count) And Not Sections[Result].Visible Do Inc(Result);
  If Result >= Count Then Result := -1;
End;
End.
