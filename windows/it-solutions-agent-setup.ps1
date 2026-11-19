# IT-Solutions Asset-Collector - Setup-Installer
# ================================================
# Einmal pro Kundenrechner ALS ADMINISTRATOR ausfuehren (Windows PowerShell 5.1 oder neuer).
# Richtet alles selbst ein:
#   1. Enrollment beim CRM  -> Agent-Token   (Kundennummer + kurzlebiger Installationscode)
#   2. Collector + Config nach C:\ProgramData\IT-Solutions\Agent\   (Signatur wird vorher geprueft)
#      Nur der Unterordner Agent wird auf SYSTEM + Administratoren beschraenkt; der Elternordner bleibt unberuehrt.
#   3. Scheduled Task (SYSTEM, alle 2 h, ueberlebt Reboot)
#   4. Erster Scan sofort - und Kontrolle, dass der Bericht im CRM angekommen ist
#
# Der Collector liest Systemdaten und sendet sie ans CRM. Fernbefehle (Updates) fuehrt er nur aus,
# wenn sie im CRM fuer dieses Geraet freigegeben sind (Opt-in, Default aus).
#
# Kurzform (ohne Datei, Admin-PowerShell) - den fertigen Befehl liefert managed.it-villach.at/agents:
#   [Net.ServicePointManager]::SecurityProtocol='Tls12'; & ([scriptblock]::Create((irm https://managed.it-villach.at/agent/it-solutions-agent-setup.ps1))) -CustomerNo 10033 -Code K7M2-9QXA
# Altweg mit Enrollment-Key bzw. vorab angelegtem Agent-Token:
#   ... -CustomerNo 10033 -EnrollmentKey enr_...      oder      ... -Token ita_...
# -Force installiert neu und legt ein NEUES Token an (sonst bleibt ein vorhandenes Token erhalten).
param([string]$CustomerNo, [string]$Code, [string]$EnrollmentKey, [string]$Token, [switch]$Force)

$ErrorActionPreference = "Stop"
# Windows PowerShell 5.1 nutzt per Default TLS 1.0/1.1 - moderne Server lehnen
# das ab. TLS 1.2 erzwingen, sonst scheitert jeder HTTPS-Call.
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$CrmBase     = "https://managed.it-villach.at"
# Oeffentlicher Schluessel zur Pruefung der Collector-Signatur (identisch mit dem im Collector).
$SigningKeyXml = '<RSAKeyValue><Modulus>uAxspiYovBEcA7viyD9y1pDu+gw4n/ASAGAgLZHCURTOYeD6Az/Udz8JavYAf7SQmISWfe28nVhzskliDyYyy23RiS9NpEnS0tqMXBNr+tKz29N4wOhTdyhqsIyAulxN9rK+VA+WyF9lNBmTI94OvUJ3qeebgrJpHThdVILVVhqQVwUjTJvq2ZQDoCZcofdGYVWowBRyCewoW9KMnDsoEGXy/1/nuxKRB4GicQMo4P5+HMWbNQFf+c5n+qGKE3N4TdPUHQOE38i25y5zgJ8e88Olqhla2cKfhU5wwJhZ5JgvR/R6BSt0QAxdXmkOLtfjH8SWIyHLdaUXRQyWPo4cb2bDaUsEbL3R7IapkqejvGwQJMsamoGU9xVUP0+Cj/UlpVYWQ1wSmFnIZS02LG7bpAIfkeUEhc/3/iu2nJ/PV2dROIHZ1rlxNBwcmWb0QnaYEYHd1IGHdVCMBpx2ggmgChphkbhhaGd3r84ZRt3SmIefwmx025R/CgSX/6Fvsqih</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>'
# Zweiter Schluessel (ab Collector v20, siehe collector.ps1).
$SigningKeyBackupXml = '<RSAKeyValue><Modulus>7+5/Kc1CjYdIwYuR0rKP2u0vz21GwxbNOJWAUmoEfIZzjd8gYE/FcUiDtKxTOeQ6RnijhnDNrXwAp15iX7MZe/6k3IgO5O9y0KyYAtAYwyuZRv1FxKGgjjUF9LKoDyTom+onvkVbMJac8gb+KdYi6zHwwXRTpDFm6VIWvaofLfsr9GggMrazGFi0gBxWNIJdnhrRCGM9Qy7MHkg0kqB1ohggfzDH6kcUvOZ1/lhAE1DIACeklgROtI+4ZcklJG6c8bk+JPSGkljVo5R90AAhcDS4QbM2ctFz8yAS3h+ITrQ9oYuDinn9JDMg+zSqNnzV8Xur/r2PZDizxOxmpfla8eaOd9J75MJCGEc6CF9xBI4ssyVIRnfw/AMd1Wu7mn4THpllU3hNEKHvmUTCmfupL9V1vg4KxvPGuAqTJTD48wDjrtzL2iS2QcYEyvqVEZgWbkA+ma/qHuBvoqSJPz0s7MbjlAmd4W1/oZpBwC81Ip7rtUp3n0MSsQcp0UT81Pq9</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>'
# Daten (Token, Zustand, Protokoll): nur SYSTEM + Administratoren.
$InstallDir  = "C:\ProgramData\IT-Solutions\Agent"
# Programm (ab Collector v20): unter Program Files kann kein Benutzer etwas anlegen oder austauschen.
# Unter ProgramData darf jeder Benutzer Ordner anlegen - wer "IT-Solutions" vor der Installation selbst
# angelegt hat, koennte den Unterordner samt Skript ersetzen, und das Skript laeuft als SYSTEM.
$CodeDir     = Join-Path (Join-Path $env:ProgramFiles "IT-Solutions") "Agent"
$TaskName    = "IT-Solutions Asset-Collector"
$LogFile     = Join-Path $InstallDir "setup.log"

