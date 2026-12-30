Unit SpeechPermission;

{ Whether this program may use the microphone (c) 2026 Michell Computing.

  Only macOS has such a check. Without the usage text in its bundle a program may be ended when it opens the microphone, and one that was
  denied can be given silence instead of an error. So this is asked before every start. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

{$IFDEF DARWIN}
{$MODESWITCH OBJECTIVEC1}
{$ENDIF}

Interface

Type
  { mpUndecided: the user has not been asked yet. Opening the microphone makes macOS ask. }
  TMicrophonePermission = (mpAllowed, mpUndecided, mpNoUsageText, mpDenied, mpRestricted);

Const
  MicrophoneUsageKey = 'NSMicrophoneUsageDescription';

Var
  { What the user can do when the usage text is missing. Set once at start by the program that knows how its bundle is made. }
  MissingUsageTextAdvice: String = '';

/// The state now. Never asks the user and opens nothing. May be called on any thread.
Function MicrophonePermission: TMicrophonePermission;
/// Why the microphone must not be opened, or empty when it may be.
Function MicrophoneRefusal(Permission: TMicrophonePermission): String;

Implementation

{$IFDEF DARWIN}
Uses
  CocoaAll;

{$LINKFRAMEWORK AVFoundation}

Const
  { AVAuthorizationStatus }
  StatusRestricted = 1;
  StatusDenied = 2;
  StatusAuthorized = 3;

Type
  { Only what is needed here. The declarations that come with Free Pascal are older than this call. }
  AVCaptureDevice = ObjCClass External (NSObject)
    Class Function authorizationStatusForMediaType(MediaType: NSString): NSInteger; Message 'authorizationStatusForMediaType:';
  End;

Var
  AVMediaTypeAudio: NSString; CVar; External;

Function MicrophonePermission: TMicrophonePermission;
Var
  Pool: NSAutoreleasePool;
  Bundle: NSBundle;
Begin
  Pool := NSAutoreleasePool.alloc.init;
  Try
    { A program without a bundle, such as a test, is judged by the program that started it. }
    Bundle := NSBundle.mainBundle;
    If Assigned(Bundle.bundleIdentifier) And Not Assigned(Bundle.objectForInfoDictionaryKey(NSSTR(MicrophoneUsageKey))) Then
      Exit(mpNoUsageText);
    { Before macOS 10.14 there was nothing to allow. }
    If Not Assigned(class_getClassMethod(objc_getClass('AVCaptureDevice'), sel_registerName('authorizationStatusForMediaType:'))) Then
      Exit(mpAllowed);
    Case AVCaptureDevice.authorizationStatusForMediaType(AVMediaTypeAudio) Of
      StatusRestricted: Result := mpRestricted;
      StatusDenied: Result := mpDenied;
      StatusAuthorized: Result := mpAllowed;
    Else
      Result := mpUndecided;
    End;
  Finally
    Pool.drain;
  End;
End;
{$ELSE}
Function MicrophonePermission: TMicrophonePermission;
Begin
  Result := mpAllowed;
End;
{$ENDIF}

Function MicrophoneRefusal(Permission: TMicrophonePermission): String;
Begin
  Case Permission Of
    mpNoUsageText:
      Begin
        Result := 'macOS does not let this program use the microphone, because its Info.plist has no ' + MicrophoneUsageKey + '.';
        If MissingUsageTextAdvice <> '' Then
          Result := Result + ' ' + MissingUsageTextAdvice;
      End;
    mpDenied:
      Result := 'macOS does not let this program use the microphone. Allow it in System Settings, under Privacy & Security, Microphone. ' +
        'Then start the program again.';
    mpRestricted:
      Result := 'A restriction on this Mac, such as Screen Time or a management profile, does not let this program use the microphone. ' +
        'See System Settings, under Privacy & Security, Microphone.';
  Else
    Result := '';
  End;
End;

End.
