# The floating pet: one always-on-top window for every session that writes to PET_DIR.
$ErrorActionPreference = 'Stop'
$dir = $env:PET_DIR
$mutex = New-Object Threading.Mutex($false, 'Local\claude-pet')
# Waits a moment, as the last pet may still be closing. One that was killed leaves the lock to us.
try { if (-not $mutex.WaitOne(2000)) { exit } } catch [Threading.AbandonedMutexException] {}

Add-Type -AssemblyName PresentationFramework
Add-Type -Name Native -Namespace Pet -MemberDefinition @'
[DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
[DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
[StructLayout(LayoutKind.Sequential)] public struct Spot { public int X; public int Y; }
[DllImport("user32.dll")] public static extern bool GetCursorPos(out Spot p);
[DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, int flags, IntPtr extra);
// Windows + H, the only way to start Windows' voice typing. It types into the box that has the focus.
public static void StartVoiceTyping() { keybd_event(0x5B, 0, 1, IntPtr.Zero); keybd_event(0x48, 0, 0, IntPtr.Zero); keybd_event(0x48, 0, 2, IntPtr.Zero); keybd_event(0x5B, 0, 3, IntPtr.Zero); }

// The microphone Windows listens through: its name, and whether it is muted. Reads only.
// Every slot before the ones used is listed in the order of mmdeviceapi.h and endpointvolume.h: a wrong slot calls something else.
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class Devices {}
[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] interface IDevices { void EnumAudioEndpoints(); void GetDefaultAudioEndpoint(int flow, int role, out IDevice d); }
[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] interface IDevice { void Activate(ref Guid id, int context, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o); void OpenPropertyStore(int access, out IStore s); }
[ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] interface IStore { void GetCount(); void GetAt(); void GetValue(ref Key k, out Value v); }
[StructLayout(LayoutKind.Sequential)] struct Key { public Guid Set; public int Id; }
[StructLayout(LayoutKind.Sequential)] struct Value { public long Kind; public IntPtr Text; public IntPtr Rest; }
[ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] interface IVolume {
  void RegisterControlChangeNotify(); void UnregisterControlChangeNotify(); void GetChannelCount();
  void SetMasterVolumeLevel(); void SetMasterVolumeLevelScalar(); void GetMasterVolumeLevel(); void GetMasterVolumeLevelScalar();
  void SetChannelVolumeLevel(); void SetChannelVolumeLevelScalar(); void GetChannelVolumeLevel(); void GetChannelVolumeLevelScalar();
  void SetMute(); void GetMute(out int muted); }
public static string MicName; public static bool MicMuted;
public static void ReadMic() {
  IDevice d; ((IDevices)new Devices()).GetDefaultAudioEndpoint(1, 0, out d);
  IStore s; d.OpenPropertyStore(0, out s);
  Key k = new Key(); k.Set = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"); k.Id = 14;
  Value v; s.GetValue(ref k, out v); MicName = Marshal.PtrToStringUni(v.Text);
  Guid g = new Guid("5CDF2C82-841E-4546-9722-0CF74078229A"); object o; d.Activate(ref g, 23, IntPtr.Zero, out o);
  int m; ((IVolume)o).GetMute(out m); MicMuted = m != 0;
}

// Records from that microphone into memory, in pieces of a tenth of a second, until the speaker goes quiet.
public class Recorder {
  [StructLayout(LayoutKind.Sequential, Pack = 1)] struct Format { public short Tag, Channels; public int Rate, BytesPerSecond; public short Align, Bits, Extra; }
  [StructLayout(LayoutKind.Sequential)] struct Header { public IntPtr Data; public int Length, Got; public IntPtr User; public int Flags, Loops; public IntPtr Next, Reserved; }
  [DllImport("winmm.dll")] static extern int waveInOpen(out IntPtr h, int id, ref Format f, IntPtr callback, IntPtr instance, int flags);
  [DllImport("winmm.dll")] static extern int waveInPrepareHeader(IntPtr h, IntPtr header, int size);
  [DllImport("winmm.dll")] static extern int waveInUnprepareHeader(IntPtr h, IntPtr header, int size);
  [DllImport("winmm.dll")] static extern int waveInAddBuffer(IntPtr h, IntPtr header, int size);
  [DllImport("winmm.dll")] static extern int waveInStart(IntPtr h);
  [DllImport("winmm.dll")] static extern int waveInReset(IntPtr h);
  [DllImport("winmm.dll")] static extern int waveInClose(IntPtr h);
  const int Piece = 3200, Pieces = 280; // 16,000 samples a second, 28 seconds at most: Whisper hears 30 at a time
  static readonly int Size = Marshal.SizeOf(typeof(Header));
  IntPtr h, headers, data; int next;
  double[] recent = new double[30]; double loudest = -100; int spoken, quiet, run, heardFrom = -1; bool over;
  public readonly System.IO.MemoryStream Sound = new System.IO.MemoryStream();
  public int Spoken { get { return spoken; } }
  public int Quiet { get { return quiet; } }
  public bool Heard { get { return spoken >= 2; } }
  public void Finish() { over = true; }
  public bool Done { get { return over || next == Pieces || (Heard ? quiet >= 12 : next >= 100); } } // 1.2 s quiet after words, or 10 s without any
  public int Start() {
    Format f = new Format(); f.Tag = 1; f.Channels = 1; f.Rate = 16000; f.BytesPerSecond = 32000; f.Align = 2; f.Bits = 16;
    int error = waveInOpen(out h, -1, ref f, IntPtr.Zero, IntPtr.Zero, 0);
    if (error != 0) { h = IntPtr.Zero; return error; }
    headers = Marshal.AllocHGlobal(Size * Pieces); data = Marshal.AllocHGlobal(Piece * Pieces);
    for (int i = 0; i < Pieces; i++) {
      Header x = new Header(); x.Data = data + i * Piece; x.Length = Piece;
      Marshal.StructureToPtr(x, headers + i * Size, false);
      waveInPrepareHeader(h, headers + i * Size, Size); waveInAddBuffer(h, headers + i * Size, Size);
    }
    return waveInStart(h);
  }
  public void Read() {
    while (h != IntPtr.Zero && next < Pieces) {
      Header x = (Header)Marshal.PtrToStructure(headers + next * Size, typeof(Header));
      if ((x.Flags & 1) == 0) return; // not full yet
      byte[] b = new byte[x.Got]; Marshal.Copy(x.Data, b, 0, x.Got);
      Add(b);
    }
  }
  // Speech is what stands out from the room, whose noise is the quietest moment of the last 3 seconds, and is not far below the voice so far.
  public void Add(byte[] b) {
    double sum = 0; for (int i = 0; i + 1 < b.Length; i += 2) { double v = BitConverter.ToInt16(b, i) / 32768.0; sum += v * v; }
    double level = 10 * Math.Log10(sum / Math.Max(1, b.Length / 2) + 1e-12);
    if (heardFrom < 0 && level > -80) heardFrom = next; // a microphone can give pure silence while it starts
    if (heardFrom >= 0) recent[(next - heardFrom) % 30] = Math.Max(level, -75);
    double floor = 0; for (int i = 0; i < Math.Min(30, next - heardFrom + 1) && heardFrom >= 0; i++) floor = Math.Min(floor, recent[i]);
    loudest = Math.Max(loudest - 0.3, level);
    // Going on talking soon undoes the quiet so far. A key or a click hardly does.
    if (level > Math.Max(floor + 8, loudest - 20)) { if (++run > 1) { spoken++; quiet = Math.Max(0, quiet - 4); } } else { run = 0; quiet++; }
    Sound.Write(b, 0, b.Length); next++;
  }
  public void Stop() {
    if (h == IntPtr.Zero) return;
    waveInReset(h);
    for (int i = 0; i < Pieces; i++) waveInUnprepareHeader(h, headers + i * Size, Size);
    waveInClose(h); h = IntPtr.Zero;
    Marshal.FreeHGlobal(headers); Marshal.FreeHGlobal(data);
  }
}
'@

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
  Title="Pawprompt" Width="240" Height="222" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
  Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize" Focusable="True">
  <StackPanel VerticalAlignment="Bottom">
    <Border x:Name="Bubble" Background="#F51B2145" CornerRadius="10" Padding="10,7" Margin="4,0,4,12" HorizontalAlignment="Center">
      <StackPanel>
        <TextBlock x:Name="Heading" Foreground="#FFF5F2EC" FontFamily="Segoe UI" FontSize="12" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
        <StackPanel Orientation="Horizontal" Margin="0,3,0,0">
          <Ellipse x:Name="Dot" Width="7" Height="7" Margin="0,1,6,0" VerticalAlignment="Center"/>
          <TextBlock x:Name="Status" Foreground="#FFC3C8E6" FontFamily="Segoe UI" FontSize="11" MaxWidth="205" MaxHeight="31" TextTrimming="CharacterEllipsis"/>
        </StackPanel>
      </StackPanel>
    </Border>
    <Grid x:Name="Pet" Height="78" HorizontalAlignment="Center" Margin="0,0,0,4" Cursor="Hand">
      <Grid.RenderTransform><TranslateTransform x:Name="Hop"/></Grid.RenderTransform>
      <Canvas x:Name="Body" Width="96"/>
      <Canvas x:Name="Eyes" Width="96"/>
      <Image x:Name="Sprite" Width="126" Height="136.5" Visibility="Collapsed" RenderOptions.BitmapScalingMode="HighQuality"/>
    </Grid>
  </StackPanel>
</Window>
'@
$win = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $xaml))
$bubble, $heading, $dot, $status, $grid, $hop, $body, $eyes, $sprite = 'Bubble', 'Heading', 'Dot', 'Status', 'Pet', 'Hop', 'Body', 'Eyes', 'Sprite' |
  ForEach-Object { $win.FindName($_) }