function Log($msg) { try { if (Test-Path $InstallDir) { Add-Content -Path $LogFile -Value ("{0} {1}" -f (Get-Date -Format s), $msg) } } catch {} }
function Fail($msg) {
  Write-Host ""
  Write-Host "FEHLER: $msg" -ForegroundColor Red
  Log "FEHLER: $msg"
  exit 1
}

# --- Administrator? (Selbst-Erhoehung nur, wenn als Datei gestartet; aus dem Speicher gibt es keinen Pfad) ---
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
  if ($PSCommandPath) {
    Write-Host "Starte mit Administrator-Rechten neu..." -ForegroundColor Yellow
    $passArgs = ""
    if ($CustomerNo)    { $passArgs += " -CustomerNo `"$CustomerNo`"" }
    if ($Code)          { $passArgs += " -Code `"$Code`"" }
    if ($EnrollmentKey) { $passArgs += " -EnrollmentKey `"$EnrollmentKey`"" }
    if ($Token)         { $passArgs += " -Token `"$Token`"" }
    if ($Force)         { $passArgs += " -Force" }
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-ExecutionPolicy Bypass -File `"$PSCommandPath`"$passArgs"
    exit
  }
  Fail "Bitte in einer ADMINISTRATOR-PowerShell ausfuehren (Start -> PowerShell -> Rechtsklick -> Als Administrator ausfuehren)."
}

Write-Host ""
Write-Host "=== IT-Solutions Asset-Collector - Setup ===" -ForegroundColor Cyan
Write-Host ""

# --- Vorab-Pruefungen ---
if ($PSVersionTable.PSVersion.Major -lt 5) { Fail "Windows PowerShell 5.1 oder neuer wird benoetigt (gefunden: $($PSVersionTable.PSVersion))." }
try {
  $cs = Get-CimInstance Win32_ComputerSystem
  if ($cs.DomainRole -ge 4) {
    Write-Host "Hinweis: Das ist ein Domaenencontroller. Mit install-fleet.ps1 (Befehl unter managed.it-villach.at/agents) kommen alle Server der Domaene auf einmal." -ForegroundColor Yellow
  }
} catch {}

if (-not $Token) {
  if (-not $CustomerNo) { $CustomerNo = Read-Host "Kundennummer" }
  if (-not $Code -and -not $EnrollmentKey) { $Code = Read-Host "Installationscode (XXXX-XXXX)" }
  $CustomerNo = "$CustomerNo".Trim()
  if ($CustomerNo -notmatch '^\d{3,8}$') { Fail "Die Kundennummer '$CustomerNo' ist keine Zahl (Platzhalter nicht ersetzt?)." }
  if ($Code) {
    $Code = "$Code".Trim().ToUpper()
    if ($Code -notmatch '^[2-9A-HJKMNP-Z]{4}-?[2-9A-HJKMNP-Z]{4}$') { Fail "Der Installationscode '$Code' hat nicht das Format XXXX-XXXX (ohne 0, O, 1, I, L)." }
  } else {
    $EnrollmentKey = "$EnrollmentKey".Trim()
    if ($EnrollmentKey -notmatch '^enr_[0-9a-f]{20,}$') { Fail "Der Enrollment-Key sieht nicht richtig aus (erwartet enr_ + Zeichen). Besser den Installationscode verwenden: managed.it-villach.at/agents" }
  }
}

Write-Host "Pruefe Verbindung zum CRM ..." -ForegroundColor Cyan
try {
  $null = Invoke-WebRequest -Uri "$CrmBase/agent/collector.ps1.sig" -UseBasicParsing -TimeoutSec 20
} catch {
  Fail "Das CRM ($CrmBase) ist von diesem Rechner nicht erreichbar: $($_.Exception.Message). Internet/Proxy/Firewall (ausgehend HTTPS 443) pruefen."
}

# --- Eigener Unterordner C:\ProgramData\IT-Solutions\Agent (v19) -----------------
# Nur der Agent-Ordner ist auf SYSTEM + Administratoren beschraenkt (Token). Den Elternordner nutzt der
# IT-Solutions-Anmeldestandard (Laufwerke, Desktop-Info, Starter, Logs) - dessen Skripte laufen als normaler
# Benutzer und brauchen Lesezugriff. Bis v18 lag der Agent direkt im Elternordner und hat dort die Vererbung
# abgeschaltet; der Umzug unten holt das nach (Token bleibt, kein neues Enrollment).
# Dieser Block steht gleichlautend in collector.ps1.
$AgentLegacyDir = Join-Path $env:ProgramData "IT-Solutions"
$AgentDir       = Join-Path $AgentLegacyDir "Agent"
$AgentAdminSids = @("S-1-5-18", "S-1-5-32-544")   # SYSTEM, Administratoren (sprachunabhaengig)

function Protect-AgentDir {
  New-Item -ItemType Directory -Force -Path $AgentDir | Out-Null
  $acl = (Get-Item $AgentDir).GetAccessControl("Access")
  $acl.SetAccessRuleProtection($true, $false)
  foreach ($r in @($acl.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier]))) { [void]$acl.RemoveAccessRuleSpecific($r) }
  foreach ($sid in $AgentAdminSids) {
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
      (New-Object System.Security.Principal.SecurityIdentifier $sid), "FullControl", "ContainerInherit,ObjectInherit", "None", "Allow")))
  }
  (Get-Item $AgentDir).SetAccessControl($acl)
}

