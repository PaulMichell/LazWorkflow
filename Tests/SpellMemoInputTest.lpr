Program SpellMemoInputTest;
{$mode objfpc}{$H+}{$codepage utf8}

Uses
  cthreads, Interfaces, Forms, Controls, Classes, SysUtils, StdCtrls,
  LCLType, LazUTF8, Clipbrd, Menus, SpellMemo;

Type
  TInputMemo = Class(TSpellMemo)
  Public
    ClosedCount: Integer;
    ClosedText: String;
    Procedure NoteClosed(Sender: TObject);
    Procedure StartProvisional(Const Value: String; NewSelStart, NewSelLength: Integer);
    Procedure TypeText(Const Value: String);
    Procedure Press(Key: Word; Shift: TShiftState = []);
    Procedure CheckWrap(Const Value: String; AWidth: Integer);
    Procedure CheckUndo;
    Procedure CheckProvisional;
    Procedure ApplyAmpersandSuggestion;
    Procedure CheckRightClickKeepsSelection;
  End;

Procedure Check(Const Name: String; OK: Boolean);
Begin
  If Not OK Then
    Begin
      WriteLn('FAIL ', Name);
      Halt(1);
    End;
End;

Procedure TInputMemo.TypeText(Const Value: String);
Var Offset, Count: Integer; Key: TUTF8Char;
Begin
  Offset := 1;
  While Offset <= Length(Value) Do
    Begin
      Count := UTF8CodepointSize(@Value[Offset]);
      Key := Copy(Value, Offset, Count);
      UTF8KeyPress(Key);
      Inc(Offset, Count);
    End;
End;

Procedure TInputMemo.Press(Key: Word; Shift: TShiftState);
Begin
  KeyDown(Key, Shift);
End;

Procedure TInputMemo.CheckUndo;
Var
  Handled: Boolean;
  Index, UndoAt, RedoAt, CutAt: Integer;
  UndoItem, RedoItem: TMenuItem;
