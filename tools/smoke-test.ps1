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
    6. Avisos por Telegram (contra un servidor simulado en este equipo): muchas caídas a la vez con nombres
       largos llegan completas, repartidas en mensajes que no superan el límite de Telegram (4096 caracteres).
    7. Comprobación web de un equipo antiguo que sólo admite TLS 1.0 (servidor de prueba con openssl.exe):
       responde «en línea» con el certificado aceptado, sigue fallando si no se aceptan certificados no
       válidos, y un servidor TLS 1.2 normal también responde. Se omite si no hay openssl.exe o si el propio
       Windows no admite TLS 1.0 como cliente (las máquinas de GitHub Actions lo tienen desactivado en el
       registro de SCHANNEL), salvo con -RequireTls10, que lo da por fallo. Para probarlo de verdad, en un
       equipo con TLS 1.0 activado: -Cases 7 -RequireTls10.
    8. Avisos por Telegram a un grupo que cambió de identificador (pasó a supergrupo): el aviso llega al nuevo
       y queda guardado; y un chat que rechaza al bot queda anotado en logs\errores.log.
  Lo usa el workflow de GitHub Actions; también se puede ejecutar a mano:
    .\tools\smoke-test.ps1 -Exe dist\MonitorIPs.exe
    .\tools\smoke-test.ps1 -Exe dist\MonitorIPs.exe -Cases 7 -RequireTls10
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    # Casos a ejecutar (por defecto, todos)
    [int[]]$Cases = @(1, 2, 3, 4, 5, 6, 7, 8),
    # Caso 7: fallar (en vez de omitirlo) si no hay openssl.exe o si este Windows no admite TLS 1.0
    [switch]$RequireTls10
)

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

function Get-FreePort {
    $l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    $l.Start(); $p = $l.LocalEndpoint.Port; $l.Stop()
    return $p
}

function Wait-Port([int]$port, [int]$seconds = 15) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        $c = New-Object Net.Sockets.TcpClient
        try { $c.Connect('127.0.0.1', $port); return $true } catch { Start-Sleep -Milliseconds 300 } finally { $c.Close() }
    }
    return $false
}

# Ejecuta un programa externo sin que su salida de errores corte el script (ErrorActionPreference = Stop).
function Invoke-Native([string]$exe, [string[]]$arguments) {
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = & $exe @arguments 2>&1 | Out-String; return @{ Code = $LASTEXITCODE; Out = $out } }
    finally { $ErrorActionPreference = $old }
}

# Escribe config.json (modo portable) con los objetivos y ajustes indicados.
function Write-Config([string]$dir, $cfg) {
    [IO.File]::WriteAllText((Join-Path $dir 'config.json'), ($cfg | ConvertTo-Json -Depth 6), $utf8)
}

# Espera hasta que $test devuelva $true con el estado de /api/state, o hasta $seconds. Devuelve el último estado.
function Wait-State($m, [scriptblock]$test, [int]$seconds) {
    $deadline = (Get-Date).AddSeconds($seconds)
    do {
        $state = Invoke-Api $m '/api/state'
        if (& $test $state) { return $state }
        Start-Sleep -Seconds 1
    } while ((Get-Date) -lt $deadline)
    return $state
}

