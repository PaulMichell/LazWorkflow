Program AssistantCompatibleClientTest;

{ Fixture coverage for the OpenAI-compatible client. The transport answers in
  memory, so this program does not open a socket. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Classes, SysUtils, fpjson, Interfaces, AssistantConnections, AssistantCompatibleClient, AssistantHttps,
  AssistantOpenRouter, AssistantAccountUsage;

Const
  FixtureKey = 'fixture-secret-key';
  ModelListBody = '{"data":[{"id":"openai/gpt-4.1"},{"id":"meta/llama"}]}';
  { Cut down from GET /images/models on 2026-12-23: a raster model, an edit model, a vector model, and one with no
    output_format descriptor. }
  ImageModelListBody = '{"data":[' +
    '{"id":"openai/gpt-image-2","name":"GPT Image 2","supported_parameters":{' +
    '"output_format":{"type":"enum","values":["png","jpeg","webp"]},"input_references":{"type":"range","min":0,"max":16}}},' +
    '{"id":"krea/k3-edit","name":"K3 Edit","supported_parameters":{"input_references":{"type":"range","min":1,"max":8}}},' +
    '{"id":"recraft/vector","name":"Vector","supported_parameters":{"output_format":{"type":"enum","values":["svg"]}}},' +
    '{"id":"google/gemini-image","name":"Gemini Image","supported_parameters":{' +
    '"input_references":{"type":"range","min":0,"max":14}}}]}';
  UsageBody = '{"choices":[{"message":{"role":"assistant","content":"fixture answer"}}],' +
    '"usage":{"prompt_tokens":12,"completion_tokens":4,"cost":0.5}}';
  NoUsageBody = '{"choices":[{"message":{"role":"assistant","content":"plain answer"}}]}';

Var
  NextStatus: Integer;
  NextBody, LastUrl, LastHeaders, LastBody: String;

Procedure Check(Const Name: String; OK: Boolean);
Begin
  If Not OK Then
    Begin
      WriteLn('FAIL ', Name);
      Halt(1);
    End;
  WriteLn('ok   ', Name);
End;

Function FixtureGet(Const Url, ExtraHeaders: String; Out ResponseBody: String; Out StatusCode: Integer;
  Out ErrorText: String): Boolean;
Begin
  LastUrl := Url;
  LastHeaders := ExtraHeaders;
  LastBody := '';
  StatusCode := NextStatus;
  ResponseBody := NextBody;
  ErrorText := '';
  Result := True;
End;

Function FixturePost(Const Url, JsonBody, ExtraHeaders: String; Out ResponseBody: String; Out StatusCode: Integer;
  Out ErrorText: String): Boolean;
Begin
  LastUrl := Url;
  LastHeaders := ExtraHeaders;
  LastBody := JsonBody;
  StatusCode := NextStatus;
  ResponseBody := NextBody;
  ErrorText := '';
  Result := True;
End;

Function PostedHas(Const Name: String): Boolean;
Var
  Data: TJSONData;
Begin
  Result := False;
  Data := Nil;
  Try
    Data := GetJSON(LastBody);
    Result := Assigned(Data) And (Data Is TJSONObject) And Assigned(TJSONObject(Data).Find(Name));
  Except
    On E: Exception Do
      Result := False;
  End;
  Data.Free;
End;

Function PostedInt(Const Name: String): Integer;
Var
  Data: TJSONData;
Begin
  Result := -1;
  Data := Nil;
  Try
    Data := GetJSON(LastBody);
    If Data Is TJSONObject Then
      Result := TJSONObject(Data).Get(Name, -1);
  Except
    On E: Exception Do
      Result := -1;
  End;
  Data.Free;
End;

Function Messages: TJSONArray;
Begin
  Result := TJSONArray.Create;
  Result.Add(TJSONObject.Create);
  TJSONObject(Result.Items[0]).Add('role', 'user');
  TJSONObject(Result.Items[0]).Add('content', 'Say hello');
End;

Procedure PrepareConnection(Connection: TAssistantConnection; Const Preset: String; MaxTokens: Integer);
Begin
  Connection.ApiBase := AssistantOpenRouterApiBase;
  Connection.WireApi := AssistantWireChatCompletions;
  Connection.KeySource := 'stored';
  Connection.KeyValue := FixtureKey;
  Connection.Preset := Preset;
  Connection.Model := 'fixture-model';
  Connection.MaxOutputTokens := MaxTokens;
End;

Var
  Client: TOpenRouterClient;
  Connection: TAssistantConnection;
  Models: TStringList;
  Sent: TJSONArray;
  Completion: TCompatibleCompletion;
  ErrorText, KeyBody: String;
  StatusCode: Integer;
  Snapshot: TAccountUsageSnapshot;
  Catalogue: TOpenRouterModelArray;
  Purchased, Used, Remaining: Double;
Begin
  Check('loopback http is allowed without acceptance',
    GenericEndpointHttpAllowed('openai-compatible', 'http://127.0.0.1:11434/v1', ''));
  Check('localhost name is loopback', GenericEndpointHttpAllowed('openai-compatible', 'HTTP://LocalHost/v1', ''));
  Check('ipv6 loopback is allowed', GenericEndpointHttpAllowed('openai-compatible', 'http://[::1]:11434/v1', ''));
  Check('localhost prefix is not loopback',
    Not GenericEndpointHttpAllowed('openai-compatible', 'http://localhost.example.com/v1', ''));
  Check('userinfo does not make a remote host loopback', Not HttpUrlIsLoopback('http://localhost@192.168.1.9/v1'));
  Check('userinfo on loopback is still loopback', HttpUrlIsLoopback('http://user:pass@127.0.0.1:11434/v1'));
  Check('remote http needs the exact address',
    Not GenericEndpointHttpAllowed('openai-compatible', 'http://192.168.1.9:11434/v1', ''));
  Check('remote http matches the accepted address',
    GenericEndpointHttpAllowed('openai-compatible', 'http://192.168.1.9:11434/v1', 'http://192.168.1.9:11434/v1'));
  Check('a changed remote address is not accepted',
    Not GenericEndpointHttpAllowed('openai-compatible', 'http://192.168.1.10:11434/v1', 'http://192.168.1.9:11434/v1'));
  Check('https does not use the http allowance',
    Not GenericEndpointHttpAllowed('openai-compatible', 'https://example.test/v1', 'https://example.test/v1'));
  Check('openrouter cannot opt into http',
    Not GenericEndpointHttpAllowed('openrouter', 'http://127.0.0.1:11434/v1', 'http://127.0.0.1:11434/v1'));
  Check('https remains https', UrlIsHttps('https://api.x.ai/v1') And Not UrlIsHttp('https://api.x.ai/v1'));
  NextStatus := 200;
  NextBody := ModelListBody;
  LastUrl := '';
  Client := TOpenRouterClient.CreateForTransport(@FixtureGet, @FixturePost);
  Connection := TAssistantConnection.Create;
  Models := TStringList.Create;
  Try
    PrepareConnection(Connection, 'openrouter', 32);
    Check('model list fixture', Client.ListModels(Connection, Models, ErrorText) And (Models.Count = 2) And
      (Models[0] = 'openai/gpt-4.1') And (Models[1] = 'meta/llama'));
    Check('model list uses the models path', LastUrl = AssistantOpenRouterApiBase + '/models');
    Check('openrouter list sends the title', Pos('X-Title: LazWorkflow', LastHeaders) > 0);
    Check('list authorization is the stored bearer', Pos('Authorization: Bearer ' + FixtureKey, LastHeaders) = 1);

    NextBody := UsageBody;
    Sent := Messages;
    Try
      Check('usage fixture completion', Client.CompleteOnce(Connection, Sent, Completion, ErrorText));
    Finally
      Sent.Free;
    End;
    Check('usage fixture returns the assistant text', Completion.Text = 'fixture answer');
    Check('usage fixture returns token counts', (Completion.PromptTokens = 12) And (Completion.CompletionTokens = 4));
    Check('usage fixture returns the cost', Completion.HasCost And (Abs(Completion.Cost - 0.5) < 0.000001));
    Check('usage fixture is reported', Completion.UsageState = CompatibleUsageReported);
    Check('completion uses chat completions', LastUrl = AssistantOpenRouterApiBase + '/chat/completions');
    Check('completion sends max tokens', PostedInt('max_tokens') = 32);
    Check('completion does not send Grok fields', Not PostedHas('reasoning') And Not PostedHas('search') And
      Not PostedHas('citation') And Not PostedHas('reasoning_effort'));
    Check('completion body does not contain the key', Pos(FixtureKey, LastBody) = 0);

    NextBody := NoUsageBody;
    Connection.Preset := 'custom';
    Connection.ApiBase := 'https://example.invalid/v1';
    Connection.MaxOutputTokens := 0;
    Sent := Messages;
    Try
      Check('no-usage fixture completion', Client.CompleteOnce(Connection, Sent, Completion, ErrorText));
    Finally
      Sent.Free;
    End;
    Check('no-usage fixture returns the text', Completion.Text = 'plain answer');
    Check('no-usage fixture is unavailable', Completion.UsageState = CompatibleUsageUnavailable);
    Check('no-usage fixture has no cost', Not Completion.HasCost);
    Check('zero token cap is omitted', Not PostedHas('max_tokens'));
    Check('custom preset does not send the title', Pos('X-Title', LastHeaders) = 0);

    NextBody := '{"object":"list"}';
    Check('non-list body is an error', Not Client.ListModels(Connection, Models, ErrorText) And
      (ErrorText = 'The response is not a model list.'));

    NextStatus := 503;
    NextBody := '{"error":{"message":"overloaded"}}';
    Check('non-200 returns the provider error', Not Client.ListModels(Connection, Models, ErrorText) And
      (Pos('HTTP 503', ErrorText) > 0) And (Pos('overloaded', ErrorText) > 0));
    Check('provider error does not contain the key', Pos(FixtureKey, ErrorText) = 0);

    PrepareConnection(Connection, 'openrouter', 0);
    Connection.Id := 'or-key';
    Connection.Backend := 'openai-compatible';
    NextStatus := 200;
    NextBody := '{"data":{"limit_remaining":18.2,"usage_daily":1.25}}';
    LastUrl := '';
    Check('openrouter key uses /key', Client.FetchKey(Connection, KeyBody, StatusCode, ErrorText) And
      (StatusCode = 200));
    Check('openrouter key path is /key', LastUrl = AssistantOpenRouterApiBase + '/key');
    Check('openrouter key does not call /credits', Pos('/credits', LastUrl) = 0);
    Check('openrouter key sends the bearer', Pos('Authorization: Bearer ' + FixtureKey, LastHeaders) = 1);
    Check('openrouter key sends the title', Pos('X-Title: LazWorkflow', LastHeaders) > 0);
    Check('openrouter key error does not contain the key', Pos(FixtureKey, ErrorText) = 0);

    LastUrl := '';
    Connection.ApiBase := 'https://example.invalid/v1';
    Check('client refuses a custom key URL', (Not Client.FetchKey(Connection, KeyBody, StatusCode, ErrorText)) And
      (LastUrl = ''));

    SetAccountUsageCompatibleTransport(@FixtureGet, @FixturePost);
    Connection.ApiBase := 'https://example.invalid/v1';
    LastUrl := '';
    Check('custom base is unknown', QueryAccountUsage(Connection, '', '', Snapshot, ErrorText) And
      (Not Snapshot.Known) And (ErrorText = '') And (Snapshot.Caption = ''));
    Check('custom base does not call transport', LastUrl = '');

    Connection.Backend := 'openrouter';
    Connection.ApiBase := AssistantOpenRouterApiBase;
    NextStatus := 200;
    NextBody := '{"data":{"limit_remaining":18.2,"usage_daily":1.25}}';
    Check('openrouter query reports the balance', QueryAccountUsage(Connection, '', '', Snapshot, ErrorText) And
      Snapshot.Known And (Snapshot.Caption = 'Left $18.20') And (Snapshot.ConnectionId = 'or-key'));
    Check('openrouter query hint has the daily figure', Pos('Daily 1.25', Snapshot.Hint) > 0);
    Check('registered query also reads credits', LastUrl = AssistantOpenRouterApiBase + '/credits');

    NextBody := '{"data":{"limit_remaining":null,"free_model_daily_requests":{"remaining":12}}}';
    Check('free request counter is shown', QueryAccountUsage(Connection, '', '', Snapshot, ErrorText) And
      Snapshot.Known And (Snapshot.Caption = 'Free 12 left'));

    NextBody := '{"data":{"limit_remaining":null}}';
    Check('unlimited key is unknown', QueryAccountUsage(Connection, '', '', Snapshot, ErrorText) And
      (Not Snapshot.Known) And (ErrorText = '') And (Snapshot.Caption = ''));

    NextBody := '{"data":{}}';
    Check('key body without a balance is a failed query', (Not QueryAccountUsage(Connection, '', '', Snapshot, ErrorText)) And
      (Not Snapshot.Known) And (Snapshot.Caption = ''));

    NextStatus := 402;
    NextBody := '{"data":{"limit_remaining":0}}';
    Check('non-200 key usage is a failed query', (Not QueryAccountUsage(Connection, '', '', Snapshot, ErrorText)) And
      (Not Snapshot.Known) And (Snapshot.Caption = '') And (Pos(FixtureKey, ErrorText) = 0) And
      (Pos('0.00', ErrorText) = 0));

    LastUrl := '';
    Connection.KeyValue := '';
    Check('missing key fails before transport', (Not QueryAccountUsage(Connection, '', '', Snapshot, ErrorText)) And
      (LastUrl = '') And (Pos(FixtureKey, ErrorText) = 0));
    SetAccountUsageCompatibleTransport(Nil, Nil);

    LastUrl := '';
    Connection.KeySource := 'env';
    Connection.KeyEnv := 'LAZ_COMPATIBLE_FIXTURE_KEY_UNSET';
    Connection.KeyValue := '';
    Check('unset environment variable fails clearly', Not Client.ListModels(Connection, Models, ErrorText) And
      (Pos('is not set', ErrorText) > 0));
    Check('unset environment variable does not call transport', LastUrl = '');
    Check('unset message does not contain a key', Pos(FixtureKey, ErrorText) = 0);

    Check('catalogue parse keeps name, context and price',
      ParseOpenRouterCatalogue('{"data":[{"id":"openai/gpt-4","name":"GPT-4","context_length":8192,' +
        '"pricing":{"prompt":"0.00003","completion":"0.00006"},"architecture":{"modality":"text->text"}}]}',
        Catalogue, ErrorText) And (Length(Catalogue) = 1) And (Catalogue[0].Id = 'openai/gpt-4') And
      (Catalogue[0].Name = 'GPT-4') And (Catalogue[0].ContextLength = 8192) And Catalogue[0].HasPromptPrice And
      (Catalogue[0].Modality = 'text->text'));
    Check('all authors keeps the author first', OpenRouterChoiceLine(Catalogue[0], True) = 'openai GPT-4');
    Check('one author drops the author prefix', OpenRouterChoiceLine(Catalogue[0], False) = 'GPT-4');
    Check('selected model stays visible without a catalogue row',
      OpenRouterSelectedDetail('anthropic/claude', Catalogue) = 'Selected model: anthropic/claude');
    PrepareConnection(Connection, '', 0);
    NextStatus := 200;
    NextBody := ImageModelListBody;
    Check('image list keeps only models that draw a saved format from a prompt',
      Client.ListImageModels(Connection, Catalogue, ErrorText) And (Length(Catalogue) = 2) And
      (Catalogue[0].Id = 'openai/gpt-image-2') And (Catalogue[1].Id = 'google/gemini-image'));
    Check('image list uses its own path', LastUrl = AssistantOpenRouterApiBase + '/images/models');
    Check('image list starts empty', Length(OpenRouterImageModels(Connection)) = 0);
    StoreOpenRouterImageModels(Connection, Catalogue);
    CollectConnectionConfig(Connection);
    Catalogue := OpenRouterImageModels(Connection);
    Check('image list is cached on the connection', (Length(Catalogue) = 2) And
      (Catalogue[1].Id = 'google/gemini-image') And (Connection.CachedModelsJson = ''));
    NextStatus := 503;
    Check('a refused image list is an error', (Not Client.ListImageModels(Connection, Catalogue, ErrorText)) And
      (ErrorText <> '') And (Length(Catalogue) = 0) And (Pos(FixtureKey, ErrorText) = 0));
    Check('credits parse reports purchased and used',
      ParseOpenRouterCredits('{"data":{"total_credits":100.5,"total_usage":25.75}}', Purchased, Used, Remaining,
        ErrorText) And (Purchased = 100.5) And (Used = 25.75) And (Abs(Remaining - 74.75) < 0.001));
  Finally
    Models.Free;
    Connection.Free;
    Client.Free;
  End;
End.