function Add-Pixel($canvas, $x, $y, $color) {
  $r = New-Object Windows.Shapes.Rectangle
  $r.Width = 6.3; $r.Height = 6.3 # a little over 6, so no seam shows between pixels
  $r.Fill = $color
  [Windows.Controls.Canvas]::SetLeft($r, $x * 6)
  [Windows.Controls.Canvas]::SetTop($r, $y * 6)
  [void]$canvas.Children.Add($r)
}

# A tool window shows on every virtual desktop and stays out of Alt+Tab.
$everywhere = {
  $h = (New-Object Windows.Interop.WindowInteropHelper $this).Handle
  [void][Pet.Native]::SetWindowLong($h, -20, [Pet.Native]::GetWindowLong($h, -20) -bor 0x80)
}
$win.Add_SourceInitialized($everywhere)

$colors = @{ O = '#FF3B2A4A'; B = '#FF9B7BD4'; W = '#FFE9DEFA'; P = '#FFF2A0B5' }
$art = @(
  '..OO........OO..'
  '.OPBO......OBPO.'
  '.OBBBOOOOOOBBBO.'
  '.OBBBBBBBBBBBBO.'
  'OBBBBBBBBBBBBBBO'
  'OBBBBBBBBBBBBBBO'
  'OBBBBBBBBBBBBBBO'
  'OBPPBBBOOBBBPPBO'
  'OBBBBBBBBBBBBBBO'
  '.OBBWWWWWWWWBBO.'
  '.OBBWWWWWWWWBBO.'
  '..OOBBOOOOBBOO..'
  '...OOO....OOO...'
)
for ($y = 0; $y -lt $art.Count; $y++) {
  for ($x = 0; $x -lt 16; $x++) {
    $c = [string]$art[$y][$x]
    if ($c -ne '.') { Add-Pixel $body $x $y $colors[$c] }
  }
}