# Vom alten Agent gesperrt? = Vererbung aus und ausschliesslich SYSTEM/Administratoren eingetragen.
function Test-AgentLockedAcl($acl) {
  if (-not $acl.AreAccessRulesProtected) { return $false }
  $rules = @($acl.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier]))
  if ($rules.Count -eq 0) { return $false }
  foreach ($r in $rules) { if ($AgentAdminSids -notcontains $r.IdentityReference.Value) { return $false } }
  return $true
}

# Aufgaben lesen/aendern mit Rueckfall auf schtasks.exe (v24). Auf manchen Geraeten ist die Aufgabenverwaltung
# teilweise kaputt: Get-ScheduledTask bricht mit "Das System kann die angegebene Datei nicht finden" ab, schtasks
# funktioniert (beobachtet am 12.11.2026). Der Umzug hat dort die Aufgaben nicht umgestellt, das alte Skript aber
# geloescht - danach lief der Agent nicht mehr. Gelesen wird deshalb auf beiden Wegen; geloescht wird erst, wenn
# die Aufgabe nachweislich auf den neuen Pfad zeigt.
# schtasks.exe ueber eine Funktion aufrufen (Test-Collector.ps1 ersetzt sie durch ein Testdoppel)
function Invoke-Schtasks { & (Join-Path $env:windir "System32\schtasks.exe") @args }
function Get-AgentTaskXml([string]$Name) {
  $out = Invoke-Schtasks /query /tn $Name /xml 2>$null
  if ($LASTEXITCODE -ne 0 -or -not $out) { return $null }
  return ($out -join "`r`n")
}
# Argumente der ersten Aktion; $null, wenn es die Aufgabe nicht gibt.
function Get-AgentTaskArguments([string]$Name) {
  try {
    $t = Get-ScheduledTask -TaskName $Name -ErrorAction Stop
    return [string]$t.Actions[0].Arguments
  } catch {}
  $xml = Get-AgentTaskXml $Name
  if (-not $xml) { return $null }
  $m = [regex]::Match($xml, '<Arguments>([^<]*)</Arguments>')
  if (-not $m.Success) { return "" }
  return [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value)
}
# Ersetzt in den Argumenten der Aufgabe $Old durch $New. Liefert $true, wenn etwas geaendert wurde; wirft, wenn die
# Aufgabe danach nicht auf $New zeigt.
function Set-AgentTaskPath([string]$Name, [string]$Old, [string]$New) {
  $args0 = Get-AgentTaskArguments $Name
  if ($null -eq $args0 -or $args0 -notmatch [regex]::Escape($Old)) { return $false }
  $done = $false
  try {
    $t = Get-ScheduledTask -TaskName $Name -ErrorAction Stop
    $act = $t.Actions[0]
    $act.Arguments = $act.Arguments -replace [regex]::Escape($Old), $New.Replace('$', '$$')
    Set-ScheduledTask -TaskName $Name -Action $act -ErrorAction Stop | Out-Null
    $done = $true
  } catch {}
  if (-not $done) {
    $xml = Get-AgentTaskXml $Name
    if (-not $xml) { throw "Aufgabe $Name nicht lesbar" }
    $tmp = Join-Path $env:TEMP ("its-task-" + [guid]::NewGuid().ToString("N") + ".xml")
    try {
      [IO.File]::WriteAllText($tmp, $xml.Replace([System.Security.SecurityElement]::Escape($Old), [System.Security.SecurityElement]::Escape($New)).Replace($Old, $New), [Text.Encoding]::Unicode)
      $null = Invoke-Schtasks /create /tn $Name /xml $tmp /f 2>&1
    } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
  }
  $now = Get-AgentTaskArguments $Name
  if ($null -eq $now -or $now -notmatch [regex]::Escape($New) -or $now -match [regex]::Escape($Old)) {
    throw "Aufgabe $Name zeigt nach dem Umstellen nicht auf $New"
  }
  return $true
}

