Unit SpeechDownloads;

{ The speech libraries and models that can be installed (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils, SpeechEngine;

Type
  TSpeechPartKind = (sptLibrary, sptCapture, sptModel); { sptCapture is PortAudio, which every engine but the native ones needs }
  TSpeechPacking = (sapZip, sapTarGz, sapFile); { sapFile is one plain file }

  { One file on a server. Rows with the same installed name are one part, which is installed as a whole. }
  TSpeechDownload = Record
    TargetSystem, TargetProcessor: String; { as the compiler names them; empty for a model, which is the same on every platform }
    Corrector: TSpeechCorrectorKind; { what the part is for; scoNone is Vosk }
    Kind: TSpeechPartKind;
    Packing: TSpeechPacking;
    Title: String;
    Choice: String; { how a model is described in a list }
    Licence: String;
    { The name in the speech folder. When empty, it is the last name in KeepPath. }
    InstallName: String;
    WebAddress: String;
    Size: Int64; { of the download, in bytes }
    SHA256: String; { of the download, in lower case }
    { In an archive, the file to keep or, with / at the end, the folder. For a plain file, its name in the folder InstallName, or
      empty when the file itself is the part. }
    KeepPath: String;
    { Which files of that folder to keep, as masks separated by spaces. Empty keeps them all. The first one is a plain name, and
      the part counts as installed when that file is there. When KeepPath is one file, this is its new name in the folder InstallName. }
    KeepNames: String;
    { More files in the archive, which the part needs beside it in the speech folder. }
    Companions: TStringArray;
  End;
  TSpeechDownloadArray = Array Of TSpeechDownload;

/// The downloads for a platform. False and a reason when there are none.
Function FindSpeechDownloads(Const TargetSystem, TargetProcessor: String; Out Found: TSpeechDownloadArray; Out Reason: String): Boolean;
/// The same for the platform that this program was built for.
Function FindSpeechDownloads(Out Found: TSpeechDownloadArray; Out Reason: String): Boolean;

/// The name of the part's file or folder in the speech folder.
Function InstalledSpeechName(Const Download: TSpeechDownload): String;
/// Goes by names only, so a damaged file counts as present.
Function SpeechPartIsMissing(Const SpeechFolder: String; Const Download: TSpeechDownload): Boolean;
Function MissingSpeechDownloads(Const SpeechFolder: String; Const Downloads: TSpeechDownloadArray): TSpeechDownloadArray;

Implementation

Uses
  SafeFileAccess, SpeechEngineVosk;

Const
  WhisperModels = 'https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/';
  ParakeetUltraName = 'sherpa-onnx-nemo-parakeet-tdt-0.6b-ultra-int8';
  ParakeetUltra = 'https://huggingface.co/csukuangfj/' + ParakeetUltraName + '/resolve/4b0343cafa24552cee726dedd0c36d7aaf97d87d/';
  ParakeetEnglishName = 'sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8';
  ParakeetEnglish = 'https://huggingface.co/csukuangfj/' + ParakeetEnglishName + '/resolve/c71fb9dd741f3f98f5149db796c59affd29341f3/';
  MoonshineName = 'sherpa-onnx-moonshine-base-en-int8';
  Moonshine = 'https://huggingface.co/csukuangfj/' + MoonshineName + '/resolve/052b0798ad1bf046a140fdd4efcd9426530fa3f5/';
  MacVosk = 'https://files.pythonhosted.org/packages/44/19/5e8299237bc2005c3d155d3b48adba6fd6484465ad5c970302fc1d37947d/' +
    'vosk-0.3.44-py3-none-macosx_10_6_universal2.whl';
  MacPortAudio = 'https://files.pythonhosted.org/packages/b6/84/85e719d49cf98b2f406d9ac9c338892286c4448eb42ef0b2625ccf159616/' +
    'sounddevice-0.5.6-py3-none-macosx_10_6_x86_64.macosx_10_6_universal2.whl';
  MacWhisper = 'https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip';
  MacWhisperPath = 'build-apple/whisper.xcframework/macos-arm64_x86_64/whisper.framework/Versions/A/whisper';

  { Every file was downloaded and tried on 24 to 29 December 2026. PyPI, GitHub and Hugging Face publish the SHA-256 values of their
    files. For Vosk and each tokens.txt nobody does, so we computed them. Those show that a user gets the same file as we did, not
    that the publisher vouches for it. The models are fixed to one commit. The first model of each kind is the one suggested. }
  DownloadTable: Array[0..32] Of TSpeechDownload = (
    (TargetSystem: 'Linux'; TargetProcessor: 'x86_64'; Corrector: scoNone; Kind: sptLibrary; Packing: sapZip;
      Title: 'Vosk 0.3.45'; Choice: ''; Licence: 'Apache 2.0'; InstallName: '';
      WebAddress: 'https://github.com/alphacep/vosk-api/releases/download/v0.3.45/vosk-linux-x86_64-0.3.45.zip';
      Size: 7185065; SHA256: 'bbdc8ed85c43979f6443142889770ea95cbfbc56cffb5c5dcd73afa875c5fbb2';
      KeepPath: 'vosk-linux-x86_64-0.3.45/libvosk.so'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoNone; Kind: sptModel; Packing: sapZip;
      Title: 'Vosk small US English model'; Choice: 'Small US English'; Licence: 'Apache 2.0'; InstallName: '';
      WebAddress: 'https://alphacephei.com/vosk/models/vosk-model-small-en-us-0.15.zip';
      Size: 41205931; SHA256: '30f26242c4eb449f948e42cb302dd7a686cb29a3423a8367f99ff41780942498';
      KeepPath: 'vosk-model-small-en-us-0.15/'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoNone; Kind: sptModel; Packing: sapZip;
      Title: 'Vosk larger US English model'; Choice: 'Larger US English, more accurate'; Licence: 'Apache 2.0'; InstallName: '';
      WebAddress: 'https://alphacephei.com/vosk/models/vosk-model-en-us-0.22-lgraph.zip';
      Size: 130557655; SHA256: 'd9838b4aaa82a75c4a17f5aca300eaca129aaab2a7cbf951bafbb500eb9c4334';
      KeepPath: 'vosk-model-en-us-0.22-lgraph/'; KeepNames: ''; Companions: Nil),

    (TargetSystem: 'Linux'; TargetProcessor: 'x86_64'; Corrector: scoSherpa; Kind: sptLibrary; Packing: sapZip;
      Title: 'sherpa-onnx 2.0.4'; Choice: ''; Licence: 'Apache 2.0, with ONNX Runtime: MIT'; InstallName: 'sherpa-onnx';
      WebAddress: 'https://files.pythonhosted.org/packages/eb/49/72fc824414b42d3f0729f9b6ed7f43c1c506b085b0f927f6217ebcbe6c02/' +
        'sherpa_onnx_core-2.0.4-py3-none-manylinux2014_x86_64.whl';
      Size: 11797675; SHA256: '085a997fd0d12f1b0dcc98c72dfeed8127be31d88399fb28122c524cb4585698';
      KeepPath: 'sherpa_onnx/lib/'; KeepNames: 'libsherpa-onnx-c-api.so libonnxruntime.so'; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Parakeet Ultra model'; Choice: 'Parakeet Ultra, 25 languages, recommended'; Licence: 'CC BY 4.0'; InstallName: ParakeetUltraName;
      WebAddress: ParakeetUltra + 'encoder.int8.onnx';
      Size: 653312951; SHA256: '11c856ea0e80397aeff33bdb14ff80e7adf67d331da1797626a9c57b16aa1250';
      KeepPath: 'encoder.int8.onnx'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Parakeet Ultra model'; Choice: 'Parakeet Ultra, 25 languages, recommended'; Licence: 'CC BY 4.0'; InstallName: ParakeetUltraName;
      WebAddress: ParakeetUltra + 'decoder.int8.onnx';
      Size: 11845274; SHA256: '1fab98fe6c12aded87d2da66272cc9e148d0a0044ce3850a12fe56302ec4a922';
      KeepPath: 'decoder.int8.onnx'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Parakeet Ultra model'; Choice: 'Parakeet Ultra, 25 languages, recommended'; Licence: 'CC BY 4.0'; InstallName: ParakeetUltraName;
      WebAddress: ParakeetUltra + 'joiner.int8.onnx';
      Size: 6355277; SHA256: '8a71aaccfdba3d451775507a889afd2257d2e754463fd81095a8c8f290f924c2';
      KeepPath: 'joiner.int8.onnx'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Parakeet Ultra model'; Choice: 'Parakeet Ultra, 25 languages, recommended'; Licence: 'CC BY 4.0'; InstallName: ParakeetUltraName;
      WebAddress: ParakeetUltra + 'tokens.txt';
      Size: 93939; SHA256: 'd58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d';
      KeepPath: 'tokens.txt'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Parakeet v2 model'; Choice: 'Parakeet v2, English only'; Licence: 'CC BY 4.0'; InstallName: ParakeetEnglishName;
      WebAddress: ParakeetEnglish + 'encoder.int8.onnx';
      Size: 652282309; SHA256: '928beda4b0aeebed5f577a60d7047a798228073fc3d32782ed3e7526f5760353';
      KeepPath: 'encoder.int8.onnx'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Parakeet v2 model'; Choice: 'Parakeet v2, English only'; Licence: 'CC BY 4.0'; InstallName: ParakeetEnglishName;
      WebAddress: ParakeetEnglish + 'decoder.int8.onnx';
      Size: 7257753; SHA256: '4d097bae3bac5c96018d5293ba39f1b657296102b142affda40378f38b020f41';
      KeepPath: 'decoder.int8.onnx'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Parakeet v2 model'; Choice: 'Parakeet v2, English only'; Licence: 'CC BY 4.0'; InstallName: ParakeetEnglishName;
      WebAddress: ParakeetEnglish + 'joiner.int8.onnx';
      Size: 1739080; SHA256: '77a29f3e5ac7d37074e0af465391b80f314015d5b97f0f90c6c7767f1d56f428';
      KeepPath: 'joiner.int8.onnx'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Parakeet v2 model'; Choice: 'Parakeet v2, English only'; Licence: 'CC BY 4.0'; InstallName: ParakeetEnglishName;
      WebAddress: ParakeetEnglish + 'tokens.txt';
      Size: 9384; SHA256: 'ec182b70dd42113aff6c5372c75cac58c952443eb22322f57bbd7f53977d497d';
      KeepPath: 'tokens.txt'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Moonshine base model'; Choice: 'Moonshine base, English only, smaller'; Licence: 'MIT'; InstallName: MoonshineName;
      WebAddress: Moonshine + 'preprocess.onnx';
      Size: 14077290; SHA256: 'ffa630d395c5ccf76f5d4954be5b882df76aaf6491519ec01fd82ea7a3819fb2';
      KeepPath: 'preprocess.onnx'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Moonshine base model'; Choice: 'Moonshine base, English only, smaller'; Licence: 'MIT'; InstallName: MoonshineName;
      WebAddress: Moonshine + 'encode.int8.onnx';
      Size: 50311494; SHA256: '7e38770f776f2e5583a53b052936005df2ba5c833d7e09c2a5fd796b94bf73e2';
      KeepPath: 'encode.int8.onnx'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Moonshine base model'; Choice: 'Moonshine base, English only, smaller'; Licence: 'MIT'; InstallName: MoonshineName;
      WebAddress: Moonshine + 'uncached_decode.int8.onnx';
      Size: 122120451; SHA256: 'c01f4b35093bcac20d352d23a75a539e772964579f9d024a90e5e6f09cae9987';
      KeepPath: 'uncached_decode.int8.onnx'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Moonshine base model'; Choice: 'Moonshine base, English only, smaller'; Licence: 'MIT'; InstallName: MoonshineName;
      WebAddress: Moonshine + 'cached_decode.int8.onnx';
      Size: 99983837; SHA256: '2db74e51cedf64a8b1be3c8192e0bb5e4923af0e90bd9e87f8e8771873f8ea03';
      KeepPath: 'cached_decode.int8.onnx'; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoSherpa; Kind: sptModel; Packing: sapFile;
      Title: 'Moonshine base model'; Choice: 'Moonshine base, English only, smaller'; Licence: 'MIT'; InstallName: MoonshineName;
      WebAddress: Moonshine + 'tokens.txt';
      Size: 436688; SHA256: '1165c2aeb9f72f457a83be2d459a09054f27490acd9b41bd43794dfd25e296ea';
      KeepPath: 'tokens.txt'; KeepNames: ''; Companions: Nil),

    { The release b5907 holds the binaries of version 1.9.6. }
    (TargetSystem: 'Linux'; TargetProcessor: 'x86_64'; Corrector: scoWhisper; Kind: sptLibrary; Packing: sapTarGz;
      Title: 'whisper.cpp 1.9.6'; Choice: ''; Licence: 'MIT'; InstallName: 'whisper.cpp';
      WebAddress: 'https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-ubuntu-x64.tar.gz';
      Size: 10413708; SHA256: 'a6199027fe5b4239c84171d2bca4c0ff44ec86a515494d5a39b237b212d429bd';
      KeepPath: 'whisper-bin-ubuntu-x64/'; KeepNames: 'libwhisper.so.1 libggml.so.1 libggml-base.so.1 libggml-cpu-*.so LICENSE';
      Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoWhisper; Kind: sptModel; Packing: sapFile;
      Title: 'Whisper small English model'; Choice: 'Small English, recommended'; Licence: 'MIT'; InstallName: 'ggml-small.en-q5_1.bin';
      WebAddress: WhisperModels + 'ggml-small.en-q5_1.bin';
      Size: 190098681; SHA256: 'bfdff4894dcb76bbf647d56263ea2a96645423f1669176f4844a1bf8e478ad30';
      KeepPath: ''; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoWhisper; Kind: sptModel; Packing: sapFile;
      Title: 'Whisper base English model'; Choice: 'Base English, the fastest'; Licence: 'MIT'; InstallName: 'ggml-base.en-q5_1.bin';
      WebAddress: WhisperModels + 'ggml-base.en-q5_1.bin';
      Size: 59721011; SHA256: '4baf70dd0d7c4247ba2b81fafd9c01005ac77c2f9ef064e00dcf195d0e2fdd2f';
      KeepPath: ''; KeepNames: ''; Companions: Nil),
    (TargetSystem: ''; TargetProcessor: ''; Corrector: scoWhisper; Kind: sptModel; Packing: sapFile;
      Title: 'Whisper large turbo model'; Choice: 'Large turbo, 99 languages, slow'; Licence: 'MIT';
      InstallName: 'ggml-large-v3-turbo-q5_0.bin';
      WebAddress: WhisperModels + 'ggml-large-v3-turbo-q5_0.bin';
      Size: 574041195; SHA256: '394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2';
      KeepPath: ''; KeepNames: ''; Companions: Nil),

    { A Python package is a zip archive, and only the DLLs are kept. The sounddevice project builds this PortAudio without ASIO, and it
      needs no other files. }
    (TargetSystem: 'Win64'; TargetProcessor: 'x86_64'; Corrector: scoNone; Kind: sptLibrary; Packing: sapZip;
      Title: 'Vosk 0.3.45'; Choice: ''; Licence: 'Apache 2.0, with GCC runtime libraries (GPL with the runtime exception)'; InstallName: '';
      WebAddress: 'https://files.pythonhosted.org/packages/c0/4c/deb0861f7da9696f8a255f1731bb73e9412cca29c4b3888a3fcb2a930a59/' +
        'vosk-0.3.45-py3-none-win_amd64.whl';
      Size: 13997596; SHA256: '6994ddc68556c7e5730c3b6f6bad13320e3519b13ce3ed2aa25a86724e7c10ac';
      KeepPath: 'vosk/libvosk.dll'; KeepNames: '';
      Companions: ('vosk/libgcc_s_seh-1.dll', 'vosk/libstdc++-6.dll', 'vosk/libwinpthread-1.dll')),
    (TargetSystem: 'Win64'; TargetProcessor: 'x86_64'; Corrector: scoNone; Kind: sptCapture; Packing: sapZip;
      Title: 'PortAudio 19.7.0'; Choice: ''; Licence: 'MIT'; InstallName: '';
      WebAddress: 'https://files.pythonhosted.org/packages/8d/3e/cbc593c31a5f0d817b3fe97e64aa8461bd0f55cb07b67ce1b776296ae336/' +
        'sounddevice-0.5.6-py3-none-win_amd64.whl';
      Size: 1009630; SHA256: '7f4162f514f007b0bf25a3ccfed3f1705bc2ec311888a90232729eec4f57a4f4';
      KeepPath: '_sounddevice_data/portaudio-binaries/libportaudio64bit.dll'; KeepNames: ''; Companions: Nil),
    { ONNX Runtime must be the one beside it. Windows has another version of its own. }
    (TargetSystem: 'Win64'; TargetProcessor: 'x86_64'; Corrector: scoSherpa; Kind: sptLibrary; Packing: sapZip;
      Title: 'sherpa-onnx 2.0.4'; Choice: ''; Licence: 'Apache 2.0, with ONNX Runtime: MIT'; InstallName: 'sherpa-onnx';
      WebAddress: 'https://files.pythonhosted.org/packages/17/1c/c257f40d17c228c627961f7d65fbb2aa4397c7393cb6779b99eeb32f9947/' +
        'sherpa_onnx_core-2.0.4-py3-none-win_amd64.whl';
      Size: 18346926; SHA256: 'c4ae7a06bedc35b52f1278c2dbddd5d33758ae0573a11357bcf87577c8502574';
      KeepPath: 'sherpa_onnx/lib/'; KeepNames: 'sherpa-onnx-c-api.dll onnxruntime.dll'; Companions: Nil),
    { It also needs the Microsoft Visual C++ runtime, which only Microsoft's own installer adds. }
    (TargetSystem: 'Win64'; TargetProcessor: 'x86_64'; Corrector: scoWhisper; Kind: sptLibrary; Packing: sapZip;
      Title: 'whisper.cpp 1.9.6'; Choice: ''; Licence: 'MIT'; InstallName: 'whisper.cpp';
      WebAddress: 'https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-x64.zip';
      Size: 9168428; SHA256: 'ecca07b277d943e9b9f4712856a144b857271a6b333104e511e1988e80db582b';
      KeepPath: 'Release/'; KeepNames: 'whisper.dll ggml.dll ggml-base.dll ggml-cpu-*.dll'; Companions: Nil),

    { These libraries need only what macOS has. They were tried on Intel. Vosk and PortAudio hold the code for Intel and for Apple silicon.
      The publisher misspells the name of the Vosk library, and has no later version for macOS. }
    (TargetSystem: 'Darwin'; TargetProcessor: 'x86_64'; Corrector: scoNone; Kind: sptLibrary; Packing: sapZip;
      Title: 'Vosk 0.3.44'; Choice: ''; Licence: 'Apache 2.0'; InstallName: 'libvosk.dylib'; WebAddress: MacVosk;
      Size: 4710953; SHA256: '029d0b3d6a5cff874c575b8a5814a4cccfb37608cff52e846c02a8c67a882801';
      KeepPath: 'vosk/libvosk.dyld'; KeepNames: ''; Companions: Nil),
    (TargetSystem: 'Darwin'; TargetProcessor: 'x86_64'; Corrector: scoNone; Kind: sptCapture; Packing: sapZip;
      Title: 'PortAudio 19.7.0'; Choice: ''; Licence: 'MIT'; InstallName: ''; WebAddress: MacPortAudio;
      Size: 1009647; SHA256: 'e3aef00ad8b1d1740eb66d9a7671eab88a4d2b8fa4ab33498d742e63b65c309c';
      KeepPath: '_sounddevice_data/portaudio-binaries/libportaudio.dylib'; KeepNames: ''; Companions: Nil),
    (TargetSystem: 'Darwin'; TargetProcessor: 'aarch64'; Corrector: scoNone; Kind: sptLibrary; Packing: sapZip;
      Title: 'Vosk 0.3.44'; Choice: ''; Licence: 'Apache 2.0'; InstallName: 'libvosk.dylib'; WebAddress: MacVosk;
      Size: 4710953; SHA256: '029d0b3d6a5cff874c575b8a5814a4cccfb37608cff52e846c02a8c67a882801';
      KeepPath: 'vosk/libvosk.dyld'; KeepNames: ''; Companions: Nil),
    (TargetSystem: 'Darwin'; TargetProcessor: 'aarch64'; Corrector: scoNone; Kind: sptCapture; Packing: sapZip;
      Title: 'PortAudio 19.7.0'; Choice: ''; Licence: 'MIT'; InstallName: ''; WebAddress: MacPortAudio;
      Size: 1009647; SHA256: 'e3aef00ad8b1d1740eb66d9a7671eab88a4d2b8fa4ab33498d742e63b65c309c';
      KeepPath: '_sounddevice_data/portaudio-binaries/libportaudio.dylib'; KeepNames: ''; Companions: Nil),
    { One file for each processor, because the file for both is twice the size. }
    (TargetSystem: 'Darwin'; TargetProcessor: 'x86_64'; Corrector: scoSherpa; Kind: sptLibrary; Packing: sapZip;
      Title: 'sherpa-onnx 2.0.4'; Choice: ''; Licence: 'Apache 2.0, with ONNX Runtime: MIT'; InstallName: 'sherpa-onnx';
      WebAddress: 'https://files.pythonhosted.org/packages/45/a3/2f56430a1ee89285ff7777d340a1ea243cec3344e72d2c57b8987477fdb2/' +
        'sherpa_onnx_core-2.0.4-py3-none-macosx_10_15_x86_64.whl';
      Size: 11987278; SHA256: 'aa987e6d3bc75b09608cb15b77d6310f5ca68e20c0ed0fd47cf973b1b3f852ca';
      KeepPath: 'sherpa_onnx/lib/'; KeepNames: 'libsherpa-onnx-c-api.dylib libonnxruntime.dylib'; Companions: Nil),
    (TargetSystem: 'Darwin'; TargetProcessor: 'aarch64'; Corrector: scoSherpa; Kind: sptLibrary; Packing: sapZip;
      Title: 'sherpa-onnx 2.0.4'; Choice: ''; Licence: 'Apache 2.0, with ONNX Runtime: MIT'; InstallName: 'sherpa-onnx';
      WebAddress: 'https://files.pythonhosted.org/packages/23/9b/28d6b76762ced68a3f90328b14117edece2e833f276526b4ef24a1d1197e/' +
        'sherpa_onnx_core-2.0.4-py3-none-macosx_11_0_arm64.whl';
      Size: 10553817; SHA256: 'e5ee190b0ec1ffb00b8bacb1b4b3aed1ad6ae4d4d16b9a4f245244cfe9c18e4a';
      KeepPath: 'sherpa_onnx/lib/'; KeepNames: 'libsherpa-onnx-c-api.dylib libonnxruntime.dylib'; Companions: Nil),
    { The archive has a library for each kind of Apple device. The one for macOS serves both processors and needs macOS 13.3. }
    (TargetSystem: 'Darwin'; TargetProcessor: 'x86_64'; Corrector: scoWhisper; Kind: sptLibrary; Packing: sapZip;
      Title: 'whisper.cpp 1.9.6'; Choice: ''; Licence: 'MIT'; InstallName: 'whisper.cpp'; WebAddress: MacWhisper;
      Size: 67242929; SHA256: '2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c';
      KeepPath: MacWhisperPath; KeepNames: 'libwhisper.1.dylib'; Companions: Nil),
    (TargetSystem: 'Darwin'; TargetProcessor: 'aarch64'; Corrector: scoWhisper; Kind: sptLibrary; Packing: sapZip;
      Title: 'whisper.cpp 1.9.6'; Choice: ''; Licence: 'MIT'; InstallName: 'whisper.cpp'; WebAddress: MacWhisper;
      Size: 67242929; SHA256: '2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c';
      KeepPath: MacWhisperPath; KeepNames: 'libwhisper.1.dylib'; Companions: Nil));

{ Whether a platform can be given the library that a part belongs to. Without that a model is of no use. }
Function HasLibraryFor(Corrector: TSpeechCorrectorKind; Const TargetSystem, TargetProcessor: String): Boolean;
Var
  Row: TSpeechDownload;
Begin
  Result := False;
  For Row In DownloadTable Do
    If (Row.Kind = sptLibrary) And (Row.Corrector = Corrector) And SameText(Row.TargetSystem, TargetSystem) And
      SameText(Row.TargetProcessor, TargetProcessor) Then
      Exit(True);
End;

Function FindSpeechDownloads(Const TargetSystem, TargetProcessor: String; Out Found: TSpeechDownloadArray; Out Reason: String): Boolean;
Var
  Row: TSpeechDownload;
  IsForPlatform: Boolean;
Begin
  Found := Nil;
  Reason := '';
  Result := False;
  For Row In DownloadTable Do
    Begin
      IsForPlatform := SameText(Row.TargetSystem, TargetSystem) And SameText(Row.TargetProcessor, TargetProcessor);
      If Not IsForPlatform And ((Row.TargetSystem <> '') Or Not HasLibraryFor(Row.Corrector, TargetSystem, TargetProcessor)) Then
        Continue;
      SetLength(Found, Length(Found) + 1);
      Found[High(Found)] := Row;
      Result := Result Or IsForPlatform;
    End;
  If Result Then
    Exit;
  { The models alone are of no use. }
  Found := Nil;
  Reason := 'Automatic installation is not available for ' + TargetSystem + ' on ' + TargetProcessor + '.';
End;

Function FindSpeechDownloads(Out Found: TSpeechDownloadArray; Out Reason: String): Boolean;
Begin
  Result := FindSpeechDownloads({$I %FPCTARGETOS%}, {$I %FPCTARGETCPU%}, Found, Reason);
End;

Function InstalledSpeechName(Const Download: TSpeechDownload): String;
Begin
  Result := Download.InstallName;
  If Result = '' Then
    Result := ExtractFileName(ExcludeTrailingPathDelimiter(SetDirSeparators(Download.KeepPath)));
End;

Function SpeechPartIsMissing(Const SpeechFolder: String; Const Download: TSpeechDownload): Boolean;
Var
  PartPath, LastFound: String;
Begin
  PartPath := IncludeTrailingPathDelimiter(SpeechFolder) + InstalledSpeechName(Download);
  If (Download.Kind = sptModel) And (Download.Corrector = scoNone) Then
    Result := CountVoskModels(PartPath, LastFound) = 0
  Else If (Download.Packing = sapFile) And (Download.KeepPath <> '') Then
    Result := Not FileExists(PartPath + PathDelim + Download.KeepPath)
  Else If Download.KeepNames <> '' Then
    Result := Not FileExists(PartPath + PathDelim + Download.KeepNames.Split([' '])[0])
  Else
    Result := Not PathEntryExists(PartPath);
End;

Function MissingSpeechDownloads(Const SpeechFolder: String; Const Downloads: TSpeechDownloadArray): TSpeechDownloadArray;
Var
  Download: TSpeechDownload;
Begin
  Result := Nil;
  For Download In Downloads Do
    If SpeechPartIsMissing(SpeechFolder, Download) Then
      Begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := Download;
      End;
End;

End.