# Each eye as x,y pairs for the left one; the right one is its mirror.
$eyeShapes = @{
  open  = (4, 5), (4, 6)
  left  = (3, 5), (3, 6)
  shut  = (3, 6), (4, 6)
  happy = (3, 6), (4, 5), (5, 6)
  cross = (3, 4), (5, 4), (4, 5), (3, 6), (5, 6)
}
$script:eye = ''
function Set-Eyes($name) {
  if ($script:eye -eq $name) { return }
  $script:eye = $name
  $eyes.Children.Clear()
  foreach ($p in $eyeShapes[$name]) {
    Add-Pixel $eyes $p[0] $p[1] $colors.O
    # A sideways look moves both eyes the same way; every other shape mirrors.
    $right = if ($name -eq 'left') { $p[0] + 7 } else { 15 - $p[0] }
    Add-Pixel $eyes $right $p[1] $colors.O
  }
}

$looks = @{ # in order of who gets the pet when several sessions are busy
  needs   = @{ rank = 0; text = 'Needs input'; color = '#FFFFB74A' }
  blocked = @{ rank = 1; text = 'Blocked'; color = '#FFFF6B6B' }
  ready   = @{ rank = 2; text = 'Ready'; color = '#FF5FD08A' }
  running = @{ rank = 3; text = 'Running'; color = '#FF6BB2FF' }
  idle    = @{ rank = 4; text = 'Idle'; color = '#FF999999' }
}

# Custom pets use Codex's format: pet.json beside an 8 x 9 sheet of 192 x 208 cells.
# Each state has a row, and each of its frames a time in milliseconds.
$rows = @{
  idle    = @{ row = 0; ms = 280, 110, 110, 140, 140, 320 }
  blocked = @{ row = 5; ms = 140, 140, 140, 140, 140, 140, 140, 240 }
  needs   = @{ row = 6; ms = 150, 150, 150, 150, 150, 260 }
  running = @{ row = 7; ms = 120, 120, 120, 120, 120, 220 }
  ready   = @{ row = 8; ms = 150, 150, 150, 150, 150, 280 }
  right   = @{ row = 1; ms = 120, 120, 120, 120, 120, 120, 120, 220 }
  left    = @{ row = 2; ms = 120, 120, 120, 120, 120, 120, 120, 220 }
  wave    = @{ row = 3; ms = 140, 140, 140, 280 }
  jump    = @{ row = 4; ms = 140, 140, 140, 140, 280 }
}
$ownPets = "$env:USERPROFILE\.claude\pets"
$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { "$env:USERPROFILE\.codex" }

$script:pet = 'cat'      # 'cat' is the built-in one; any other pet is its folder's path
$script:sheet = $null
$script:pose = ''
$script:frame = 0
$script:notice = $null
$script:once = $null     # a row to play through one time, such as wave or jump
# What an idle pet passes the time with, in turn: a row of its sheet and how many times to play it.
$pastimes = ('running', 5), ('jump', 2), ('running', 3), ('wave', 2)
$script:turn = 0
$script:plays = 0        # how many are left of a pastime; none means nothing is being passed
$script:nextPastime = (Get-Date).AddSeconds(3)
$script:dragging = $false
$script:course = $null  # right or left, while dragged
$script:lastLeft = 0

function Set-Pet($choice) {
  $script:pet = $choice; $script:sheet = $null; $script:pose = ''; $script:notice = $null
  if ($choice -ne 'cat') {
    $why = 'Cannot read its pet.json or image'
    try {
      $json = Get-Content -LiteralPath "$choice\pet.json" -Raw -Encoding UTF8 | ConvertFrom-Json
      # Only the file name counts, so a pet.json cannot point outside its own folder.
      $stream = [IO.File]::OpenRead((Join-Path $choice (Split-Path $json.spritesheetPath -Leaf)))
      try { $image = [Windows.Media.Imaging.BitmapFrame]::Create($stream, 'None', 'OnLoad') } finally { $stream.Close() }
      if ($image.PixelWidth -ne 1536 -or $image.PixelHeight -ne 1872) {
        $why = "Sheet is $($image.PixelWidth)x$($image.PixelHeight), not 1536x1872"
        throw $why
      }
      $script:sheet = $image
      $script:once = 'wave'; $script:plays = 0
    } catch { $script:notice = @{ head = "Can't load $(Split-Path $choice -Leaf)"; why = $why; until = (Get-Date).AddSeconds(10) } }
  }
  $custom = [bool]$script:sheet
  $sprite.Visibility = if ($custom) { 'Visible' } else { 'Collapsed' }
  $body.Visibility = $eyes.Visibility = if ($custom) { 'Collapsed' } else { 'Visible' }
  $grid.Height = if ($custom) { 136.5 } else { 78 }
  $hop.Y = 0
  $timer.Interval = [TimeSpan]::FromMilliseconds(140)
}

# /pet <name> and the menu both choose by writing this file.
function Read-Choice {
  $want = 'cat'
  if (Test-Path "$dir\pet") {
    try { $want = (Get-Content "$dir\pet" -Raw -Encoding UTF8).Trim() } catch { return } # mid-write
  }
  # An update moves the plugin to a new folder, and the pets it ships with move along.
  if ($want -ne 'cat' -and -not (Test-Path -LiteralPath $want)) {
    $moved = "$PSScriptRoot\pets\$(Split-Path $want -Leaf)"
    if (Test-Path -LiteralPath $moved) { $want = $moved }
  }
  if ($want -ne $script:pet) { Set-Pet $want }
}

function Reset-Position {
  $area = [Windows.SystemParameters]::WorkArea
  $win.Left = $area.Right - $win.Width - 16
  $win.Top = $area.Bottom - $win.Height
}
function Save-Position { "$([int]$win.Left),$([int]$win.Top)" | Set-Content "$dir\position" }
Reset-Position
try {
  $left, $top = (Get-Content "$dir\position").Split(',') | ForEach-Object { [int]$_ }
  $s = [Windows.SystemParameters]
  # A monitor may be gone since the position was saved.
  if ($left -ge $s::VirtualScreenLeft -and $left -le $s::VirtualScreenLeft + $s::VirtualScreenWidth - $win.Width -and
      $top -ge $s::VirtualScreenTop -and $top -le $s::VirtualScreenTop + $s::VirtualScreenHeight - $win.Height) {
    $win.Left = $left; $win.Top = $top
  }
} catch {}

