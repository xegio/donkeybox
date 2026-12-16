# DonkeyBox all-in-one window for Stage 0 (Windows): Donkey Kong and a web page in one window.
#   powershell -STA -File donkeybox-window.ps1 -Work DIR -MamePid N -WebView2 DIR
# Donkey Kong (MAME, started by donkeybox.ps1) is pulled into the window. When the builder needs a file only a web
# page can give (the Windows 11 ISO from Microsoft, your answer file from the unattend generator), the window
# maximizes and the page takes most of it, Donkey Kong (with its progress panel) beside it. The download is caught
# by the window itself and saved where the builder wants it; "Back to Donkey Kong" shrinks the page to a progress
# strip while it downloads, and the strip goes away once the file is complete.
#
# donkeybox.ps1 talks to this window through files in DIR\ui:
#   web-request-*.json {id, title, url, dir, match}   written by the builder: pages to show, oldest first
#   web-state-ID.json {id, state, file, done, total}  written here: waiting / browsing / downloading / done
#   active            exists while this window runs   written here
param([Parameter(Mandatory)] [string]$Work, [int]$MamePid = 0, [Parameter(Mandatory)] [string]$WebView2)
$ErrorActionPreference = 'Stop'
$Ui = Join-Path $Work 'ui'; New-Item -ItemType Directory -Force -Path $Ui | Out-Null