Begin
  Clear;
  TypeText('ab cd');
  Press(VK_Z, [ssCtrl]);
  Check('ctrl+z removes the last word', Text = 'ab ');
  Press(VK_Z, [ssCtrl]);
  Check('ctrl+z removes the space burst', Text = 'ab');
  Press(VK_Z, [ssCtrl, ssShift]);
  Check('ctrl+shift+z redoes one group', Text = 'ab ');
  Redo;
  Check('redo restores the word', Text = 'ab cd');
  Undo;
  TypeText('x');
  Check('a new edit drops redo', (Text = 'ab x') And Not CanRedo);

  Clear;
  TypeText('hello');
  SelStart := 1;
  SelLength := 3;
  TypeText('i');
  Check('typing over a selection', Text = 'hio');
  Undo;
  Check('undo restores the replaced selection', (Text = 'hello') And (SelStart = 1) And (SelLength = 3));

  Clear;
  TypeText('abcd');
  Press(VK_BACK);
  Press(VK_BACK);
  Undo;
  Check('backspace burst undoes together', Text = 'abcd');
  Press(VK_HOME);
  Press(VK_DELETE);
  Press(VK_DELETE);
  Undo;
  Check('forward-delete burst undoes together', Text = 'abcd');

  Clear;
  TypeText('ab'+#10+'c');
  Undo;
  Check('undo stops at the newline', Text = 'ab'+#10);
  Undo;
  Check('newline is its own step', Text = 'ab');
  Undo;
  Check('first line undoes after the newline', Text = '');

  Clear;
  TypeText('café😀');
  Undo;
  Check('undo removes a utf-8 typing burst', Text = '');
  Redo;
  Check('redo restores utf-8', Text = 'café😀');
  Press(VK_BACK);
  Check('backspace still removes one codepoint', Text = 'café');
  Undo;
  Check('undo restores the emoji', Text = 'café😀');

  Clear;
  TypeText('pre');
  SelText := 'PASTED';
  TypeText('post');
  Undo;
  Check('typing after a paste is a separate step', Text = 'prePASTED');
  Undo;
  Check('paste undoes as one step', Text = 'pre');

  Clear;
  TypeText('hello');
  SelStart := 1;
  SelLength := 4;
  CutToClipboard;
  Undo;
  Check('undo cut restores the selection', (Text = 'hello') And (SelStart = 1) And (SelLength = 4));

  Clear;
  TypeText('keep');
  Text := 'loaded';
  Check('replacing the text drops history', Not CanUndo And Not CanRedo);
  Undo;
  Check('undo cannot return the replaced prompt', Text = 'loaded');

  Clear;
  TypeText('x');
  ReadOnly := True;
  Press(VK_Z, [ssCtrl]);
  Check('read-only ctrl+z does not change text', (Text = 'x') And Not CanUndo);
  ReadOnly := False;
  Press(VK_Z, [ssCtrl]);
  Check('ctrl+z works again when editing returns', Text = '');
  Press(VK_Z, [ssCtrl, ssShift]);
  Check('ctrl+shift+z restores the cleared edit', Text = 'x');

  Clear;
  TypeText('aa');
  Sleep(1100);
  TypeText('b');
  Undo;
  Check('a pause starts a new undo group', Text = 'aa');

  Clear;
  { The memo keeps 200 undo entries. One more newline drops the oldest. }
  For Index := 1 To 201 Do
    TypeText(#10);
  For Index := 1 To 200 Do
    Undo;
  Check('undo history stays bounded', (Text = #10) And Not CanUndo);

  Handled := False;
  DoContextPopup(Point(4, 4), Handled);
  UndoItem := Nil;
  RedoItem := Nil;
  UndoAt := -1;
  RedoAt := -1;
  CutAt := -1;
  If Assigned(PopupMenu) Then
    For Index := 0 To PopupMenu.Items.Count - 1 Do
      Begin
        If PopupMenu.Items[Index].Caption = 'Undo' Then
          Begin
            UndoItem := PopupMenu.Items[Index];
            UndoAt := Index;
          End;
        If PopupMenu.Items[Index].Caption = 'Redo' Then
          Begin
            RedoItem := PopupMenu.Items[Index];
            RedoAt := Index;
          End;
        If PopupMenu.Items[Index].Caption = 'Cut' Then
          CutAt := Index;
      End;
  Check('popup lists undo', Assigned(UndoItem) And (UndoItem.ShortCut = ShortCut(Ord('Z'), [ssCtrl])));
  Check('popup lists redo', Assigned(RedoItem) And (RedoItem.ShortCut = ShortCut(Ord('Z'), [ssCtrl, ssShift])));
  Check('undo sits before cut', (UndoAt >= 0) And (RedoAt > UndoAt) And (CutAt > RedoAt));
  Clear;
  TypeText('menu');
  UndoItem.Click;
  Check('undo command removes the typing burst', Text = '');
  RedoItem.Click;
  Check('redo command restores it', Text = 'menu');
  Application.ProcessMessages;
End;

Procedure TInputMemo.NoteClosed(Sender: TObject);
Begin
  Inc(ClosedCount);
  ClosedText := Text;
End;

Procedure TInputMemo.StartProvisional(Const Value: String; NewSelStart, NewSelLength: Integer);
Begin
  Text := Value;
  SelStart := NewSelStart;
  SelLength := NewSelLength;
  ClosedCount := 0;
  ClosedText := '';
  BeginProvisional;
End;

Procedure TInputMemo.CheckProvisional;
Var
  Index: Integer;
Begin
  OnProvisionalClosed := @NoteClosed;

  { One undo step for a long dictation, with the earlier typing still below it. }
  Clear;
  TypeText('keep hello');
  SelStart := 5;
  SelLength := 5;
  ClosedCount := 0;
  BeginProvisional;
  UpdateProvisional('');
  Check('silence keeps the selection', (Text = 'keep hello') And (SelText = 'hello'));
  For Index := 1 To 300 Do
    UpdateProvisional('word ' + IntToStr(Index));
  Check('updates replace the span', (Text = 'keep word 300') And (SelStart = 13) And (SelLength = 0));
  Check('own updates do not close the span', ClosedCount = 0);
  CommitProvisional;
  Check('commit keeps the text and raises no event', (Text = 'keep word 300') And (ClosedCount = 0));
  UpdateProvisional('late');
  Check('an update after commit is ignored', Text = 'keep word 300');
  Undo;
  Check('300 updates undo as one step', Text = 'keep hello');
  Check('undo restores the replaced provisional selection', (SelStart = 5) And (SelLength = 5));
  Redo;
  Check('redo restores the committed span', (Text = 'keep word 300') And (SelStart = 13));
  Undo;
  Undo;
  Check('earlier history survives', Text = 'keep ');
  Undo;
  Undo;
  Check('earlier history reaches its start', (Text = '') And Not CanUndo);

  { Silence and withdrawn text leave the text, selection and redo history alone. }
  Clear;
  TypeText('abc');
  Undo;
  BeginProvisional;
  UpdateProvisional('');
  CommitProvisional;
  Check('a silent span keeps redo', CanRedo And Not CanUndo);
  StartProvisional('hello', 1, 3);
  UpdateProvisional('x');
  UpdateProvisional('');
  Check('withdrawn text restores the selection', (Text = 'hello') And (SelStart = 1) And (SelLength = 3));
  CommitProvisional;
  Check('withdrawn text adds no undo step', Not CanUndo);

  StartProvisional('ab', 1, 0);
  UpdateProvisional('one');
  TypeText('xy');
  Check('typing closes the span once', (Text = 'aonexyb') And (ClosedCount = 1) And (ClosedText = 'aoneb'));
  UpdateProvisional('late');
  Check('an update after typing is ignored', Text = 'aonexyb');
  Undo;
  Check('typing after the span is its own step', Text = 'aoneb');
  Undo;
  Check('the closed span is one step', (Text = 'ab') And (ClosedCount = 1));

  StartProvisional('ab', 1, 0);
  UpdateProvisional('one');
  Text := 'loaded';
  Check('replacing the text closes the span once', (ClosedCount = 1) And (ClosedText = 'aoneb'));
  Check('replacing the text still drops history', (Text = 'loaded') And Not CanUndo);
  UpdateProvisional('late');
  Check('an update after replacement is ignored', Text = 'loaded');

  StartProvisional('ab', 1, 0);
  UpdateProvisional('one');
  Check('open span text can be undone', CanUndo And Not CanRedo);
  Undo;
  Check('undo closes the span and removes it', (Text = 'ab') And (ClosedCount = 1) And (ClosedText = 'aoneb'));
  BeginProvisional;
  Redo;
  Check('redo closes a silent span', (Text = 'aoneb') And (ClosedCount = 2));

  StartProvisional('ab', 1, 0);
  UpdateProvisional('one');
  ReadOnly := True;
  Check('read-only closes the span and keeps its text', (Text = 'aoneb') And (ClosedCount = 1));
  BeginProvisional;
  UpdateProvisional('no');
  Check('read-only refuses a span', Text = 'aoneb');
  ReadOnly := False;
  Undo;
  Check('the span closed by read-only is one step', Text = 'ab');

  StartProvisional('ab', 1, 0);
  UpdateProvisional('one');
  Press(VK_LEFT);
  Check('a caret move inside keeps the span', (SelStart = 3) And (ClosedCount = 0));
  UpdateProvisional('three');
  Check('the next update follows a caret move inside', (Text = 'athreeb') And (SelStart = 6));
  Press(VK_RIGHT);
  Check('a caret move outside closes the span', (SelStart = 7) And (ClosedCount = 1) And (Text = 'athreeb'));
  StartProvisional('ab', 1, 0);
  UpdateProvisional('one');
  SelectAll;
  Check('selecting beyond the span closes it', (SelLength = 5) And (ClosedCount = 1));
  StartProvisional('hello', 1, 3);
  SelStart := 2;
  UpdateProvisional('lost');
  Check('text deselected before speech is not replaced', (Text = 'hello') And (ClosedCount = 1));

  StartProvisional('café 😀 fin', 5, 1);
  UpdateProvisional('é');
  UpdateProvisional('été naïve');
  Check('accented text is placed by character', (Text = 'café été naïve fin') And (SelStart = 14));
  UpdateProvisional('où'+#13#10+'là');
  Check('accented text is replaced by character', (Text = 'café où'+#10+'là fin') And (SelStart = 10));
  CommitProvisional;
  Undo;
  Check('undo restores the emoji selection', (Text = 'café 😀 fin') And (SelStart = 5) And (SelText = '😀'));
  OnProvisionalClosed := Nil;
End;

Procedure TInputMemo.ApplyAmpersandSuggestion;
Var
  Menu: TPopupMenu;
  Item: TMenuItem;
Begin
  Text := 'wrod';
  SelStart := 1;
  LocateTokenAtCaret;
  Menu := TPopupMenu.Create(Self);
  Try
    Item := AddSpellSuggestion(Menu, 'AT&T');
    Check('caption escapes a literal ampersand', Item.Caption = 'AT&&T');
    Item.Caption := 'ATT';
    SuggestionClick(Item);
  Finally
    Menu.Free;
  End;
  Check('suggestion AT&T replaces the word', Text = 'AT&T');
  Check('suggestion is one undo step', CanUndo);
  Undo;
  Check('undo restores the misspelled word', Text = 'wrod');
  Redo;
  Check('redo applies the suggestion', Text = 'AT&T');
End;

Procedure TInputMemo.CheckRightClickKeepsSelection;
Begin
  Clear;
  TypeText('hello world');
  SelStart := 0;
  SelLength := 5;
  MouseDown(mbRight, [], 4, 4);
  Check('right-click keeps the selection', (SelStart = 0) And (SelLength = 5));
  MouseDown(mbLeft, [], 4, 4);
  Check('left-click still places the caret', SelLength = 0);
End;

Procedure TInputMemo.CheckWrap(Const Value: String; AWidth: Integer);
Var
  ParaStart, ParaEnd, RowStart, Walk, CodeLen, BreakAt, LastSpace, MaxWidth: Integer;
Begin
  Width := AWidth;
  Text := Value;
  Canvas.Font := Font;
  MaxWidth := ClientWidth - 6;
  If MaxWidth < 20 Then MaxWidth := 20;
  ParaStart := 1;
  While ParaStart <= Length(Value) Do
    Begin
      ParaEnd := ParaStart;
      While (ParaEnd <= Length(Value)) And (Value[ParaEnd] <> #10) Do Inc(ParaEnd);
      RowStart := ParaStart;
      Repeat
        { Independent reference: the former sequential full-prefix measurement.
          Verify observable End-key positions, not the new fit implementation. }
        Walk := RowStart;
        BreakAt := 0;
        LastSpace := 0;
        While Walk < ParaEnd Do
          Begin
            CodeLen := UTF8CodepointSize(@Value[Walk]);
            If (Canvas.TextWidth(Copy(Value, RowStart, Walk + CodeLen - RowStart)) > MaxWidth)
              And (BreakAt > 0) Then
              Begin
                If LastSpace > 0 Then BreakAt := LastSpace;
                Break;
              End;
            BreakAt := Walk + CodeLen - RowStart;
            If Value[Walk] In [' ', #9] Then LastSpace := BreakAt;
            Inc(Walk, CodeLen);
          End;
        SelStart := UTF8Length(PChar(Value), RowStart - 1);
        Press(VK_END);
        Check('wrapped End position at width ' + IntToStr(AWidth) +
          ', byte ' + IntToStr(RowStart) + ', got ' + IntToStr(SelStart) +
          ', expected ' + IntToStr(UTF8Length(PChar(Value), RowStart + BreakAt - 1)),
          SelStart = UTF8Length(PChar(Value), RowStart + BreakAt - 1));
        Inc(RowStart, BreakAt);
      Until (RowStart >= ParaEnd) Or (BreakAt = 0);
      ParaStart := ParaEnd + 1;
    End;
  Check('wrapping preserves source', Text = Value);
End;

Const
  WrapWidths: Array[0..3] Of Integer = (42, 80, 177, 420);
Var
  Host: TForm;
  Memo: TInputMemo;
  Prompt, SavedClipboard: String;
  Started: QWord;
  WidthValue: Integer;
Begin
  Application.Initialize;
  Host := TForm.CreateNew(Nil);
  Try
    Host.SetBounds(100, 100, 1000, 400);
    Memo := TInputMemo.Create(Host);
    Memo.Parent := Host;
    Memo.UseSharedConfig := False;
    Memo.SetBounds(10, 10, 880, 220);
    Memo.ScrollBars := ssNone;
    Host.Show;
    Memo.SetFocus;
    Application.ProcessMessages;
    Prompt := 'INPUT ACCEPTANCE ';
    For WidthValue := 1 To 8 Do
      Prompt := Prompt + 'The quick brown fox tests the complete input buffer. ';
    Prompt := Prompt + ' END INPUT CHECK';
    Started := GetTickCount64;
    Memo.TypeText(Prompt);
    Check('complete rapid input', Memo.Text = Prompt);
    Check('caret at input end', Memo.SelStart = Length(Prompt));
    Memo.Press(VK_END); { Flush the pending layout before reporting time. }
    WriteLn('457-character input and final layout: ', GetTickCount64 - Started, ' ms');
    Check('navigation flush preserves caret', Memo.SelStart = Length(Prompt));
    For WidthValue In WrapWidths Do
      Begin
        Memo.CheckWrap(Prompt, WidthValue);
        Memo.CheckWrap('AVATAR office WAVE dj café naïve Ελληνικά 日本語 😀'+#10+
          #10+'word'+#9+'tab  trailing spaces  '+#10+
          'supercalifragilisticexpialidocious', WidthValue);
      End;
    WriteLn('ok wrapping agrees with full-prefix reference at four widths');

    Memo.Clear;
    Memo.TypeText('café 😀');
    Check('UTF-8 text and caret', (Memo.Text = 'café 😀') And (Memo.SelStart = 6));
    Memo.Press(VK_BACK);
    Check('backspace removes whole emoji', Memo.Text = 'café ');
    Memo.Press(VK_HOME);
    Memo.Press(VK_DELETE);
    Check('delete at start', Memo.Text = 'afé ');
    Memo.SelectAll;
    Memo.TypeText('new');
    Check('typing replaces selection', Memo.Text = 'new');
    Memo.ReadOnly := True;
    Memo.TypeText('ignored');
    Memo.Press(VK_BACK);
    Check('read-only rejects edits', Memo.Text = 'new');
    Memo.ReadOnly := False;

    Memo.Clear;
    Memo.TypeText('first'+#13+'second');
    Memo.Press(VK_HOME);
    Check('Home sees pending hard-newline layout', Memo.SelStart = 6);
    Memo.Press(VK_UP);
    Check('Up uses current paragraph geometry', Memo.SelStart = 0);
    Memo.Clear;
    Memo.TypeText('pending text');
    Memo.Text := 'replacement';
    Started := GetTickCount64;
    Repeat
      Application.ProcessMessages;
      Sleep(1);
    Until GetTickCount64 - Started >= 40;
    Check('pending timer cannot restore replaced text', Memo.Text = 'replacement');

    SavedClipboard := Clipboard.AsText;
    Try
      Clipboard.AsText := 'pasted café'+#13#10+'second line';
      Memo.SelectAll;
      Memo.PasteFromClipboard;
      Check('paste normalizes line endings', Memo.Text = 'pasted café'+#10+'second line');
      Memo.SelectAll;
      Memo.CopyToClipboard;
      Check('copy preserves UTF-8 and lines', Clipboard.AsText = Memo.Text);
    Finally
      Clipboard.AsText := SavedClipboard;
    End;
    Memo.WordWrap := False;
    Memo.Text := Prompt;
    Memo.Press(VK_HOME);
    Memo.Press(VK_END);
    Check('unwrapped End', Memo.SelStart = Length(Prompt));
    Memo.CheckUndo;
    Memo.CheckProvisional;
    WriteLn('ok provisional span');
    Memo.ApplyAmpersandSuggestion;
    Memo.CheckRightClickKeepsSelection;
    Memo.TypeText(' pending at destruction');
    Memo.Free;
    Application.ProcessMessages;
    WriteLn('ok UTF-8, selection replacement, deletion, paste/copy, undo/redo and read-only input');
  Finally
    Host.Free;
  End;
End.