New-Item -ItemType Directory -Force $root | Out-Null
try {
    # ------------------------------------------------------------------ 1. primer arranque
    if ($Cases -contains 1) {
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
    }

    # ------------------------------------------------------------------ 2. dañado sin copia
    if ($Cases -contains 2) {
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
    }

    # ------------------------------------------------------------------ 3. dañado con copia buena
    if ($Cases -contains 3) {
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
    }

    # ------------------------------------------------------------------ 4. bloqueado
    if ($Cases -contains 4) {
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
    }

    # ------------------------------------------------------------------ 5. sólo este equipo
    if ($Cases -contains 5) {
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

    # ------------------------------------------------------------------ 6. Telegram: mensajes dentro del límite
    if ($Cases -contains 6) {
        Step '6. Avisos por Telegram: muchas caídas a la vez caben en mensajes válidos'
        $dir = New-Case 'telegram'
        $tgPort = Get-FreePort
        $tgDir = Join-Path $dir 'tg'
        New-Item -ItemType Directory -Force $tgDir | Out-Null
        # Servidor simulado de la API de Telegram: guarda cada petición y responde ok.
        $tgJob = Start-Job -ArgumentList $tgPort, $tgDir -ScriptBlock {
            param($port, $out)
            $l = New-Object Net.HttpListener
            $l.Prefixes.Add("http://localhost:$port/")
            $l.Start()
            $n = 0
            while ($true) {
                # GetContext() a secas no se puede interrumpir, y Stop-Job esperaría sin fin a la siguiente petición
                $wait = $l.BeginGetContext($null, $null)
                while (-not $wait.AsyncWaitHandle.WaitOne(200)) { }
                $ctx = $l.EndGetContext($wait)
                $body = (New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8)).ReadToEnd()
                $n++
                [IO.File]::WriteAllText((Join-Path $out ('{0:D4}.txt' -f $n)), $ctx.Request.Url.AbsolutePath + "`n" + $body, (New-Object Text.UTF8Encoding $false))
                $bytes = [Text.Encoding]::UTF8.GetBytes('{"ok":true,"result":{"message_id":1}}')
                $ctx.Response.ContentType = 'application/json'
                $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                $ctx.Response.Close()
            }
        }
        try {
            Check (Wait-Port $tgPort 20) 'arranca el servidor simulado de Telegram'
            Add-Type -AssemblyName System.Security
            $entropy = [Text.Encoding]::UTF8.GetBytes('MonitorIPs.Telegram.v1')
            $tokenEnc = [Convert]::ToBase64String([Security.Cryptography.ProtectedData]::Protect(
                [Text.Encoding]::UTF8.GetBytes('123456789:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'), $entropy, 'CurrentUser'))
            $count = 30
            $targets = @(1..$count | ForEach-Object {
                @{ Id = "tg$_"; Name = ("Equipo de prueba numero $_ " + ('x' * 140)); Host = "192.0.2.$_"; Group = ''; IntervalMs = 1000; Check = 'ping'; DownAfter = 1 }
            })
            Write-Config $dir @{
                Targets = $targets; TimeoutMs = 300; UpdateCheck = $false; HistoryDays = 7
                TelegramEnabled = $true; TelegramTokenEnc = $tokenEnc; TelegramBot = '@prueba'
                TelegramChats = @(@{ Id = '12345'; Name = 'Prueba' })
                TelegramDown = $true; TelegramUp = $false; TelegramCert = $false; TelegramAllGroups = $true; TelegramMinDownMin = 0
            }
            $env:MONITORIPS_TG_API = "http://localhost:$tgPort"
            try { $m = Start-Monitor $dir } finally { Remove-Item Env:\MONITORIPS_TG_API -ErrorAction SilentlyContinue }
            try {
                $seen = @{}; $texts = @()
                $deadline = (Get-Date).AddSeconds(90)
                while ((Get-Date) -lt $deadline -and $seen.Count -lt $count) {
                    Start-Sleep -Seconds 2
                    $seen = @{}; $texts = @()
                    foreach ($f in @(Get-ChildItem $tgDir -Filter '*.txt' | Sort-Object Name)) {
                        $raw = [IO.File]::ReadAllText($f.FullName, $utf8)
                        if (-not $raw.StartsWith('/bot')) { continue }
                        if (-not $raw.Substring(0, $raw.IndexOf("`n")).EndsWith('/sendMessage')) { continue }
                        $msg = $raw.Substring($raw.IndexOf("`n") + 1) | ConvertFrom-Json
                        $texts += [string]$msg.text
                        foreach ($mm in [regex]::Matches([string]$msg.text, 'numero (\d+) x')) { $seen[$mm.Groups[1].Value] = $true }
                    }
                }
                Check ($texts.Count -ge 2) "reparte los avisos en varios mensajes ($($texts.Count))"
                $long = @($texts | Where-Object { $_.Length -gt 4096 })
                Check ($long.Count -eq 0) ('ningún mensaje supera 4096 caracteres (el más largo: ' + (($texts | ForEach-Object { $_.Length } | Measure-Object -Maximum).Maximum) + ')')
                # Si faltan, saber si se perdió el aviso o si el equipo de prueba no llegó a darse por caído
                $found = @(Get-ChildItem (Join-Path $dir 'logs') -Filter 'eventos-*.csv' -ErrorAction SilentlyContinue |
                    ForEach-Object { [IO.File]::ReadAllLines($_.FullName, $utf8) } | Where-Object { $_ -match ';CAIDA;' }).Count
                Check ($seen.Count -eq $count) "llegan las $count caídas ($($seen.Count); detectadas por el monitor: $found)"
            } finally { Stop-Monitor $m }
        } finally {
            Stop-Job $tgJob -ErrorAction SilentlyContinue
            Remove-Job $tgJob -Force -ErrorAction SilentlyContinue
        }
    }

    # ------------------------------------------------------------------ 7. equipo antiguo con TLS 1.0
    if ($Cases -contains 7) {
        Step '7. Comprobación web de un equipo antiguo (sólo TLS 1.0)'
        $openssl = @("$env:ProgramFiles\Git\mingw64\bin\openssl.exe", "$env:ProgramFiles\OpenSSL\bin\openssl.exe",
                     "$env:ProgramFiles\Git\usr\bin\openssl.exe") + @(Get-Command openssl.exe -ErrorAction SilentlyContinue | ForEach-Object { $_.Source }) |
            Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
        if (-not $openssl) {
            if ($RequireTls10) { Check $false 'hay openssl.exe para el servidor de prueba' }
            else { Write-Warning 'No se encontró openssl.exe: se omite la prueba de TLS 1.0.' }
        }
        else {
            Write-Host "    openssl: $openssl ($((Invoke-Native $openssl @('version')).Out.Trim()))"
            $dir = New-Case 'tls'
            $cert = Join-Path $dir 'cert.pem'; $key = Join-Path $dir 'key.pem'; $cnf = Join-Path $dir 'req.cnf'
            [IO.File]::WriteAllText($cnf, "[req]`ndistinguished_name = dn`nprompt = no`n[dn]`nCN = localhost`n", $utf8)
            $r = Invoke-Native $openssl @('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', $key, '-out', $cert, '-days', '2', '-config', $cnf)
            if ($r.Code -ne 0 -or -not (Test-Path $cert)) { Check $false "openssl genera un certificado de prueba: $($r.Out)" }
            else {
                $oldPort = Get-FreePort; $newPort = Get-FreePort
                while ($newPort -eq $oldPort) { $newPort = Get-FreePort }
                $servers = @()
                try {
                    # -www responde a cualquier GET con una página de estado (HTTP/1.0 200).
                    $servers += Start-Process $openssl -PassThru -WindowStyle Hidden -ArgumentList @('s_server', '-accept', "127.0.0.1:$oldPort",
                        '-cert', "`"$cert`"", '-key', "`"$key`"", '-tls1', '-cipher', 'DEFAULT:@SECLEVEL=0', '-www', '-quiet')
                    $servers += Start-Process $openssl -PassThru -WindowStyle Hidden -ArgumentList @('s_server', '-accept', "127.0.0.1:$newPort",
                        '-cert', "`"$cert`"", '-key', "`"$key`"", '-tls1_2', '-www', '-quiet')
                    Check ((Wait-Port $oldPort) -and (Wait-Port $newPort)) 'arrancan los servidores de prueba (TLS 1.0 y TLS 1.2)'

                    # ¿Este Windows admite TLS 1.0 como cliente? Si no, la prueba no puede hacerse aquí.
                    $tls10 = $false
                    $tcp = New-Object Net.Sockets.TcpClient
                    try {
                        $tcp.Connect('127.0.0.1', $oldPort)
                        $cb = [Net.Security.RemoteCertificateValidationCallback] { param($a, $b, $c, $d) $true }
                        $ssl = New-Object Net.Security.SslStream($tcp.GetStream(), $false, $cb)
                        $ssl.AuthenticateAsClient('localhost', $null, [Security.Authentication.SslProtocols]::Tls, $false)
                        $tls10 = $ssl.SslProtocol -eq [Security.Authentication.SslProtocols]::Tls
                        $ssl.Dispose()
                    } catch {
                        Write-Host "    TLS 1.0 desde PowerShell: $($_.Exception.GetBaseException().Message)"
                        # Las máquinas de GitHub Actions lo desactivan en el registro (Enabled=0) y el cambio pide reiniciar
                        $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.0\Client'
                        $reg = Get-ItemProperty $key -ErrorAction SilentlyContinue
                        Write-Host "    Registro SCHANNEL, TLS 1.0 Client: Enabled=$($reg.Enabled) DisabledByDefault=$($reg.DisabledByDefault)"
                    }
                    finally { $tcp.Close() }
                    $os = (Get-CimInstance Win32_OperatingSystem).Caption

                    if (-not $tls10) {
                        if ($RequireTls10) { Check $false "este Windows ($os) admite TLS 1.0 como cliente" }
                        else { Write-Warning "Este Windows ($os) no admite TLS 1.0 como cliente: se omite la prueba del equipo antiguo." }
                    }
                    else {
                        Write-Host "    $os admite TLS 1.0 como cliente"
                        Write-Config $dir @{
                            UpdateCheck = $false; HistoryDays = 7
                            Targets = @(
                                @{ Id = 'old'; Name = 'Antiguo'; Check = 'http'; Url = "https://127.0.0.1:$oldPort/"; Insecure = $true; IntervalMs = 5000; DownAfter = 1 },
                                @{ Id = 'strict'; Name = 'Antiguo estricto'; Check = 'http'; Url = "https://127.0.0.1:$oldPort/estricto"; Insecure = $false; IntervalMs = 5000; DownAfter = 1 },
                                @{ Id = 'new'; Name = 'Moderno'; Check = 'http'; Url = "https://127.0.0.1:$newPort/"; Insecure = $true; IntervalMs = 5000; DownAfter = 1 }
                            )
                        }
                        $m = Start-Monitor $dir
                        try {
                            $byName = { param($st, $n) @($st.targets | Where-Object { $_.name -eq $n })[0] }
                            $state = Wait-State $m {
                                param($st)
                                ((& $byName $st 'Antiguo').state -eq 'up') -and ((& $byName $st 'Moderno').state -eq 'up') -and ((& $byName $st 'Antiguo estricto').state -eq 'down')
                            } 45
                            $old = & $byName $state 'Antiguo'; $strict = & $byName $state 'Antiguo estricto'; $new = & $byName $state 'Moderno'
                            Check ($old.state -eq 'up') "el equipo con sólo TLS 1.0 responde en línea (estado $($old.state), $($old.error))"
                            Check ($strict.state -eq 'down') "sin «aceptar certificados no válidos» sigue fallando (estado $($strict.state), $($strict.short))"
                            Check ($new.state -eq 'up') "el servidor TLS 1.2 responde en línea (estado $($new.state), $($new.error))"
                        } finally { Stop-Monitor $m }
                    }
                } finally {
                    foreach ($s in $servers) { try { if (-not $s.HasExited) { $s.Kill() } } catch { } }
                }
            }
        }
    }

    # ------------------------------------------------------------------ 8. Telegram: grupo que cambia de identificador
    if ($Cases -contains 8) {
        Step '8. Avisos por Telegram: grupo que pasa a supergrupo y chat que rechaza al bot'
        $dir = New-Case 'migrado'
        $tgPort = Get-FreePort
        $tgDir = Join-Path $dir 'tg'
        New-Item -ItemType Directory -Force $tgDir | Out-Null
        $tgJob = Start-Job -ArgumentList $tgPort, $tgDir -ScriptBlock {
            param($port, $out)
            $l = New-Object Net.HttpListener
            $l.Prefixes.Add("http://localhost:$port/")
            $l.Start()
            $n = 0
            while ($true) {
                # GetContext() a secas no se puede interrumpir, y Stop-Job esperaría sin fin a la siguiente petición
                $wait = $l.BeginGetContext($null, $null)
                while (-not $wait.AsyncWaitHandle.WaitOne(200)) { }
                $ctx = $l.EndGetContext($wait)
                $body = (New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8)).ReadToEnd()
                $chat = ''; try { $chat = [string]($body | ConvertFrom-Json).chat_id } catch { }
                $answer = '{"ok":true,"result":{"message_id":1}}'
                if ($chat -eq '-4001') {
                    $ctx.Response.StatusCode = 400
                    $answer = '{"ok":false,"error_code":400,"description":"Bad Request: group chat was upgraded to a supergroup chat","parameters":{"migrate_to_chat_id":-1001234567890}}'
                }
                elseif ($chat -eq '-4002') {
                    $ctx.Response.StatusCode = 403
                    $answer = '{"ok":false,"error_code":403,"description":"Forbidden: bot was kicked from the group chat"}'
                }
                $n++
                [IO.File]::WriteAllText((Join-Path $out ('{0:D4}.txt' -f $n)), $chat, (New-Object Text.UTF8Encoding $false))
                $bytes = [Text.Encoding]::UTF8.GetBytes($answer)
                $ctx.Response.ContentType = 'application/json'
                $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                $ctx.Response.Close()
            }
        }
        try {
            Check (Wait-Port $tgPort 20) 'arranca el servidor simulado de Telegram'
            Add-Type -AssemblyName System.Security
            $tokenEnc = [Convert]::ToBase64String([Security.Cryptography.ProtectedData]::Protect(
                [Text.Encoding]::UTF8.GetBytes('123456789:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'),
                [Text.Encoding]::UTF8.GetBytes('MonitorIPs.Telegram.v1'), 'CurrentUser'))
            Write-Config $dir @{
                Targets = @(@{ Id = 'm1'; Name = 'Equipo'; Host = '192.0.2.1'; Group = ''; IntervalMs = 1000; Check = 'ping'; DownAfter = 1 })
                TimeoutMs = 300; UpdateCheck = $false; HistoryDays = 7
                TelegramEnabled = $true; TelegramTokenEnc = $tokenEnc; TelegramBot = '@prueba'
                TelegramChats = @(@{ Id = '-4001'; Name = 'Grupo' }, @{ Id = '-4002'; Name = 'Expulsado' }, @{ Id = '777'; Name = 'Yo' })
                TelegramDown = $true; TelegramUp = $false; TelegramCert = $false; TelegramAllGroups = $true; TelegramMinDownMin = 0
            }
            $env:MONITORIPS_TG_API = "http://localhost:$tgPort"
            try { $m = Start-Monitor $dir } finally { Remove-Item Env:\MONITORIPS_TG_API -ErrorAction SilentlyContinue }
            try {
                $deadline = (Get-Date).AddSeconds(45); $chats = @()
                while ((Get-Date) -lt $deadline -and -not ($chats -contains '777')) {
                    Start-Sleep -Seconds 1
                    $chats = @(Get-ChildItem $tgDir -Filter '*.txt' | ForEach-Object { [IO.File]::ReadAllText($_.FullName, $utf8) } | Where-Object { $_ })
                }
                Check ($chats -contains '-1001234567890') ('el aviso llega al identificador nuevo (' + ($chats -join ', ') + ')')
                Check ($chats -contains '777') 'un chat que falla no impide avisar a los demás'
            } finally { Stop-Monitor $m }
            $ids = @((Read-Config (Join-Path $dir 'config.json'))['TelegramChats'] | ForEach-Object { $_['Id'] })
            Check (($ids -join ',') -eq '-1001234567890,-4002,777') ('el identificador nuevo queda guardado (' + ($ids -join ', ') + ')')
            $log = Join-Path $dir 'logs\errores.log'
            Check ((Test-Path $log) -and ([IO.File]::ReadAllText($log, $utf8) -match 'Telegram: .*Expulsado.*403')) 'el rechazo definitivo queda en logs\errores.log'
        } finally {
            Stop-Job $tgJob -ErrorAction SilentlyContinue
            Remove-Job $tgJob -Force -ErrorAction SilentlyContinue
        }
    }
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