$script:seen = @{}   # session file -> the finished turn a click has dismissed
$script:known = @{}  # session file -> its last readable state
$script:current = $null
$script:tick = 0
$script:live = @()

function Read-Sessions {
  $live = @()
  foreach ($f in Get-ChildItem $dir -Filter *.json) {
    $age = ([DateTime]::UtcNow - $f.LastWriteTimeUtc).TotalSeconds
    if ($age -gt 86400) { Remove-Item $f.FullName -ErrorAction SilentlyContinue }
    if ($age -gt 35) { continue }
    # Mid-write the file can be empty or locked: keep what it last said.
    try {
      $read = Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
      if ($read) { $script:known[$f.Name] = $read }
    } catch {}
    $s = $script:known[$f.Name]
    if (-not $s) { continue }
    $state = [string]$s.status
    if (-not $looks.ContainsKey($state)) { continue }
    if ($state -in 'ready', 'blocked' -and $script:seen[$f.Name] -eq $s.at) { $state = 'idle' }
    # The pet cheers a finished turn for about 3 seconds. The panel goes on saying Ready until it is opened.
    $shown = if ($state -eq 'ready' -and [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - $s.at -gt 2600) { 'idle' } else { $state }
    $live += [pscustomobject]@{ file = $f.Name; state = $state; shown = $shown; title = $(if ($s.title) { $s.title } elseif ($s.folder) { $s.folder } else { 'New session' }); detail = $s.detail; at = $s.at; folder = $s.folder; link = $s.link; active = $s.active; unsent = $s.unsent; rank = $looks[$shown].rank }
  }
  $script:live = @($live | Sort-Object active -Descending)
  Update-Panel
  $script:current = $live | Sort-Object rank, @{ e = 'at'; Descending = $true } | Select-Object -First 1
  if ($panel.IsVisible) { $bubble.Visibility = 'Hidden'; return } # the panel says it all
  $status.TextWrapping = 'NoWrap'
  if ($script:voice) {
    $heading.Text = if ($script:heard) { $script:heard } else { 'Voice chat' }
    $status.Text = $win.Title = $voiceLines[$script:voice]
    $dot.Fill = $looks.ready.color
    $bubble.Visibility = 'Visible'
    return
  }
  if ($script:notice -and (Get-Date) -lt $script:notice.until) {
    $heading.Text = $script:notice.head
    $status.Text = $win.Title = $script:notice.why
    $status.TextWrapping = 'Wrap'
    $dot.Fill = $looks.blocked.color
    $bubble.Visibility = 'Visible'
    return
  }
  if (-not $script:current -or $script:current.shown -eq 'idle') { $bubble.Visibility = 'Hidden'; $win.Title = 'Pawprompt: idle'; return }

  $look = $looks[$script:current.shown]
  $line = $look.text
  if ($script:current.shown -eq 'running' -and $script:current.detail) { $line += ': ' + $script:current.detail }
  $more = @($live | Where-Object shown -ne 'idle').Count - 1
  if ($more -gt 0) { $line = "+$more more | $line" }
  $heading.Text = $script:current.title
  $status.Text = $line
  $dot.Fill = $look.color
  $bubble.Visibility = 'Visible'
  $win.Title = "Pawprompt: $($look.text)"
}

# ---------- the panel that opens on hover ----------
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
  Title="Pawprompt panel" Width="212" SizeToContent="Height" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
  Topmost="True" ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize" FontFamily="Segoe UI" FontSize="12" Foreground="#FFF3F4FC">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="#FFF3F4FC"/><Setter Property="Background" Value="Transparent"/><Setter Property="Padding" Value="8,4"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border Background="{TemplateBinding Background}" CornerRadius="7">
          <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="7" Padding="{TemplateBinding Padding}"><ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/></Border>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="#26FFFFFF"/></Trigger>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="#FFF3F4FC"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
  </Window.Resources>
  <Border Background="#F51B2145" CornerRadius="12" Padding="5">
    <StackPanel>
      <ScrollViewer MaxHeight="104" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="List"/></ScrollViewer>
      <TextBlock x:Name="Note" Foreground="#FFC3C8E6" FontSize="11" TextWrapping="Wrap" TextTrimming="CharacterEllipsis" MaxHeight="31" Margin="9,3,9,2" Visibility="Collapsed" AutomationProperties.LiveSetting="Polite"/>
      <TextBox x:Name="Box" Visibility="Collapsed" Margin="4,4,4,1" Padding="5,4" MaxHeight="90" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" Background="#FF2A3160" Foreground="#FFF3F4FC" CaretBrush="#FFF3F4FC" BorderBrush="#FF8890C8" AutomationProperties.Name="Your message"/>
      <DockPanel Margin="0,5,0,0">
        <Button x:Name="Mic" Background="#FFF58430" Foreground="#FF1B2145" AutomationProperties.Name="Start voice chat">
          <StackPanel Orientation="Horizontal"><TextBlock x:Name="MicIcon" Text="&#xE720;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,6,0"/><TextBlock x:Name="MicText" Text="Talk" FontWeight="SemiBold"/></StackPanel>
        </Button>
        <Button x:Name="New" HorizontalAlignment="Right">
          <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE710;" FontFamily="Segoe MDL2 Assets" FontSize="10" VerticalAlignment="Center" Margin="0,1,6,0"/><TextBlock Text="New session"/></StackPanel>
        </Button>
      </DockPanel>
    </StackPanel>
  </Border>
</Window>
'@
$panel = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $xaml))
$panel.Add_SourceInitialized($everywhere)
$pNew, $pList, $pMic, $pMicIcon, $pMicText, $pNote, $pBox = 'New', 'List', 'Mic', 'MicIcon', 'MicText', 'Note', 'Box' | ForEach-Object { $panel.FindName($_) }
$script:chosen = $null  # the session last opened or talked to from here
$script:chosenAt = 0
$script:drawn = ''
$script:rest = $false   # after a click or a drag, the panel stays shut until the pointer has left

