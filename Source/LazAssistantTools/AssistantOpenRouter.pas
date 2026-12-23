Unit AssistantOpenRouter;

{ OpenRouter connector. A child of the Generic Endpoint chat client.
  The catalogue is the models list with name, context and price.
  Credits are GET /credits; a normal key still reads GET /key.
  Image models have their own list, GET /images/models. Those that write_image
  cannot use are left out. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils, AssistantConnections, AssistantCompatibleClient;

Type
  TOpenRouterModel = Record
    Id, Name, Modality: String;
    ContextLength: Integer;
    PromptPrice, CompletionPrice: Double;
    HasPromptPrice, HasCompletionPrice: Boolean;
  End;
  TOpenRouterModelArray = Array Of TOpenRouterModel;

  TOpenRouterClient = Class(TAssistantCompatibleClient)
  Public
    Function ListCatalogue(Connection: TAssistantConnection; Out Models: TOpenRouterModelArray;
      Out ErrorText: String): Boolean;
    /// GET /images/models, reduced to the models write_image can use.
    Function ListImageModels(Connection: TAssistantConnection; Out Models: TOpenRouterModelArray;
      Out ErrorText: String): Boolean;
    /// GET /key. True when a status comes back, including a refusal.
    Function FetchKey(Connection: TAssistantConnection; Out Body: String; Out StatusCode: Integer;
      Out ErrorText: String): Boolean;
    /// GET /credits. A management key returns the account balance. An inference key is refused.
    Function FetchCredits(Connection: TAssistantConnection; Out Body: String; Out StatusCode: Integer;
      Out ErrorText: String): Boolean;
  End;

Function ParseOpenRouterCatalogue(Const Body: String; Out Models: TOpenRouterModelArray; Out ErrorText: String): Boolean;
/// The image model list without models that need a source image or that only return SVG.
Function ParseOpenRouterImageModels(Const Body: String; Out Models: TOpenRouterModelArray; Out ErrorText: String): Boolean;
/// The image models cached on this connection. Empty until they have been loaded.
Function OpenRouterImageModels(Connection: TAssistantConnection): TOpenRouterModelArray;
Procedure StoreOpenRouterImageModels(Connection: TAssistantConnection; Const Models: TOpenRouterModelArray);
Function OpenRouterCatalogueJson(Const Models: TOpenRouterModelArray): String;
Function OpenRouterModelLine(Const Model: TOpenRouterModel): String;
Function OpenRouterModelDetail(Const Model: TOpenRouterModel): String;
Function FindOpenRouterModel(Const Models: TOpenRouterModelArray; Const ModelId: String;
  Out Model: TOpenRouterModel): Boolean;
/// Catalogue author, the id before the first slash. Empty when the id has none.
Function OpenRouterAuthorId(Const Model: TOpenRouterModel): String;
/// Model name with a leading author prefix removed.
Function OpenRouterBareName(Const Model: TOpenRouterModel): String;
/// All authors: author, then the bare name. One author: the bare name only.
Function OpenRouterChoiceLine(Const Model: TOpenRouterModel; IncludeAuthor: Boolean): String;
/// Stored model id, plus catalogue detail when that id has been loaded.
Function OpenRouterSelectedDetail(Const ModelId: String; Const Models: TOpenRouterModelArray): String;
Function ParseOpenRouterCredits(Const Body: String; Out Purchased, Used, Remaining: Double;
  Out ErrorText: String): Boolean;

Implementation

Uses
  Classes, fpjson, jsonparser;

Const
  { BackendConfig key. The settings file keeps that object whole, so the list is still there after a restart. }
  ImageModelsKey = 'image_models_json';

Procedure ClearModel(Out Model: TOpenRouterModel);
Begin
  Model.Id := '';
  Model.Name := '';
  Model.Modality := '';
  Model.ContextLength := 0;
  Model.PromptPrice := 0;
  Model.CompletionPrice := 0;
  Model.HasPromptPrice := False;
  Model.HasCompletionPrice := False;
End;

Function JsonObject(Data: TJSONData): TJSONObject;
Begin
  If Data Is TJSONObject Then
    Result := TJSONObject(Data)
  Else
    Result := Nil;
End;

Function ReadAmount(Node: TJSONData; Out Value: Double): Boolean;
Var
  Text: String;
Begin
  Result := False;
  Value := 0;
  If Not Assigned(Node) Or (Node.JSONType = jtNull) Then
    Exit;
  If Node.JSONType = jtNumber Then
    Begin
      Value := Node.AsFloat;
      Exit(True);
    End;
  If Node.JSONType <> jtString Then
    Exit;
  Text := StringReplace(Trim(Node.AsString), ',', '.', []);
  Result := TryStrToFloat(Text, Value);
  If Result Then
    Exit;
  Result := TryStrToFloat(StringReplace(Text, '.', ',', []), Value);
End;

Function DotAmount(Value: Double): String;
Begin
  Result := StringReplace(FormatFloat('0.##########', Value), ',', '.', []);
End;

Function ContextText(Length: Integer): String;
Begin
  If Length <= 0 Then
    Result := ''
  Else If Length Mod 1000 = 0 Then
    Result := IntToStr(Length Div 1000) + 'k'
  Else If Length >= 1000 Then
    Result := StringReplace(FormatFloat('0.#', Length / 1000), ',', '.', []) + 'k'
  Else
    Result := IntToStr(Length);
End;

Function MillionText(Value: Double; HasValue: Boolean): String;
Begin
  If Not HasValue Then
    Result := '—'
  Else
    Result := '$' + StringReplace(FormatFloat('0.00', Value * 1000000), ',', '.', []);
End;

Function OpenRouterConnection(Connection: TAssistantConnection; Out ErrorText: String): Boolean;
Begin
  Result := False;
  ErrorText := '';
  If Not Assigned(Connection) Or ((Connection.Backend <> 'openrouter') And
    (Connection.ApiBase <> AssistantOpenRouterApiBase)) Then
    Begin
      ErrorText := 'This connection is not OpenRouter.';
      Exit;
    End;
  Result := True;
End;

Function ReadModel(Item: TJSONObject; Out Model: TOpenRouterModel): Boolean;
Var
  Pricing, Architecture: TJSONObject;
  Node: TJSONData;
Begin
  ClearModel(Model);
  Result := False;
  If Not Assigned(Item) Then
    Exit;
  Model.Id := Trim(Item.Get('id', ''));
  If Model.Id = '' Then
    Exit;
  Model.Name := Trim(Item.Get('name', ''));
  If Model.Name = '' Then
    Model.Name := Model.Id;
  Node := Item.Find('context_length');
  If Assigned(Node) And (Node.JSONType = jtNumber) Then
    Model.ContextLength := Node.AsInteger;
  Architecture := JsonObject(Item.Find('architecture'));
  If Assigned(Architecture) Then
    Model.Modality := Trim(Architecture.Get('modality', ''));
  If Model.Modality = '' Then
    Model.Modality := Trim(Item.Get('modality', ''));
  Pricing := JsonObject(Item.Find('pricing'));
  If Not Assigned(Pricing) Then
    Pricing := Item;
  Model.HasPromptPrice := ReadAmount(Pricing.Find('prompt'), Model.PromptPrice);
  Model.HasCompletionPrice := ReadAmount(Pricing.Find('completion'), Model.CompletionPrice);
  Result := True;
End;

{ write_image sends a prompt and saves a PNG, JPEG or WebP file. A model that needs a source image refuses that request,
  and a vector model charges for an SVG that cannot be saved. An absent descriptor sets no limit. }
Function DrawsFromPrompt(Item: TJSONObject): Boolean;
Var
  Parameters, Descriptor: TJSONObject;
  Minimum: TJSONData;
  Formats: TJSONArray;
  I: Integer;
Begin
  Result := True;
  Parameters := JsonObject(Item.Find('supported_parameters'));
  If Not Assigned(Parameters) Then
    Exit;
  Descriptor := JsonObject(Parameters.Find('input_references'));
  If Assigned(Descriptor) Then
    Begin
      Minimum := Descriptor.Find('min');
      If Assigned(Minimum) And (Minimum.JSONType = jtNumber) And (Minimum.AsInteger > 0) Then
        Exit(False);
    End;
  Descriptor := JsonObject(Parameters.Find('output_format'));
  If Not Assigned(Descriptor) Or Not (Descriptor.Find('values') Is TJSONArray) Then
    Exit;
  Formats := TJSONArray(Descriptor.Find('values'));
  If Formats.Count = 0 Then
    Exit;
  For I := 0 To Formats.Count - 1 Do
    If (Formats.Items[I].JSONType = jtString) And ((Formats.Items[I].AsString = 'png') Or
      (Formats.Items[I].AsString = 'jpeg') Or (Formats.Items[I].AsString = 'webp')) Then
      Exit;
  Result := False;
End;

Function ParseModelList(Const Body: String; ImageModelsOnly: Boolean; Out Models: TOpenRouterModelArray;
  Out ErrorText: String): Boolean;
Var
  Data: TJSONData;
  Root: TJSONObject;
  Arr: TJSONArray;
  I, Count: Integer;
  Model: TOpenRouterModel;
Begin
  Result := False;
  ErrorText := '';
  SetLength(Models, 0);
  Data := Nil;
  Try
    Try
      Data := GetJSON(Body);
    Except
      On E: Exception Do
        Begin
          ErrorText := 'OpenRouter model list was not JSON.';
          Exit;
        End;
    End;
    Root := JsonObject(Data);
    If Not Assigned(Root) Or Not (Root.Find('data') Is TJSONArray) Then
      Begin
        ErrorText := 'OpenRouter model list had no data array.';
        Exit;
      End;
    Arr := TJSONArray(Root.Find('data'));
    Count := 0;
    SetLength(Models, Arr.Count);
    For I := 0 To Arr.Count - 1 Do
      If (Arr.Items[I] Is TJSONObject) And ReadModel(TJSONObject(Arr.Items[I]), Model) And
        (Not ImageModelsOnly Or DrawsFromPrompt(TJSONObject(Arr.Items[I]))) Then
        Begin
          Models[Count] := Model;
          Inc(Count);
        End;
    SetLength(Models, Count);
    Result := True;
  Finally
    Data.Free;
  End;
End;

Function ParseOpenRouterCatalogue(Const Body: String; Out Models: TOpenRouterModelArray; Out ErrorText: String): Boolean;
Begin
  Result := ParseModelList(Body, False, Models, ErrorText);
End;

Function ParseOpenRouterImageModels(Const Body: String; Out Models: TOpenRouterModelArray; Out ErrorText: String): Boolean;
Begin
  Result := ParseModelList(Body, True, Models, ErrorText);
End;

Function OpenRouterImageModels(Connection: TAssistantConnection): TOpenRouterModelArray;
Var
  Cached, ErrorText: String;
Begin
  SetLength(Result, 0);
  If Not Assigned(Connection) Or Not Assigned(Connection.BackendConfig) Then
    Exit;
  Cached := Connection.BackendConfig.Get(ImageModelsKey, '');
  If Cached <> '' Then
    ParseModelList(Cached, False, Result, ErrorText);
End;

Procedure StoreOpenRouterImageModels(Connection: TAssistantConnection; Const Models: TOpenRouterModelArray);
Begin
  If Assigned(Connection) And Assigned(Connection.BackendConfig) Then
    Connection.BackendConfig.Strings[ImageModelsKey] := OpenRouterCatalogueJson(Models);
End;

Function OpenRouterCatalogueJson(Const Models: TOpenRouterModelArray): String;
Var
  Root, Item, Pricing: TJSONObject;
  Data: TJSONArray;
  I: Integer;
Begin
  Root := TJSONObject.Create;
  Try
    Data := TJSONArray.Create;
    Root.Add('data', Data);
    For I := 0 To High(Models) Do
      Begin
        Item := TJSONObject.Create;
        Item.Add('id', Models[I].Id);
        Item.Add('name', Models[I].Name);
        Item.Add('context_length', Models[I].ContextLength);
        Item.Add('modality', Models[I].Modality);
        Pricing := TJSONObject.Create;
        If Models[I].HasPromptPrice Then
          Pricing.Add('prompt', DotAmount(Models[I].PromptPrice));
        If Models[I].HasCompletionPrice Then
          Pricing.Add('completion', DotAmount(Models[I].CompletionPrice));
        Item.Add('pricing', Pricing);
        Data.Add(Item);
      End;
    Result := Root.AsJSON;
  Finally
    Root.Free;
  End;
End;

Function OpenRouterModelLine(Const Model: TOpenRouterModel): String;
Var
  Context, Price: String;
Begin
  If Model.Name <> '' Then
    Result := Model.Name
  Else
    Result := Model.Id;
  Context := ContextText(Model.ContextLength);
  If Context <> '' Then
    Result := Result + '   ' + Context;
  If Model.HasPromptPrice Or Model.HasCompletionPrice Then
    Begin
      Price := MillionText(Model.PromptPrice, Model.HasPromptPrice) + ' / ' +
        MillionText(Model.CompletionPrice, Model.HasCompletionPrice) + ' per 1M';
      Result := Result + '   ' + Price;
    End;
End;

Function OpenRouterModelDetail(Const Model: TOpenRouterModel): String;
Begin
  Result := Model.Id;
  If Model.Modality <> '' Then
    Result := Result + '   ' + Model.Modality;
  If Model.ContextLength > 0 Then
    Result := Result + '   ' + ContextText(Model.ContextLength) + ' context';
  If Model.HasPromptPrice Or Model.HasCompletionPrice Then
    Result := Result + '   prompt ' + MillionText(Model.PromptPrice, Model.HasPromptPrice) +
      '  completion ' + MillionText(Model.CompletionPrice, Model.HasCompletionPrice) + ' per 1M tokens';
End;

Function OpenRouterAuthorId(Const Model: TOpenRouterModel): String;
Var
  Slash: Integer;
Begin
  Slash := Pos('/', Model.Id);
  If Slash > 1 Then
    Result := Copy(Model.Id, 1, Slash - 1)
  Else
    Result := '';
End;

Function StripLeadingMark(Const Text: String): String;
Begin
  Result := Trim(Text);
  If Result = '' Then
    Exit;
  If (Length(Result) >= 3) And (Copy(Result, 1, 3) = '—') Then
    Delete(Result, 1, 3)
  Else If Result[1] In [':', '-', '/', ' '] Then
    Delete(Result, 1, 1);
  Result := Trim(Result);
End;

Function OpenRouterBareName(Const Model: TOpenRouterModel): String;
Var
  Name, Author, Rest: String;
  Slash: Integer;
Begin
  Author := OpenRouterAuthorId(Model);
  Name := Trim(Model.Name);
  If Name = '' Then
    Name := Model.Id;
  If (Author <> '') And (Length(Name) > Length(Author)) And
    (CompareText(Copy(Name, 1, Length(Author)), Author) = 0) Then
    Begin
      Rest := StripLeadingMark(Copy(Name, Length(Author) + 1, MaxInt));
      If Rest <> '' Then
        Exit(Rest);
    End;
  Slash := Pos('/', Model.Id);
  If (Name = Model.Id) And (Slash > 0) Then
    Exit(Copy(Model.Id, Slash + 1, MaxInt));
  Result := Name;
End;

Function OpenRouterChoiceLine(Const Model: TOpenRouterModel; IncludeAuthor: Boolean): String;
Var
  Author, Bare: String;
Begin
  Bare := OpenRouterBareName(Model);
  Author := OpenRouterAuthorId(Model);
  If IncludeAuthor And (Author <> '') Then
    Result := Author + ' ' + Bare
  Else
    Result := Bare;
End;

Function OpenRouterSelectedDetail(Const ModelId: String; Const Models: TOpenRouterModelArray): String;
Var
  Model: TOpenRouterModel;
Begin
  If Trim(ModelId) = '' Then
    Exit('No model selected.');
  Result := 'Selected model: ' + Trim(ModelId);
  If FindOpenRouterModel(Models, ModelId, Model) Then
    Result := Result + LineEnding + OpenRouterModelDetail(Model);
End;

Function FindOpenRouterModel(Const Models: TOpenRouterModelArray; Const ModelId: String;
  Out Model: TOpenRouterModel): Boolean;
Var
  I: Integer;
Begin
  ClearModel(Model);
  Result := False;
  For I := 0 To High(Models) Do
    If Models[I].Id = ModelId Then
      Begin
        Model := Models[I];
        Exit(True);
      End;
End;

Function ParseOpenRouterCredits(Const Body: String; Out Purchased, Used, Remaining: Double;
  Out ErrorText: String): Boolean;
Var
  Data: TJSONData;
  Root, Payload: TJSONObject;
Begin
  Result := False;
  ErrorText := '';
  Purchased := 0;
  Used := 0;
  Remaining := 0;
  Data := Nil;
  Try
    Try
      Data := GetJSON(Body);
    Except
      On E: Exception Do
        Begin
          ErrorText := 'OpenRouter credits were not JSON.';
          Exit;
        End;
    End;
    Root := JsonObject(Data);
    Payload := Nil;
    If Assigned(Root) Then
      Payload := JsonObject(Root.Find('data'));
    If Not Assigned(Payload) Then
      Begin
        ErrorText := 'OpenRouter credits had no data object.';
        Exit;
      End;
    If Not ReadAmount(Payload.Find('total_credits'), Purchased) Or Not ReadAmount(Payload.Find('total_usage'), Used) Then
      Begin
        ErrorText := 'OpenRouter credits did not include a balance.';
        Exit;
      End;
    Remaining := Purchased - Used;
    Result := True;
  Finally
    Data.Free;
  End;
End;

Function TOpenRouterClient.ListCatalogue(Connection: TAssistantConnection; Out Models: TOpenRouterModelArray;
  Out ErrorText: String): Boolean;
Var
  Body: String;
  StatusCode: Integer;
Begin
  Result := False;
  ErrorText := '';
  SetLength(Models, 0);
  If Not OpenRouterConnection(Connection, ErrorText) Then
    Exit;
  If Not FetchGet(Connection, '/models', Body, StatusCode, ErrorText) Then
    Exit;
  If StatusCode <> 200 Then
    Begin
      ErrorText := 'OpenRouter model list was not returned.';
      Exit;
    End;
  Result := ParseOpenRouterCatalogue(Body, Models, ErrorText);
End;

Function TOpenRouterClient.ListImageModels(Connection: TAssistantConnection; Out Models: TOpenRouterModelArray;
  Out ErrorText: String): Boolean;
Var
  Body: String;
  StatusCode: Integer;
Begin
  Result := False;
  ErrorText := '';
  SetLength(Models, 0);
  If Not OpenRouterConnection(Connection, ErrorText) Then
    Exit;
  If Not FetchGet(Connection, '/images/models', Body, StatusCode, ErrorText) Then
    Exit;
  If StatusCode <> 200 Then
    Begin
      ErrorText := 'OpenRouter image model list was not returned.';
      Exit;
    End;
  Result := ParseOpenRouterImageModels(Body, Models, ErrorText);
End;

Function TOpenRouterClient.FetchKey(Connection: TAssistantConnection; Out Body: String; Out StatusCode: Integer;
  Out ErrorText: String): Boolean;
Begin
  Result := False;
  Body := '';
  StatusCode := 0;
  ErrorText := '';
  If Not OpenRouterConnection(Connection, ErrorText) Then
    Exit;
  Result := FetchGet(Connection, '/key', Body, StatusCode, ErrorText);
  If Result And (ErrorText = '') And (StatusCode <> 200) Then
    ErrorText := 'OpenRouter key usage was not returned.';
End;

Function TOpenRouterClient.FetchCredits(Connection: TAssistantConnection; Out Body: String; Out StatusCode: Integer;
  Out ErrorText: String): Boolean;
Begin
  Result := False;
  Body := '';
  StatusCode := 0;
  ErrorText := '';
  If Not OpenRouterConnection(Connection, ErrorText) Then
    Exit;
  Result := FetchGet(Connection, '/credits', Body, StatusCode, ErrorText);
  If Result And (StatusCode = 403) Then
    ErrorText := 'Account credits need a management key.'
  Else If Result And (ErrorText = '') And (StatusCode <> 200) Then
    ErrorText := 'OpenRouter credits were not returned.';
End;

End.
