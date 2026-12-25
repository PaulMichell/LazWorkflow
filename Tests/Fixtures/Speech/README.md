# Speech fixture

`open-the-window.wav` says "please open the window and close the door". It is 16-bit mono at 16 kHz, with half a second of
silence at each end. `SpeechEngineVoskTest` sends it to the installed Vosk library and model, and skips that check when
either is missing. `SpeechEngineWindowsTest` sends it to the recogniser built into Windows.

The voice is synthetic: Flite's `slt`, through FFmpeg. No person was recorded. To make the file again, run this in the
project root:

```sh
ffmpeg -f lavfi -i "flite=text='please open the window and close the door':voice=slt" -af "adelay=500,apad=pad_dur=0.5" \
  -ar 16000 -ac 1 -c:a pcm_s16le -map_metadata -1 -fflags +bitexact -flags:a +bitexact Tests/Fixtures/Speech/open-the-window.wav
```