function Select-Session($file) { $script:chosen = $file; $script:chosenAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
# The current session: the one used last, here or in the app. A voice chat stays with the one it began in.
function Get-Target {
  $latest = $script:live | Select-Object -First 1
  $picked = $script:live | Where-Object file -eq $script:chosen | Select-Object -First 1
  if ($picked -and ($script:voice -or $latest.active -le $script:chosenAt)) { $picked } else { $latest }
}
function Set-Note($text) { $pNote.Text = $text; $pNote.Visibility = if ($text) { 'Visible' } else { 'Collapsed' } }
function Hide-Panel { $watch.Stop(); $panel.Hide() }
function Open-Link($link) { Hide-Panel; Start-Process $link }
function Open-Session($s) {
  if ($s) {
    Select-Session $s.file
    $script:seen[$s.file] = $s.at # opening it is seeing what it finished
  }
  # A terminal session has no link. The bare one brings the app forward as it is.
  Open-Link $(if ($s.link) { [string]$s.link } else { 'claude://' })
  Read-Sessions
}

function Update-Panel {
  $target = Get-Target
  # Redrawn only when something changed, so a press is not lost to a redraw.
  $now = ($script:live | ForEach-Object { "$($_.file)|$($_.state)|$($_.title)" }) -join ';'
  $now += "#$($target.file)"
  if ($now -eq $script:drawn) { return }
  $script:drawn = $now
  $pList.Children.Clear()
  foreach ($s in $script:live) {
    $look = $looks[$s.state]
    $line = New-Object Windows.Controls.DockPanel
    if ($s.state -ne 'idle') {
      $word = New-Object Windows.Controls.TextBlock
      $word.Text = $look.text; $word.Foreground = $look.color; $word.FontSize = 11; $word.Margin = '8,0,0,0'; $word.VerticalAlignment = 'Center'
      [Windows.Controls.DockPanel]::SetDock($word, 'Right')
      [void]$line.Children.Add($word)
    }
    $name = New-Object Windows.Controls.TextBlock
    $name.Text = $s.title; $name.TextTrimming = 'CharacterEllipsis'
    [void]$line.Children.Add($name)
    $row = New-Object Windows.Controls.Button
    $row.Content = $line; $row.Tag = $s.file; $row.HorizontalContentAlignment = 'Stretch'
    if ($s.file -eq $target.file) { $row.Background = '#1FFFFFFF'; $name.FontWeight = 'SemiBold' }
    [Windows.Automation.AutomationProperties]::SetName($row, "Open $($s.title), $($look.text)")
    $row.Add_Click({ $file = $this.Tag; Open-Session ($script:live | Where-Object file -eq $file | Select-Object -First 1) })
    [void]$pList.Children.Add($row)
  }
  if (-not $target) {
    $none = New-Object Windows.Controls.TextBlock
    $none.Text = 'No open sessions'; $none.Foreground = '#FFC3C8E6'; $none.Margin = '9,5,9,4'
    [void]$pList.Children.Add($none)
  }
  $pMic.IsEnabled = [bool]$target
}

# Right on top of the pet's head, so the pointer never crosses a gap on its way there.
function Move-Panel {
  $s = [Windows.SystemParameters]
  $middle = $win.Left + $win.Width / 2 - $panel.Width / 2
  $panel.Left = [Math]::Max($s::VirtualScreenLeft + 4, [Math]::Min($middle, $s::VirtualScreenLeft + $s::VirtualScreenWidth - $panel.Width - 4))
  $above = $win.Top + $win.Height - $grid.Height - $panel.ActualHeight - 2
  $panel.Top = if ($above -ge $s::VirtualScreenTop) { $above } else { $win.Top + $win.Height - 4 }
}
function Show-Panel {
  if ($panel.IsVisible -or $script:rest -or $script:dragging) { return }
  $bubble.Visibility = 'Hidden'
  $panel.Left = -9999; $panel.Show(); $panel.UpdateLayout() # off screen first, to learn its height
  Move-Panel
  $watch.Start()
}
# On the pet's body or the panel. Measured, as the see-through parts of a window report no pointer.
function Test-Hover {
  $at = New-Object Pet.Native+Spot
  if (-not [Pet.Native]::GetCursorPos([ref]$at)) { return $false } # the lock screen has no pointer
  $p = $win.PointFromScreen((New-Object Windows.Point $at.X, $at.Y))
  $side = if ($script:sheet) { 14 } else { 0 } # a sheet's cells have empty sides
  if ([Math]::Abs($p.X - $win.Width / 2) -le $grid.ActualWidth / 2 - $side -and $p.Y -ge $win.Height - $grid.Height - 4 -and $p.Y -le $win.Height) { return $true }
  if (-not $panel.IsVisible) { return $false }
  $x = $p.X + $win.Left - $panel.Left; $y = $p.Y + $win.Top - $panel.Top
  $x -ge 0 -and $x -le $panel.ActualWidth -and $y -ge 0 -and $y -le $panel.ActualHeight
}
$watch = New-Object Windows.Threading.DispatcherTimer ([Windows.Threading.DispatcherPriority]::Input)
$watch.Interval = [TimeSpan]::FromMilliseconds(30)
$watch.Add_Tick({ if ($script:voice -ne 'type' -and -not (Test-Hover)) { Hide-Panel } }) # shutting it would end the typing
$panel.Add_SizeChanged({ if ($panel.Left -gt -9999) { Move-Panel } })
$panel.Add_KeyDown({ if ($_.Key -eq 'Escape') { if ($script:voice -eq 'type') { Stop-Voice '' }; $script:rest = $true; Hide-Panel } })
$pNew.Add_Click({ Open-Link 'claude://code/new' })

function Send-Text($text) {
  $script:sentAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  $path = "$dir\$($script:chosen -replace 'json$', 'say')"
  # Written whole, then moved into place: the session must not read half of it. No BOM, which JSON refuses.
  [IO.File]::WriteAllText("$path.part", (@{ text = $text; at = $script:sentAt } | ConvertTo-Json))
  Move-Item -LiteralPath "$path.part" $path -Force
}

# ---------- talking to a session: listen, send ----------
$voiceLines = @{ setup = 'Downloading voice chat (200 MB)...'; type = 'Speak now. It sends when you pause.'; listen = ''; think = 'Working out what you said...'; wait = 'Sent to Claude.' }
$script:voice = $null   # one of the keys above, or none
$script:recorder = $null
$script:whisper = $null # the program turning the recording into words
$script:plain = $false  # use the recognizer that comes with Windows, which is less accurate
$script:setup = $null   # the one-time download of that program
$script:caught = 0       # how much speech that program was given
$script:words = $null   # what it writes
$script:heard = ''      # what was last said to the pet
$script:backup = $false   # that gave nothing last time, so the next chat uses the speech to text below
$script:typedAt = Get-Date # when the box last changed
$script:called = $false   # whether voice typing was started
$script:away = 0          # for how many looks in a row the box was without the focus
# The backup runs on this PC (whisper.cpp), so nothing said to it leaves it.
$voiceHome = "$env:USERPROFILE\.claude\pet-voice"
$recording = "$dir\voice.wav"

function Set-Voice($step) {
  $script:voice = $step
  $pMicText.Text = if ($step) { 'Stop' } else { 'Talk' }
  $pMicIcon.Text = [string][char]$(if ($step) { 0xE71A } else { 0xE720 })
  [Windows.Automation.AutomationProperties]::SetName($pMic, $(if ($step) { 'Stop voice chat' } else { 'Start voice chat' }))
  Set-Note $(if ($step) { $voiceLines[$step] })
  $pBox.Visibility = if ($step -eq 'type') { 'Visible' } else { 'Collapsed' }
}
function Show-Send {
  if ($pMicText.Text -eq 'Send') { return }
  $pMicText.Text = 'Send'; $pMicIcon.Text = [string][char]0xE724; [Windows.Automation.AutomationProperties]::SetName($pMic, 'Send what you said')
}
function Stop-Words {
  if ($script:whisper) { try { $script:whisper.Kill(); [void]$script:whisper.WaitForExit(500) } catch {}; $script:whisper = $null }
}
function Stop-Voice($why) {
  if ($script:recorder) { $script:recorder.Stop(); $script:recorder = $null } # switches the microphone off
  if ($script:setup) { try { $script:setup.Kill() } catch {}; $script:setup = $null }
  Stop-Words
  Remove-Item $recording -ErrorAction SilentlyContinue
  $script:heard = ''
  Set-Voice $null
  # The panel may be shut by now, so the bubble says why too.
  Set-Note $why
  if ($why) { $script:notice = @{ head = 'Voice chat is off'; why = $why; until = (Get-Date).AddSeconds(12) } }
}
# Windows listens through its default microphone, which is not always the one being spoken into.
function Test-Mic {
  try { [Pet.Native]::ReadMic() } catch { Stop-Voice 'Windows has no microphone. Connect one, then press Talk.'; return $false }
  $script:mic = [Pet.Native]::MicName -replace ' (on .+|\(.+)$', ''
  $voiceLines.listen = "Listening on $($script:mic)..."
  if (-not [Pet.Native]::MicMuted) { return $true }
  Stop-Voice "$($script:mic) is muted. Unmute it, or pick another, under Input."
  Start-Process 'ms-settings:sound'
  $false
}
# Asks first, as it downloads a program and runs it from then on.
function Start-Setup {
  $ask = "Voice chat turns speech into text on this PC. It needs a one-time download of about 200 MB:`n`n- whisper.cpp, from github.com/ggml-org`n- its small speech model, from huggingface.co`n`nYes: download it now.`nNo: use the speech recognizer that comes with Windows. It needs no download, but gets more words wrong."
  $pick = [string][Windows.MessageBox]::Show($ask, 'Set up voice chat', 'YesNoCancel', 'Question')
  if ($pick -eq 'No') { $script:plain = $true; Start-Chat }
  if ($pick -ne 'Yes') { return }
  $script:setup = Start-Process powershell.exe -WindowStyle Hidden -PassThru -ArgumentList ('-NoProfile -ExecutionPolicy RemoteSigned -File "{0}" "{1}"' -f "$PSScriptRoot\setup-voice.ps1", $voiceHome)
  $null = $script:setup.Handle # keeps the exit code readable
  Set-Voice 'setup'
}
function Start-Listening {
  $script:heard = ''
  $script:recorder = New-Object Pet.Native+Recorder
  $fault = $script:recorder.Start()
  if ($fault) {
    Stop-Voice "Windows would not open the microphone (error $fault). Allow it for desktop apps."
    Start-Process 'ms-settings:privacy-microphone'
  } else { Set-Voice 'listen' }
}
function Start-Whisper($sound) {
  $file = New-Object IO.BinaryWriter ([IO.File]::Create($recording))
  try {
    $file.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $file.Write([int](36 + $sound.Length)); $file.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
    $file.Write(16); $file.Write([int16]1); $file.Write([int16]1); $file.Write(16000); $file.Write(32000); $file.Write([int16]2); $file.Write([int16]16)
    $file.Write([Text.Encoding]::ASCII.GetBytes('data')); $file.Write([int]$sound.Length); $file.Write($sound)
  } finally { $file.Close() }
  Start-Words $sound.Length
}
function Start-Words($bytes) {
  # Looking at only as much time as was recorded makes short messages quicker. 1500 is all 30 seconds.
  $span = [Math]::Min(1500, [Math]::Max(512, [int][Math]::Ceiling(($bytes / 32000 + 2) * 50 / 64) * 64))
  # shortcut: English only, as guessing the language takes over twice as long; give -l another code for more
  $how = New-Object Diagnostics.ProcessStartInfo "$voiceHome\bin\whisper-cli.exe", "-m `"$voiceHome\model.bin`" -f `"$recording`" -l en -t $([Math]::Min(6, [Environment]::ProcessorCount)) -ac $span -bs 1 -bo 1 -nt -np -sns"
  if ($script:plain) { $how = New-Object Diagnostics.ProcessStartInfo 'powershell.exe', "-NoProfile -ExecutionPolicy RemoteSigned -File `"$PSScriptRoot\windows-speech.ps1`" `"$recording`"" }
  $how.UseShellExecute = $false; $how.CreateNoWindow = $true; $how.RedirectStandardOutput = $true; $how.StandardOutputEncoding = [Text.Encoding]::UTF8
  try { $script:whisper = [Diagnostics.Process]::Start($how) }
  catch { if ($script:plain) { throw }; $script:plain = $true; Start-Words $bytes; return } # missing or blocked
  $script:words = $script:whisper.StandardOutput.ReadToEndAsync()
}
function Send-Heard($text) {
  Send-Text $text
  Set-Voice 'wait'
  $script:heard = "You: $text"
  Set-Note $script:heard
}
function Start-Typing {
  Select-Session (Get-Target).file
  if (-not (Test-Mic)) { return }
  $script:called = $false; $script:away = 0
  $pBox.Text = ''
  Set-Voice 'type'
  [void]$panel.Activate(); [void]$pBox.Focus()
  $script:typedAt = Get-Date
}
function Test-Box { $pBox.IsKeyboardFocused } # only true while the panel is the window in use
function Step-Voice {
  if (-not $script:voice) { return }
  if ($script:voice -eq 'setup') {
    if (-not $script:setup.HasExited) { return }
    $fault = $script:setup.ExitCode
    $script:setup = $null
    if ($fault) { Stop-Voice 'The download failed. Check the internet and press Talk.' }
    else { Stop-Voice 'Press Talk and speak.'; $script:backup = $true; $script:notice.head = 'Voice chat is ready' }
    return
  }
  $s = $script:live | Where-Object file -eq $script:chosen | Select-Object -First 1
  if (-not $s) { Stop-Voice 'That session closed.'; return }
  switch ($script:voice) {
    'type' {
      $still = ((Get-Date) - $script:typedAt).TotalSeconds
      if (-not $script:called) {
        if (Test-Box) { $script:called = $true; $script:typedAt = Get-Date; [Pet.Native]::StartVoiceTyping() }
        elseif ($still -gt 1) { Start-Backup } # Windows would not give the box the focus
        return
      }
      $script:away = if (Test-Box) { 0 } else { $script:away + 1 }
      $text = $pBox.Text.Trim()
      if ($text) { if ($still -gt 2 -or $script:away -gt 4) { Send-Heard $text } }
      elseif ($script:away -gt 4) { Stop-Voice 'You moved to another window. Press Talk to try again.' }
      elseif ($still -gt 12) { $script:backup = $true; Stop-Voice 'Windows typed nothing. Press Talk again to use the backup.' }
    }
    'listen' {
      $r = $script:recorder
      $r.Read()
      if ($r.Heard) {
        Show-Send
        # Half a second of quiet is often the end: start on the words now, and start over if more follow.
        if ($r.Spoken -ne $script:caught) { Stop-Words }
        if (-not $script:whisper -and ($r.Quiet -ge 5 -or $r.Done)) { $script:caught = $r.Spoken; Start-Whisper $r.Sound.ToArray() }
      }
      if (-not $r.Done) { return }
      $r.Stop()
      if ($r.Heard) { Set-Voice 'think' }
      else { Stop-Voice "No sound came through $($script:mic). If you use another one, pick it under Input."; Start-Process 'ms-settings:sound' }
    }
    'think' {
      if (-not $script:words.IsCompleted -or -not $script:whisper.WaitForExit(0)) { return }
      $fault = $script:whisper.ExitCode
      $script:whisper = $null
      if ($fault -and -not $script:plain) { $script:plain = $true; Start-Words 0; return } # Windows gets a try at the same words
      Remove-Item $recording -ErrorAction SilentlyContinue
      if ($fault) { Stop-Voice "Speech to text failed (error $fault)."; return }
      # It names sounds that are not speech in brackets, such as [BLANK_AUDIO].
      $heard = ($script:words.Result -replace '\[[^\]]*\]|\([^)]*\)', '' -replace '\s+', ' ').Trim()
      if ($heard -notmatch '\w') { Stop-Voice 'I heard sound but no words. Press Talk to try again.'; return }
      Send-Heard $heard
    }
    # Claude Code can still refuse the words, which shows within a second or two.
    'wait' {
      if ($s.unsent -and $s.at -ge $script:sentAt) { Stop-Voice $s.unsent; $script:notice.head = 'Not sent yet' }
      elseif ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - $script:sentAt -gt 4000) { Stop-Voice '' }
    }
  }
}
$pBox.Add_TextChanged({ $script:typedAt = Get-Date; if ($script:voice -eq 'type' -and $pBox.Text.Trim()) { Show-Send } })
$pBox.Add_PreviewKeyDown({ if ($_.Key -eq 'Return') { $_.Handled = $true; if ($pBox.Text.Trim()) { Send-Heard $pBox.Text.Trim() } } })
function Start-Backup {
  $script:backup = $false
  Set-Voice $null
  if (-not $script:plain -and -not (Test-Path "$voiceHome\model.bin")) { Start-Setup } else { Start-Chat }
}
function Start-Chat {
  Select-Session (Get-Target).file
  try { if (Test-Mic) { Start-Listening } } catch { Stop-Voice 'Voice chat could not start. Try again.' }
}
$script:pressed = Get-Date 0
$pMic.Add_Click({
  # A double-click must not start the chat and stop it again.
  if (((Get-Date) - $script:pressed).TotalMilliseconds -lt 700) { return }
  $script:pressed = Get-Date
  if ($script:voice -eq 'listen' -and $script:recorder.Heard) { $script:recorder.Finish() }
  elseif ($script:voice -eq 'type' -and $pBox.Text.Trim()) { Send-Heard $pBox.Text.Trim() }
  elseif ($script:voice) { Stop-Voice '' }
  # Windows' voice typing is quick but needs the internet.
  elseif ($script:backup -or -not [Net.NetworkInformation.NetworkInterface]::GetIsNetworkAvailable()) { Start-Backup }
  else { try { Start-Typing } catch { Stop-Voice 'Voice chat could not start. Try again.' } }
})

function Update-Pose {
  $state = if ($script:current) { $script:current.shown } else { 'idle' }
  if ($script:sheet) {
    if ([Windows.SystemParameters]::ClientAreaAnimation) {
      if ($script:once -and $script:pose -eq $script:once -and $script:frame -eq $rows[$script:once].ms.Count - 1 -and --$script:plays -lt 1) { $script:once = $null }
      $free = $state -eq 'idle' -and -not $script:dragging -and -not $script:voice
      if (-not $free) {
        if ($script:plays -gt 0) { $script:plays = 0; $script:once = $null } # real news ends a pastime at once
        $script:nextPastime = (Get-Date).AddSeconds(2)
      } elseif ($script:once) { $script:nextPastime = (Get-Date).AddSeconds((Get-Random -Minimum 2 -Maximum 5)) }
      elseif ((Get-Date) -gt $script:nextPastime) { $script:once, $script:plays = $pastimes[$script:turn++ % $pastimes.Count] }
      $moved = $win.Left - $script:lastLeft
      $script:lastLeft = $win.Left
      if ([Math]::Abs($moved) -gt 1) { $script:course = if ($moved -gt 0) { 'right' } else { 'left' } }
      if ($script:dragging -and $script:course) { $state = $script:course }
      elseif ($script:once) { $state = $script:once }
    }
    $row = $rows[$state]
    if ($script:pose -ne $state) { $script:pose = $state; $script:frame = 0 }
    elseif ([Windows.SystemParameters]::ClientAreaAnimation) { $script:frame = ($script:frame + 1) % $row.ms.Count }
    $cell = New-Object Windows.Int32Rect ($script:frame * 192), ($row.row * 208), 192, 208
    $sprite.Source = New-Object Windows.Media.Imaging.CroppedBitmap $script:sheet, $cell
    $timer.Interval = [TimeSpan]::FromMilliseconds($row.ms[$script:frame])
    return
  }
  $t = $script:tick
  $y = 0
  switch ($state) {
    'running' { $y = (0, -3, -5, -3)[$t % 4]; $eye = if ($t % 24 -lt 12) { 'open' } else { 'left' } }
    'needs'   { $y = (0, -7, -10, -7, 0, 0, 0, 0)[$t % 8]; $eye = 'open' }
    'ready'   { $y = (0, 0, -2, -2)[[int][Math]::Floor($t / 3) % 4]; $eye = 'happy' }
    'blocked' { $eye = 'cross' }
    default   { $y = (0, 1)[[int][Math]::Floor($t / 7) % 2]; $eye = if ($t % 30 -lt 2) { 'shut' } else { 'open' } }
  }
  # Windows' "Animation effects" switch: off means a still pet, with the face still telling the state.
  if (-not [Windows.SystemParameters]::ClientAreaAnimation) { $y = 0; if ($eye -in 'left', 'shut') { $eye = 'open' } }
  $hop.Y = $y
  Set-Eyes $eye
}

$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(140)
$timer.Add_Tick({
  if (Test-Path "$dir\off") { $win.Close(); return }
  try { if ($script:tick % 3 -eq 0) { Read-Choice; Read-Sessions } } catch {}
  try { Step-Voice } catch { Stop-Voice 'Voice chat stopped working. Try again.' }
  $script:tick++
  Update-Pose
  if ($script:rest -and -not (Test-Hover)) { $script:rest = $false }
})

$win.Add_MouseLeftButtonDown({
  $from = "$($win.Left),$($win.Top)"
  $script:course = $null
  $script:dragging = $true
  $script:rest = $true
  Hide-Panel
  $win.DragMove()
  $script:dragging = $false
  if ($from -ne "$($win.Left),$($win.Top)") { Save-Position }
  else {
    $script:once = 'jump'; $script:plays = 0
    Open-Session (Get-Target)
  }
})
$win.Add_KeyDown({
  switch ([string]$_.Key) {
    'Left'   { $win.Left -= 10 }
    'Right'  { $win.Left += 10 }
    'Up'     { $win.Top -= 10 }
    'Down'   { $win.Top += 10 }
    'Escape' { Reset-Position }
    'Return' { Open-Session (Get-Target); return }
    default  { return }
  }
  Save-Position
})
function Add-MenuItem($text, $action, $tag) {
  $item = New-Object Windows.Controls.MenuItem
  $item.Header = $text -replace '_', '__' # WPF takes a single _ as a shortcut key
  $item.Tag = $tag
  $item.IsChecked = $tag -and $tag -eq $script:pet
  $item.Add_Click($action)
  [void]$win.ContextMenu.Items.Add($item)
}
function Update-Menu {
  $win.ContextMenu.Items.Clear()
  $choose = { $this.Tag | Set-Content "$dir\pet" -Encoding UTF8; Read-Choice; Update-Pose }
  Add-MenuItem 'Cat' $choose 'cat'
  foreach ($json in Get-ChildItem "$ownPets\*\pet.json", "$codexHome\pets\*\pet.json", "$PSScriptRoot\pets\*\pet.json" -ErrorAction SilentlyContinue) {
    $name = try { (Get-Content -LiteralPath $json.FullName -Raw -Encoding UTF8 | ConvertFrom-Json).displayName } catch {}
    if (-not $name) { $name = $json.Directory.Name }
    Add-MenuItem $name $choose $json.Directory.FullName
  }
  [void]$win.ContextMenu.Items.Add((New-Object Windows.Controls.Separator))
  Add-MenuItem 'Open pets folder' { New-Item $ownPets -ItemType Directory -Force | Out-Null; Invoke-Item $ownPets }
  Add-MenuItem 'Hide (type /pet to bring it back)' { New-Item "$dir\off" -ItemType File -Force | Out-Null; $win.Close() }
}
$win.ContextMenu = New-Object Windows.Controls.ContextMenu
Update-Menu
$win.Add_ContextMenuOpening({ Update-Menu })

$grid.Add_MouseEnter({ Show-Panel })
$win.Add_Closed({ Stop-Voice ''; $watch.Stop(); $panel.Close() })

$timer.Start()
[void]$win.ShowDialog()
