@echo off
rem Voegt NemoChonk (Pyroclast in je LXC) toe aan OpenCode, of werkt de instellingen bij. Opnieuw uitvoeren is veilig.
rem   opencode-nemochonk.bat                 vraagt het IP van de container
rem   opencode-nemochonk.bat 10.0.0.5        IP meegeven (andere poort: 10.0.0.5:8081)
rem   opencode-nemochonk.bat 10.0.0.5 /default    ook meteen als standaardmodel instellen
setlocal
set "PYR_SELF=%~f0"
set "PYR_ADDR=%~1"
set "PYR_DEFAULT=%~2"
if "%PYR_ADDR%"=="" set /p "PYR_ADDR=IP-adres van de LXC-container: "
powershell -NoProfile -ExecutionPolicy Bypass -Command "$s = Get-Content -LiteralPath $env:PYR_SELF -Raw; Invoke-Expression $s.Substring($s.IndexOf('#PS' + 'START'))"
set "RC=%errorlevel%"
if "%~1"=="" pause
exit /b %RC%

#PSSTART
$ErrorActionPreference = 'Stop'
function Fail($m) { Write-Host "FOUT: $m" -ForegroundColor Red; exit 1 }
function Has($o, $n) { $null -ne $o.PSObject.Properties[$n] }
function Put($o, $n, $v) { $o | Add-Member -NotePropertyName $n -NotePropertyValue $v -Force }
function Child($o, $n) { if (-not (Has $o $n) -or $null -eq $o.$n) { Put $o $n ([pscustomobject]@{}) }; $o.$n }

$addr = ([string]$env:PYR_ADDR).Trim() -replace '^https?://', '' -replace '/.*$', ''
if (-not $addr) { Fail 'geen IP-adres opgegeven' }
if ($addr -notmatch ':\d+$') { $addr = "${addr}:8080" }
$base = "http://$addr"

# Wat draait er? Draait de server nog niet, dan vaste waarden; later opnieuw uitvoeren vult de echte in.
$id = 'NemoChonk-Nano-95B-A7B-Preview-MXFP4'; $context = 524288; $vision = $true
try {
  $h = Invoke-RestMethod -Uri "$base/health" -TimeoutSec 5
  $m = Invoke-RestMethod -Uri "$base/v1/models" -TimeoutSec 5
  if ($h.status -ne 'ok') { throw 'nog aan het laden' }
  $id = [string]$m.data[0].id
  if ($h.max_ctx) { $context = [Math]::Min(524288, [int]$h.max_ctx) }
  $vision = [bool]$h.vision
  Write-Host "server gevonden: $id (context $($h.max_ctx))"
} catch {
  Write-Host "server op $base antwoordt nog niet: ik gebruik standaardwaarden. Voer dit na de installatie nog eens uit." -ForegroundColor Yellow
}
$output = [int][Math]::Min(65536, [Math]::Floor($context / 8))

$dir = Join-Path $env:USERPROFILE '.config\opencode'
$file = $env:OPENCODE_CONFIG
if (-not $file) {
  $file = Join-Path $dir 'opencode.json'
  $jsonc = Join-Path $dir 'opencode.jsonc'
  if (Test-Path -LiteralPath $jsonc) { $file = $jsonc }
}
$cfg = [pscustomobject]@{ '$schema' = 'https://opencode.ai/config.json' }
$exists = Test-Path -LiteralPath $file
if ($exists) {
  $text = [IO.File]::ReadAllText($file)
  # commentaar en losse komma's weghalen (JSONC), tekst tussen aanhalingstekens blijft staan
  $str = '"(?:\\.|[^"\\])*"'
  $clean = [regex]::Replace($text, "($str)|//[^\r\n]*|/\*[\s\S]*?\*/", '$1')
  $clean = [regex]::Replace($clean, "($str)|,(?=\s*[}\]])", '$1')
  if ($clean.Trim()) {
    try { $cfg = $clean | ConvertFrom-Json } catch { Fail "$file is geen geldige JSON; er is niets veranderd. $($_.Exception.Message)" }
  }
}

# OpenCode 2 gebruikt "providers", OpenCode 1 "provider". Wat al in je bestand staat gaat voor, anders de geinstalleerde versie.
$v1 = $false
if (Has $cfg 'providers') { $v1 = $false }
elseif (Has $cfg 'provider') { $v1 = $true }
else {
  try { $ver = [string](& opencode --version 2>$null); if ($ver -match '(\d+)\.\d+') { $v1 = [int]$Matches[1] -lt 2 } } catch { }
}

$input_ = @('text'); if ($vision) { $input_ += 'image' }
$key = 'nemochonk-nano-95b'
if ($v1) {
  $p = Child (Child $cfg 'provider') 'pyroclast'
  Put $p 'npm' '@ai-sdk/openai-compatible'
  Put $p 'name' 'Pyroclast (local)'
  Put (Child $p 'options') 'baseURL' "$base/v1"
  Put (Child $p 'models') $key ([pscustomobject]@{
    id = $id; name = 'NemoChonk Nano 95B'; tool_call = $true; reasoning = $true; attachment = $vision
    modalities = [pscustomobject]@{ input = [object[]]$input_; output = [object[]]@('text') }
    limit = [pscustomobject]@{ context = $context; output = $output }
    options = [pscustomobject]@{ reasoningEffort = 'max' } })
} else {
  $p = Child (Child $cfg 'providers') 'pyroclast'
  Put $p 'name' 'Pyroclast (NemoChonk op de LXC)'
  Put $p 'package' '@opencode/ai/providers/openai-compatible'
  $s = Child $p 'settings'
  Put $s 'baseURL' "$base/v1"
  Put $s 'timeout' $false
  Put (Child $p 'models') $key ([pscustomobject]@{
    modelID = $id; name = 'NemoChonk Nano 95B'
    body = [pscustomobject]@{ reasoning_effort = 'max' }
    variants = [object[]]@('low', 'high', 'max' | ForEach-Object { [pscustomobject]@{ id = $_; body = [pscustomobject]@{ reasoning_effort = $_ } } })
    compatibility = [pscustomobject]@{ reasoningField = 'reasoning_content' }
    capabilities = [pscustomobject]@{ tools = $true; input = [object[]]$input_; output = [object[]]@('text'); reasoning = [pscustomobject]@{ supported = $true } }
    limit = [pscustomobject]@{ context = $context; input = $context - $output; output = $output } })
}
if ($env:PYR_DEFAULT -eq '/default') { Put $cfg 'model' "pyroclast/$key" }

New-Item -ItemType Directory -Force -Path (Split-Path -Parent $file) | Out-Null
if ($exists) {
  $backup = "$file.backup-$(Get-Date -Format yyyyMMdd-HHmmss)"
  Copy-Item -LiteralPath $file -Destination $backup
  Write-Host "reservekopie: $backup"
}
[IO.File]::WriteAllText($file, ($cfg | ConvertTo-Json -Depth 64), (New-Object Text.UTF8Encoding($false)))
$fmt = 2; if ($v1) { $fmt = 1 }
Write-Host "klaar: $file (formaat van OpenCode $fmt)" -ForegroundColor Green
Write-Host "Start OpenCode opnieuw en kies 'NemoChonk Nano 95B' onder 'Pyroclast'."
exit 0