Set-Content (Join-Path $Ui 'active') $PID
$Log = Join-Path $Ui 'window.log'
function Log($m) { Add-Content $Log ("[{0}] {1}" -f (Get-Date -f HH:mm:ss), $m) }
trap { Log "FAILED: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"; break }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$env:PATH = "$WebView2;$env:PATH"   # WebView2Loader.dll sits next to the two managed DLLs
Add-Type -Path (Join-Path $WebView2 'Microsoft.Web.WebView2.Core.dll')
Add-Type -Path (Join-Path $WebView2 'Microsoft.Web.WebView2.WinForms.dll')
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class DbxWin {
    [DllImport("user32.dll")] public static extern IntPtr SetParent(IntPtr child, IntPtr parent);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int ht, bool repaint);
    [DllImport("user32.dll")] public static extern IntPtr SetFocus(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
'@

[void][DbxWin]::SetProcessDPIAware()   # sharp text on high-DPI screens (before any window exists)
function Human([double]$b) { $u = 'B','KB','MB','GB'; $i = 0; while ($b -ge 1024 -and $i -lt 3) { $b /= 1024; $i++ }; '{0:N1} {1}' -f $b, $u[$i] }
function Write-State($o) { $sf = Join-Path $Ui "web-state-$($o.id).json"; $o | ConvertTo-Json -Compress | Set-Content "$sf.tmp" -Encoding utf8; Move-Item "$sf.tmp" $sf -Force }

# ---------- layout: top bar, then [web page | Donkey Kong] in a split ----------
$form = New-Object Windows.Forms.Form
$k = $form.CreateGraphics().DpiX / 96   # sizes below are for 100% scaling
$form.Text = 'DonkeyBox'; $form.BackColor = [Drawing.Color]::Black; $form.ForeColor = [Drawing.Color]::White
$form.StartPosition = 'CenterScreen'; $form.Size = New-Object Drawing.Size([int](1100 * $k), [int](860 * $k))
$bar = New-Object Windows.Forms.Panel; $bar.Dock = 'Top'; $bar.Height = [int](40 * $k); $bar.BackColor = [Drawing.Color]::FromArgb(40, 0, 0)
$label = New-Object Windows.Forms.Label; $label.Dock = 'Fill'; $label.TextAlign = 'MiddleLeft'; $label.Padding = '10,0,0,0'
$label.Font = New-Object Drawing.Font('Consolas', 11); $label.ForeColor = [Drawing.Color]::Gold
$label.Text = 'DonkeyBox Stage 0: building your stick. Play Donkey Kong (5 = coin, 1 = start).'
$btn = New-Object Windows.Forms.Button; $btn.Dock = 'Right'; $btn.Width = [int](240 * $k); $btn.FlatStyle = 'Flat'
$btn.Font = New-Object Drawing.Font('Segoe UI', 11, [Drawing.FontStyle]::Bold); $btn.BackColor = [Drawing.Color]::FromArgb(200, 30, 30)
$btn.Visible = $false
$bar.Controls.Add($label); $bar.Controls.Add($btn)
$split = New-Object Windows.Forms.SplitContainer; $split.Dock = 'Fill'; $split.BackColor = [Drawing.Color]::Black
$split.Panel1Collapsed = $true   # no page: Donkey Kong gets the whole window
$web = New-Object Microsoft.Web.WebView2.WinForms.WebView2; $web.Dock = 'Fill'
$cp = New-Object Microsoft.Web.WebView2.WinForms.CoreWebView2CreationProperties
$cp.UserDataFolder = Join-Path $Work 'webview2-data'   # elevated PowerShell: the default (next to powershell.exe) is not writable
$web.CreationProperties = $cp
$split.Panel1.Controls.Add($web)
$game = $split.Panel2; $game.BackColor = [Drawing.Color]::Black
$form.Controls.Add($split); $form.Controls.Add($bar)
$label.BringToFront(); $split.BringToFront()   # docking order: the Fill parts take what the button and the bar leave

$script:Req = $null; $script:Op = $null; $script:Mame = [IntPtr]::Zero; $script:Mode = 'game'; $script:Tick = 0

# ---------- autopilot: pages the window can click through by itself (a request names one in "auto") ----------
# Run on the page every second until the download starts. Each step looks for its control by visible text, not by
# id, and does nothing when the control is not there yet, so a slow page or a changed layout only means you click
# the rest by hand (the page stays in front until the download starts).
$AutoJs = @{
    win11iso = @'
(function () {
  if (!/(^|\.)microsoft\.com$/.test(location.hostname)) return 'other site';
  var st = window.__dbx = window.__dbx || {};
  function vis(e) { return e && e.offsetParent !== null && !e.disabled; }
  function pick(want) {             // a visible <select> with an option whose text contains want
    var ss = document.querySelectorAll('select');
    for (var i = 0; i < ss.length; i++) {
      if (!vis(ss[i])) continue;
      for (var j = 0; j < ss[i].options.length; j++)
        if (ss[i].options[j].text.indexOf(want) >= 0) return { sel: ss[i], opt: ss[i].options[j] };
    }
    return null;
  }
  function after(el, re) {          // the first visible button after el (in page order) whose text matches re
    var bs = document.querySelectorAll('button, input[type=button], input[type=submit], a');
    for (var i = 0; i < bs.length; i++)
      if ((el.compareDocumentPosition(bs[i]) & 4) && vis(bs[i]) && re.test((bs[i].innerText || bs[i].value || '').trim())) return bs[i];
    return null;
  }
  function choose(key, want) {
    var p = pick(want); if (!p || st[key]) return !!st[key];
    if (p.sel.value !== p.opt.value) { p.sel.value = p.opt.value; p.sel.dispatchEvent(new Event('change', { bubbles: true })); }
    var b = after(p.sel, /^Confirm$/i); if (!b) return false;
    b.click(); st[key] = 1; return true;
  }
  if (!choose('edition', 'multi-edition ISO for x64')) return 'edition';
  if (!choose('language', 'English (United States)')) return 'language';
  if (st.download) return 'download clicked';
  var as = document.querySelectorAll('a, button');
  for (var i = 0; i < as.length; i++)
    if (vis(as[i]) && /64-bit\s+Download/i.test(as[i].innerText || '')) { as[i].click(); st.download = 1; return 'download'; }
  return 'waiting for 64-bit Download';
})()
'@
}

function Fit-Mame { if ($script:Mame -ne [IntPtr]::Zero) { [void][DbxWin]::MoveWindow($script:Mame, 0, 0, $game.ClientSize.Width, $game.ClientSize.Height, $true) } }
function Set-Split { if (-not $split.Panel1Collapsed -and $split.Width -gt 100) { $split.SplitterDistance = [int]($split.Width * 0.72) } }
function Show-Page {   # the page is the big part; Donkey Kong (with its progress panel) stays beside it
    $script:Mode = 'web'; $form.WindowState = 'Maximized'; $split.Panel1Collapsed = $false
    $form.TopMost = $true; $form.Activate()   # in front of everything while you need the page
    Set-Split; $btn.Text = 'Back to Donkey Kong'; $btn.Visible = $true; Fit-Mame
}
function Show-Game {   # the page shrinks away; while a download runs the top bar keeps its progress
    $script:Mode = 'game'; $split.Panel1Collapsed = $true; $form.TopMost = $false; Fit-Mame
    if ($script:Op) { $btn.Text = 'Show the page'; $btn.Visible = $true } else { $btn.Visible = $false }
    if ($script:Mame -ne [IntPtr]::Zero) { [void][DbxWin]::SetFocus($script:Mame) }
}
$btn.add_Click({ if ($script:Mode -eq 'web') { Show-Game } else { Show-Page } })
$game.add_Resize({ Fit-Mame }); $form.add_Resize({ Set-Split })
$game.add_Click({ if ($script:Mame -ne [IntPtr]::Zero) { [void][DbxWin]::SetFocus($script:Mame) } })

# ---------- downloads: caught here, saved straight where the builder wants them ----------
$web.add_CoreWebView2InitializationCompleted({
    param($s, $e)
    if (-not $e.IsSuccess) { Log "WebView2 failed to start: $($e.InitializationException.Message)"; return }
    $web.CoreWebView2.add_DownloadStarting({
        param($s2, $d)
        $r = $script:Req; $name = Split-Path -Leaf $d.ResultFilePath
        if (-not $r -or $name -notmatch $r.match) { Log "download ignored: $name"; return }   # not the file we want: the normal browser way
        New-Item -ItemType Directory -Force -Path $r.dir | Out-Null
        $d.ResultFilePath = Join-Path $r.dir $name; $d.Handled = $true   # no download pop-up: our own bar shows it
        $script:Op = $d.DownloadOperation; Log "download: $name -> $($r.dir)"
        Write-State @{ id = $r.id; state = 'downloading'; file = $d.ResultFilePath; done = 0; total = [long]$script:Op.TotalBytesToReceive }
        $script:Op.add_StateChanged({
            param($o, $x)
            $st = "$($o.State)"
            if ($st -eq 'Completed') {
                Write-State @{ id = $script:Req.id; state = 'done'; file = $o.ResultFilePath; done = [long]$o.BytesReceived; total = [long]$o.BytesReceived }
                Log "done: $($o.ResultFilePath)"; $label.Text = "Got it: $(Split-Path -Leaf $o.ResultFilePath). Back to the game."
                $script:Op = $null; $script:Req = $null; Show-Game
            } elseif ($st -eq 'Interrupted') {
                Log "interrupted: $($o.InterruptReason)"
                if ($o.CanResume) { $o.Resume() } else {
                    Write-State @{ id = $script:Req.id; state = 'browsing'; file = ''; done = 0; total = 0 }
                    $label.Text = "The download stopped ($($o.InterruptReason)). Start it again on the page."; $script:Op = $null; Show-Page
                }
            }
        })
        Show-Game   # the download runs; Donkey Kong is back right away (the page is one click away)
    })
})

# ---------- every half second: Donkey Kong's window, the builder's requests, the download meter ----------
$timer = New-Object Windows.Forms.Timer; $timer.Interval = 500
$timer.add_Tick({
    if ($script:Mame -eq [IntPtr]::Zero -and $MamePid) {   # pull Donkey Kong in once its window exists
        $p = Get-Process -Id $MamePid -ErrorAction SilentlyContinue
        if ($p -and $p.MainWindowHandle -ne [IntPtr]::Zero) {
            $h = $p.MainWindowHandle
            $style = [DbxWin]::GetWindowLong($h, -16)
            [void][DbxWin]::SetWindowLong($h, -16, ($style -band -bnot 0x00C40000) -bor 0x40000000)   # no caption/frame, a child
            [void][DbxWin]::SetParent($h, $game.Handle); $script:Mame = $h; Fit-Mame; [void][DbxWin]::SetFocus($h)
            Log 'Donkey Kong is in the window'
        }
    }
    $next = if (-not $script:Req) { Get-ChildItem $Ui -Filter 'web-request-*.json' | Sort-Object Name | Select-Object -First 1 }
    if ($next) {
        $r = Get-Content $next.FullName -Raw | ConvertFrom-Json; Remove-Item $next.FullName -Force
        $script:Req = $r; Log "page: $($r.title) $($r.url)"
        Write-State @{ id = $r.id; state = 'browsing'; file = ''; done = 0; total = 0 }
        $label.Text = "$($r.title)  (the builder carries on meanwhile)"
        $web.Source = [Uri]$r.url; Show-Page
    }
    $script:Tick++
    if ($script:Req -and $script:Req.auto -and -not $script:Op -and $web.CoreWebView2 -and $AutoJs[$script:Req.auto] -and ($script:Tick % 2) -eq 0) {
        $t = $script:AutoTask   # the last run's answer (read here: a script block can't run on the task's thread)
        if ($t -and $t.IsCompleted -and -not $t.IsFaulted -and $t.Result -ne $script:AutoLast) { $script:AutoLast = $t.Result; Log "autopilot: $($t.Result)" }
        if (-not $t -or $t.IsCompleted) { $script:AutoTask = $web.CoreWebView2.ExecuteScriptAsync($AutoJs[$script:Req.auto]) }
    }
    if ($script:Op) {
        $d =[long]$script:Op.BytesReceived; $t = [long]$script:Op.TotalBytesToReceive
        $pct = if ($t -gt 0) { [int](100 * $d / $t) } else { 0 }
        $label.Text = "Downloading $(Split-Path -Leaf $script:Op.ResultFilePath): $pct%  $(Human $d) / $(Human $t)"
        Write-State @{ id = $script:Req.id; state = 'downloading'; file = $script:Op.ResultFilePath; done = $d; total = $t }
    }
    if ($script:Mame -ne [IntPtr]::Zero -and -not [DbxWin]::IsWindow($script:Mame)) { $script:Mame = [IntPtr]::Zero; $MamePid = 0 }
})
$form.add_Shown({ $timer.Start(); [void]$web.EnsureCoreWebView2Async($null) })
$form.add_FormClosed({ Remove-Item (Join-Path $Ui 'active') -Force -ErrorAction SilentlyContinue })
Log "window up (MAME pid $MamePid)"
[Windows.Forms.Application]::Run($form)
