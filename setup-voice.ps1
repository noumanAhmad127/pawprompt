# Downloads what voice chat needs, once: whisper.cpp from its GitHub releases, and its small speech model.
# powershell -ExecutionPolicy RemoteSigned -File setup-voice.ps1 [folder]
param([string]$To = "$env:USERPROFILE\.claude\pet-voice")
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue' # drawing the progress bar makes downloads many times slower
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.IO.Compression.FileSystem

$work = "$To\download"
function Get-Checked($url, $name, $hash) {
  Invoke-WebRequest $url -OutFile "$work\$name" -UseBasicParsing
  # Nothing is unpacked or run unless it is exactly the file this version was tested with.
  if ((Get-FileHash "$work\$name" -Algorithm SHA256).Hash -ne $hash) { throw "$name is not the expected file. Nothing was installed." }
}
if (Test-Path $work) { Remove-Item $work -Recurse -Force } # an earlier download that was cut off
New-Item $work, "$To\bin" -ItemType Directory -Force | Out-Null
try {
  Get-Checked 'https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-x64.zip' 'whisper.zip' 'ecca07b277d943e9b9f4712856a144b857271a6b333104e511e1988e80db582b'
  Get-Checked 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin' 'model.bin' 'ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb'
  $zip = [IO.Compression.ZipFile]::OpenRead("$work\whisper.zip")
  try {
    foreach ($file in $zip.Entries) {
      if ($file.Name -match '^(whisper-cli\.exe|whisper\.dll|ggml.*\.dll)$') { [IO.Compression.ZipFileExtensions]::ExtractToFile($file, "$To\bin\$($file.Name)", $true) }
    }
  } finally { $zip.Dispose() }
  Move-Item "$work\model.bin" "$To\model.bin" -Force # last, as its presence means the setup is complete
  'Voice chat is ready.'
} finally { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
