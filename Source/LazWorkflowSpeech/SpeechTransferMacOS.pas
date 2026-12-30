Unit SpeechTransferMacOS;

{ HTTPS through macOS itself (c) 2026 Michell Computing.

  Free Pascal's client needs OpenSSL, which macOS does not have for other programs: loading Apple's own copy can end the process. Other
  hosts compile this unit empty, so that the package can list it. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

{$IFDEF DARWIN}
Uses
  Classes, SysUtils;

/// Requests one address and returns the HTTP status. Only the body of status 200 is written to Target. A redirect is not followed;
/// Location is where it leads. macOS checks the certificate. While it waits, it makes empty writes to Target, which may raise to cancel.
Function FetchMacAddress(Const WebAddress: String; Target: TStream; TimeoutMs: Integer; Out Location: String): Integer;
{$ENDIF}

Implementation

{$IFDEF DARWIN}
Uses
  CFBase, CFDictionary, CFString, CFURL, CFError, CFRunLoop, CFStream, CFHTTPMessage, CFHTTPStream, CFProxySupport;

{$LINKFRAMEWORK CoreFoundation}
{$LINKFRAMEWORK CFNetwork}

Const
  AgentName = 'Mozilla/5.0 (compatible; CFNetwork)';
  StatusOK = 200;
  WaitSeconds = 0.1;

Function NewText(Const Value: String): CFStringRef;
Begin
  Result := CFStringCreateWithCString(Nil, PAnsiChar(Value), kCFStringEncodingUTF8);
End;

{ Releases Value, which may be Nil. }
Function TakeText(Value: CFStringRef): String;
Var
  Buffer: TBytes;
Begin
  Result := '';
  If Not Assigned(Value) Then
    Exit;
  Buffer := Nil;
  SetLength(Buffer, CFStringGetMaximumSizeForEncoding(CFStringGetLength(Value), kCFStringEncodingUTF8) + 1);
  If CFStringGetCString(Value, @Buffer[0], Length(Buffer), kCFStringEncodingUTF8) Then
    Result := PAnsiChar(@Buffer[0]);
  CFRelease(Value);
End;

{ Nothing to do: having a client is what makes the run loop return when something arrives. }
Procedure StreamChanged(Stream: CFReadStreamRef; EventType: CFStreamEventType; Info: Pointer); MWPascal;
Begin
End;

Procedure RaiseStreamError(Stream: CFReadStreamRef);
Var
  Error: CFErrorRef;
  Explanation: String;
Begin
  Explanation := '';
  Error := CFReadStreamCopyError(Stream);
  If Assigned(Error) Then
    Begin
      Explanation := TakeText(CFErrorCopyDescription(Error));
      CFRelease(Error);
    End;
  If Explanation = '' Then
    Explanation := 'the network reported an error.';
  Raise Exception.Create(Explanation);
End;

Function OpenRequest(Const WebAddress: String): CFReadStreamRef;
Var
  Address: CFURLRef;
  Request: CFHTTPMessageRef;
  Method, FieldName, FieldValue: CFStringRef;
  Proxies: CFDictionaryRef;
Begin
  Address := CFURLCreateWithBytes(Nil, @WebAddress[1], Length(WebAddress), kCFStringEncodingUTF8, Nil);
  If Not Assigned(Address) Then
    Raise Exception.Create('the address is not valid.');
  Method := NewText('GET');
  Request := CFHTTPMessageCreateRequest(Nil, Method, Address, kCFHTTPVersion1_1);
  CFRelease(Method);
  CFRelease(Address);
  { Otherwise macOS sends the name of this program. }
  FieldName := NewText('User-Agent');
  FieldValue := NewText(AgentName);
  CFHTTPMessageSetHeaderFieldValue(Request, FieldName, FieldValue);
  CFRelease(FieldName);
  CFRelease(FieldValue);
  Result := CFReadStreamCreateForHTTPRequest(Nil, Request);
  CFRelease(Request);
  If Not Assigned(Result) Then
    Raise Exception.Create('the request could not be made.');
  Proxies := CFNetworkCopySystemProxySettings;
  If Assigned(Proxies) Then
    Begin
      CFReadStreamSetProperty(Result, kCFStreamPropertyHTTPProxy, Proxies);
      CFRelease(Proxies);
    End;
End;

{ The status, or zero when there is no header. }
Function ReadHeader(Stream: CFReadStreamRef; Out Location: String): Integer;
Var
  Header: CFHTTPMessageRef;
  FieldName: CFStringRef;
Begin
  Result := 0;
  Location := '';
  Header := CFHTTPMessageRef(CFReadStreamCopyProperty(Stream, kCFStreamPropertyHTTPResponseHeader));
  If Not Assigned(Header) Then
    Exit;
  Result := CFHTTPMessageGetResponseStatusCode(Header);
  FieldName := NewText('Location');
  Location := TakeText(CFHTTPMessageCopyHeaderFieldValue(Header, FieldName));
  CFRelease(FieldName);
  CFRelease(Header);
End;

Function ReceiveResponse(Stream: CFReadStreamRef; Target: TStream; TimeoutMs: Integer; Out Location: String): Integer;
Var
  Buffer: Array[0..16383] Of Byte;
  Count: CFIndex;
  LastArrival: QWord;
  HasBytes, AtEnd: Boolean;
Begin
  Result := 0;
  Location := '';
  LastArrival := GetTickCount64;
  Repeat
    HasBytes := CFReadStreamHasBytesAvailable(Stream);
    AtEnd := CFReadStreamGetStatus(Stream) = kCFStreamStatusAtEnd;
    If CFReadStreamGetStatus(Stream) = kCFStreamStatusError Then
      RaiseStreamError(Stream);
    { The header is complete before the first byte of the body, or the end of an empty one. }
    If (Result = 0) And (HasBytes Or AtEnd) Then
      Begin
        Result := ReadHeader(Stream, Location);
        If Result <> StatusOK Then
          Exit;
      End;
    If HasBytes Then
      Begin
        Count := CFReadStreamRead(Stream, @Buffer[0], SizeOf(Buffer));
        If Count < 0 Then
          RaiseStreamError(Stream);
        If Count > 0 Then
          Target.WriteBuffer(Buffer[0], Count);
        LastArrival := GetTickCount64;
      End
    Else If Not AtEnd Then
      Begin
        If GetTickCount64 - LastArrival > QWord(TimeoutMs) Then
          Raise Exception.Create('the server did not answer in time.');
        Target.Write(Buffer[0], 0);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, WaitSeconds, True);
      End;
  Until AtEnd And Not HasBytes;
End;

Function FetchMacAddress(Const WebAddress: String; Target: TStream; TimeoutMs: Integer; Out Location: String): Integer;
Const
  Events = kCFStreamEventOpenCompleted Or kCFStreamEventHasBytesAvailable Or kCFStreamEventErrorOccurred Or kCFStreamEventEndEncountered;
Var
  Stream: CFReadStreamRef;
  Context: CFStreamClientContext;
Begin
  Stream := OpenRequest(WebAddress);
  Try
    Context := Default(CFStreamClientContext);
    CFReadStreamSetClient(Stream, Events, @StreamChanged, Context);
    CFReadStreamScheduleWithRunLoop(Stream, CFRunLoopGetCurrent, kCFRunLoopDefaultMode);
    Try
      If Not CFReadStreamOpen(Stream) Then
        RaiseStreamError(Stream);
      Result := ReceiveResponse(Stream, Target, TimeoutMs, Location);
    Finally
      CFReadStreamUnscheduleFromRunLoop(Stream, CFRunLoopGetCurrent, kCFRunLoopDefaultMode);
      CFReadStreamClose(Stream);
    End;
  Finally
    CFRelease(Stream);
  End;
End;
{$ENDIF}

End.