# Liefert $true, wenn es etwas umzuziehen gab. Wirft bei Fehlern, BEVOR am alten Ort etwas geloescht wird.
function Move-AgentToSubdir {
  $legacyScript = Join-Path $AgentLegacyDir "collector.ps1"
  if (-not (Test-Path (Join-Path $AgentLegacyDir "agent-config.json")) -and -not (Test-Path $legacyScript)) { return $false }
  Protect-AgentDir
  # Kopieren statt Verschieben: die Kopie erbt die Rechte des Agent-Ordners. Was im Ziel schon liegt, bleibt.
  foreach ($f in "agent-config.json", "collector.ps1", "setup.log") {
    $src = Join-Path $AgentLegacyDir $f; $dst = Join-Path $AgentDir $f
    if ((Test-Path $src) -and -not (Test-Path $dst)) { Copy-Item -Path $src -Destination $dst }
  }
  $newScript = Join-Path $AgentDir "collector.ps1"
  # Wirft, wenn eine Aufgabe nicht umgestellt werden kann - dann bleibt am alten Ort alles liegen.
  foreach ($name in "IT-Solutions Asset-Collector", "IT-Solutions Agent Poll") { [void](Set-AgentTaskPath $name $legacyScript $newScript) }
  foreach ($f in "agent-config.json", "collector.ps1", "collector.ps1.bak", "collector.ps1.new", "setup.log") {
    Remove-Item -Force -ErrorAction SilentlyContinue -Path (Join-Path $AgentLegacyDir $f)
  }
  $acl = (Get-Item $AgentLegacyDir).GetAccessControl("Access")
  if (Test-AgentLockedAcl $acl) {
    $acl.SetAccessRuleProtection($false, $true)
    (Get-Item $AgentLegacyDir).SetAccessControl($acl)   # nur DACL (Set-Acl will sonst auch die SACL schreiben)
  }
  return $true
}

