<#
.SYNOPSIS
  Prueba de humo del ejecutable: arranca el monitor (modo bandeja) en carpetas temporales y comprueba
  el servidor local y la carga de config.json en los casos delicados.

.DESCRIPTION
  Cada caso copia el .exe a una carpeta propia (modo portable: los datos quedan junto al .exe) y no toca
  la configuración real del usuario. Casos:
    1. Primer arranque: crea config.json válido con los ejemplos y, al volver a guardar, config.json.bak.
    2. config.json dañado sin copia buena: lo conserva aparte (.danado-*.bak), arranca con los ejemplos y avisa.
    3. config.json dañado con copia buena: carga config.json.bak y avisa.
    4. config.json bloqueado por otro programa: no lo modifica ni crea copias.
    5. Servidor local: responde en localhost y rechaza (403) una petición que llega por otra IP del equipo.
  Lo usa el workflow de GitHub Actions; también se puede ejecutar a mano:
    .\tools\smoke-test.ps1 -Exe dist\MonitorIPs.exe
#>
[CmdletBinding()]
param([Parameter(Mandatory = $true)][string]$Exe)

$ErrorActionPreference = 'Stop'
$Exe = (Resolve-Path $Exe).Path
$portFile = Join-Path ([IO.Path]::GetTempPath()) 'MonitorIPs.port'
$root = Join-Path ([IO.Path]::GetTempPath()) ('mip-smoke-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$utf8 = New-Object System.Text.UTF8Encoding $false
$failures = New-Object System.Collections.Generic.List[string]

function Step($text) { Write-Host "==> $text" -ForegroundColor Cyan }
function Check([bool]$ok, [string]$what) {
    if ($ok) { Write-Host "    OK  $what" -ForegroundColor Green }
    else { Write-Host "    MAL $what" -ForegroundColor Red; $script:failures.Add($what) }
}

function New-Case([string]$name) {
    $dir = Join-Path $root $name
    New-Item -ItemType Directory -Force $dir | Out-Null
    Copy-Item $Exe (Join-Path $dir 'MonitorIPs.exe')
    return $dir
}

function Start-Monitor([string]$dir, [int]$waitSeconds = 40) {
    Remove-Item $portFile -ErrorAction SilentlyContinue
    $p = Start-Process (Join-Path $dir 'MonitorIPs.exe') -ArgumentList '--tray' -WorkingDirectory $dir -PassThru
    $deadline = (Get-Date).AddSeconds($waitSeconds)
    while ((Get-Date) -lt $deadline) {
        if ($p.HasExited) { throw "El monitor se cerró al arrancar (código $($p.ExitCode))" }
        if (Test-Path $portFile) {
            $txt = (Get-Content $portFile -Raw -ErrorAction SilentlyContinue)
            if ($txt -and $txt.Trim() -match '^\d+$') {
                $port = [int]$txt.Trim()
                try {
                    $html = (Invoke-WebRequest "http://localhost:$port/" -UseBasicParsing -TimeoutSec 10).Content
                    $m = [regex]::Match($html, 'const TOKEN = "([0-9a-f]{32})"')
                    if ($m.Success) { return @{ Process = $p; Port = $port; Token = $m.Groups[1].Value } }
                } catch { }
            }
        }
        Start-Sleep -Milliseconds 500
    }
    try { $p.Kill() } catch { }
    throw "El monitor no respondió en $waitSeconds s"
}

function Invoke-Api($m, [string]$path, [string]$method = 'GET') {
    $req = @{ Uri = "http://localhost:$($m.Port)$path"; Method = $method; Headers = @{ 'X-Token' = $m.Token }; TimeoutSec = 15 }
    if ($method -eq 'POST') { $req.ContentType = 'application/json'; $req.Body = '{}' }
    return Invoke-RestMethod @req
}

function Stop-Monitor($m) {
    try { Invoke-Api $m '/api/quit' 'POST' | Out-Null } catch { }
    if (-not $m.Process.WaitForExit(20000)) {
        try { $m.Process.Kill() } catch { }
        Check $false 'el monitor se cierra con /api/quit'
    }
    Remove-Item $portFile -ErrorAction SilentlyContinue
}

function Read-Config([string]$path) {
    Add-Type -AssemblyName System.Web.Extensions
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    return $ser.DeserializeObject([IO.File]::ReadAllText($path, $utf8))
}

function Get-StateTargets($state) { return @($state.targets | ForEach-Object { $_.name }) }

New-Item -ItemType Directory -Force $root | Out-Null
try {
    # ------------------------------------------------------------------ 1. primer arranque
    Step '1. Primer arranque'
    $dir = New-Case 'primer'
    $m = Start-Monitor $dir
    $state = Invoke-Api $m '/api/state'
    Check ((Get-StateTargets $state) -contains 'Google DNS') 'carga los ejemplos'
    Check (-not $state.warning.text) 'sin avisos'
    Stop-Monitor $m
    $cfgPath = Join-Path $dir 'config.json'
    Check (Test-Path $cfgPath) 'crea config.json'
    $ok = $true; try { $null = Read-Config $cfgPath } catch { $ok = $false }
    Check $ok 'config.json es JSON válido'
    Check (Test-Path "$cfgPath.bak") 'deja config.json.bak (copia buena anterior)'
    Check (-not (Test-Path "$cfgPath.tmp")) 'no quedan temporales'

    # ------------------------------------------------------------------ 2. dañado sin copia
    Step '2. config.json dañado, sin copia buena'
    $dir = New-Case 'danado'
    $cfgPath = Join-Path $dir 'config.json'
    $broken = '{ "Targets": [ { "Name": "Equipo de prueba", '
    [IO.File]::WriteAllText($cfgPath, $broken, $utf8)
    $m = Start-Monitor $dir
    $state = Invoke-Api $m '/api/state'
    Check ([string]$state.warning.text -match 'da\u00f1ado') 'avisa de que estaba dañado'
    Stop-Monitor $m
    $copies = @(Get-ChildItem $dir -Filter 'config.json.danado-*.bak')
    Check ($copies.Count -eq 1) 'guarda el archivo dañado aparte'
    if ($copies.Count -ge 1) { Check ([IO.File]::ReadAllText($copies[0].FullName, $utf8) -eq $broken) 'la copia conserva el contenido original' }
    $ok = $true; try { $null = Read-Config $cfgPath } catch { $ok = $false }
    Check $ok 'config.json vuelve a ser válido'
    Check (Test-Path (Join-Path $dir 'logs\errores.log')) 'lo registra en logs\errores.log'

    # ------------------------------------------------------------------ 3. dañado con copia buena
    Step '3. config.json dañado, con copia buena'
    $dir = New-Case 'copia'
    $cfgPath = Join-Path $dir 'config.json'
    $good = '{"Targets":[{"Id":"t1","Name":"Equipo guardado","Host":"192.0.2.10","Group":"","IntervalMs":1000}]}'
    [IO.File]::WriteAllText("$cfgPath.bak", $good, $utf8)
    [IO.File]::WriteAllText($cfgPath, 'esto no es json', $utf8)
    $m = Start-Monitor $dir
    $state = Invoke-Api $m '/api/state'
    $names = Get-StateTargets $state
    Check ($names -contains 'Equipo guardado') 'recupera la configuración de config.json.bak'
    Check (-not ($names -contains 'Google DNS')) 'no carga los ejemplos'
    Check ([string]$state.warning.text -match 'copia buena') 'avisa de que usó la copia buena'
    Stop-Monitor $m
    Check ((Read-Config "$cfgPath.bak") -ne $null) 'config.json.bak sigue siendo válido (no se pisa con el dañado)'
    Check ([IO.File]::ReadAllText("$cfgPath.bak", $utf8) -notmatch 'esto no es json') 'config.json.bak no contiene el archivo dañado'

    # ------------------------------------------------------------------ 4. bloqueado
    Step '4. config.json bloqueado por otro programa'
    $dir = New-Case 'bloqueado'
    $cfgPath = Join-Path $dir 'config.json'
    [IO.File]::WriteAllText($cfgPath, $good, $utf8)
    $before = (Get-FileHash $cfgPath).Hash
    $lock = [IO.File]::Open($cfgPath, 'Open', 'ReadWrite', 'None')
    try {
        Remove-Item $portFile -ErrorAction SilentlyContinue
        $p = Start-Process (Join-Path $dir 'MonitorIPs.exe') -ArgumentList '--tray' -WorkingDirectory $dir -PassThru
        Start-Sleep -Seconds 12
        Check (-not (Test-Path $portFile)) 'no arranca el servidor con la configuración bloqueada'
        try { $p.Kill() } catch { }
        $null = $p.WaitForExit(10000)
    } finally { $lock.Dispose() }
    Check ((Get-FileHash $cfgPath).Hash -eq $before) 'config.json queda intacto'
    # -like y no -Filter: el filtro de Windows 'config.json.*' también coincide con 'config.json'.
    $extra = @(Get-ChildItem $dir -File | Where-Object { $_.Name -like 'config.json.*' } | ForEach-Object { $_.Name })
    Check ($extra.Count -eq 0) ('no crea copias ni temporales' + $(if ($extra.Count) { ' (' + ($extra -join ', ') + ')' } else { '' }))

    # ------------------------------------------------------------------ 5. sólo este equipo
    Step '5. Servidor local: sólo conexiones de este equipo'
    $dir = New-Case 'red'
    $m = Start-Monitor $dir
    try {
        $ip = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
            Select-Object -First 1 -ExpandProperty IPAddress
        if (-not $ip) { Write-Warning 'No hay una IPv4 que no sea de loopback: se omite la prueba de red.' }
        else {
            $req = [Net.HttpWebRequest]::Create("http://${ip}:$($m.Port)/")
            $req.Host = "localhost:$($m.Port)"
            $req.Timeout = 10000
            $code = 0
            try { $resp = $req.GetResponse(); $code = [int]$resp.StatusCode; $resp.Close() }
            catch [Net.WebException] {
                if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
                else { Write-Warning "No se pudo conectar por $ip ($($_.Exception.Status)): se omite la prueba de red." ; $code = -1 }
            }
            if ($code -ne -1) { Check ($code -eq 403) "rechaza la petición que llega por $ip (respuesta $code)" }
        }
    } finally { Stop-Monitor $m }
}
finally {
    Get-Process MonitorIPs -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$root*" } | ForEach-Object { try { $_.Kill() } catch { } }
    Start-Sleep -Seconds 1
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count -gt 0) {
    Write-Host ''
    Write-Host "Fallaron $($failures.Count) comprobaciones:" -ForegroundColor Red
    $failures | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    exit 1
}
Write-Host ''
Write-Host 'Prueba de humo superada.' -ForegroundColor Green
