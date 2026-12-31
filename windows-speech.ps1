# Writes the words in a sound file, using the speech recognizer that comes with Windows. Works offline.
param([Parameter(Mandatory)][string]$Path)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Speech
$voice = [Speech.Recognition.SpeechRecognitionEngine]::InstalledRecognizers() | Where-Object { $_.Culture.Name -like 'en*' } | Select-Object -First 1
if (-not $voice) { exit 2 } # an English speech pack is not installed
$engine = New-Object Speech.Recognition.SpeechRecognitionEngine $voice
$engine.LoadGrammar((New-Object Speech.Recognition.DictationGrammar))
$engine.SetInputToWaveFile($Path)
# Nothing heard gives null, which can be a pause; the end of the file throws.
try { foreach ($part in 1..60) { $heard = $engine.Recognize(); if ($heard) { $heard.Text } } } catch [InvalidOperationException] {}