# Verknuepfungen (Junction, Symlink) an den Agent-Ordnern ablehnen: ueber sie wuerde das Setup als
# Administrator in ein fremdes Ziel schreiben.
foreach ($pth in $AgentLegacyDir, $AgentDir, $CodeDir) {
  $item = Get-Item -LiteralPath $pth -Force -ErrorAction SilentlyContinue
  if ($item -and (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
    Fail "$pth ist eine Verknuepfung und kein normaler Ordner - Installation abgebrochen. Bitte den Ordner pruefen und entfernen."
  }
}
# Hat ein Benutzer den Datenordner vorab angelegt, gehoert er ihm: Besitz an die Administratoren geben,
# bevor die Rechte gesetzt werden (der Besitzer koennte sie sonst jederzeit wieder aendern).
if (Test-Path -LiteralPath $AgentDir) {
  $owner = $null
  try { $owner = (Get-Item -LiteralPath $AgentDir -Force).GetAccessControl("Owner").GetOwner([System.Security.Principal.SecurityIdentifier]).Value } catch {}
  if (-not ($owner -and ($AgentAdminSids -contains $owner))) {
    & (Join-Path $env:windir "System32\icacls.exe") $AgentDir /setowner "*S-1-5-32-544" /T /C /Q 2>&1 | Out-Null
    Write-Host "Hinweis: Der Agent-Ordner gehoerte nicht den Administratoren - Besitz wurde zurueckgesetzt." -ForegroundColor Yellow
  }
}

# Vorhandene Installation (bis v18 direkt in C:\ProgramData\IT-Solutions) umziehen - Token bleibt erhalten.
try {
  if (Move-AgentToSubdir) { Write-Host "Vorhandene Installation nach $InstallDir umgezogen." -ForegroundColor Yellow }
} catch { Fail "Umzug der vorhandenen Installation nach $InstallDir fehlgeschlagen: $($_.Exception.Message)" }
# Ordner VOR dem Ablegen des Tokens sperren (nur SYSTEM + Administratoren).
Protect-AgentDir
Log "Setup gestartet auf $($env:COMPUTERNAME) (PowerShell $($PSVersionTable.PSVersion))"

# --- 1. Enrollment ---
Write-Host "`n[1/4] Anmeldung beim CRM..." -ForegroundColor Cyan
$cfgPath = Join-Path $InstallDir "agent-config.json"
$resp = $null
if ($Token) {
  # Token wurde vorab im CRM angelegt - kein Enrollment noetig.
  $resp = [pscustomobject]@{ ok = $true; token = $Token; reportUrl = "/api/agent/report"; customerName = "(Token vorab im CRM angelegt)" }
} elseif ((Test-Path $cfgPath) -and -not $Force) {
  # Schon installiert: vorhandenes Token behalten (sonst entsteht bei jedem Lauf ein doppelter Eintrag im CRM).
  try {
    $old = Get-Content $cfgPath -Raw | ConvertFrom-Json
    if ($old.token) {
      $u = [uri]$old.reportUrl
      $resp = [pscustomobject]@{ ok = $true; token = $old.token; reportUrl = $u.AbsolutePath; customerName = "(bereits angemeldet)" }
      Write-Host "      Dieser Rechner ist schon angemeldet - vorhandenes Token bleibt (mit -Force neu anmelden)." -ForegroundColor Yellow
    }
  } catch {}
}
if (-not $resp) {
  $payload = @{ customerNo = $CustomerNo; hostname = $env:COMPUTERNAME }
  if ($Code) { $payload.installCode = $Code } else { $payload.enrollmentKey = $EnrollmentKey }
  $lastErr = $null
  foreach ($try in 1..3) {
    try {
      $resp = Invoke-RestMethod -Method Post -Uri "$CrmBase/api/agent/enroll" -ContentType "application/json" -TimeoutSec 30 -Body ($payload | ConvertTo-Json)
      break
    } catch {
      $lastErr = $_
      $status = 0
      try { $status = [int]$_.Exception.Response.StatusCode } catch {}
      if ($status -ge 400 -and $status -lt 500) {
        # Inhaltliche Ablehnung (falscher/abgelaufener Code ...): nicht wiederholen, Meldung des CRM zeigen
        $detail = $_.Exception.Message
        try { $detail = (New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd() | ConvertFrom-Json | Select-Object -ExpandProperty error } catch {}
        Fail "Anmeldung abgelehnt: $detail"
      }
      Write-Host "      Versuch $try von 3 fehlgeschlagen ($($_.Exception.Message))" -ForegroundColor Yellow
      Start-Sleep -Seconds (3 * $try)
    }
  }
  if (-not $resp) { Fail "Anmeldung beim CRM nicht moeglich: $($lastErr.Exception.Message)" }
}
if (-not $resp.ok -or -not $resp.token) { Fail "Das CRM lieferte keinen Token." }
Write-Host "      Kunde: $($resp.customerName)" -ForegroundColor Green
Log "Enrollment ok ($($resp.customerName))"

# --- 2. Dateien ablegen ---
Write-Host "[2/4] Collector installieren nach $CodeDir ..." -ForegroundColor Cyan
# Collector + Signatur laden und pruefen, bevor irgendetwas installiert wird.
$wc = New-Object System.Net.WebClient
$collBytes = $wc.DownloadData("$CrmBase/agent/collector.ps1")
$sigText = ([System.Text.Encoding]::ASCII.GetString($wc.DownloadData("$CrmBase/agent/collector.ps1.sig"))).Trim()
$sigOk = $false
foreach ($keyXml in $SigningKeyXml, $SigningKeyBackupXml) {
  $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
  $rsa.FromXmlString($keyXml)
  if ($rsa.VerifyData($collBytes, "SHA256", [Convert]::FromBase64String($sigText))) { $sigOk = $true }
}
if (-not $sigOk) {
  Fail "Signatur des Collectors ungueltig - Installation abgebrochen."
}
New-Item -ItemType Directory -Force -Path $CodeDir | Out-Null
[System.IO.File]::WriteAllBytes((Join-Path $CodeDir "collector.ps1"), $collBytes)
# Reste einer aelteren Installation im Datenordner entfernen (das Programm liegt jetzt unter Program Files).
foreach ($f in "collector.ps1", "collector.ps1.bak", "collector.ps1.new") {
  Remove-Item -Force -ErrorAction SilentlyContinue -LiteralPath (Join-Path $InstallDir $f)
}

@{
  token     = $resp.token
  reportUrl = "$CrmBase$($resp.reportUrl)"
} | ConvertTo-Json | Set-Content -Path $cfgPath -Encoding UTF8

# --- 3. Scheduled Task ---
Write-Host "[3/4] Scheduled Task einrichten..." -ForegroundColor Cyan
$action  = New-ScheduledTaskAction -Execute "powershell.exe" `
  -Argument "-NonInteractive -ExecutionPolicy Bypass -File `"$CodeDir\collector.ps1`""
# RepetitionDuration: TimeSpan::MaxValue erzeugt P99999999D... - die Task-XML
# lehnt das ab. Endliche, grosse Dauer (10 Jahre) = praktisch dauerhaft.
$trigger1 = New-ScheduledTaskTrigger -Once -At (Get-Date) `
  -RepetitionInterval (New-TimeSpan -Hours 2) -RepetitionDuration (New-TimeSpan -Days 3650)
$trigger2 = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
# Hoechstlaufzeit 1 Stunde (v24, siehe Set-MainTaskTimeLimit im Collector) statt der Windows-Vorgabe von 72 Stunden
$settings  = New-ScheduledTaskSettingsSet -StartWhenAvailable -DontStopOnIdleEnd -ExecutionTimeLimit (New-TimeSpan -Hours 1)

Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger @($trigger1, $trigger2) `
  -Principal $principal -Settings $settings `
  -Description "IT-Solutions Asset-Collector - sendet Server-Telemetrie ans CRM" | Out-Null
# Pruefen ueber Get-AgentTaskArguments (mit Rueckfall auf schtasks): auf Geraeten mit teilweise kaputter
# Aufgabenverwaltung meldete Get-ScheduledTask hier "nicht angelegt", obwohl die Aufgabe da war.
if ($null -eq (Get-AgentTaskArguments $TaskName)) { Fail "Der geplante Task konnte nicht angelegt werden." }
Log "Task angelegt"

# --- 4. Erster Scan + Kontrolle ---
Write-Host "[4/4] Erster Scan..." -ForegroundColor Cyan
$sent = $false
try {
  $out = (& powershell.exe -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $CodeDir "collector.ps1") 2>&1 | Out-String)
  Log ("Erster Scan: " + $out.Trim())
  if ($out -match "Report gesendet") { $sent = $true } else { Write-Host $out.Trim() -ForegroundColor Yellow }
} catch {
  Log ("Erster Scan Fehler: " + $_.Exception.Message)
  Write-Host "      $($_.Exception.Message)" -ForegroundColor Yellow
}

$trayExe = Join-Path $env:ProgramFiles "IT-Solutions\IT-Solutions-Agent.exe"
if ($sent -and [Environment]::UserInteractive -and (Test-Path $trayExe) -and -not (Get-Process -Name "IT-Solutions-Agent" -ErrorAction SilentlyContinue)) {
  try { Start-Process -FilePath $trayExe; Write-Host "      Symbol im Infobereich gestartet." -ForegroundColor Green } catch {}
}

Write-Host ""
if ($sent) {
  Write-Host "=== Fertig: Bericht ist im CRM angekommen ===" -ForegroundColor Green
  Write-Host "Rechner '$($env:COMPUTERNAME)' ist jetzt im CRM unter Kunde '$($resp.customerName)' sichtbar (Server-Status)." -ForegroundColor Green
  Write-Host "Der Collector meldet sich alle 2 Stunden."
  exit 0
}
Write-Host "=== Installiert, aber der erste Bericht ist NICHT angekommen ===" -ForegroundColor Red
Write-Host "Der Task laeuft im 2-Stunden-Takt weiter. Fehlerursache siehe oben bzw. $LogFile." -ForegroundColor Yellow
Write-Host "Haeufig: Proxy/Firewall blockiert ausgehend HTTPS zu managed.it-villach.at oder falsche Systemzeit." -ForegroundColor Yellow
exit 2
