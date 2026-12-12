# IT-Solutions Asset-Collector
# collector-version: 31
# Infrastruktur-Scan (nur lesend) -> POST an das CRM. Zusaetzlich fuehrt er die FESTEN Befehle
# windows-update, winget-upgrade, rescan, reboot und (ab v31) empty-recycle-bin aus, wenn das CRM sie fuer dieses Geraet
# freigegeben hat (Opt-in) und der Nutzer sie ausgeloest hat. Kein freies Skript.
# Ab v21 richtet er RustDesk als Ausweichweg fuer die Fernwartung ein bzw. entfernt es wieder, wenn das CRM
# es fuer diesen Kunden ein- bzw. ausschaltet (Abschnitt "RustDesk" unten, docs/plan-rustdesk.md).
# Ab v22 kennt er das Kundenkennwort: ein Kennwort fuer alle Geraete eines Kunden, das das CRM vorgibt
# (fixedPassword/passwordRev in der Antwort). Es wird lokal gesetzt, aber nie gespeichert oder zurueckgemeldet;
# im Zustand steht nur seine Kennung (passwordRev). Ohne Kundenkennwort bleibt es beim eigenen Zufallskennwort.
# Ab v23 meldet er zu jedem gestoppten Autostart-Dienst Ausloeser-Start, verzoegerten Start und Exit-Codes
# (servicesDetail) - Grundlage der Selbstheilung (docs/plan-selbstheilung.md).
# Ab v26: eigene Tagesgrenze der Selbstheilung am Geraet, pausierte Dienste werden nicht angefasst, die
# Zustandsdatei wird unter einer Sperre und atomar geschrieben (Haupt- und Poll-Task gleichzeitig).
# Ab v25 Selbstheilung Stufe 1: startet abgestuerzte Autostart-Dienste und aktualisiert Defender-Signaturen,
# wenn das CRM es in der Antwort anweist (selfHeal) - nur Aktionen aus der festen Liste $SelfHealActions.
# Lokal sperren: commands.off, "commands": false oder nur die Selbstheilung "selfHeal": false.
#
# Wird von der Scheduled Task "IT-Solutions Asset-Collector" als SYSTEM
# ausgefuehrt. Konfiguration liegt in agent-config.json daneben.
#
# Ablageorte (ab v20):
#   Programm:  C:\Program Files\IT-Solutions\Agent\collector.ps1   (nur Administratoren/SYSTEM schreiben)
#   Daten:     C:\ProgramData\IT-Solutions\Agent\                   (Token, Zustand; nur Administratoren/SYSTEM)
# Das Programm liegt bewusst NICHT mehr unter ProgramData: dort darf jeder Benutzer Ordner anlegen. Wer den
# Ordner "IT-Solutions" vor der Installation selbst angelegt hat, ist dessen Besitzer und koennte den
# Unterordner samt Skript austauschen - das Skript laeuft als SYSTEM.
#
# Self-Update (signiert): fragt das CRM, welche Version fuer dieses Geraet freigegeben ist, holt
# collector.ps1 + collector.ps1.sig und installiert NUR, wenn die RSA-Signatur zum eingebetteten
# oeffentlichen Schluessel passt, die Version groesser ist als die laufende (kein Downgrade), das Skript
# fehlerfrei parst UND sein Selbsttest (-SelfTest) auf diesem Geraet durchlaeuft. Scheitert der erste echte
# Lauf der neuen Version, stellt die alte sich selbst wieder her.
#
# Test ohne Senden:  powershell -ExecutionPolicy Bypass -File collector.ps1 -DryRun
# Selbsttest:        collector.ps1 -SelfTest   (sammelt ohne zu senden und ohne etwas zu aendern; "SELFTEST-OK <version>")
# Befehle abholen:   collector.ps1 -Poll   (Scheduled Task "IT-Solutions Agent Poll", alle 10 Min.)
# Fernbefehle lokal sperren: leere Datei C:\ProgramData\IT-Solutions\Agent\commands.off anlegen. Sperrt ab v21
# auch RustDesk (wird nicht installiert bzw. entfernt); nur RustDesk sperren: "rustdesk": false in agent-config.json.
# Nur ASCII in dieser Datei (Windows PowerShell 5.1 liest sie ohne BOM als ANSI).
param([switch]$DryRun, [switch]$Poll, [switch]$SelfTest)
# Der Selbsttest ist ein DryRun ohne Update-Pruefung und ohne Netzwerk-Scan (siehe unten).
if ($SelfTest) { $DryRun = $true }

$ErrorActionPreference = "Stop"
# TLS 1.2 erzwingen (Windows PowerShell 5.1 nutzt sonst veraltetes TLS).
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$CollectorVersion = 31
$SigningKeyXml = '<RSAKeyValue><Modulus>uAxspiYovBEcA7viyD9y1pDu+gw4n/ASAGAgLZHCURTOYeD6Az/Udz8JavYAf7SQmISWfe28nVhzskliDyYyy23RiS9NpEnS0tqMXBNr+tKz29N4wOhTdyhqsIyAulxN9rK+VA+WyF9lNBmTI94OvUJ3qeebgrJpHThdVILVVhqQVwUjTJvq2ZQDoCZcofdGYVWowBRyCewoW9KMnDsoEGXy/1/nuxKRB4GicQMo4P5+HMWbNQFf+c5n+qGKE3N4TdPUHQOE38i25y5zgJ8e88Olqhla2cKfhU5wwJhZ5JgvR/R6BSt0QAxdXmkOLtfjH8SWIyHLdaUXRQyWPo4cb2bDaUsEbL3R7IapkqejvGwQJMsamoGU9xVUP0+Cj/UlpVYWQ1wSmFnIZS02LG7bpAIfkeUEhc/3/iu2nJ/PV2dROIHZ1rlxNBwcmWb0QnaYEYHd1IGHdVCMBpx2ggmgChphkbhhaGd3r84ZRt3SmIefwmx025R/CgSX/6Fvsqih</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>'
# Zweiter Schluessel (v20): sein privater Teil liegt getrennt vom ersten (Passwort-Manager, nicht auf dem
# Arbeitsplatz). Geht der erste verloren oder muss er ersetzt werden, laesst sich mit dem zweiten weiter
# signieren - ohne Neuinstallation auf jedem Geraet.
$SigningKeyBackupXml = '<RSAKeyValue><Modulus>7+5/Kc1CjYdIwYuR0rKP2u0vz21GwxbNOJWAUmoEfIZzjd8gYE/FcUiDtKxTOeQ6RnijhnDNrXwAp15iX7MZe/6k3IgO5O9y0KyYAtAYwyuZRv1FxKGgjjUF9LKoDyTom+onvkVbMJac8gb+KdYi6zHwwXRTpDFm6VIWvaofLfsr9GggMrazGFi0gBxWNIJdnhrRCGM9Qy7MHkg0kqB1ohggfzDH6kcUvOZ1/lhAE1DIACeklgROtI+4ZcklJG6c8bk+JPSGkljVo5R90AAhcDS4QbM2ctFz8yAS3h+ITrQ9oYuDinn9JDMg+zSqNnzV8Xur/r2PZDizxOxmpfla8eaOd9J75MJCGEc6CF9xBI4ssyVIRnfw/AMd1Wu7mn4THpllU3hNEKHvmUTCmfupL9V1vg4KxvPGuAqTJTD48wDjrtzL2iS2QcYEyvqVEZgWbkA+ma/qHuBvoqSJPz0s7MbjlAmd4W1/oZpBwC81Ip7rtUp3n0MSsQcp0UT81Pq9</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>'

# Signatur gilt, wenn sie zu EINEM der beiden Schluessel passt (RSA, PKCS#1 v1.5, SHA-256).
function Test-AgentSignature($bytes, $sigText) {
  foreach ($keyXml in $SigningKeyXml, $SigningKeyBackupXml) {
    try {
      $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
      $rsa.FromXmlString($keyXml)
      if ($rsa.VerifyData($bytes, "SHA256", [Convert]::FromBase64String($sigText))) { return $true }
    } catch {}
  }
  return $false
}

# --- Eigener Unterordner C:\ProgramData\IT-Solutions\Agent (v19) -----------------
# Nur der Agent-Ordner ist auf SYSTEM + Administratoren beschraenkt (Token). Den Elternordner nutzt der
# IT-Solutions-Anmeldestandard (Laufwerke, Desktop-Info, Starter, Logs) - dessen Skripte laufen als normaler
# Benutzer und brauchen Lesezugriff. Bis v18 lag der Agent direkt im Elternordner und hat dort die Vererbung
# abgeschaltet; der Umzug unten holt das nach (Token bleibt, kein neues Enrollment).
# Dieser Block steht gleichlautend in it-solutions-agent-setup.ps1.
$AgentLegacyDir = Join-Path $env:ProgramData "IT-Solutions"
$AgentDir       = Join-Path $AgentLegacyDir "Agent"
$AgentAdminSids = @("S-1-5-18", "S-1-5-32-544")   # SYSTEM, Administratoren (sprachunabhaengig)
# Programmordner (v20): unter Program Files koennen Benutzer nichts anlegen oder austauschen.
$CodeDir        = Join-Path (Join-Path $env:ProgramFiles "IT-Solutions") "Agent"
# Nur an diese Hosts wird berichtet und nur von dort kommen Befehle und Updates. Eine untergeschobene
# agent-config.json kann den Agent damit nicht auf einen fremden Server umlenken.
$AllowedHosts   = @("crm.it-villach.at", "managed.it-villach.at")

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

# Ist der Pfad eine Verknuepfung (Junction, Symlink)? Solche Ordner/Dateien fasst der Agent nicht an -
# sonst liesse sich ein Schreibzugriff als SYSTEM auf ein beliebiges Ziel umlenken.
function Test-ReparsePoint($path) {
  $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
  if (-not $item) { return $false }
  return (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

# Datenordner pruefen und noetigenfalls zuruecknehmen (v20). Liefert den Zustand fuer den Bericht:
#   ok | owner-reset | acl-reset | owner-unfixed | acl-unfixed | reparse:<pfad>
#  - Verknuepfung statt Ordner (auch am Elternordner oder an der Konfigurationsdatei): der Aufrufer bricht
#    ab - ueber eine Verknuepfung wuerde SYSTEM in ein fremdes Ziel schreiben.
#  - Besitzer nicht SYSTEM/Administratoren (Ordner wurde von einem Benutzer angelegt oder ausgetauscht):
#    Besitz an die Administratoren, Rechte neu setzen. Was im Ordner liegt, kann dann ein Benutzer
#    hineingelegt haben - das faengt die Host-Pruefung der Konfiguration ab ($AllowedHosts), und das
#    Programm selbst liegt nicht mehr hier. Gelingt die Reparatur nicht, laeuft der Agent weiter und
#    meldet es (ein stummer Agent waere der groessere Schaden).
function Repair-AgentDirTrust {
  foreach ($pth in $AgentLegacyDir, $AgentDir, (Join-Path $AgentDir "agent-config.json")) {
    if (Test-ReparsePoint $pth) { return "reparse:$pth" }
  }
  if (-not (Test-Path -LiteralPath $AgentDir)) { return "ok" }
  $getOwner = { try { (Get-Item -LiteralPath $AgentDir -Force).GetAccessControl("Owner").GetOwner([System.Security.Principal.SecurityIdentifier]).Value } catch { $null } }
  $owner = & $getOwner
  $acl = $null
  try { $acl = (Get-Item -LiteralPath $AgentDir -Force).GetAccessControl("Access") } catch {}
  $ownerOk = ($owner -and ($AgentAdminSids -contains $owner))
  $aclOk = ($acl -and (Test-AgentLockedAcl $acl))
  if ($ownerOk -and $aclOk) { return "ok" }
  $state = "acl-reset"
  if (-not $ownerOk) {
    # icacls setzt die noetigen Privilegien selbst (SetOwner ueber .NET scheitert ohne SeRestorePrivilege).
    $icacls = Join-Path $env:windir "System32\icacls.exe"
    try { & $icacls $AgentDir /setowner "*S-1-5-32-544" /T /C /Q 2>&1 | Out-Null } catch {}
    $owner = & $getOwner
    if (-not ($owner -and ($AgentAdminSids -contains $owner))) { return "owner-unfixed" }
    $state = "owner-reset"
  }
  try { Protect-AgentDir } catch { return "acl-unfixed" }
  return $state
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

# Programm nach Program Files umziehen (v20). Kopiert dieses Skript, stellt beide Aufgaben auf den neuen
# Pfad und raeumt die alten Skriptdateien weg. Liefert $true, wenn umgezogen wurde. Wirft bei Fehlern,
# BEVOR am alten Ort etwas geloescht wird - dann laeuft der Agent vom alten Ort weiter und versucht es
# beim naechsten Lauf erneut.
function Move-CodeToProgramFiles {
  if ($PSScriptRoot -eq $CodeDir) { return $false }
  $target = Join-Path $CodeDir "collector.ps1"
  New-Item -ItemType Directory -Force -Path $CodeDir | Out-Null
  if (Test-ReparsePoint $CodeDir) { throw "Programmordner ist eine Verknuepfung: $CodeDir" }
  # Liegt am Ziel schon dieselbe oder eine NEUERE Version (ein frueherer Umzug ist halb gelungen, die Kopie
  # dort hat sich inzwischen selbst aktualisiert), wird sie nicht ueberschrieben - sonst Rueckschritt.
  $targetVersion = 0
  if (Test-Path -LiteralPath $target) {
    $head = [string](Get-Content -LiteralPath $target -TotalCount 5 -ErrorAction SilentlyContinue | Out-String)
    if ($head -match '(?m)^# collector-version:\s*(\d+)') { $targetVersion = [int]$Matches[1] }
  }
  if ($targetVersion -lt $CollectorVersion) {
    Copy-Item -LiteralPath $PSCommandPath -Destination $target -Force
    $a = (Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash
    $b = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash
    if ($a -ne $b) { throw "Kopie nach $target ist unvollstaendig" }
  }
  # Wirft, wenn eine Aufgabe nicht umgestellt werden kann - dann bleibt das Skript am alten Ort liegen.
  foreach ($name in "IT-Solutions Asset-Collector", "IT-Solutions Agent Poll") { [void](Set-AgentTaskPath $name $PSCommandPath $target) }
  # Erst jetzt am alten Ort aufraeumen - nur Skriptdateien, Konfiguration und Zustand bleiben im Datenordner.
  if ($PSScriptRoot -eq $AgentDir -or $PSScriptRoot -eq $AgentLegacyDir) {
    foreach ($f in "collector.ps1", "collector.ps1.bak", "collector.ps1.new") {
      Remove-Item -Force -ErrorAction SilentlyContinue -LiteralPath (Join-Path $PSScriptRoot $f)
    }
  }
  return $true
}

$agentDirState = "not-checked"
if (-not $DryRun) {
  $moved = $false
  try { $moved = Move-AgentToSubdir } catch { Write-Warning "Umzug nach $AgentDir fehlgeschlagen: $($_.Exception.Message)" }

  # Datenordner pruefen, bevor Konfiguration und Token daraus gelesen werden.
  try { $agentDirState = [string](Repair-AgentDirTrust) } catch { $agentDirState = "check-failed" }
  if ($agentDirState -like "reparse:*") { Write-Error "Agent-Ordner ist eine Verknuepfung - Abbruch ($agentDirState)"; exit 1 }

  $codeMoved = $false
  try { $codeMoved = Move-CodeToProgramFiles } catch { Write-Warning "Umzug nach $CodeDir fehlgeschlagen: $($_.Exception.Message)" }
  if ($codeMoved -or ($moved -and $PSScriptRoot -eq $AgentLegacyDir)) {
    # Diese Instanz laeuft noch vom alten Ort: mit der Kopie am neuen Ort weitermachen.
    $next = Join-Path $(if ($codeMoved) { $CodeDir } else { $AgentDir }) "collector.ps1"
    $runArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $next)
    if ($Poll) { $runArgs += "-Poll" }
    # Ausgabe durchreichen: das Setup wertet "Report gesendet" des ersten Laufs aus.
    & powershell.exe @runArgs
    exit $LASTEXITCODE
  }
}

# Konfiguration und Token liegen im Datenordner. Faellt nur fuer den Uebergang auf den Skriptordner
# zurueck (Umzug nach Program Files nicht gelungen, Skript laeuft noch am alten Ort).
$cfgPath = Join-Path $AgentDir "agent-config.json"
if (-not (Test-Path $cfgPath)) { $cfgPath = Join-Path $PSScriptRoot "agent-config.json" }
if (-not (Test-Path $cfgPath)) { Write-Error "agent-config.json fehlt"; exit 1 }
$cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json
if (-not $cfg.token -or -not $cfg.reportUrl) { Write-Error "Config unvollstaendig"; exit 1 }

# Nur https und nur die eigenen Hosts (siehe $AllowedHosts).
$reportUri = $null
try { $reportUri = [uri][string]$cfg.reportUrl } catch {}
if (-not $reportUri -or $reportUri.Scheme -ne "https" -or ($AllowedHosts -notcontains $reportUri.Host) -or
    $reportUri.AbsolutePath -ne "/api/agent/report") {
  Write-Error "Config abgelehnt: reportUrl zeigt nicht auf das CRM"; exit 1
}

# Konfiguration schreiben (ein Ort fuer alle Aenderungen am Zustand in agent-config.json).
function Save-AgentConfig { $cfg | ConvertTo-Json | Set-Content -Path $cfgPath -Encoding UTF8 }

# Zustand des Agents (Befehlsgrenzen, abgelehnte Updates) - JSON im geschuetzten Datenordner.
$StatePath = Join-Path $AgentDir "agent-state.json"
function Get-AgentState {
  try { return (Get-Content -LiteralPath $StatePath -Raw -ErrorAction Stop | ConvertFrom-Json) } catch { return [pscustomobject]@{} }
}
# v26: Haupt- und Poll-Task koennen gleichzeitig schreiben - Lesen-Aendern-Schreiben unter einer systemweiten
# Sperre, geschrieben ueber eine Zwischendatei (ein abgebrochener Lauf hinterlaesst keine halbe Datei).
# Ohne Sperre (Zeitueberschreitung nach 10 s) wird trotzdem geschrieben - wie bis v25.
function Set-AgentStateValue($name, $value) {
  $lock = $null; $held = $false
  try {
    $lock = New-Object System.Threading.Mutex($false, "Global\ITSolutionsAgentState")
    try { $held = $lock.WaitOne(10000) } catch [System.Threading.AbandonedMutexException] { $held = $true }
  } catch { $lock = $null }
  try {
    $st = Get-AgentState
    if ($st.PSObject.Properties[$name]) { $st.$name = $value } else { $st | Add-Member -NotePropertyName $name -NotePropertyValue $value }
    $tmp = "$StatePath.tmp"
    $st | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $tmp -Encoding UTF8
    # [NullString]: ein $null wuerde als "" uebergeben (ungueltiger Pfad); Replace geht nicht ueberall -> Move
    $done = $false
    if (Test-Path -LiteralPath $StatePath) { try { [IO.File]::Replace($tmp, $StatePath, [NullString]::Value); $done = $true } catch {} }
    if (-not $done) { Move-Item -LiteralPath $tmp -Destination $StatePath -Force }
  } finally {
    if ($lock) { if ($held) { try { $lock.ReleaseMutex() } catch {} }; $lock.Dispose() }
  }
}

# Umzug auf den Agent-Host (2026-10-22): crm.it-villach.at -> managed.it-villach.at. Nur wenn der neue Host von hier
# erreichbar ist (Kunden-Firewalls mit Freigabeliste); sonst bleibt es bei crm, das die Agent-Pfade weiter bedient.
if ($cfg.reportUrl -match '^https://crm\.it-villach\.at/') {
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $newUrl = $cfg.reportUrl -replace '^https://crm\.it-villach\.at/', 'https://managed.it-villach.at/'
    $null = Invoke-WebRequest -Uri ($newUrl -replace '/api/agent/report$', '/agent/collector.ps1.sig') -UseBasicParsing -TimeoutSec 15
    $cfg.reportUrl = $newUrl
    Save-AgentConfig
  } catch {}
}

function Safe($block, $default = $null) {
  try { & $block } catch { return $default }
}

# Wie Safe, misst aber die Dauer je Block (landet als "timing" im Report - so
# sieht man im CRM, welcher Block auf einem Kundenserver langsam ist).
$timing = [ordered]@{}
function Timed($name, $block, $default = $null) {
  $t0 = Get-Date
  $r = Safe $block $default
  $timing[$name] = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1)
  return $r
}

# --- Wiederverwendete Bausteine (Datenerfassung + Befehlsausfuehrung) -------------
# Neustart ausstehend? (Windows Update / Komponentenwartung)
function Test-PendingReboot {
  (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
  (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
}

# v23: Details je gestopptem Auto-Dienst. Ausloeser-Start (Unterschluessel TriggerInfo) und verzoegerter
# Start (DelayedAutostart = 1) aus der Registry, Exit-Codes aus Win32_Service ($exitCodes: Name -> @{ exitCode,
# serviceExitCode }). Dienste mit Ausloeser stehen normal gestoppt und zaehlen im CRM nicht als Ausfall.
# Hoechstens 40 Dienste; $regRoot nur fuer Tests.
function Get-StoppedServiceDetails($names, $exitCodes, $regRoot = "HKLM:\SYSTEM\CurrentControlSet\Services") {
  $out = New-Object System.Collections.ArrayList
  foreach ($n in @($names | Where-Object { $_ } | Select-Object -First 40)) {
    $key = Join-Path $regRoot ([string]$n)
    $p = Safe { Get-ItemProperty -LiteralPath $key -ErrorAction Stop } $null
    $e = if ($exitCodes -and $exitCodes.ContainsKey([string]$n)) { $exitCodes[[string]$n] } else { $null }
    [void]$out.Add([pscustomobject]@{
      name            = [string]$n
      delayed         = [bool]($p -and $p.DelayedAutostart -eq 1)
      trigger         = [bool](Safe { Test-Path -LiteralPath (Join-Path $key "TriggerInfo") } $false)
      exitCode        = if ($e) { $e.exitCode } else { $null }
      serviceExitCode = if ($e) { $e.serviceExitCode } else { $null }
    })
  }
  return $out.ToArray()   # Aufrufer packen mit @() wieder ein
}

# Rollen (ueber Dienste erkannt)
function Get-Roles {
  $r = New-Object System.Collections.ArrayList
  $names = @(Get-Service | Select-Object -ExpandProperty Name)
  if ($names -contains 'NTDS')        { [void]$r.Add('AD-DC') }
  if ($names -contains 'vmms')        { [void]$r.Add('Hyper-V') }
  if ($names -contains 'DHCPServer')  { [void]$r.Add('DHCP') }
  if ($names -contains 'DNS')         { [void]$r.Add('DNS') }
  if ($names -contains 'W3SVC')       { [void]$r.Add('IIS') }
  if (@($names | Where-Object { $_ -match '^MSSQL(\$|SERVER)' }).Count -gt 0) { [void]$r.Add('SQL') }
  if (@($names | Where-Object { $_ -match '^Veeam' }).Count -gt 0) { [void]$r.Add('Veeam') }
  if ($names -contains 'wbengine')    { [void]$r.Add('WinServerBackup') }
  @($r)
}

# Backup-Nachweis: Windows Server Backup und Veeam (Ereignisprotokolle), best-effort, rein lesend.
# "product" bleibt leer, wenn nichts erkannt wird - andere Sicherungsprogramme sieht der Collector nicht.
function Get-BackupInfo($roles) {
  $product = $null; $lastOk = $null; $lastFail = $null; $lastResult = $null; $samples = @(); $anyJobFailed = $false
  if (($roles -contains 'WinServerBackup') -or (Get-WinEvent -ListLog 'Microsoft-Windows-Backup' -ErrorAction SilentlyContinue | Where-Object { $_.RecordCount -gt 0 })) {
    $ok = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Backup'; Id = 4 } -MaxEvents 1 -ErrorAction SilentlyContinue)
    $bad = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Backup'; Id = 5,9,14,17,22,49,50,52,100 } -MaxEvents 1 -ErrorAction SilentlyContinue)
    if ($ok.Count -gt 0 -or $bad.Count -gt 0) {
      $product = 'WindowsServerBackup'
      if ($ok.Count -gt 0)  { $lastOk = $ok[0].TimeCreated }
      if ($bad.Count -gt 0) { $lastFail = $bad[0].TimeCreated }
    }
  }
  if ($roles -contains 'Veeam') {
    # Veeam B&R schreibt "Backup job 'X' finished with Success|Warning|Failed" als Ereignis 190
    # (Backup-Copy: 490) des Anbieters "Veeam MP"; der Text steht in den Eigenschaften, nicht in Message.
    $ve = @(Get-WinEvent -FilterHashtable @{ LogName = 'Veeam Backup'; ProviderName = 'Veeam MP'; Id = 190, 490 } -MaxEvents 100 -ErrorAction SilentlyContinue)
    if ($ve.Count -gt 0) {
      $product = 'Veeam'
      $jobs = @{}
      foreach ($e in $ve) {
        $msg = [string]$e.Message
        if ($msg.Length -lt 5 -and $e.Properties.Count -gt 0) { $msg = [string]$e.Properties[$e.Properties.Count - 1].Value }
        if ($msg -match "[Jj]ob '(.+?)' finished with (\w+)") {
          $jn = $Matches[1]; $res = $Matches[2]
          if (-not $jobs.ContainsKey($jn)) { $jobs[$jn] = [pscustomobject]@{ job = $jn; result = $res; time = $e.TimeCreated } }
          if ($res -match 'Success|Warning') { if (-not $lastOk -or $e.TimeCreated -gt $lastOk) { $lastOk = $e.TimeCreated } }
        }
      }
      # Ein Job, dessen LETZTER Lauf fehlgeschlagen ist, zaehlt als Fehler - auch wenn ein anderer Job spaeter erfolgreich war.
      foreach ($j in $jobs.Values) {
        if ($j.result -match 'Fail|Error') { $anyJobFailed = $true; if (-not $lastFail -or $j.time -gt $lastFail) { $lastFail = $j.time } }
      }
      $samples = @($jobs.Values | ForEach-Object { [pscustomobject]@{ job = $_.job; result = $_.result; time = $_.time.ToUniversalTime().ToString("o") } })
    }
  }
  if ($lastOk -and $lastFail) { $lastResult = $(if ($lastOk -ge $lastFail) { 'success' } else { 'failed' }) }
  elseif ($lastOk) { $lastResult = 'success' } elseif ($lastFail) { $lastResult = 'failed' }
  if ($anyJobFailed) { $lastResult = 'failed' }
  [pscustomobject]@{
    product = $product
    lastSuccess = $(if ($lastOk) { $lastOk.ToUniversalTime().ToString("o") } else { $null })
    lastFailure = $(if ($lastFail) { $lastFail.ToUniversalTime().ToString("o") } else { $null })
    lastResult = $lastResult
    samples = $samples
  }
}

# Winget: Pfad suchen (als SYSTEM ist winget nicht im PATH) und verfuegbare Updates lesen.
function Get-WingetInfo {
  $exe = $null
  $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue
  if ($cmd) { $exe = $cmd.Source }
  if (-not $exe) {
    # Als SYSTEM ist winget nicht im PATH - die App-Installer-Datei direkt suchen.
    $c = @(Resolve-Path 'C:\Program Files\WindowsApps\Microsoft.DesktopAppInstaller_*__8wekyb3d8bbwe\winget.exe' -ErrorAction SilentlyContinue | Sort-Object Path)
    if ($c.Count -gt 0) { $exe = $c[$c.Count - 1].Path }
  }
  if (-not $exe) { return [pscustomobject]@{ available = $false } }
  $ver = ((& $exe --version 2>&1 | Out-String)).Trim()
  $lines = @(((& $exe upgrade --accept-source-agreements --disable-interactivity 2>&1 | Out-String) -split "`r?`n"))
  $sep = -1
  for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^-{5,}\s*$') { $sep = $i; break } }
  $list = New-Object System.Collections.ArrayList
  if ($sep -ge 1) {
    # Spalten nach den Positionen der Kopfzeile schneiden (Namen koennen Leerzeichen enthalten).
    $starts = @([regex]::Matches($lines[$sep - 1], '(?<=^|\s{2,})\S+(?:\s\S+)*') | ForEach-Object { $_.Index })
    if ($starts.Count -ge 4) {
      for ($i = $sep + 1; $i -lt $lines.Count; $i++) {
        $ln = $lines[$i].TrimEnd()
        if (-not $ln) { break }
        $cut = @(); for ($k = 0; $k -lt $starts.Count; $k++) {
          $from = $starts[$k]; $to = if ($k + 1 -lt $starts.Count) { $starts[$k + 1] } else { $ln.Length }
          if ($from -ge $ln.Length) { $cut += '' } else { $cut += $ln.Substring($from, [math]::Min($to, $ln.Length) - $from).Trim() }
        }
        # Gueltige Paket-ID: ohne Leerzeichen, mit Buchstaben, keine reine Versionsnummer (Fusstext der Ausgabe ausfiltern).
        if ($cut[1] -match '^[A-Za-z0-9][A-Za-z0-9._+-]*$' -and $cut[1] -match '[A-Za-z]' -and $cut[1] -notmatch '^[\d.]+$' -and $list.Count -lt 60) {
          [void]$list.Add([pscustomobject]@{ name = $cut[0]; id = $cut[1]; version = $cut[2]; available = $cut[3] })
        }
      }
    }
  }
  [pscustomobject]@{ available = $true; version = $ver; upgrades = @($list) }
}

function Get-WingetExe {
  $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  $c = @(Resolve-Path 'C:\Program Files\WindowsApps\Microsoft.DesktopAppInstaller_*__8wekyb3d8bbwe\winget.exe' -ErrorAction SilentlyContinue | Sort-Object Path)
  if ($c.Count -gt 0) { return $c[$c.Count - 1].Path }
  return $null
}

# --- Benutzerdaten auf C: messen, Papierkorb leeren (v31) ---------------------------------------------
# Downloads und Papierkorb sind Benutzerdaten: die Selbstheilung (disk-cleanup) laesst sie aus. Der Collector
# meldet nur ihre Groesse (userData), damit im CRM sichtbar ist, wo der Platz liegt. Geloescht wird davon
# ausschliesslich der Papierkorb, nur per Fernbefehl "empty-recycle-bin" und nur Eintraege, die seit mindestens
# $RecycleMinAgeDays Tagen im Papierkorb liegen. Downloads werden nie geloescht. Verknuepfte Ordner
# (Junction/Symlink) werden weder vermessen noch betreten.
$RecycleMinAgeDays = 30
$UserDataMaxSeconds = 60
$RecycleEmptyMaxSeconds = 300

function Get-RecycleBinRoot { return (Join-Path $env:SystemDrive '$Recycle.Bin') }

# Eintraege des Papierkorbs: je geloeschtem Objekt eine $I-Datei (Groesse ab Byte 8, Loeschzeit als FILETIME ab
# Byte 16 - gleich in Format 1 und 2) und daneben das Objekt selbst ($R..., Datei oder Ordner).
function Get-RecycleBinItems([string]$binRoot) {
  $items = @()
  if (-not (Test-Path -LiteralPath $binRoot -PathType Container) -or (Test-ReparsePoint $binRoot)) { return $items }
  foreach ($sidDir in @((New-Object System.IO.DirectoryInfo($binRoot)).GetDirectories())) {
    if (($sidDir.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
    $infos = @()
    try { $infos = @($sidDir.GetFiles('$I*')) } catch { continue }
    foreach ($i in $infos) {
      if (($i.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
      try {
        $fs = [System.IO.File]::Open($i.FullName, 'Open', 'Read', 'ReadWrite')
        try {
          $buf = New-Object byte[] 24
          if ($fs.Read($buf, 0, 24) -lt 24) { continue }
        } finally { $fs.Dispose() }
        $size = [BitConverter]::ToInt64($buf, 8)
        $deleted = [DateTime]::FromFileTimeUtc([BitConverter]::ToInt64($buf, 16))
        $items += [pscustomobject]@{
          info = $i.FullName; data = (Join-Path $sidDir.FullName ('$R' + $i.Name.Substring(2)))
          size = [math]::Max([long]0, $size); deletedUtc = $deleted
        }
      } catch {}
    }
  }
  return $items
}

# Groesse eines Ordners in Bytes, ohne Verknuepfungen zu folgen. $state.partial = $true, wenn die Zeit nicht reichte.
function Get-DirSizeBytes([string]$root, [datetime]$deadline, $state) {
  $sum = [long]0
  if (Test-ReparsePoint $root) { return $sum }
  $stack = New-Object System.Collections.Stack
  $stack.Push((New-Object System.IO.DirectoryInfo($root)))
  while ($stack.Count -gt 0) {
    if ((Get-Date) -ge $deadline) { $state.partial = $true; break }
    $dir = $stack.Pop()
    $entries = @()
    try { $entries = @($dir.GetFileSystemInfos()) } catch { continue }
    foreach ($e in $entries) {
      if (($e.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
      if ($e -is [System.IO.DirectoryInfo]) { $stack.Push($e) } else { $sum += $e.Length }
    }
  }
  return $sum
}

# Fuer den Bericht: { recycleBinGb, recycleBinOldGb, downloads: [{ user, gb }], partial }. Downloads ab 0,1 GB,
# die groessten 10. Nur Groessen - keine Datei- oder Ordnernamen.
function Get-UserDataSpace([string]$usersRoot = (Join-Path $env:SystemDrive "Users"), [string]$binRoot = (Get-RecycleBinRoot)) {
  $deadline = (Get-Date).AddSeconds($UserDataMaxSeconds)
  $state = @{ partial = $false }
  $cut = (Get-Date).ToUniversalTime().AddDays(-$RecycleMinAgeDays)
  $bin = [long]0; $binOld = [long]0
  foreach ($it in @(Get-RecycleBinItems $binRoot)) {
    $bin += $it.size
    if ($it.deletedUtc -lt $cut) { $binOld += $it.size }
  }
  $dl = @()
  foreach ($u in @(Get-ChildItem -LiteralPath $usersRoot -Directory -Force -ErrorAction SilentlyContinue)) {
    if (($u.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
    $p = Join-Path $u.FullName "Downloads"
    # Fremdes Profil ohne Leserecht (nur ohne SYSTEM-Rechte, z.B. im lokalen Test): auslassen statt abbrechen
    $isDir = $false
    try { $isDir = [System.IO.Directory]::Exists($p) } catch {}
    if (-not $isDir) { continue }
    $b = Get-DirSizeBytes $p $deadline $state
    if ($b -ge 100MB) { $dl += [pscustomobject]@{ user = $u.Name; gb = [math]::Round($b / 1GB, 1) } }
  }
  return [pscustomobject]@{
    recycleBinGb    = [math]::Round($bin / 1GB, 1)
    recycleBinOldGb = [math]::Round($binOld / 1GB, 1)
    downloads       = @($dl | Sort-Object gb -Descending | Select-Object -First 10)
    partial         = [bool]$state.partial
  }
}

# Ordnerbaum loeschen, ohne Verknuepfungen zu folgen: Dateien und leere Ordner werden entfernt, eine Junction/ein
# Symlink im Baum bleibt samt Ziel stehen (der Ordner darueber dann auch). Liefert geloeschte Bytes.
function Remove-TreeNoFollow([string]$path, [datetime]$deadline) {
  $freed = [long]0
  $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
  if (-not $item -or ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $freed }
  if ($item -is [System.IO.FileInfo]) {
    try {
      $len = $item.Length
      if ($item.IsReadOnly) { $item.IsReadOnly = $false }
      $item.Delete(); $freed += $len
    } catch {}
    return $freed
  }
  # Ordner: erst alle Unterordner einsammeln (tiefste zuletzt), Dateien loeschen, dann von unten die leeren Ordner.
  $dirs = New-Object System.Collections.ArrayList
  $stack = New-Object System.Collections.Stack
  $stack.Push($item)
  while ($stack.Count -gt 0 -and (Get-Date) -lt $deadline) {
    $dir = $stack.Pop()
    [void]$dirs.Add($dir)
    $entries = @()
    try { $entries = @($dir.GetFileSystemInfos()) } catch { continue }
    foreach ($e in $entries) {
      if (($e.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
      if ($e -is [System.IO.DirectoryInfo]) { $stack.Push($e); continue }
      try {
        $len = $e.Length
        if (($e.Attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) { $e.Attributes = [System.IO.FileAttributes]::Normal }
        $e.Delete(); $freed += $len
      } catch {}
    }
  }
  for ($k = $dirs.Count - 1; $k -ge 0; $k--) {
    try { $dirs[$k].Refresh(); if (@($dirs[$k].GetFileSystemInfos()).Count -eq 0) { $dirs[$k].Delete() } } catch {}
  }
  return $freed
}

# Fernbefehl "empty-recycle-bin": Eintraege, die seit mindestens $RecycleMinAgeDays Tagen im Papierkorb liegen,
# endgueltig loeschen. Die $I-Datei wird erst entfernt, wenn das Objekt ganz weg ist (sonst bleibt es sichtbar).
function Invoke-EmptyRecycleBin([string]$binRoot = (Get-RecycleBinRoot)) {
  $deadline = (Get-Date).AddSeconds($RecycleEmptyMaxSeconds)
  $cut = (Get-Date).ToUniversalTime().AddDays(-$RecycleMinAgeDays)
  $freed = [long]0; $done = 0; $kept = 0; $young = 0
  foreach ($it in @(Get-RecycleBinItems $binRoot)) {
    if ($it.deletedUtc -ge $cut) { $young++; continue }
    if ((Get-Date) -ge $deadline) { $kept++; continue }
    if (Test-Path -LiteralPath $it.data) { $freed += Remove-TreeNoFollow $it.data $deadline }
    if (-not (Test-Path -LiteralPath $it.data)) {
      try { [System.IO.File]::Delete($it.info); $done++ } catch { $kept++ }
    } else { $kept++ }
  }
  $gb = [math]::Round($freed / 1GB, 2)
  $summary = "$done Eintraege geloescht ($gb GB), $young juenger als $RecycleMinAgeDays Tage behalten"
  if ($kept -gt 0) { $summary += ", $kept nicht loeschbar" }
  $status = if ($kept -gt 0 -and $done -eq 0) { "failed" } else { "done" }
  return New-CmdResult $status $summary ([pscustomobject]@{ deleted = $done; freedBytes = $freed; young = $young; failed = $kept })
}

# --- Fernbefehle (Update jetzt starten) ------------------------------------------
# NUR diese festen Befehle werden ausgefuehrt - kein freies Skript, kein Invoke-Expression:
#   windows-update | winget-upgrade | rescan | reboot | feature-update (v29, nur aus dem Einzeltermin der Wartung)
#   | empty-recycle-bin (v31, nur Papierkorb-Eintraege aelter als 30 Tage)
# Das CRM liefert sie nur aus, wenn fuer dieses Geraet freigegeben (Opt-in) und per Klick ausgeloest.
# Die lokalen Voraussetzungen werden hier nochmals geprueft. Ein Neustart passiert NIE von selbst.
$RiskyRoles = 'AD-DC', 'Hyper-V', 'SQL'

function New-CmdResult($status, $summary, $details = $null) {
  return [pscustomobject]@{ status = $status; summary = $summary; details = $details }
}

# --- Lokale Bremse (v20) ----------------------------------------------------------------------------
# Das CRM entscheidet, WAS laufen soll - das Geraet entscheidet, ob es das hier und jetzt zulaesst.
# Beides ist unabhaengig vom CRM und wirkt auch, wenn dort etwas falsch laeuft oder missbraucht wird.
#  - Lokale Sperre: "commands": false in agent-config.json ODER eine Datei commands.off im Datenordner
#    (ein Administrator am Geraet kann sie jederzeit anlegen). Dann laeuft nur noch "rescan".
#  - Grenzen je Befehl in einem gleitenden Zeitfenster. Ein Wartungsfenster braucht hoechstens zwei
#    Neustarts (vor und nach den Updates); drei in zwoelf Stunden lassen das zu und stoppen eine Schleife.
$CommandLimits = @{
  'reboot'         = @{ max = 3; hours = 12; minGapMinutes = 10 }
  'windows-update' = @{ max = 4; hours = 24; minGapMinutes = 0 }
  'winget-upgrade' = @{ max = 4; hours = 24; minGapMinutes = 0 }
  'feature-update' = @{ max = 1; hours = 24; minGapMinutes = 0 }
  'empty-recycle-bin' = @{ max = 2; hours = 24; minGapMinutes = 0 }
}

function Test-CommandsLocallyOff {
  if ($cfg.PSObject.Properties["commands"] -and $cfg.commands -eq $false) { return $true }
  return (Test-Path -LiteralPath (Join-Path $AgentDir "commands.off"))
}

# Zeitpunkte frueherer Laeufe dieses Befehls (UTC), nur die innerhalb des Fensters.
function Get-CommandRuns($command, $hours) {
  $st = Get-AgentState
  $all = @()
  if ($st.PSObject.Properties["commandRuns"] -and $st.commandRuns.PSObject.Properties[$command]) { $all = @($st.commandRuns.$command) }
  $cut = (Get-Date).ToUniversalTime().AddHours(-$hours)
  $out = @()
  foreach ($t in $all) {
    try {
      $d = [datetime]::Parse([string]$t, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
      if ($d -gt $cut) { $out += $d }
    } catch {}
  }
  return $out
}

# Liefert $null, wenn die Grenze den Befehl zulaesst, sonst den Ablehnungsgrund.
function Get-CommandLimitRefusal($command) {
  $lim = $CommandLimits[$command]
  if (-not $lim) { return $null }
  $runs = @(Get-CommandRuns $command $lim.hours)
  if ($runs.Count -ge $lim.max) { return "Lokale Grenze erreicht: hoechstens $($lim.max) x $command in $($lim.hours) Stunden." }
  if ($lim.minGapMinutes -gt 0 -and $runs.Count -gt 0) {
    $last = ($runs | Sort-Object | Select-Object -Last 1)
    if (((Get-Date).ToUniversalTime() - $last).TotalMinutes -lt $lim.minGapMinutes) {
      return "Lokale Grenze: zwischen zwei $command muessen $($lim.minGapMinutes) Minuten liegen."
    }
  }
  return $null
}

# Lauf vermerken - VOR der Ausfuehrung, damit auch ein abgebrochener Lauf zaehlt.
function Add-CommandRun($command) {
  $lim = $CommandLimits[$command]
  if (-not $lim) { return }
  $keep = @(Get-CommandRuns $command $lim.hours | ForEach-Object { $_.ToString("o") })
  $keep += (Get-Date).ToUniversalTime().ToString("o")
  $st = Get-AgentState
  $runs = [pscustomobject]@{}
  if ($st.PSObject.Properties["commandRuns"]) { $runs = $st.commandRuns }
  if ($runs.PSObject.Properties[$command]) { $runs.$command = $keep } else { $runs | Add-Member -NotePropertyName $command -NotePropertyValue $keep }
  Set-AgentStateValue "commandRuns" $runs
}

# Liefert $null, wenn der Befehl laufen darf, sonst den Ablehnungsgrund.
function Get-CommandRefusal($command, $p) {
  if ($command -ne 'rescan') {
    if (Test-CommandsLocallyOff) { return "Fernbefehle sind auf diesem Geraet lokal gesperrt." }
    $limited = Get-CommandLimitRefusal $command
    if ($limited) { return $limited }
  }
  $osCaption = [string](Get-CimInstance Win32_OperatingSystem).Caption
  $isServer = ($osCaption -match 'Server')
  $myRoles = @(Safe { Get-Roles } @())
  $risky = (@($myRoles | Where-Object { $RiskyRoles -contains $_ }).Count -gt 0)
  switch ($command) {
    'rescan' { return $null }
    'windows-update' {
      if (Test-PendingReboot) { return "Neustart ausstehend - zuerst neu starten." }
      $c = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"
      if ($c -and ($c.FreeSpace / 1GB) -lt 5) { return "Zu wenig freier Platz auf C: (unter 5 GB)." }
      if ($isServer -and ($p.ignoreBackup -ne $true)) {
        $b = Safe { Get-BackupInfo $myRoles } $null
        $fresh = $false
        if ($b -and $b.product -and $b.lastSuccess) {
          $ok = [datetime]::Parse([string]$b.lastSuccess, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
          $failedAfter = $false
          if ($b.lastResult -eq 'failed' -and $b.lastFailure) {
            $failedAfter = ([datetime]::Parse([string]$b.lastFailure, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) -gt $ok)
          }
          $fresh = (-not $failedAfter) -and (((Get-Date).ToUniversalTime() - $ok.ToUniversalTime()).TotalHours -le 24)
        }
        if (-not $fresh) { return "Keine erfolgreiche Sicherung der letzten 24 Stunden nachweisbar." }
      }
    }
    'feature-update' {
      $fu = Get-FeatureUpdateRefusal
      if ($fu) { return $fu }
    }
    default {
      if ($command -ne 'winget-upgrade' -and $command -ne 'reboot' -and $command -ne 'empty-recycle-bin') { return "Unbekannter Befehl." }
      if ($isServer -and ($p.serverConfirmed -ne $true)) { return "Server-Bestaetigung fehlt." }
    }
  }
  if ($risky -and ($p.roleConfirmed -ne $true)) { return "Kritische Rolle (AD-DC/Hyper-V/SQL) nicht bestaetigt." }
  return $null
}

# $whatIf = $true: nur auflisten, was installiert wuerde (fuer lokale Tests, wird vom CRM nie gesetzt).
# Windows-Update-Befehl: Ist der Dienst deaktiviert, wird er nur mit ausdruecklicher Freigabe im Befehl
# (params.enableService = true, im CRM bestaetigt) auf "Manuell" gestellt - sonst Abbruch mit Hinweis.
function Invoke-WindowsUpdateInstall($whatIf = $false, $p = $null) {
  $note = ""
  $svc = Get-Service -Name wuauserv -ErrorAction SilentlyContinue
  if ($svc -and [string]$svc.StartType -eq "Disabled") {
    if (-not $whatIf -and $p -and $p.enableService -eq $true) {
      Set-Service -Name wuauserv -StartupType Manual
      Start-Service -Name wuauserv -ErrorAction SilentlyContinue
      $note = "Windows-Update-Dienst war deaktiviert und steht jetzt auf Manuell. "
    } else {
      return New-CmdResult "failed" "Der Windows-Update-Dienst ist deaktiviert (Freigabe zum Einschalten fehlt)." $null
    }
  }
  $r = Invoke-WindowsUpdateCore $whatIf
  if ($note -and $r) { $r.summary = $note + $r.summary }
  return $r
}

function Invoke-WindowsUpdateCore($whatIf = $false) {
  $session  = New-Object -ComObject Microsoft.Update.Session
  $searcher = $session.CreateUpdateSearcher()
  $found = $searcher.Search("IsInstalled=0 and IsHidden=0 and Type='Software'").Updates
  $coll = New-Object -ComObject Microsoft.Update.UpdateColl
  foreach ($u in $found) {
    $cats = @(); foreach ($c in $u.Categories) { $cats += $c.Name }
    # Nur Sicherheits-/Qualitaets-Updates: keine Treiber, Feature-Updates/Upgrades, Vorschau.
    $skip = ($cats -contains 'Upgrades') -or ($cats -contains 'Feature Packs') -or ($cats -contains 'Drivers') -or
            ($u.Title -match 'Feature update|Upgrade to|Preview') -or $u.BrowseOnly
    if ($skip) { continue }
    if (-not $whatIf -and -not $u.EulaAccepted) { $u.AcceptEula() }
    [void]$coll.Add($u)
  }
  if ($whatIf) {
    return New-CmdResult "done" "WhatIf: $($coll.Count) Updates wuerden installiert." ([pscustomobject]@{ titles = @(foreach ($u in $coll) { [string]$u.Title }) })
  }
  if ($coll.Count -eq 0) { return New-CmdResult "done" "Keine passenden Updates (Sicherheit/Qualitaet) offen." ([pscustomobject]@{ installed = 0 }) }

  $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll; [void]$dl.Download()
  $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll; $inst.AllowSourcePrompts = $false
  $r = $inst.Install()

  $ok = 0; $bad = 0; $items = New-Object System.Collections.ArrayList
  for ($i = 0; $i -lt $coll.Count; $i++) {
    $code = $r.GetUpdateResult($i).ResultCode
    $t = [string]$coll.Item($i).Title; if ($t.Length -gt 90) { $t = $t.Substring(0, 90) }
    if ($code -eq 2) { $ok++ } else { $bad++ }
    if ($items.Count -lt 30) { [void]$items.Add([pscustomobject]@{ title = $t; result = [int]$code }) }
  }
  $reboot = [bool]$r.RebootRequired
  $summary = "$ok installiert, $bad mit Fehler" + $(if ($reboot) { ", Neustart erforderlich" } else { "" })
  $status = if ($ok -gt 0 -or $bad -eq 0) { "done" } else { "failed" }
  return New-CmdResult $status $summary ([pscustomobject]@{ installed = $ok; failed = $bad; rebootRequired = $reboot; items = @($items) })
}

# --- Feature-Update (v29) ------------------------------------------------------------------------------
# Windows 11 auf $FeatureUpdateTarget ueber Windows Update - nur aus dem Einzeltermin der Wartung (abends, ein
# Neustart folgt ueber den Wartungslauf, nie von hier aus). Damit Windows Update genau diese Version anbietet,
# wird die Zielversion per Richtlinie gesetzt (TargetReleaseVersion) - sie bleibt stehen, damit das Geraet nicht
# ungefragt auf eine spaetere Version springt. Eine Domaenen-Richtlinie kann sie wieder ueberschreiben.
$FeatureUpdateTarget = '25H2'
$FeatureUpdateTargetBuild = 26200
$FeatureUpdateMinFreeGb = 20
# v30: Bietet Windows Update das Upgrade nicht an (so bei den ersten 23H2-Geraeten am 09.12.2026 - die
# Suchschnittstelle liefert Feature-Updates ohne WSUS offenbar nicht), uebernimmt der Windows-11-
# Installationsassistent von Microsoft. Er laedt immer die aktuelle Version (derzeit 25H2), laeuft still und
# soll mit /NoRestartUI nicht selbst neu starten - das ist nicht dokumentiert, darum zuerst auf dem
# Vorab-Geraet pruefen. Gestartet wird nur eine gueltig von Microsoft signierte Datei.
$FeatureUpdateAssistantUrl = 'https://go.microsoft.com/fwlink/?linkid=2171764'
# Gesamtzeit des Befehls: unter der Laufzeitgrenze der Poll-Aufgabe (3 Std.) und der des CRM (4 Std.).
$FeatureUpdateMaxMinutes = 165

function Get-FeatureUpdateRefusal {
  $os = Get-CimInstance Win32_OperatingSystem
  if ([string]$os.Caption -match 'Server') { return "Feature-Update nur fuer Arbeitsplaetze." }
  $build = [int]$os.BuildNumber
  if ($build -lt 22000) { return "Kein Windows 11 (Build $build) - dafuer gibt es diesen Befehl nicht." }
  if (Test-PendingReboot) { return "Neustart ausstehend - zuerst neu starten." }
  $c = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"
  if ($c -and ($c.FreeSpace / 1GB) -lt $FeatureUpdateMinFreeGb) { return "Zu wenig freier Platz auf C: (unter $FeatureUpdateMinFreeGb GB)." }
  # Notebook am Akku: ein Abbruch mitten im Upgrade waere schlimmer als ein verschobener Termin.
  $onBattery = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Where-Object { $_.BatteryStatus -eq 1 }).Count -gt 0
  if ($onBattery) { return "Notebook laeuft auf Akku - bitte ans Netzteil." }
  return $null
}

# Zielversion setzen; liefert die vorherige Vorgabe ("Windows 11 23H2") oder $null.
function Set-FeatureUpdateTarget {
  $k = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
  if (-not (Test-Path -LiteralPath $k)) { [void](New-Item -Path $k -Force) }
  $prev = Get-ItemProperty -LiteralPath $k -ErrorAction SilentlyContinue
  $before = $null
  if ($prev -and $prev.PSObject.Properties['TargetReleaseVersion'] -and $prev.TargetReleaseVersion -eq 1) {
    $before = "$($prev.ProductVersion) $($prev.TargetReleaseVersionInfo)".Trim()
  }
  Set-ItemProperty -LiteralPath $k -Name TargetReleaseVersion -Value 1 -Type DWord
  Set-ItemProperty -LiteralPath $k -Name ProductVersion -Value 'Windows 11' -Type String
  Set-ItemProperty -LiteralPath $k -Name TargetReleaseVersionInfo -Value $FeatureUpdateTarget -Type String
  return $before
}

# Ist $title das Feature-Update auf die Zielversion? (reine Funktion, Test-Collector.ps1)
function Test-FeatureUpdateTitle($title, $cats) {
  $isFeature = (@($cats) -contains 'Upgrades') -or ([string]$title -match 'Windows 11, version|Feature update')
  return $isFeature -and ([string]$title -match [regex]::Escape($FeatureUpdateTarget))
}

function Invoke-FeatureUpdate($whatIf = $false) {
  $deadline = (Get-Date).AddMinutes($FeatureUpdateMaxMinutes)
  $build = [int](Get-CimInstance Win32_OperatingSystem).BuildNumber
  if ($build -ge $FeatureUpdateTargetBuild) {
    return New-CmdResult "done" "Bereits Windows 11 $FeatureUpdateTarget oder neuer (Build $build)." ([pscustomobject]@{ installed = 0; build = $build; rebootRequired = $false })
  }
  $before = if ($whatIf) { $null } else { Set-FeatureUpdateTarget }
  $session  = New-Object -ComObject Microsoft.Update.Session
  $searcher = $session.CreateUpdateSearcher()
  $found = $searcher.Search("IsInstalled=0 and Type='Software'").Updates
  $coll = New-Object -ComObject Microsoft.Update.UpdateColl
  foreach ($u in $found) {
    $cats = @(); foreach ($c in $u.Categories) { $cats += $c.Name }
    if (-not (Test-FeatureUpdateTitle $u.Title $cats)) { continue }
    if (-not $whatIf) {
      if ($u.IsHidden) { $u.IsHidden = $false }
      if (-not $u.EulaAccepted) { $u.AcceptEula() }
    }
    [void]$coll.Add($u)
    break
  }
  $info = [pscustomobject]@{ build = $build; target = $FeatureUpdateTarget; targetBefore = $before; title = $null; rebootRequired = $false; method = 'windows-update' }
  if ($coll.Count -eq 0) {
    return Invoke-FeatureUpdateAssistant $info $whatIf $deadline
  }
  $info.title = [string]$coll.Item(0).Title
  if ($whatIf) { return New-CmdResult "done" "WhatIf: wuerde installieren: $($info.title)" $info }

  $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll
  $d = $dl.Download()
  if ($d.ResultCode -ne 2 -and $d.ResultCode -ne 3) {
    return New-CmdResult "failed" "Download von $FeatureUpdateTarget fehlgeschlagen (Code $($d.ResultCode))." $info
  }
  $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll; $inst.AllowSourcePrompts = $false
  $r = $inst.Install()
  $code = [int]$r.GetUpdateResult(0).ResultCode
  $info.rebootRequired = [bool]$r.RebootRequired
  if ($code -ne 2 -and $code -ne 3) {
    return New-CmdResult "failed" "Feature-Update $FeatureUpdateTarget nicht installiert (Code $code, HResult $('0x{0:X8}' -f $r.GetUpdateResult(0).HResult))." $info
  }
  $summary = "Feature-Update $FeatureUpdateTarget vorbereitet" + $(if ($info.rebootRequired) { ", Neustart erforderlich" } else { "" })
  return New-CmdResult "done" $summary $info
}

# Gueltig signiert von Microsoft? Auch katalogsignierte Windows-Dateien zaehlen (Test-Collector.ps1).
function Test-MicrosoftSigned($path) {
  $s = Get-AuthenticodeSignature -LiteralPath $path -ErrorAction SilentlyContinue
  if (-not $s -or $s.Status -ne 'Valid' -or -not $s.SignerCertificate) { return $false }
  return ([string]$s.SignerCertificate.Subject -match '(^|,\s*)O=Microsoft Corporation(,|$)')
}

# Fortschritt des laufenden Windows-Setups in Prozent (fluechtiger Schluessel, nach einem Neustart weg) oder $null.
function Get-FeatureSetupProgress {
  $v = Safe { (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\Setup\MoSetup\Volatile' -ErrorAction Stop).SetupProgress } $null
  if ($null -eq $v) { return $null }
  return [int]$v
}

# Ist das Upgrade fertig vorbereitet (wartet nur noch auf den Neustart)? (reine Funktion, Test-Collector.ps1)
function Test-FeatureSetupReady($progress, $pendingReboot) {
  return [bool]$pendingReboot -or ($null -ne $progress -and [int]$progress -ge 100)
}

$FeatureUpdateAssistantProcesses = 'Windows11InstallationAssistant', 'Windows10UpgraderApp'

function Invoke-FeatureUpdateAssistant($info, $whatIf, $deadline) {
  $info | Add-Member -NotePropertyName setupProgress -NotePropertyValue $null -Force
  $info.method = 'assistant'
  if ($whatIf) { return New-CmdResult "done" "WhatIf: Windows Update bietet $FeatureUpdateTarget nicht an - wuerde den Windows-11-Installationsassistenten starten." $info }
  $dir = Join-Path $AgentDir "FeatureUpdate"
  $logs = Join-Path $dir "Logs"
  [void](New-Item -ItemType Directory -Force -Path $logs)
  $exe = Join-Path $dir "Windows11InstallationAssistant.exe"
  Remove-Item -LiteralPath $exe -Force -ErrorAction SilentlyContinue
  try {
    $null = Invoke-WebRequest -Uri $FeatureUpdateAssistantUrl -OutFile $exe -UseBasicParsing -TimeoutSec 600
  } catch {
    return New-CmdResult "failed" "Windows Update bietet $FeatureUpdateTarget nicht an; Installationsassistent nicht ladbar: $($_.Exception.Message)" $info
  }
  if (-not (Test-MicrosoftSigned $exe)) {
    Remove-Item -LiteralPath $exe -Force -ErrorAction SilentlyContinue
    return New-CmdResult "failed" "Installationsassistent ohne gueltige Microsoft-Signatur - nicht gestartet." $info
  }
  $proc = Start-Process -FilePath $exe -PassThru -ArgumentList @('/QuietInstall', '/SkipEULA', '/Auto', 'Upgrade', '/NoRestartUI', '/CopyLogs', "`"$logs`"")
  $null = $proc.Handle
  # Der Assistent uebergibt an Windows10UpgraderApp und beendet sich evtl. vorher - auf beide warten.
  $ready = $false; $alive = $true
  while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 30
    $ready = Test-FeatureSetupReady (Get-FeatureSetupProgress) (Test-PendingReboot)
    if ($ready) { break }
    $alive = @(Get-Process -Name $FeatureUpdateAssistantProcesses -ErrorAction SilentlyContinue).Count -gt 0
    if (-not $alive) { break }
  }
  $info.setupProgress = Get-FeatureSetupProgress
  if ($ready -or (Test-FeatureSetupReady $info.setupProgress (Test-PendingReboot))) {
    $info.rebootRequired = $true
    return New-CmdResult "done" "Feature-Update $FeatureUpdateTarget ueber den Installationsassistenten vorbereitet, Neustart erforderlich" $info
  }
  $pct = if ($null -ne $info.setupProgress) { " (Fortschritt $($info.setupProgress) %)" } else { "" }
  if ($alive) {
    return New-CmdResult "failed" "Installationsassistent nach $FeatureUpdateMaxMinutes Min. nicht fertig$pct - laeuft weiter, Neustart folgt nicht automatisch." $info
  }
  return New-CmdResult "failed" "Installationsassistent ohne Ergebnis beendet$pct - Protokolle unter $logs (Kompatibilitaet pruefen)." $info
}

function Invoke-WingetUpgradeAll($whatIf = $false) {
  $exe = Get-WingetExe
  if (-not $exe) { return New-CmdResult "failed" "winget ist auf diesem Geraet nicht verfuegbar." $null }
  $info = Get-WingetInfo
  $todo = @($info.upgrades)
  # Sicherheits-/Infrastruktursoftware wird nie automatisch angefasst (eigene Update-Wege).
  $never = '(^ESET\.|^Veeam\.|^Microsoft\.SQLServer|^VMware\.|^Docker\.|^Microsoft\.HyperV|Backup|Acronis|Sophos|Kaspersky|Bitdefender|Malwarebytes|Defender)'
  $upgraded = @(); $failed = @(); $skipped = @()
  foreach ($u in ($todo | Select-Object -First 25)) {
    if ($u.id -match $never) { $skipped += $u.id; continue }
    if ($whatIf) { $upgraded += $u.id; continue }
    $tmp = [System.IO.Path]::GetTempFileName()
    try {
      $proc = Start-Process -FilePath $exe -PassThru -NoNewWindow -RedirectStandardOutput $tmp -ArgumentList @(
        'upgrade', '--id', $u.id, '--exact', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
      # Handle sofort holen: ohne das liefert Start-Process -PassThru nach dem Ende keinen ExitCode (leer statt 0),
      # und jeder Lauf zaehlte als fehlgeschlagen.
      $null = $proc.Handle
      if (-not $proc.WaitForExit(900000)) { try { $proc.Kill() } catch {}; $failed += "$($u.id) (Zeitueberschreitung)"; continue }
      if ($proc.ExitCode -eq 0) { $upgraded += $u.id } else { $failed += "$($u.id) (Code $($proc.ExitCode))" }
    } finally { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
  }
  $status = if ($failed.Count -gt 0 -and $upgraded.Count -eq 0) { "failed" } else { "done" }
  return New-CmdResult $status "$($upgraded.Count) aktualisiert, $($failed.Count) fehlgeschlagen, $($skipped.Count) ausgenommen" ([pscustomobject]@{ upgraded = $upgraded; failed = $failed; skipped = $skipped })
}

function Invoke-AgentCommand($command, $p) {
  $why = Get-CommandRefusal $command $p
  if ($why) { return New-CmdResult "refused" $why $null }
  # Kann der Lauf nicht vermerkt werden, laeuft der Befehl nicht - sonst waere die Grenze wirkungslos.
  try { Add-CommandRun $command } catch { return New-CmdResult "refused" "Lokaler Zustand nicht schreibbar - Befehl nicht ausgefuehrt." $null }
  switch ($command) {
    'rescan' { return New-CmdResult "done" "Neu eingelesen." $null }   # der Bericht folgt direkt nach dem Befehl
    'windows-update' { return Invoke-WindowsUpdateInstall $false $p }
    'winget-upgrade' { return Invoke-WingetUpgradeAll }
    'feature-update' { return Invoke-FeatureUpdate }
    'empty-recycle-bin' { return Invoke-EmptyRecycleBin }
    'reboot' {
      & shutdown.exe /r /t 300 /c "Neustart durch IT-Solutions (Wartung) in 5 Minuten. Abbrechen: shutdown /a"
      return New-CmdResult "done" "Neustart in 5 Minuten geplant." $null
    }
  }
  return New-CmdResult "refused" "Unbekannter Befehl." $null
}

# Eigene Scheduled Task "IT-Solutions Agent Poll": alle 10 Minuten nur nachsehen, ob Befehle warten
# (klein und schnell). Der grosse Scan laeuft alle 2 Stunden.
function Register-PollTask {
  $name = "IT-Solutions Agent Poll"
  $taskArgs = "-NonInteractive -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Poll"
  $existing = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
  if ($existing -and ($existing.Actions[0].Arguments -eq $taskArgs)) { return }
  $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $taskArgs
  $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) `
    -RepetitionInterval (New-TimeSpan -Minutes 10) -RepetitionDuration (New-TimeSpan -Days 3650)
  $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
  $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -DontStopOnIdleEnd -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Hours 3)
  Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
  Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
    -Description "IT-Solutions Agent - holt freigegebene Wartungsbefehle vom CRM ab" | Out-Null
}

# Haupt-Task auf 2-Stunden-Takt bringen (aeltere Installationen laufen noch alle 4 Stunden). Aendert die laufende
# Aufgabe direkt (Set-ScheduledTask), ohne sie zu stoppen oder neu anzulegen.
function Set-MainTaskInterval($taskName = "IT-Solutions Asset-Collector", $interval = "PT2H") {
  $task = Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
  $changed = $false
  foreach ($tr in $task.Triggers) {
    if ($tr.Repetition -and $tr.Repetition.Interval -and $tr.Repetition.Interval -ne $interval) { $tr.Repetition.Interval = $interval; $changed = $true }
  }
  if ($changed) { $task | Set-ScheduledTask | Out-Null }
}

# Hoechstlaufzeit des Haupt-Tasks auf 1 Stunde (v24). Ohne Angabe gilt die Windows-Vorgabe von 72 Stunden: Ein
# haengender Lauf blockierte damit drei Tage lang jeden weiteren (MultipleInstances IgnoreNew) - so am 12.11.2026
# auf zwei Servern nach der RustDesk-Installation. Ein normaler Lauf braucht Minuten; Befehle
# (Windows-Update, winget) laufen im Poll-Task mit eigener Grenze.
$MainTaskTimeLimit = "PT1H"
function Set-MainTaskTimeLimit($taskName = "IT-Solutions Asset-Collector", $limit = $MainTaskTimeLimit) {
  try {
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
    if ($task.Settings.ExecutionTimeLimit -eq $limit) { return $false }
    $task.Settings.ExecutionTimeLimit = $limit
    $task | Set-ScheduledTask -ErrorAction Stop | Out-Null
    return $true
  } catch {}
  # Rueckfall schtasks (Aufgabenverwaltung teilweise kaputt, siehe Get-AgentTaskXml)
  $xml = Get-AgentTaskXml $taskName
  if (-not $xml) { return $false }
  $m = [regex]::Match($xml, '<ExecutionTimeLimit>([^<]*)</ExecutionTimeLimit>')
  if ($m.Success -and $m.Groups[1].Value -eq $limit) { return $false }
  $new = if ($m.Success) { $xml.Replace($m.Value, "<ExecutionTimeLimit>$limit</ExecutionTimeLimit>") }
         else { $xml -replace '</Settings>', "  <ExecutionTimeLimit>$limit</ExecutionTimeLimit>`r`n  </Settings>" }
  $tmp = Join-Path $env:TEMP ("its-task-" + [guid]::NewGuid().ToString("N") + ".xml")
  try {
    [IO.File]::WriteAllText($tmp, $new, [Text.Encoding]::Unicode)
    $null = Invoke-Schtasks /create /tn $taskName /xml $tmp /f 2>&1
  } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
  return $true
}

# Angemeldete Benutzer duerfen den Collector-Task STARTEN (Tray: "Jetzt melden"), aber nicht aendern.
# DACL des Tasks um "Authenticated Users: Lesen + Ausfuehren" ergaenzen (idempotent).
function Set-TaskUserRunnable($taskName = "IT-Solutions Asset-Collector") {
  $svc = New-Object -ComObject Schedule.Service
  $svc.Connect()
  $t = $svc.GetFolder("\").GetTask($taskName)
  $sd = [string]$t.GetSecurityDescriptor(4)
  # Windows speichert das Recht als Hexmaske (0x1200a9) - daher jede Erlauben-Regel fuer AU als "schon vorhanden" werten.
  if ($sd -and $sd -notmatch '\(A;[^;)]*;[^;)]*;;;AU\)') { $t.SetSecurityDescriptor($sd + "(A;;GRGX;;;AU)", 0) }
}

# Tray-Programm (Symbol im Infobereich) installieren bzw. aktualisieren - nur mit gueltiger Signatur.
# Abschaltbar je Geraet mit "tray": false in agent-config.json. Server Core (kein explorer.exe) wird uebersprungen.
# Symbol in den angemeldeten Sitzungen starten. Der Collector laeuft in einem Job-Objekt der Aufgabenplanung
# ohne Breakaway; Prozesse daraus duerfen nicht in fremden Sitzungen starten (CreateProcessAsUser: Fehler 5).
# Darum eine eigene Aufgabe mit der Gruppe "Benutzer" als Prinzipal: Beim Start fuehrt Windows sie in jeder
# angemeldeten Sitzung als der jeweilige Benutzer aus, ausserdem bei jeder Anmeldung.
$TrayTaskName = "IT-Solutions Agent Tray"
function Register-TrayTask($exe) {
  $existing = Get-ScheduledTask -TaskName $TrayTaskName -ErrorAction SilentlyContinue
  if ($existing -and $existing.Actions[0].Execute -eq $exe) { return }
  $action = New-ScheduledTaskAction -Execute $exe
  $trigger = New-ScheduledTaskTrigger -AtLogOn
  $principal = New-ScheduledTaskPrincipal -GroupId "S-1-5-32-545" -RunLevel Limited
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -DontStopOnIdleEnd `
    -MultipleInstances Parallel -ExecutionTimeLimit ([TimeSpan]::Zero) -Priority 5
  Unregister-ScheduledTask -TaskName $TrayTaskName -Confirm:$false -ErrorAction SilentlyContinue
  Register-ScheduledTask -TaskName $TrayTaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
    -Description "IT-Solutions Agent - Symbol im Infobereich fuer angemeldete Benutzer" | Out-Null
}

# Sitzungen mit Desktop, aber ohne Symbol.
function Get-SessionsWithoutTray {
  $desk = @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Select-Object -ExpandProperty SessionId -Unique)
  $tray = @(Get-Process -Name IT-Solutions-Agent -ErrorAction SilentlyContinue | Select-Object -ExpandProperty SessionId -Unique)
  return @($desk | Where-Object { $_ -ne 0 -and $tray -notcontains $_ })
}

function Start-TrayInSessions {
  $before = @(Get-SessionsWithoutTray).Count
  if ($before -eq 0) { return 0 }
  Start-ScheduledTask -TaskName $TrayTaskName
  Start-Sleep -Seconds 5
  return $before - @(Get-SessionsWithoutTray).Count
}

function Install-Tray {
  $runKey = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run"
  $runName = "IT-Solutions Agent"
  if ($cfg.PSObject.Properties["tray"] -and $cfg.tray -eq $false) {
    Remove-ItemProperty -Path $runKey -Name $runName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TrayTaskName -Confirm:$false -ErrorAction SilentlyContinue
    return "abgeschaltet"
  }
  if (-not (Test-Path (Join-Path $env:windir "explorer.exe"))) { return "kein Desktop" }
  $base = $cfg.reportUrl -replace '/api/agent/report$', ''
  $dir = Join-Path $env:ProgramFiles "IT-Solutions"
  $exe = Join-Path $dir "IT-Solutions-Agent.exe"
  $sigLocal = "$exe.sig"
  $wc = New-Object System.Net.WebClient
  $sigText = ([System.Text.Encoding]::ASCII.GetString($wc.DownloadData("$base/agent/IT-Solutions-Agent.exe.sig"))).Trim()
  $have = ""
  if (Test-Path $sigLocal) { $have = ([string](Get-Content $sigLocal -Raw)).Trim() }
  $result = "aktuell"
  if ($sigText -ne $have -or -not (Test-Path $exe)) {
    $bytes = $wc.DownloadData("$base/agent/IT-Solutions-Agent.exe")
    if (-not (Test-AgentSignature $bytes $sigText)) { return "Signatur ungueltig - nicht installiert" }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    # Laufende Instanzen sperren die Datei: umbenennen geht trotzdem, die neue Version gilt ab der naechsten Anmeldung.
    if (Test-Path $exe) {
      Remove-Item "$exe.old" -Force -ErrorAction SilentlyContinue
      try { Move-Item -Path $exe -Destination "$exe.old" -Force } catch {}
    }
    [System.IO.File]::WriteAllBytes($exe, $bytes)
    Set-Content -Path $sigLocal -Value $sigText -Encoding ASCII
    $result = "installiert"
  }
  # Die Anmelde-Aufgabe ersetzt den Run-Schluessel (beide zugleich wuerden das Symbol doppelt anstossen);
  # scheitert die Aufgabe, bleibt der Schluessel stehen.
  Register-TrayTask $exe
  Remove-ItemProperty -Path $runKey -Name $runName -ErrorAction SilentlyContinue
  # Offene Sitzungen ohne Symbol (neue Installation, Gruppenrichtlinie, Symbol beendet): gleich starten.
  try { $n = Start-TrayInSessions; if ($n -gt 0) { $result = "$result, in $n Sitzung(en) gestartet" } } catch {}
  return $result
}

# TeamViewer-ID und -Version (64- oder 32-Bit-Installation).
function Get-TeamViewerInfo {
  foreach ($k in 'HKLM:\SOFTWARE\TeamViewer', 'HKLM:\SOFTWARE\WOW6432Node\TeamViewer') {
    $p = Get-ItemProperty -Path $k -ErrorAction SilentlyContinue
    if ($p -and $p.ClientID) { return [pscustomobject]@{ id = [string]$p.ClientID; version = ([string]$p.Version).Trim() } }
  }
  return $null
}

# --- RustDesk als Ausweichweg fuer die Fernwartung (v21) --------------------------------------------
# Plan: docs/plan-rustdesk.md; Schnittstelle: docs/asset-collector.md, Abschnitt "RustDesk". Das CRM sagt in
# der Antwort auf den Bericht (Feld "rustdesk"), ob RustDesk an sein soll, womit und ob ein neues Kennwort
# faellig ist. Der Agent setzt das nach dem Bericht um und meldet den Stand im NAECHSTEN Bericht.
#  - Feld fehlt (CRM-Stoerung, aelteres CRM): nichts aendern - eine Stoerung darf den Ausweichweg nicht abbauen.
#  - EXE nur von downloadUrl: https, Host aus $AllowedHosts, fester Pfad der freigegebenen Version, SHA-256
#    muss passen. Hoechstens ein Installationsversuch je $RustDeskInstallGapHours Stunden (kaputter Download
#    soll keine Schleife werden).
#  - Lokale Sperre: commands.off, "commands": false oder "rustdesk": false in agent-config.json. RustDesk ist
#    ein Fernzugriff - wer am Geraet die Fernbefehle sperrt, will auch keinen Fernzugriff von IT-Solutions.
#    Dann wird nichts installiert und eine eigene Installation entfernt.
#  - Entfernt wird nur eine Installation, die der Agent selbst angelegt hat (oder die schon auf den eigenen
#    Server zeigt, z.B. vom Handtest). Eine RustDesk-Installation des Kunden bleibt unberuehrt.
#  - Kennwort: lokal erzeugt, geht nur an "rustdesk.exe --password" und an /api/agent/rustdesk/password.
#    Nie in Datei, Ausgabe, Zustand oder Fehlertext.
#  - Kundenkennwort (v22): kommt als fixedPassword mit passwordRev vom CRM, geht nur an "rustdesk.exe --password".
#    Wird NICHT an das CRM gemeldet und nicht gespeichert; im Zustand und im Bericht steht nur passwordRev.
#  - Kein Desktop (Server Core): nichts installieren, "no-desktop" melden.
$RustDeskExe             = Join-Path $env:ProgramFiles "RustDesk\rustdesk.exe"
$RustDeskServiceName     = "RustDesk"
$RustDeskProfileDir      = Join-Path $env:windir "ServiceProfiles\LocalService\AppData\Roaming\RustDesk"
$RustDeskConfigDir       = Join-Path $RustDeskProfileDir "config"
$RustDeskInstallGapHours = 6
# Ohne verwechselbare Zeichen (0/O, 1/l/I); passt zur Pruefung im CRM (16-64 Zeichen A-Z a-z 0-9).
$RustDeskPasswordChars   = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"
# Kundenkennwort (v22): dieselbe Regel wie im CRM (lib/rustdesk-rule.ts RUSTDESK_CUSTOMER_PASSWORD_RE) - 8-64
# Zeichen, keine Leerzeichen, Anfuehrungszeichen, Backslash, ^ oder Backtick (geht ueber Start-Process auf die
# Kommandozeile). Kennung: 12 Hex-Zeichen (RUSTDESK_PASSWORD_REV_RE).
$RustDeskFixedPasswordPattern = '^[A-Za-z0-9!#$%&*+,\-./:;=?@_~]{8,64}$'
$RustDeskPasswordRevPattern   = '^[0-9a-f]{12}$'

function Test-RustDeskLocallyOff {
  if ($cfg.PSObject.Properties["rustdesk"] -and $cfg.rustdesk -eq $false) { return $true }
  return (Test-CommandsLocallyOff)
}

# Desktop vorhanden? Server Core hat weder Explorer noch eine Sitzung, in der RustDesk etwas zeigen koennte.
function Test-HasDesktop {
  $t = $null
  try { $t = [string](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop).InstallationType } catch {}
  if ($t -match 'Server\s*Core') { return $false }
  return (Test-Path (Join-Path $env:windir "explorer.exe"))
}

# Installierte Version ($null = nicht installiert, "unknown" = Programm da, Version nicht lesbar).
function Get-RustDeskInstalledVersion {
  if (-not (Test-Path -LiteralPath $RustDeskExe)) { return $null }
  $v = $null
  foreach ($k in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*') {
    $hit = Get-ItemProperty $k -ErrorAction SilentlyContinue | Where-Object { [string]$_.DisplayName -eq 'RustDesk' } | Select-Object -First 1
    if ($hit -and $hit.DisplayVersion) { $v = [string]$hit.DisplayVersion; break }
  }
  if (-not $v) { try { $v = [string](Get-Item -LiteralPath $RustDeskExe).VersionInfo.ProductVersion } catch {} }
  if ($v -match '^\s*v?(\d{1,3}\.\d{1,3}\.\d{1,3}(?:-\d{1,3})?)') { return $Matches[1] }
  return "unknown"
}

# Download-Adresse pruefen (gleiche Regel wie fuer Updates). $null = in Ordnung, sonst der Grund.
function Get-RustDeskUrlError($url, $version) {
  $u = $null
  try { $u = [uri][string]$url } catch {}
  if (-not $u -or -not $u.IsAbsoluteUri) { return "Download-Adresse ungueltig" }
  if ($u.Scheme -ne "https") { return "Download nur ueber https" }
  if ($AllowedHosts -notcontains $u.Host) { return "Download-Host nicht erlaubt: $($u.Host)" }
  if (-not $u.IsDefaultPort -or $u.UserInfo -or $u.Query -or $u.Fragment) { return "Download-Adresse ungueltig" }
  if ($u.AbsolutePath -ne "/agent/rustdesk/rustdesk-$version-x86_64.exe") { return "Download-Pfad passt nicht zur freigegebenen Version" }
  return $null
}

# Anweisung des CRM pruefen, bevor irgendetwas davon verwendet wird. Die Werte landen in einer
# Konfigurationsdatei und auf einer Kommandozeile - darum nur eng umrissene Zeichen.
function Get-RustDeskInstructionError($rd) {
  if ([string]$rd.version -notmatch '^\d{1,3}\.\d{1,3}\.\d{1,3}(-\d{1,3})?$') { return "Version ungueltig" }
  if ([string]$rd.sha256 -notmatch '^[0-9A-Fa-f]{64}$') { return "SHA-256 ungueltig" }
  if ([string]$rd.server -notmatch '^[A-Za-z0-9.-]{1,253}(:\d{1,5})?$') { return "Server-Adresse ungueltig" }
  if ([string]$rd.key -cnotmatch '^[A-Za-z0-9+/]{43}=$') { return "Schluessel ungueltig" }
  $wl = @($rd.whitelist | Where-Object { $_ })
  if ($wl.Count -lt 1 -or $wl.Count -gt 20) { return "Liste erlaubter Absender leer oder zu lang" }
  foreach ($w in $wl) { if ([string]$w -notmatch '^[0-9A-Fa-f:.]{2,45}(/\d{1,3})?$') { return "erlaubte Absender-Adresse ungueltig" } }
  # Kundenkennwort (v22): nur mit gueltiger Kennung, nur erlaubte Zeichen. Der Fehlertext nennt das Kennwort nie.
  $hasRev = $rd.PSObject.Properties["passwordRev"] -and $null -ne $rd.passwordRev
  if ($hasRev -and [string]$rd.passwordRev -cnotmatch $RustDeskPasswordRevPattern) { return "Kennung des Kundenkennworts ungueltig" }
  if ($rd.PSObject.Properties["fixedPassword"] -and $null -ne $rd.fixedPassword) {
    if ([string]$rd.fixedPassword -cnotmatch $RustDeskFixedPasswordPattern) { return "Kundenkennwort ungueltig" }
    if (-not $hasRev) { return "Kundenkennwort ohne Kennung" }
  }
  return (Get-RustDeskUrlError $rd.downloadUrl ([string]$rd.version))
}

function Test-RustDeskFileHash($path, $sha256) {
  try { return ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -eq ([string]$sha256).ToLowerInvariant()) } catch { return $false }
}

# Kryptografisch zufaellig, gleichverteilt (Bytes oberhalb des letzten vollen Durchgangs werden verworfen).
function New-RustDeskPassword($length = 24) {
  $chars = $RustDeskPasswordChars.ToCharArray()
  $limit = 256 - (256 % $chars.Length)
  $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
  $sb = New-Object System.Text.StringBuilder
  $buf = New-Object byte[] 64
  try {
    while ($sb.Length -lt $length) {
      $rng.GetBytes($buf)
      foreach ($b in $buf) { if ($b -lt $limit -and $sb.Length -lt $length) { [void]$sb.Append($chars[$b % $chars.Length]) } }
    }
  } finally { $rng.Dispose() }
  return $sb.ToString()
}

# Zustand fuer den naechsten Bericht (agent-state.json, Feld "rustdesk"). Nur diese Felder - ein Kennwort
# kann hier gar nicht landen.
function Get-RustDeskState {
  $st = Get-AgentState
  if ($st.PSObject.Properties["rustdesk"]) { return $st.rustdesk }
  return $null
}
function Set-RustDeskStateValues([hashtable]$values) {
  $cur = Get-RustDeskState
  $o = [ordered]@{ id = $null; version = $null; state = $null; error = $null; managed = $false; installAttemptAt = $null; passwordRev = $null; at = $null }
  if ($cur) { foreach ($k in @($o.Keys)) { if ($cur.PSObject.Properties[$k]) { $o[$k] = $cur.$k } } }
  foreach ($k in $values.Keys) { if ($o.Contains($k)) { $o[$k] = $values[$k] } }
  $o["at"] = (Get-Date).ToUniversalTime().ToString("o")
  Set-AgentStateValue "rustdesk" ([pscustomobject]$o)
}

# Block "rustdesk" fuer den Bericht: { id, version, state, error, passwordRev } oder $null (noch nie etwas zu tun
# gehabt). passwordRev (v22) = Kennung des gesetzten Kundenkennworts, $null = eigenes Kennwort des Geraets.
function Get-RustDeskReport {
  $s = Get-RustDeskState
  if (-not $s -or -not $s.state) { return $null }
  $err = $null
  if ($s.error) { $err = [string]$s.error; if ($err.Length -gt 300) { $err = $err.Substring(0, 300) } }
  $ver = $null
  if ($s.version -and [string]$s.version -ne "unknown") { $ver = [string]$s.version }
  $rev = $null
  if ($s.PSObject.Properties["passwordRev"] -and [string]$s.passwordRev -cmatch $RustDeskPasswordRevPattern) { $rev = [string]$s.passwordRev }
  return [pscustomobject]@{ id = $(if ($s.id) { [string]$s.id } else { $null }); version = $ver; state = [string]$s.state; error = $err; passwordRev = $rev }
}

# Reine Entscheidung, ohne etwas zu aendern (Test: agent-next/test/Test-Collector.ps1).
# $ctx: hasDesktop, localOff, installedVersion ($null = nicht installiert), managed (vom Agent installiert),
#       ourServer (Installation zeigt schon auf den Server aus der Anweisung), lastAttempt (UTC oder $null), lastError
# Ergebnis: action (none | remove | install | configure), state und error fuer den Bericht
# (state $null = Zustand nicht aendern).
function Get-RustDeskAction($rd, $ctx) {
  $res = { param($a, $s, $e) [pscustomobject]@{ action = $a; state = $s; error = $e } }
  $installed = [bool]$ctx.installedVersion
  $mine = $installed -and ($ctx.managed -or $ctx.ourServer)
  if ($null -eq $rd) { return & $res "none" $null $null }
  if ($rd.enabled -ne $true) {
    if ($mine) { return & $res "remove" "removed" $null }
    if ($installed) { return & $res "none" "not-installed" "RustDesk des Kunden (nicht von IT-Solutions) vorhanden - nicht angefasst" }
    return & $res "none" "not-installed" $null
  }
  if ($ctx.localOff) {
    $why = "Am Geraet lokal gesperrt (commands.off bzw. agent-config.json) - RustDesk wird nicht installiert"
    if ($mine) { return & $res "remove" "removed" $why }
    return & $res "none" "not-installed" $why
  }
  if (-not $ctx.hasDesktop) { return & $res "none" "no-desktop" $null }
  $bad = Get-RustDeskInstructionError $rd
  if ($bad) { return & $res "none" "error" "Anweisung des CRM abgelehnt: $bad" }
  if ($installed -and -not $mine) { return & $res "none" "error" "RustDesk des Kunden (anderer Server) vorhanden - nicht uebernommen" }
  if (-not $installed -or $ctx.installedVersion -ne [string]$rd.version) {
    if ($ctx.lastAttempt -and ((Get-Date).ToUniversalTime() - $ctx.lastAttempt).TotalHours -lt $RustDeskInstallGapHours) {
      $next = "naechster Versuch fruehestens $RustDeskInstallGapHours Stunden nach dem letzten"
      if ($installed) { return & $res "configure" "installed" "Update auf $($rd.version) wartet ($next)" }
      $last = $(if ($ctx.lastError) { [string]$ctx.lastError + " - " } else { "" })
      return & $res "none" "error" ($last + $next)
    }
    return & $res "install" "installing" $null
  }
  return & $res "configure" "installed" $null
}

# --- RustDesk2.toml (Einstellungen des Dienstes) -----------------------------------------------------
# Wert einer Option aus dem Abschnitt [options] ($null = nicht gesetzt).
function Get-RustDeskTomlOption([string]$text, $key) {
  $inOpt = $false
  foreach ($l in ($text -split "\r?\n")) {
    if ($l -match '^\s*\[([^\]]*)\]') { $inOpt = ($Matches[1].Trim() -eq 'options'); continue }
    if ($inOpt -and $l -match ('^\s*' + [regex]::Escape($key) + '\s*=\s*([''"])(.*)\1\s*$')) { return $Matches[2] }
  }
  return $null
}

# Optionen im Abschnitt [options] setzen, alles andere (Zeilen ausserhalb, fremde Optionen) bleibt stehen.
# Die Werte sind vorher geprueft (Get-RustDeskInstructionError) und enthalten keine Anfuehrungszeichen.
function Update-RustDeskToml([string]$text, $options) {
  $lines = New-Object System.Collections.ArrayList
  if ($text) { foreach ($l in ($text -split "\r?\n")) { [void]$lines.Add($l) } }
  $start = -1
  for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -eq '[options]') { $start = $i; break } }
  if ($start -lt 0) {
    while ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim() -eq '') { $lines.RemoveAt($lines.Count - 1) }
    if ($lines.Count -gt 0) { [void]$lines.Add('') }
    [void]$lines.Add('[options]')
    $start = $lines.Count - 1
  }
  $end = $lines.Count
  for ($i = $start + 1; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\s*\[') { $end = $i; break } }
  $done = @{}
  for ($i = $start + 1; $i -lt $end; $i++) {
    if ($lines[$i] -match '^\s*([A-Za-z0-9_-]+)\s*=') {
      $k = $Matches[1]
      if ($options.Contains($k)) { $lines[$i] = "$k = '$($options[$k])'"; $done[$k] = $true }
    }
  }
  $at = $end
  while ($at -gt $start + 1 -and $lines[$at - 1].Trim() -eq '') { $at-- }
  foreach ($k in $options.Keys) {
    if (-not $done[$k]) { $lines.Insert($at, "$k = '$($options[$k])'"); $at++ }
  }
  return ((($lines -join "`n").TrimEnd()) + "`n")
}

# Soll-Einstellungen aus der Anweisung: eigener Server (Weiterleitung ueber denselben Rechner, Standardport),
# Schluessel, erlaubte Absender (Leitplanke 9), Verbinden nur mit festem Kennwort, ohne Klick-Bestaetigung.
function Get-RustDeskWantedOptions($rd) {
  $hostOnly = ([string]$rd.server -split ':')[0]
  return [ordered]@{
    'custom-rendezvous-server' = [string]$rd.server
    'relay-server'             = $hostOnly
    'key'                      = [string]$rd.key
    'verification-method'      = 'use-permanent-password'
    'approve-mode'             = 'password'
    'whitelist'                = (@($rd.whitelist | Where-Object { $_ } | ForEach-Object { [string]$_ }) -join ',')
  }
}

# Prozesse genau dieser Installation (nicht etwa ein portables RustDesk des Benutzers).
function Stop-RustDeskProcesses {
  Get-Process -Name rustdesk -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $RustDeskExe } |
    Stop-Process -Force -ErrorAction SilentlyContinue
}

# EINZIGE Stelle, die die Einstellungen von RustDesk setzt (Server, Schluessel, erlaubte Absender,
# Kennwort-Modus). Stand: Datei RustDesk2.toml des Dienstes, wie im Handtest (agent-next/test/rustdesk/).
# Zeigt der Handtest (Stufe 0), dass RustDesk die Datei beim Start verwirft, wird NUR diese Funktion
# umgestellt - z.B. auf "rustdesk.exe --config $rd.config" plus "--option <name> <wert>".
# Schreibt nur, wenn ein Wert abweicht, und startet den Dienst dann neu. Liefert "unchanged" oder "changed".
function Set-RustDeskSettings($rd) {
  $file = Join-Path $RustDeskConfigDir "RustDesk2.toml"
  $want = Get-RustDeskWantedOptions $rd
  $old = ""
  if (Test-Path -LiteralPath $file) { $old = [System.IO.File]::ReadAllText($file) }
  $same = $true
  foreach ($k in $want.Keys) { if ((Get-RustDeskTomlOption $old $k) -cne $want[$k]) { $same = $false; break } }
  if ($same) { return "unchanged" }
  foreach ($p in $RustDeskProfileDir, $RustDeskConfigDir, $file) {
    if (Test-ReparsePoint $p) { throw "RustDesk-Einstellungen: $p ist eine Verknuepfung" }
  }
  # Dienst und Programm zuerst beenden - RustDesk schreibt die Datei beim Beenden sonst mit dem alten Stand.
  Stop-Service -Name $RustDeskServiceName -Force -ErrorAction SilentlyContinue
  Stop-RustDeskProcesses
  New-Item -ItemType Directory -Force -Path $RustDeskConfigDir | Out-Null
  $new = Update-RustDeskToml $old $want
  [System.IO.File]::WriteAllText("$file.tmp", $new, (New-Object System.Text.UTF8Encoding($false)))
  Move-Item -LiteralPath "$file.tmp" -Destination $file -Force
  Start-Service -Name $RustDeskServiceName
  return "changed"
}

function Get-RustDeskSetup($url, $dest) {
  (New-Object System.Net.WebClient).DownloadFile($url, $dest)
}

# Installieren bzw. auf die freigegebene Version bringen. Liefert $null (installiert) oder einen Fehlertext.
function Install-RustDesk($rd) {
  $bad = Get-RustDeskInstructionError $rd
  if ($bad) { return $bad }
  # Versuch vermerken, BEVOR geladen wird - auch ein abgebrochener Download zaehlt fuer die Grenze.
  Set-RustDeskStateValues @{ installAttemptAt = (Get-Date).ToUniversalTime().ToString("o") }
  $dir = Join-Path $AgentDir "rustdesk"
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  if (Test-ReparsePoint $dir) { return "Download-Ordner ist eine Verknuepfung" }
  $file = Join-Path $dir ("rustdesk-" + [string]$rd.version + "-x86_64.exe")
  Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
  try {
    try { Get-RustDeskSetup ([string]$rd.downloadUrl) $file } catch { return "Download fehlgeschlagen: $($_.Exception.Message)" }
    if (-not (Test-RustDeskFileHash $file $rd.sha256)) { return "Pruefsumme falsch - nicht installiert" }
    # Ab hier gehoert die Installation dem Agent (auch eine halb fertige wird spaeter wieder entfernt).
    Set-RustDeskStateValues @{ managed = $true }
    $proc = Start-Process -FilePath $file -ArgumentList "--silent-install" -PassThru -NoNewWindow
    $null = $proc.Handle
    if (-not $proc.WaitForExit(600000)) { try { $proc.Kill() } catch {}; return "Installation haengt (Zeitueberschreitung)" }
    for ($i = 0; $i -lt 60; $i++) {
      if ((Test-Path -LiteralPath $RustDeskExe) -and (Get-Service -Name $RustDeskServiceName -ErrorAction SilentlyContinue)) { break }
      Start-Sleep -Seconds 2
    }
    if (-not (Test-Path -LiteralPath $RustDeskExe)) { return "Nach der Installation fehlt $RustDeskExe" }
    if (-not (Get-Service -Name $RustDeskServiceName -ErrorAction SilentlyContinue)) { return "Dienst RustDesk fehlt nach der Installation" }
    $now = Get-RustDeskInstalledVersion
    if ($now -ne [string]$rd.version) { return "Nach der Installation meldet RustDesk Version $now statt $($rd.version)" }
    return $null
  } finally {
    Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
  }
}

# Dienst stoppen, deinstallieren, Einstellungen des Dienstes loeschen. Liefert $null oder einen Fehlertext.
function Remove-RustDesk {
  Stop-Service -Name $RustDeskServiceName -Force -ErrorAction SilentlyContinue
  if (Test-Path -LiteralPath $RustDeskExe) {
    $proc = Start-Process -FilePath $RustDeskExe -ArgumentList "--uninstall" -PassThru -NoNewWindow
    $null = $proc.Handle
    if (-not $proc.WaitForExit(300000)) { try { $proc.Kill() } catch {} }
    for ($i = 0; $i -lt 30; $i++) {
      if (-not (Get-Service -Name $RustDeskServiceName -ErrorAction SilentlyContinue) -and -not (Test-Path -LiteralPath $RustDeskExe)) { break }
      Start-Sleep -Seconds 2
    }
  }
  Stop-RustDeskProcesses
  if ((Test-Path -LiteralPath $RustDeskProfileDir) -and -not (Test-ReparsePoint $RustDeskProfileDir)) {
    Remove-Item -LiteralPath $RustDeskProfileDir -Recurse -Force -ErrorAction SilentlyContinue
  }
  if (Get-Service -Name $RustDeskServiceName -ErrorAction SilentlyContinue) { return "Dienst RustDesk ist nach der Deinstallation noch vorhanden" }
  if (Test-Path -LiteralPath $RustDeskExe) { return "RustDesk ist nach der Deinstallation noch vorhanden" }
  return $null
}

function Get-RustDeskId {
  $tmp = Join-Path $AgentDir "rustdesk-id.tmp"
  try {
    $proc = Start-Process -FilePath $RustDeskExe -ArgumentList "--get-id" -PassThru -NoNewWindow -RedirectStandardOutput $tmp
    $null = $proc.Handle
    if (-not $proc.WaitForExit(30000)) { try { $proc.Kill() } catch {}; return $null }
    $out = [string](Get-Content -LiteralPath $tmp -Raw -ErrorAction Stop)
    $digits = $out -replace '\s', ''
    if ($digits -match '^\d{6,12}$') { return $digits }
    if ($out -match '(?<!\d)(\d{6,12})(?!\d)') { return $Matches[1] }
  } catch {
  } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
  return $null
}

# Kennwort an das CRM melden. Ergebnis: ok | off (403 rustdesk-off) | retry (Netz, 429, 5xx) | rejected (4xx).
# Ausnahmetexte werden nicht weitergegeben.
function Send-RustDeskPassword($id, $password) {
  $api = $cfg.reportUrl -replace '/report$', '/rustdesk/password'
  $body = [pscustomobject]@{ hostname = $env:COMPUTERNAME; id = $id; password = $password } | ConvertTo-Json -Compress
  try {
    Invoke-RestMethod -Method Post -Uri $api -Headers @{ Authorization = "Bearer $($cfg.token)" } `
      -ContentType "application/json; charset=utf-8" -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 30 | Out-Null
    return [pscustomobject]@{ result = "ok"; code = 200 }
  } catch {
    $code = 0
    try { $code = [int]$_.Exception.Response.StatusCode } catch {}
    if ($code -eq 403) { return [pscustomobject]@{ result = "off"; code = $code } }
    if ($code -eq 0 -or $code -eq 429 -or $code -ge 500) { return [pscustomobject]@{ result = "retry"; code = $code } }
    return [pscustomobject]@{ result = "rejected"; code = $code }
  } finally { $body = $null }
}

# Kennwort lokal setzen ("rustdesk.exe --password"), fuer das eigene Zufallskennwort UND das Kundenkennwort.
# $true nur bei Exitcode 0. Wirft nie und gibt nichts aus (Ausnahmetexte koennten die Kommandozeile samt
# Kennwort enthalten).
function Set-RustDeskLocalPassword($rdPassword) {
  try {
    $proc = Start-Process -FilePath $RustDeskExe -ArgumentList @("--password", $rdPassword) -PassThru -NoNewWindow
    $null = $proc.Handle
    $ok = $proc.WaitForExit(60000) -and ($proc.ExitCode -eq 0)
    if (-not $proc.HasExited) { try { $proc.Kill() } catch {} }
    return [bool]$ok
  } catch { return $false }
}

# Neues Kennwort setzen und melden. Wirft nie; Ergebnis { result, message } - message enthaelt nie das Kennwort
# (feste Texte statt Ausnahmemeldungen: die koennten die Kommandozeile samt Kennwort enthalten).
# Geht das Melden schief, gilt beim naechsten Lauf: das CRM fordert weiter an, es wird neu erzeugt.
function Update-RustDeskPassword($id) {
  $rdPassword = $null
  try {
    $rdPassword = New-RustDeskPassword
    $set = Set-RustDeskLocalPassword $rdPassword
    if (-not $set) { return [pscustomobject]@{ result = "local-failed"; message = "Kennwort liess sich lokal nicht setzen" } }
    $sent = $null
    try { $sent = Send-RustDeskPassword $id $rdPassword } catch { $sent = [pscustomobject]@{ result = "retry"; code = 0 } }
    switch ([string]$sent.result) {
      "ok"       { return [pscustomobject]@{ result = "ok"; message = $null } }
      "off"      { return [pscustomobject]@{ result = "off"; message = $null } }
      "rejected" { return [pscustomobject]@{ result = "rejected"; message = "CRM hat das neue Kennwort abgelehnt (HTTP $($sent.code))" } }
      default    { return [pscustomobject]@{ result = "retry"; message = "Neues Kennwort nicht beim CRM angekommen (HTTP $($sent.code)) - naechster Lauf erneuert es" } }
    }
  } catch {
    return [pscustomobject]@{ result = "local-failed"; message = "Kennwort-Erneuerung fehlgeschlagen" }
  } finally { $rdPassword = $null }
}

# Kundenkennwort (v22) setzen. Wirft nie; Ergebnis { result = ok | local-failed; message }. Das Kennwort wird NICHT
# an das CRM gemeldet (es kommt von dort) und nirgends gespeichert - im Zustand steht nur die Kennung.
function Set-RustDeskFixedPassword($rd) {
  $rdPassword = $null
  try {
    $rdPassword = [string]$rd.fixedPassword
    $valid = ($rdPassword -cmatch $RustDeskFixedPasswordPattern) -and ([string]$rd.passwordRev -cmatch $RustDeskPasswordRevPattern)
    if (-not $valid) { return [pscustomobject]@{ result = "local-failed"; message = "Kundenkennwort vom CRM ungueltig - nicht gesetzt" } }
    $set = Set-RustDeskLocalPassword $rdPassword
    if (-not $set) { return [pscustomobject]@{ result = "local-failed"; message = "Kundenkennwort liess sich lokal nicht setzen" } }
    return [pscustomobject]@{ result = "ok"; message = $null }
  } catch {
    return [pscustomobject]@{ result = "local-failed"; message = "Kundenkennwort setzen fehlgeschlagen" }
  } finally { $rdPassword = $null }
}

# Reine Entscheidung zum Kennwort nach Installation/Einstellungen (Test: agent-next/test/Test-Collector.ps1).
#   fixed  = Kundenkennwort setzen: fixedPassword + passwordRev da, und neu installiert oder andere Kennung im Zustand
#   rotate = eigenes Zufallskennwort erzeugen und melden (rotatePassword oder neu installiert, kein Kundenkennwort)
#   none   = nichts (z.B. passwordRev ohne fixedPassword: das Kundenkennwort ist schon gesetzt)
function Get-RustDeskPasswordAction($rd, $stateRev, [bool]$fresh) {
  $hasFixed = [bool]($rd.PSObject.Properties["fixedPassword"] -and $rd.fixedPassword)
  $rev = $(if ($rd.PSObject.Properties["passwordRev"] -and $rd.passwordRev) { [string]$rd.passwordRev } else { "" })
  if ($hasFixed -and $rev) {
    if ($fresh -or [string]$stateRev -cne $rev) { return "fixed" }
    return "none"
  }
  if ($rd.rotatePassword -eq $true -or $fresh) { return "rotate" }
  return "none"
}

# Ablauf je Hauptlauf, nach dem Bericht ($rd = Feld "rustdesk" der Antwort, $null = nichts tun).
function Invoke-RustDesk($rd) {
  $st = Get-RustDeskState
  $installedVersion = Get-RustDeskInstalledVersion
  $cfgText = ""
  try { $f = Join-Path $RustDeskConfigDir "RustDesk2.toml"; if (Test-Path -LiteralPath $f) { $cfgText = [System.IO.File]::ReadAllText($f) } } catch {}
  $lastAttempt = $null
  if ($st -and $st.installAttemptAt) {
    try { $lastAttempt = [datetime]::Parse([string]$st.installAttemptAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() } catch {}
  }
  $ctx = @{
    hasDesktop = (Test-HasDesktop); localOff = (Test-RustDeskLocallyOff); installedVersion = $installedVersion
    managed = [bool]($st -and $st.managed -eq $true)
    ourServer = [bool]($rd -and $rd.server -and ((Get-RustDeskTomlOption $cfgText 'custom-rendezvous-server') -eq [string]$rd.server))
    lastAttempt = $lastAttempt; lastError = $(if ($st -and $st.state -eq "error") { $st.error } else { $null })
  }
  $plan = Get-RustDeskAction $rd $ctx
  switch ($plan.action) {
    "none" {
      if ($plan.state -eq "not-installed" -or $plan.state -eq "no-desktop") {
        Set-RustDeskStateValues @{ state = $plan.state; error = $plan.error; id = $null; version = $null; passwordRev = $null }
      } elseif ($plan.state) {
        Set-RustDeskStateValues @{ state = $plan.state; error = $plan.error; version = $installedVersion }
      }
      return
    }
    "remove" {
      $e = Remove-RustDesk
      if ($e) { Set-RustDeskStateValues @{ state = "error"; error = $e } }
      else { Set-RustDeskStateValues @{ state = "removed"; error = $plan.error; id = $null; version = $null; managed = $false; passwordRev = $null } }
      return
    }
  }
  # install | configure
  $fresh = $false
  if ($plan.action -eq "install") {
    $fresh = -not $installedVersion
    Set-RustDeskStateValues @{ state = "installing"; error = $null }
    $e = Install-RustDesk $rd
    if ($e) { Set-RustDeskStateValues @{ state = "error"; error = $e; version = (Get-RustDeskInstalledVersion) }; return }
    # Neu installiert: ein frueher gesetztes Kundenkennwort gibt es dort nicht mehr.
    if ($fresh) { Set-RustDeskStateValues @{ passwordRev = $null } }
  }
  if ($ctx.ourServer -and -not $ctx.managed) { Set-RustDeskStateValues @{ managed = $true } }
  [void](Set-RustDeskSettings $rd)
  $svc = Get-Service -Name $RustDeskServiceName -ErrorAction SilentlyContinue
  if ($svc -and $svc.Status -ne "Running") { Start-Service -Name $RustDeskServiceName; Start-Sleep -Seconds 3 }
  $id = Get-RustDeskId
  $state = "installed"; $err = $plan.error
  # Nach einer Neuinstallation gibt es noch kein festes Kennwort - dann immer eines setzen (Kundenkennwort, falls
  # das CRM eines schickt, sonst ein eigenes).
  $stateRev = $null
  $cur = Get-RustDeskState
  if ($cur -and $cur.PSObject.Properties["passwordRev"]) { $stateRev = $cur.passwordRev }
  switch (Get-RustDeskPasswordAction $rd $stateRev $fresh) {
    "fixed" {
      $fx = Set-RustDeskFixedPassword $rd
      if ($fx.result -eq "ok") { Set-RustDeskStateValues @{ passwordRev = [string]$rd.passwordRev } }
      else { $state = "error"; $err = $fx.message }
    }
    "rotate" {
      $pw = Update-RustDeskPassword $id
      # Lokal gesetzt (auch wenn das Melden scheiterte): ab jetzt gilt das eigene Kennwort, kein Kundenkennwort.
      if ($pw.result -ne "local-failed") { Set-RustDeskStateValues @{ passwordRev = $null } }
      if ($pw.result -eq "rejected" -or $pw.result -eq "local-failed") { $state = "error"; $err = $pw.message }
      elseif ($pw.result -eq "retry") { $err = $pw.message }
      # "off": RustDesk wurde inzwischen abgeschaltet - nichts weiter, der naechste Lauf entfernt es.
    }
  }
  if (-not $id -and $state -ne "error") { $err = $(if ($err) { "$err; " } else { "" }) + "RustDesk-ID nicht lesbar" }
  Set-RustDeskStateValues @{ state = $state; error = $err; id = $id; version = (Get-RustDeskInstalledVersion) }
}

# --- Selbstheilung Stufe 1 (v25, docs/plan-selbstheilung.md) -----------------------------------------
# Das CRM entscheidet (lib/selfheal-rule.ts) und schickt in der Antwort selfHeal: [{ id, action, target }].
# Ausgefuehrt wird NUR, was in $SelfHealActions steht - kein freier Befehl. Der Agent prueft selbst nach:
# ein Dienst wird nur gestartet, wenn er jetzt Autostart UND gestoppt ist; gestoppt wird nie etwas.
# Ergebnisse [{ id, ok, detail }] stehen im Zustand (selfHealResults) und gehen mit dem naechsten Bericht raus.
$SelfHealActions = @("service-start", "defender-update", "disk-cleanup")
$SelfHealMaxPerRun = 5
$SelfHealServiceWaitSec = 30
# v26: eigene Grenze am Geraet je Aktion und Ziel in 24 Stunden (wie SELFHEAL_LIMITS im CRM) - greift auch,
# wenn das CRM sich irrt. Gezaehlt werden ausgefuehrte Versuche (selfHealLog im Zustand).
$SelfHealLimits = @{ "service-start" = 2; "defender-update" = 4; "disk-cleanup" = 1 }
# v28: C: aufraeumen - nur Dateien aelter als so viele Tage, hoechstens so lange je Lauf.
$DiskCleanupMinAgeDays = 7
$DiskCleanupMaxSeconds = 300

# Huellen um Dienst- und Defender-Aufrufe (Test-Collector.ps1 ersetzt sie durch Testdoppel).
function Get-AgentService([string]$name) {
  # WQL: Backslash und Hochkomma mit Backslash maskieren
  $n = $name.Replace("\", "\\").Replace("'", "\'")
  return (Get-CimInstance -ClassName Win32_Service -Filter "Name='$n'" -ErrorAction Stop | Select-Object -First 1)
}
function Start-AgentService([string]$name) {
  # ServiceController mit dem exakten Namen: keine Platzhalter-Auswertung ([ ] * ? in Dienstnamen)
  $sc = New-Object System.ServiceProcess.ServiceController($name)
  try {
    $sc.Start()
    $sc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds($SelfHealServiceWaitSec))
  } finally { $sc.Dispose() }
}
function Update-AgentDefender { Update-MpSignature -ErrorAction Stop }

# v28: Aufraeum-Ordner fuer "disk-cleanup" - feste Liste, nie Benutzerdaten (Dokumente, Downloads, Papierkorb).
function Get-DiskCleanupRoots {
  $roots = @(
    (Join-Path $env:windir "Temp"),
    (Join-Path $env:windir "SoftwareDistribution\Download"),
    (Join-Path $env:ProgramData "Microsoft\Windows\WER\ReportQueue"),
    (Join-Path $env:ProgramData "Microsoft\Windows\WER\ReportArchive")
  )
  $users = Join-Path $env:SystemDrive "Users"
  foreach ($u in @(Get-ChildItem -LiteralPath $users -Directory -Force -ErrorAction SilentlyContinue)) {
    if (($u.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
    $roots += (Join-Path $u.FullName "AppData\Local\Temp")
  }
  return @($roots | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) })
}

# Dateien unter $root, die aelter als $cutoff sind, loeschen. Verknuepfte Ordner (Junction/Symlink) werden NIE
# betreten - auch nicht der Startordner selbst. Gesperrte Dateien werden uebersprungen. Liefert geloeschte Bytes.
function Remove-OldFiles([string]$root, [datetime]$cutoff, [datetime]$deadline) {
  $freed = [long]0
  if (Test-ReparsePoint $root) { return $freed }
  $stack = New-Object System.Collections.Stack
  $stack.Push((New-Object System.IO.DirectoryInfo($root)))
  while ($stack.Count -gt 0 -and (Get-Date) -lt $deadline) {
    $dir = $stack.Pop()
    $entries = @()
    try { $entries = @($dir.GetFileSystemInfos()) } catch { continue }
    foreach ($e in $entries) {
      if (($e.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
      if ($e -is [System.IO.DirectoryInfo]) { $stack.Push($e); continue }
      if ($e.LastWriteTimeUtc -ge $cutoff.ToUniversalTime()) { continue }
      try {
        $len = $e.Length
        if (($e.Attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) { $e.Attributes = [System.IO.FileAttributes]::Normal }
        $e.Delete()
        $freed += $len
      } catch {}
    }
  }
  return $freed
}

# C: aufraeumen (Selbstheilung v28). Liefert { freedBytes, usedPct } - usedPct = Belegung danach.
function Invoke-AgentDiskCleanup {
  $deadline = (Get-Date).AddSeconds($DiskCleanupMaxSeconds)
  $cutoff = (Get-Date).AddDays(-$DiskCleanupMinAgeDays)
  $before = [long](Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace
  $deleted = [long]0
  foreach ($r in (Get-DiskCleanupRoots)) { $deleted += Remove-OldFiles $r $cutoff $deadline }
  if ((Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) -and (Get-Date) -lt $deadline) {
    try { Delete-DeliveryOptimizationCache -Force -ErrorAction Stop | Out-Null } catch {}
  }
  $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"
  $gain = [long]$disk.FreeSpace - $before
  $pct = if ($disk.Size -gt 0) { [math]::Round(100 * (1 - $disk.FreeSpace / $disk.Size), 1) } else { $null }
  return [pscustomobject]@{ freedBytes = [math]::Max($deleted, $gain); usedPct = $pct }
}

function Test-SelfHealLocallyOff {
  if (Test-CommandsLocallyOff) { return $true }
  return [bool]($cfg.PSObject.Properties["selfHeal"] -and $cfg.selfHeal -eq $false)
}

# Grund, warum eine Anweisung nicht ausgefuehrt wird, sonst $null.
function Get-SelfHealActionError($a) {
  if ($null -eq $a) { return "leer" }
  if (-not ($a.id -is [int] -or $a.id -is [long]) -or $a.id -le 0) { return "Kennung ungueltig" }
  if ($SelfHealActions -cnotcontains [string]$a.action) { return "unbekannte Aktion" }
  $t = [string]$a.target
  if (-not $t -or $t.Length -gt 200) { return "Ziel ungueltig" }
  if ($a.action -eq "defender-update" -and $t -ne "defender") { return "Ziel ungueltig" }
  if ($a.action -eq "disk-cleanup" -and $t -ne "C:") { return "Ziel ungueltig" }
  return $null
}

# Ausgefuehrte Versuche der letzten 24 Stunden [{ a, t, at }] (at = UTC, ISO 8601).
function Get-SelfHealLog {
  $since = [DateTime]::UtcNow.AddHours(-24)
  return @(@((Get-AgentState).selfHealLog) | Where-Object {
    $_ -and $_.at -and ([DateTime]::Parse([string]$_.at, [Globalization.CultureInfo]::InvariantCulture,
      [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal)) -gt $since })
}
function Get-SelfHealLimitRefusal([string]$action, [string]$target) {
  $n = @(Get-SelfHealLog | Where-Object { [string]$_.a -ceq $action -and ([string]$_.t).ToLowerInvariant() -eq $target.ToLowerInvariant() }).Count
  if ($n -ge $SelfHealLimits[$action]) { return "abgelehnt: Grenze am Geraet ($($SelfHealLimits[$action]) in 24 Stunden)" }
  return $null
}
function Add-SelfHealLog([string]$action, [string]$target) {
  $entry = [pscustomobject]@{ a = $action; t = $target; at = [DateTime]::UtcNow.ToString("o") }
  Set-AgentStateValue "selfHealLog" @(@(Get-SelfHealLog) + @($entry) | Select-Object -Last 50)
}

function New-SelfHealResult($id, [bool]$ok, [string]$detail) {
  if ($detail.Length -gt 300) { $detail = $detail.Substring(0, 300) }
  return [pscustomobject]@{ id = $id; ok = $ok; detail = $detail }
}

function Invoke-SelfHealAction($a) {
  $why = Get-SelfHealActionError $a
  if ($why) { return (New-SelfHealResult $(if ($a) { $a.id } else { $null }) $false "abgelehnt: $why") }
  try {
    if ($a.action -ceq "service-start") {
      # Lokale Bremse wie bei Fernbefehlen: auf Domaenencontroller, Hyper-V und SQL startet der Agent keine
      # Dienste - auch wenn das CRM es anweist (Fehler oder Missbrauch dort).
      $risky = @($roles | Where-Object { $_ -and $RiskyRoles -contains $_ })
      if ($risky.Count -gt 0) { return (New-SelfHealResult $a.id $false "abgelehnt: Serverrolle $($risky[0])") }
      $s = Get-AgentService ([string]$a.target)
      if (-not $s) { return (New-SelfHealResult $a.id $false "Dienst nicht gefunden") }
      if ($s.State -eq "Running") { return (New-SelfHealResult $a.id $true "lief bereits") }
      # v26: pausiert hat jemand absichtlich - nicht anfassen (Start() wuerde mit unklarem Fehler abbrechen)
      if ($s.State -like "Pause*") { return (New-SelfHealResult $a.id $false "nicht angefasst: Dienst pausiert") }
      if ($s.StartMode -ne "Auto") { return (New-SelfHealResult $a.id $false "nicht mehr Autostart ($($s.StartMode))") }
      $limit = Get-SelfHealLimitRefusal "service-start" ([string]$s.Name)
      if ($limit) { return (New-SelfHealResult $a.id $false $limit) }
      Add-SelfHealLog "service-start" ([string]$s.Name)
      Start-AgentService ([string]$s.Name)
      $after = Get-AgentService ([string]$s.Name)
      if ($after -and $after.State -eq "Running") { return (New-SelfHealResult $a.id $true "gestartet") }
      return (New-SelfHealResult $a.id $false "startet nicht (Zustand $(if ($after) { $after.State } else { '?' }))")
    }
    if ($a.action -ceq "disk-cleanup") {
      $limit = Get-SelfHealLimitRefusal "disk-cleanup" "C:"
      if ($limit) { return (New-SelfHealResult $a.id $false $limit) }
      Add-SelfHealLog "disk-cleanup" "C:"
      $r = Invoke-AgentDiskCleanup
      $gb = [math]::Round($r.freedBytes / 1GB, 1, [MidpointRounding]::AwayFromZero).ToString([Globalization.CultureInfo]::InvariantCulture)
      $tail = if ($null -ne $r.usedPct) { ", C: jetzt " + ([string]$r.usedPct).Replace(",", ".") + " % belegt" } else { "" }
      return (New-SelfHealResult $a.id $true "$gb GB frei gemacht$tail")
    }
    $limit = Get-SelfHealLimitRefusal "defender-update" "defender"
    if ($limit) { return (New-SelfHealResult $a.id $false $limit) }
    Add-SelfHealLog "defender-update" "defender"
    Update-AgentDefender
    return (New-SelfHealResult $a.id $true "Signaturen aktualisiert")
  } catch {
    return (New-SelfHealResult $a.id $false ("Fehler: " + [string]$_.Exception.Message))
  }
}

# Ergebnisse an den Zustand anhaengen (hoechstens 20; gesendet und geleert mit dem naechsten Bericht).
function Add-SelfHealResults($results) {
  $all = @(@((Get-AgentState).selfHealResults) + @($results) | Where-Object { $_ } | Select-Object -Last 20)
  Set-AgentStateValue "selfHealResults" $all
}

function Invoke-SelfHeal($list) {
  $items = @($list | Where-Object { $_ } | Select-Object -First $SelfHealMaxPerRun)
  if ($items.Count -eq 0) { return }
  $off = Test-SelfHealLocallyOff
  $results = @(foreach ($a in $items) {
    if ($off) { New-SelfHealResult $a.id $false "am Geraet gesperrt" } else { Invoke-SelfHealAction $a }
  })
  Add-SelfHealResults $results
}

# "Problem melden" aus dem Symbol: Das Tray-Programm legt Meldungen als JSON in diesen Ordner (Benutzer duerfen
# schreiben, nicht aendern); der Collector sendet sie mit dem Geraete-Token als Ticket ans CRM und legt eine
# Quittung "<datei>.done" mit der Ticketnummer ab, die das Symbol anzeigt.
$OutboxDir = Join-Path $env:ProgramData "IT-Solutions-Outbox"
function Initialize-Outbox {
  if (Test-Path $OutboxDir) { return }
  New-Item -ItemType Directory -Force -Path $OutboxDir | Out-Null
  $acl = New-Object System.Security.AccessControl.DirectorySecurity
  $acl.SetAccessRuleProtection($true, $false)
  $inh = "ContainerInherit,ObjectInherit"
  $rules = @(
    @("S-1-5-18", [System.Security.AccessControl.FileSystemRights]::FullControl),
    @("S-1-5-32-544", [System.Security.AccessControl.FileSystemRights]::FullControl),
    @("S-1-5-32-545", [System.Security.AccessControl.FileSystemRights]"ReadAndExecute, Write")
  )
  foreach ($r in $rules) {
    $sid = New-Object System.Security.Principal.SecurityIdentifier($r[0])
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid, $r[1], $inh, "None", "Allow")))
  }
  Set-Acl -Path $OutboxDir -AclObject $acl
}

function Send-Outbox {
  Initialize-Outbox
  $api = $cfg.reportUrl -replace '/report$', '/ticket'
  Get-ChildItem -Path $OutboxDir -Filter "*.done" -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-1) } | Remove-Item -Force -ErrorAction SilentlyContinue
  $files = @(Get-ChildItem -Path $OutboxDir -Filter "*.json" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -First 5)
  foreach ($f in $files) {
    $done = $f.FullName + ".done"
    if ($f.Length -gt 16384 -or $f.LastWriteTime -lt (Get-Date).AddDays(-3)) {
      Set-Content -Path $done -Value "FEHLER: Meldung zu gross oder zu alt" -Encoding UTF8; Remove-Item $f.FullName -Force; continue
    }
    try { $msg = Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch {
      Set-Content -Path $done -Value "FEHLER: Meldung nicht lesbar" -Encoding UTF8; Remove-Item $f.FullName -Force; continue
    }
    $body = [pscustomobject]@{
      hostname = $env:COMPUTERNAME; user = [string]$msg.user; phone = [string]$msg.phone; text = [string]$msg.text; createdAt = [string]$msg.createdAt
    } | ConvertTo-Json -Compress
    try {
      $r = Invoke-RestMethod -Method Post -Uri $api -Headers @{ Authorization = "Bearer $($cfg.token)" } `
        -ContentType "application/json; charset=utf-8" -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 30
      Set-Content -Path $done -Value ("OK " + $r.ticketNo) -Encoding UTF8
      Remove-Item $f.FullName -Force
    } catch {
      $code = 0
      try { $code = [int]$_.Exception.Response.StatusCode } catch {}
      if ($code -ge 400 -and $code -lt 500 -and $code -ne 429) {
        Set-Content -Path $done -Value ("FEHLER: vom Server abgelehnt (" + $code + ")") -Encoding UTF8
        Remove-Item $f.FullName -Force
      }
      # Netzwerkfehler/429: Datei bleibt liegen, naechster Lauf versucht es erneut
    }
  }
}

# Statusdatei fuer das Tray-Programm: liegt AUSSERHALB des geschuetzten Installationsordners, enthaelt kein Token.
# Lesen: alle Benutzer; Schreiben: nur SYSTEM und Administratoren.
$StatusDir = Join-Path $env:ProgramData "IT-Solutions-Status"
function Write-AgentStatus($result, $message, $resp) {
  if (-not (Test-Path $StatusDir)) {
    New-Item -ItemType Directory -Force -Path $StatusDir | Out-Null
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $inh = "ContainerInherit,ObjectInherit"
    foreach ($r in @(@("*S-1-5-18", "FullControl"), @("*S-1-5-32-544", "FullControl"), @("*S-1-5-32-545", "ReadAndExecute"))) {
      $sid = New-Object System.Security.Principal.SecurityIdentifier($r[0].TrimStart("*"))
      $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid, $r[1], $inh, "None", "Allow")))
    }
    Set-Acl -Path $StatusDir -AclObject $acl
  }
  $file = Join-Path $StatusDir "status.json"
  $old = $null
  try { $old = Get-Content $file -Raw -ErrorAction Stop | ConvertFrom-Json } catch {}
  $ip = $null
  try {
    $ip = @(Get-NetIPConfiguration -ErrorAction Stop | Where-Object { $_.IPv4DefaultGateway } |
      ForEach-Object { $_.IPv4Address.IPAddress } | Where-Object { $_ })[0]
  } catch {}
  $now = (Get-Date).ToUniversalTime().ToString("o")
  $st = [ordered]@{
    agentVersion  = $CollectorVersion
    hostname      = $env:COMPUTERNAME
    ip            = $ip
    crmHost       = ([uri]$cfg.reportUrl).Host
    lastRunAt     = $now
    lastResult    = $result
    lastMessage   = $message
    lastSuccessAt = $(if ($result -eq "ok") { $now } elseif ($old) { $old.lastSuccessAt } else { $null })
    customerName  = $(if ($resp -and $resp.customerName) { [string]$resp.customerName } elseif ($old) { $old.customerName } else { $null })
    teamviewerId  = $(if ($tvInfo) { $tvInfo.id } else { $null })
    # v21: fuer das Tray-Programm ("Fernwartung (Ausweichweg)"). Die ID ist kein Geheimnis, das Kennwort steht nie hier.
    rustdeskId    = $(if ($rustdeskReport -and $rustdeskReport.state -eq "installed") { $rustdeskReport.id } else { $null })
    rustdeskState = $(if ($rustdeskReport) { $rustdeskReport.state } else { $null })
    manufacturer  = $(if ($hardware) { $hardware.manufacturer } else { $null })
    model         = $(if ($hardware) { $hardware.model } else { $null })
    serial        = $(if ($hardware) { $hardware.serial } else { $null })
    domain        = $(if ($hardware -and $hardware.partOfDomain) { $hardware.domain } else { $null })
    osName        = $(if ($os) { [string]$os.Caption } else { $null })
    osProduct     = $(if ($resp) { if ($resp.os) { [string]$resp.os.product } else { $null } } elseif ($old) { $old.osProduct } else { $null })
    osSupportEnd  = $(if ($resp) { if ($resp.os) { [string]$resp.os.supportEnd } else { $null } } elseif ($old) { $old.osSupportEnd } else { $null })
    contractNo    = $(if ($resp) { if ($resp.contract) { [string]$resp.contract.no } else { $null } } elseif ($old) { $old.contractNo } else { $null })
    ticketsEnabled = $(if ($resp) { [bool]$resp.ticketsEnabled } elseif ($old) { [bool]$old.ticketsEnabled } else { $false })
    lastPatchAt   = $(if ($updInfo -and $updInfo.lastInstalled) { [string]$updInfo.lastInstalled } elseif ($old) { $old.lastPatchAt } else { $null })
    provider      = $(if ($resp -and $resp.provider) { $resp.provider } elseif ($old) { $old.provider } else { $null })
  }
  $tmp = "$file.tmp"
  [System.IO.File]::WriteAllText($tmp, ($st | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
  Move-Item -Force -Path $tmp -Destination $file
}

if (-not $DryRun) { Safe { Send-Outbox } }

# --- Poll-Modus (-Poll): Befehle abholen, ausfuehren, Ergebnis melden ---------------
if ($Poll) {
  $api = $cfg.reportUrl -replace '/report$', '/commands'
  $hdr = @{ Authorization = "Bearer $($cfg.token)" }
  $resp = $null
  try { $resp = Invoke-RestMethod -Uri ($api + "?hostname=" + [uri]::EscapeDataString($env:COMPUTERNAME)) -Headers $hdr -TimeoutSec 20 } catch { exit 0 }
  $ranAny = $false
  foreach ($c in @($resp.commands)) {
    $ranAny = $true
    $res = $null
    try { $res = Invoke-AgentCommand ([string]$c.command) $c.params }
    catch { $res = New-CmdResult "failed" ("Fehler: " + $_.Exception.Message) $null }
    $body = @{ status = $res.status; summary = [string]$res.summary; details = $res.details } | ConvertTo-Json -Depth 6 -Compress
    for ($try = 0; $try -lt 3; $try++) {
      try {
        Invoke-RestMethod -Method Post -Uri ($api + "/" + $c.id) -Headers $hdr -ContentType "application/json; charset=utf-8" `
          -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 30 | Out-Null
        break
      } catch { Start-Sleep -Seconds 5 }
    }
  }
  # Nach einem Befehl sofort einen frischen Bericht senden, damit das CRM den neuen Stand zeigt.
  if ($ranAny) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath | Out-Null }
  exit 0
}

# Grund eines gescheiterten Selbsttests fuer den Bericht (v27): Exitcode bzw. Zeitueberschreitung und die
# letzten Zeilen aus Standardfehler und -ausgabe. Kontrollzeichen raus, hoechstens 1500 Zeichen - der Text
# landet im CRM und darf nie den Bericht sprengen.
function Get-SelfTestDetail {
  param($Exit, [bool]$TimedOut, [string]$StartError, [string]$OutLog, [string]$ErrLog)
  $parts = @()
  if ($StartError) { $parts += "Start fehlgeschlagen: $StartError" }
  elseif ($TimedOut) { $parts += "Zeitueberschreitung (10 min)" }
  elseif ($null -ne $Exit) { $parts += "Exitcode $Exit" }
  foreach ($f in @($ErrLog, $OutLog)) {
    if (-not $f) { continue }
    $lines = @()
    try { $lines = @(Get-Content -LiteralPath $f -Tail 12 -ErrorAction Stop | Where-Object { $_ -and $_.Trim() }) } catch {}
    if ($lines.Count -gt 0) { $parts += ($lines -join " | ") }
  }
  $text = ($parts -join " || ") -replace "[\x00-\x1f\x7f]", " "
  if ($text.Length -gt 1500) { $text = $text.Substring($text.Length - 1500) }
  return $text
}

# --- Signiertes Self-Update --------------------------------------------------
# Best-effort: jeder Fehler laesst die aktuelle Version unveraendert weiterlaufen.
# $updateStatus landet im Report, damit das CRM sieht, ob Updates ankommen:
#   uptodate | hold (CRM haelt Updates an) | check-failed | signature-invalid | syntax-error |
#   selftest-failed-N | rolled-back-from-N | update-available-N (DryRun) | updated-to-N
#
# Ablauf (v20):
#  1. CRM fragen, welcher Stand fuer DIESES Geraet freigegeben ist (/api/agent/update): "stable",
#     "candidate" (Vorab-Geraet) oder "hold". Antwortet das CRM darauf nicht, gilt der allgemeine Stand.
#  2. Datei + Signatur holen, Signatur gegen den eingebetteten Schluessel pruefen, Version > laufende.
#  3. Syntax pruefen, dann die neue Datei mit -SelfTest auf DIESEM Geraet laufen lassen (sammelt alles,
#     sendet nichts, aendert nichts). Nur bei "SELFTEST-OK <version>" und Exitcode 0 wird getauscht.
#  4. Tauschen (alte Datei als .bak), neue Version sofort echt laufen lassen. Endet sie mit einem Fehler,
#     der nicht nur "Bericht nicht gesendet" ist (Exitcode 3), stellt diese Instanz die alte Datei wieder
#     her und meldet rolled-back-from-N. Eine abgelehnte Fassung (gleiche Signatur) wird nicht erneut
#     versucht - erst eine neu signierte.
$ExitReportNotSent = 3
$updateStatus = "uptodate"
# Grund einer Ablehnung (Selbsttest/Rueckfall), kurz und bereinigt - nur gesetzt, wenn abgelehnt (v27).
$updateDetail = $null
if (-not $SelfTest) {
  try {
    $apiBase = $cfg.reportUrl -replace '/api/agent/report$', ''
    $updPath = "/agent/collector.ps1"
    $hold = $false
    try {
      $offer = Invoke-RestMethod -Uri ($apiBase + "/api/agent/update?platform=windows&version=$CollectorVersion&hostname=" + [uri]::EscapeDataString($env:COMPUTERNAME)) `
        -Headers @{ Authorization = "Bearer $($cfg.token)" } -TimeoutSec 20
      if ($offer.channel -eq "hold") { $hold = $true }
      # Nur die zwei bekannten Pfade annehmen - das CRM kann den Agent nicht auf eine andere Datei lenken.
      elseif ([string]$offer.path -eq "/agent/candidate/collector.ps1") { $updPath = "/agent/candidate/collector.ps1" }
    } catch {}

    if ($hold) {
      $updateStatus = "hold"
    } else {
      $wc = New-Object System.Net.WebClient
      $remoteBytes = $wc.DownloadData($apiBase + $updPath)
      $sigText = ([System.Text.Encoding]::ASCII.GetString($wc.DownloadData($apiBase + $updPath + ".sig"))).Trim()

      $sigOk = Test-AgentSignature $remoteBytes $sigText

      if (-not $sigOk) {
        $updateStatus = "signature-invalid"
        Write-Warning "Self-Update abgelehnt: Signatur ungueltig."
      } else {
        $remoteText = [System.Text.Encoding]::UTF8.GetString($remoteBytes)
        $remoteVersion = 0
        if ($remoteText -match '(?m)^# collector-version:\s*(\d+)') { $remoteVersion = [int]$Matches[1] }
        $sigId = $sigText.Substring(0, [Math]::Min(24, $sigText.Length))
        $rejected = $null
        $stUpd = Get-AgentState
        if ($stUpd.PSObject.Properties["rejectedUpdate"]) { $rejected = $stUpd.rejectedUpdate }
        if ($remoteVersion -le $CollectorVersion) {
          $updateStatus = "uptodate"
        } elseif ($rejected -and [string]$rejected.sig -eq $sigId) {
          # Diese Fassung ist hier schon gescheitert - nicht alle zwei Stunden neu versuchen.
          $updateStatus = [string]$rejected.status
          if ($rejected.PSObject.Properties["detail"]) { $updateDetail = [string]$rejected.detail }
        } else {
          $errs = $null
          [void][System.Management.Automation.Language.Parser]::ParseInput($remoteText, [ref]$null, [ref]$errs)
          if ($errs -and $errs.Count -gt 0) {
            $updateStatus = "syntax-error"
            Write-Warning "Self-Update abgelehnt: neue Version hat Syntaxfehler."
          } elseif ($DryRun) {
            $updateStatus = "update-available-$remoteVersion"
            Write-Output "DryRun: Update auf Version $remoteVersion waere gueltig, wird nicht installiert."
          } else {
            # Selbsttest der neuen Datei (eigener Name mit .ps1 - powershell -File nimmt nichts anderes).
            $nextFile = Join-Path $PSScriptRoot "collector.next.ps1"
            $testLog = Join-Path $AgentDir "selftest.log"
            $testErrLog = Join-Path $AgentDir "selftest.err.log"
            [System.IO.File]::WriteAllBytes($nextFile, $remoteBytes)
            $testOk = $false
            $testExit = $null
            $testTimedOut = $false
            $testStartError = ""
            try {
              $proc = Start-Process -FilePath "powershell.exe" -PassThru -NoNewWindow -RedirectStandardOutput $testLog -RedirectStandardError $testErrLog -ArgumentList @(
                "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", "`"$nextFile`"", "-SelfTest")
              $null = $proc.Handle   # sonst ist ExitCode nach dem Ende leer (siehe winget)
              if ($proc.WaitForExit(600000)) {
                $testExit = $proc.ExitCode
                $out = ""
                try { $out = [string](Get-Content -LiteralPath $testLog -Raw -ErrorAction Stop) } catch {}
                $testOk = ($proc.ExitCode -eq 0) -and ($out -match "(?m)^SELFTEST-OK $remoteVersion\s*$")
              } else {
                $testTimedOut = $true
                try { $proc.Kill() } catch {}
              }
            } catch { $testStartError = $_.Exception.Message }
            if (-not $testOk) {
              Remove-Item -LiteralPath $nextFile -Force -ErrorAction SilentlyContinue
              $updateStatus = "selftest-failed-$remoteVersion"
              $updateDetail = Get-SelfTestDetail -Exit $testExit -TimedOut $testTimedOut -StartError $testStartError -OutLog $testLog -ErrLog $testErrLog
              Safe { Set-AgentStateValue "rejectedUpdate" ([pscustomobject]@{ sig = $sigId; status = $updateStatus; detail = $updateDetail; at = (Get-Date).ToUniversalTime().ToString("o") }) }
              Write-Warning "Self-Update abgelehnt: Selbsttest der Version $remoteVersion fehlgeschlagen."
            } else {
              Copy-Item -LiteralPath $PSCommandPath -Destination "$PSCommandPath.bak" -Force
              Move-Item -LiteralPath $nextFile -Destination $PSCommandPath -Force
              Write-Output "Self-Update: collector.ps1 auf Version $remoteVersion aktualisiert - starte neue Version"
              # Sofort mit der neuen Version laufen, damit der Bericht aktuell ist - und um zu sehen, ob sie laeuft.
              & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath | Out-Null
              $code = $LASTEXITCODE
              if ($code -eq 0 -or $code -eq $ExitReportNotSent) { exit $code }
              # Neue Version ist gescheitert: alte Datei zurueck, mit dieser Instanz weitermachen und es melden.
              Copy-Item -LiteralPath "$PSCommandPath.bak" -Destination $PSCommandPath -Force
              $updateStatus = "rolled-back-from-$remoteVersion"
              $updateDetail = "Exitcode $code beim ersten Lauf"
              Safe { Set-AgentStateValue "rejectedUpdate" ([pscustomobject]@{ sig = $sigId; status = $updateStatus; detail = $updateDetail; at = (Get-Date).ToUniversalTime().ToString("o") }) }
              Write-Warning "Self-Update zurueckgenommen: Version $remoteVersion endete mit Exitcode $code."
            }
          }
        }
      }
    }
  } catch {
    $updateStatus = "check-failed"
  }
}

$started = Get-Date

$os  = Get-CimInstance Win32_OperatingSystem
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$cs  = Safe { Get-CimInstance Win32_ComputerSystem } $null
$bios = Safe { Get-CimInstance Win32_BIOS } $null

$lastBoot = $os.LastBootUpTime
$uptimeH  = [math]::Round(((Get-Date) - $lastBoot).TotalHours, 1)

# Laufwerke (nur lokale Festplatten, DriveType=3)
$disks = @(Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | ForEach-Object {
  [pscustomobject]@{
    drive    = $_.DeviceID
    totalGb  = [math]::Round($_.Size / 1GB, 1)
    freeGb   = [math]::Round($_.FreeSpace / 1GB, 1)
    usedPct  = if ($_.Size -gt 0) { [math]::Round((($_.Size - $_.FreeSpace) / $_.Size) * 100, 1) } else { 0 }
  }
})

# Gestoppte Auto-Start-Dienste (das CRM filtert bekannte harmlose heraus)
$svc = @(Safe { Get-Service | Where-Object { $_.StartType -eq "Automatic" -and $_.Status -ne "Running" } |
       Select-Object -ExpandProperty Name } @())
# v23: je gestopptem Auto-Dienst Ausloeser/verzoegert/Exit-Codes (Get-StoppedServiceDetails)
$svcExit = Safe {
  $h = @{}
  foreach ($s in @(Get-CimInstance Win32_Service -Filter "StartMode='Auto' AND State<>'Running'" -ErrorAction Stop)) {
    $h[[string]$s.Name] = @{ exitCode = [long]$s.ExitCode; serviceExitCode = [long]$s.ServiceSpecificExitCode }
  }
  $h
} @{}
$svcDetail = @(Safe { Get-StoppedServiceDetails $svc $svcExit } @())

# --- Windows Update: offene Updates, Details, letzte Installation -------------
$updInfo = Timed "windowsUpdate" {
  $session  = New-Object -ComObject Microsoft.Update.Session
  $searcher = $session.CreateUpdateSearcher()
  $found = $searcher.Search("IsInstalled=0 and IsHidden=0").Updates
  $list = New-Object System.Collections.ArrayList
  $security = 0; $drivers = 0
  foreach ($u in $found) {
    $cats = @(); foreach ($c in $u.Categories) { $cats += $c.Name }
    $isSec = ($cats -contains 'Security Updates') -or ($cats -contains 'Critical Updates')
    $isDrv = ($u.Type -eq 2)
    if ($isSec) { $security++ }
    if ($isDrv) { $drivers++ }
    if ($list.Count -lt 40) {
      $title = [string]$u.Title
      if ($title.Length -gt 110) { $title = $title.Substring(0, 110) }
      $kb = ''; foreach ($k in $u.KBArticleIDs) { $kb = [string]$k }
      [void]$list.Add([pscustomobject]@{ title = $title; kb = $kb; security = $isSec; driver = $isDrv; severity = [string]$u.MsrcSeverity })
    }
  }
  $lastInstalled = $null
  $total = $searcher.GetTotalHistoryCount()
  if ($total -gt 0) {
    $hist = $searcher.QueryHistory(0, [math]::Min($total, 50))
    foreach ($h in $hist) {
      if ($h.ResultCode -eq 2 -and $h.Title -notmatch 'Defender|Security Intelligence|Malicious Software Removal') {
        if (-not $lastInstalled -or $h.Date -gt $lastInstalled) { $lastInstalled = $h.Date }
      }
    }
  }
  [pscustomobject]@{
    count = $found.Count; security = $security; drivers = $drivers
    list = @($list); lastInstalled = $(if ($lastInstalled) { $lastInstalled.ToUniversalTime().ToString("o") } else { $null })
  }
} $null
$pendingUpdates = if ($updInfo) { $updInfo.count } else { $null }

# Neustart ausstehend? (Windows Update / Komponentenwartung)
$pendingReboot = Safe { Test-PendingReboot } $null

# v31: wo liegt der Platz auf C:, der nicht aufgeraeumt wird (Papierkorb, Downloads)?
$userData = Safe { Get-UserDataSpace } $null

$ramTotalGb = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
$ramUsedGb  = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 1)

# --- Windows-Version fuer Support-Ende-Pruefung ------------------------------
$osReg = Safe { Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' } $null
$osInfo = [pscustomobject]@{
  displayVersion = if ($osReg) { [string]$osReg.DisplayVersion } else { $null }
  releaseId      = if ($osReg) { [string]$osReg.ReleaseId } else { $null }
  edition        = if ($osReg) { [string]$osReg.EditionID } else { $null }
  ubr            = if ($osReg) { $osReg.UBR } else { $null }
  installDate    = $(if ($os.InstallDate) { $os.InstallDate.ToUniversalTime().ToString("o") } else { $null })
  # v21: "Client" | "Server" | "Server Core" - das CRM schaltet RustDesk bei Server Core aus.
  installationType = if ($osReg) { [string]$osReg.InstallationType } else { $null }
}

# --- Hardware / Virtualisierung ------------------------------------------------
$modelText = if ($cs) { "$($cs.Manufacturer) $($cs.Model)" } else { "" }
$hardware = [pscustomobject]@{
  manufacturer = if ($cs) { [string]$cs.Manufacturer } else { $null }
  model        = if ($cs) { [string]$cs.Model } else { $null }
  serial       = if ($bios) { [string]$bios.SerialNumber } else { $null }
  biosVersion  = if ($bios) { [string]$bios.SMBIOSBIOSVersion } else { $null }
  biosDate     = $(if ($bios -and $bios.ReleaseDate) { $bios.ReleaseDate.ToUniversalTime().ToString("o") } else { $null })
  isVirtual    = [bool]($modelText -match 'Virtual|VMware|KVM|QEMU|VirtualBox|HVM|Xen')
  domain       = if ($cs) { [string]$cs.Domain } else { $null }
  partOfDomain = if ($cs) { [bool]$cs.PartOfDomain } else { $null }
}

# Physische Datentraeger: Gesundheit (SMART-Zusammenfassung von Windows)
$physicalDisks = @(Timed "physicalDisks" {
  Get-PhysicalDisk -ErrorAction Stop | ForEach-Object {
    [pscustomobject]@{
      name = [string]$_.FriendlyName; media = [string]$_.MediaType
      health = [string]$_.HealthStatus; status = [string]($_.OperationalStatus -join ',')
      sizeGb = [math]::Round($_.Size / 1GB, 0)
    }
  }
} @())

# --- Installierte Programme (Name, Version, Hersteller) ------------------------
# Quelle: Uninstall-Registry (64+32 Bit). Wird im CRM pro Geraet als Inventar abgelegt
# (eine Zeile je Geraet, nicht je Report).
$software = @(Timed "software" {
  $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
  Get-ItemProperty $keys -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -and -not $_.SystemComponent -and -not $_.ParentKeyName -and $_.DisplayName -notmatch '^(Update for|Security Update|Hotfix|KB\d+)' } |
    ForEach-Object {
      $n = ([string]$_.DisplayName).Trim(); if ($n.Length -gt 100) { $n = $n.Substring(0, 100) }
      [pscustomobject]@{ name = $n; version = [string]$_.DisplayVersion; publisher = [string]$_.Publisher }
    } | Sort-Object name -Unique | Select-Object -First 400
} @())

# --- Winget: Programm-Updates, die verfuegbar waeren (nur Anzeige, installiert wird nichts) --
$winget = Timed "winget" { Get-WingetInfo } $null

# --- Sicherheit: Virenschutz, Firewall, BitLocker, RDP, SMB1 -------------------
$security = [pscustomobject]@{
  defender = Safe {
    $m = Get-MpComputerStatus -ErrorAction Stop
    [pscustomobject]@{
      enabled = [bool]$m.AntivirusEnabled; realtime = [bool]$m.RealTimeProtectionEnabled
      productVersion = [string]$m.AMProductVersion; engineVersion = [string]$m.AMEngineVersion
      signatureVersion = [string]$m.AntivirusSignatureVersion
      signatureUpdated = $(if ($m.AntivirusSignatureLastUpdated) { $m.AntivirusSignatureLastUpdated.ToUniversalTime().ToString("o") } else { $null })
    }
  } $null
  eset = Safe {
    # ESET (Server Security / Endpoint / Mail Security): auf Servern gibt es kein Windows Security Center,
    # daher direkt aus Registry + Dateien lesen (nur lesend). Engine = em000_64.dll im neuesten Modulordner,
    # Pruefzeit/Modulzeit = Schreibzeit von lastupd.ver bzw. mod.ver im Updfiles-Ordner.
    $info = Get-ItemProperty 'HKLM:\SOFTWARE\ESET\ESET Security\CurrentVersion\Info' -ErrorAction Stop
    $appData = [string]$info.AppDataDir
    $upd = Join-Path $appData 'Updfiles'
    $stamp = { param($f) $i = Get-Item -LiteralPath (Join-Path $upd $f) -ErrorAction SilentlyContinue; if ($i) { $i.LastWriteTime.ToUniversalTime().ToString("o") } else { $null } }
    $engine = $null
    $em = Get-ChildItem -LiteralPath (Join-Path ([string]$info.ModuleDir) 'em000_64') -Recurse -Filter 'em000_64.dll' -ErrorAction SilentlyContinue |
      Sort-Object { try { [int]$_.Directory.Name } catch { 0 } } -Descending | Select-Object -First 1
    if ($em) { $engine = ([string]$em.VersionInfo.FileVersion).Trim() }
    $svc = { param($n) $x = Get-Service -Name $n -ErrorAction SilentlyContinue; if ($x) { [string]$x.Status } else { $null } }
    [pscustomobject]@{
      productName = [string]$info.ProductName; productVersion = [string]$info.ProductVersion
      engineVersion = $engine
      updateCheckAt = (& $stamp 'lastupd.ver'); modulesUpdatedAt = (& $stamp 'mod.ver')
      serviceState = (& $svc 'ekrn'); agentState = (& $svc 'EraAgentSvc')
    }
  } $null
  antivirusProducts = @(Safe {
    # Windows Security Center (nur Arbeitsplaetze). Ein Produkt ist oft mehrfach registriert
    # (alte + neue Version): pro Name den juengsten Eintrag nehmen. "state" = Rohwert (hex) zum
    # Kalibrieren; "enabled" gilt bei Statusbyte 1x/2x als an (ESET nutzt 0x20).
    Get-CimInstance -Namespace 'root/SecurityCenter2' -ClassName AntiVirusProduct -ErrorAction Stop |
      Group-Object displayName | ForEach-Object {
        $p = $_.Group | Sort-Object { try { [datetime]::Parse([string]$_.timestamp, [Globalization.CultureInfo]::InvariantCulture) } catch { [datetime]::MinValue } } -Descending | Select-Object -First 1
        $nm = [string]$p.displayName
        $hex = '{0:X6}' -f [int]$p.productState
        $first = ($nm -split ' ')[0]
        $sw = $software | Where-Object { $_.name -like "$first*" -and $_.name -match 'Secur|Antivir|Endpoint|Protect|Defend' } | Select-Object -First 1
        [pscustomobject]@{
          name = $nm
          state = $hex
          enabled = ($hex.Substring(2, 1) -in '1', '2')
          upToDate = ($hex.Substring(4, 2) -eq '00')
          version = $(if ($sw) { $sw.version } else { $null })
        }
      }
  } @())
  firewall = @(Safe { Get-NetFirewallProfile -ErrorAction Stop | ForEach-Object { [pscustomobject]@{ profile = [string]$_.Name; enabled = [bool]$_.Enabled } } } @())
  bitlocker = @(Timed "bitlocker" { Get-BitLockerVolume -ErrorAction Stop | ForEach-Object {
    [pscustomobject]@{ mount = [string]$_.MountPoint; protection = [string]$_.ProtectionStatus; status = [string]$_.VolumeStatus } } } @())
  rdpEnabled = Safe { (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -ErrorAction Stop).fDenyTSConnections -eq 0 } $null
  rdpNla = Safe { (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -ErrorAction Stop).UserAuthentication -eq 1 } $null
  smb1 = Safe { [bool](Get-SmbServerConfiguration -ErrorAction Stop).EnableSMB1Protocol } $null
}

# --- Ereignisprotokoll: Fehler der letzten 24 h (Datentraeger-/Dateisystemfehler) --
$eventInfo = Timed "events" {
  $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1,2; StartTime = (Get-Date).AddHours(-24) } -MaxEvents 400 -ErrorAction Stop)
  $diskProviders = 'disk','Ntfs','Microsoft-Windows-Ntfs','volmgr','stornvme','storahci','Microsoft-Windows-WHEA-Logger','Microsoft-Windows-Disk'
  $top = $ev | Group-Object ProviderName | Sort-Object Count -Descending | Select-Object -First 5 |
    ForEach-Object { [pscustomobject]@{ source = [string]$_.Name; count = $_.Count } }
  [pscustomobject]@{
    errors24h = $ev.Count
    diskErrors24h = @($ev | Where-Object { $diskProviders -contains $_.ProviderName }).Count
    top = @($top)
  }
} ([pscustomobject]@{ errors24h = 0; diskErrors24h = 0; top = @() })

# --- Rollen (ueber Dienste erkannt) ---------------------------------------------
$roles = @(Safe { Get-Roles } @())

# --- Hyper-V: VMs und Checkpoints (Snapshots) -----------------------------------
$hyperv = $null
if ($roles -contains 'Hyper-V') {
  $hyperv = Timed "hyperv" {
    $vms = @(Get-VM -ErrorAction Stop | ForEach-Object {
      $snaps = @(Get-VMSnapshot -VMName $_.Name -ErrorAction SilentlyContinue)
      $oldest = $null
      foreach ($s in $snaps) { if (-not $oldest -or $s.CreationTime -lt $oldest) { $oldest = $s.CreationTime } }
      [pscustomobject]@{
        name = [string]$_.Name; state = [string]$_.State
        checkpoints = $snaps.Count
        oldestCheckpointDays = $(if ($oldest) { [math]::Round(((Get-Date) - $oldest).TotalDays, 0) } else { $null })
      }
    })
    [pscustomobject]@{ vms = $vms }
  } $null
}

# --- Backup-Nachweis: Windows Server Backup und Veeam (Ereignisprotokolle) ------
# Best-effort und rein lesend. "product" bleibt leer, wenn nichts erkannt wird -
# andere Sicherungsprogramme sieht der Collector nicht.
$backup = Timed "backup" { Get-BackupInfo $roles } $null

# --- Netzwerk-Scan: lokale /24-Bereiche per Ping-Sweep aufwecken, dann ARP ---
# Leichter Scan (nur Ping + ARP), KEIN Portscan. Best-effort.
# Abschaltbar (v20): je Kunde im CRM (kommt mit der Antwort auf den Bericht und wird als "networkScan"
# in agent-config.json gemerkt) oder am Geraet selbst mit "networkScan": false. Im Selbsttest nie.
$scanEnabled = -not ($SelfTest -or ($cfg.PSObject.Properties["networkScan"] -and $cfg.networkScan -eq $false))
$network = Timed "network" {
  if (-not $scanEnabled) { return }
  # Alle lokalen privaten IPv4-Adressen - pro /24 ein Ping-Sweep.
  $locals = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -match '^(10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.)' }
  $bases = $locals | ForEach-Object { ($_.IPAddress -split '\.')[0..2] -join '.' } | Sort-Object -Unique

  # Ping-Sweep: pro Host EIN eigenes Ping-Objekt (ein einzelnes Objekt 254x
  # parallel wirft "already in progress"). Tasks sammeln, dann WaitAll in
  # try/catch (eine gefaultete Task wuerfe sonst eine AggregateException).
  # Ergebnis bewusst in eine Variable -> KEINE Pipeline-Ausgabe (sonst landen
  # null-Werte im Block-Output).
  $pingTasks = New-Object System.Collections.ArrayList
  foreach ($b in $bases) {
    foreach ($i in 1..254) {
      Safe { [void]$pingTasks.Add((New-Object System.Net.NetworkInformation.Ping).SendPingAsync("$b.$i", 800)) }
    }
  }
  try { [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]$pingTasks, 9000) } catch {}

  # ARP-Cache auslesen: alle privaten Reachable/Stale-Eintraege mit MAC.
  $neigh = @(Get-NetNeighbor -AddressFamily IPv4 -ErrorAction Stop |
    Where-Object { $_.State -in 'Reachable','Stale' -and $_.LinkLayerAddress `
      -and $_.IPAddress -match '^(10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.)' })

  # Reverse-DNS parallel mit Gesamt-Timeout (sequentiell haengt jeder tote Eintrag
  # mehrere Sekunden - auf Netzen mit vielen Geraeten dauerte das Minuten).
  $dnsTasks = @{}
  foreach ($n in $neigh) {
    Safe { $dnsTasks[$n.IPAddress] = [System.Net.Dns]::GetHostEntryAsync($n.IPAddress) }
  }
  try { [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($dnsTasks.Values), 8000) } catch {}

  foreach ($n in $neigh) {
    $t = $dnsTasks[$n.IPAddress]
    $name = $null
    if ($t -and $t.Status -eq 'RanToCompletion') { $name = $t.Result.HostName }
    [pscustomobject]@{
      ip       = $n.IPAddress
      mac      = $n.LinkLayerAddress
      hostname = $name
    }
  }
} @()

# Abhol-Task fuer Fernbefehle sicherstellen (best-effort).
$trayState = $null
$tvInfo = Safe { Get-TeamViewerInfo } $null
$rustdeskReport = Safe { Get-RustDeskReport } $null
if (-not $DryRun) { Safe { Register-PollTask }; Safe { Set-MainTaskInterval }; Safe { [void](Set-MainTaskTimeLimit) }; Safe { Set-TaskUserRunnable }; $trayState = Safe { Install-Tray } "Fehler" }

$payload = [pscustomobject]@{
  collectorVersion = $CollectorVersion
  updateStatus     = $updateStatus
  updateDetail     = $updateDetail
  collectSeconds   = [math]::Round(((Get-Date) - $started).TotalSeconds, 0)
  timing           = $timing
  hostname         = $env:COMPUTERNAME
  osName           = $os.Caption
  osBuild          = $os.BuildNumber
  osInfo           = $osInfo
  uptimeHours      = $uptimeH
  lastBoot         = $lastBoot.ToString("o")
  cpuModel         = if ($cpu) { $cpu.Name.Trim() } else { $null }
  cpuLoadPct       = if ($cpu) { $cpu.LoadPercentage } else { $null }
  ramTotalGb       = $ramTotalGb
  ramUsedGb        = $ramUsedGb
  disks            = $disks
  physicalDisks    = $physicalDisks
  pendingUpdates   = $pendingUpdates
  updates          = $updInfo
  pendingReboot    = $pendingReboot
  servicesCritical = $svc
  # v23: [{ name, delayed, trigger, exitCode, serviceExitCode }] zu den Namen in servicesCritical
  servicesDetail   = $svcDetail
  roles            = $roles
  hardware         = $hardware
  security         = $security
  software         = $software
  winget           = $winget
  events           = $eventInfo
  hyperv           = $hyperv
  backup           = $backup
  network          = @($network | Where-Object { $_ -ne $null })
  tray             = $trayState
  teamviewer       = $tvInfo
  # v21: Stand von RustDesk nach dem letzten Lauf { id, version, state, error } - nie ein Kennwort.
  rustdesk         = $rustdeskReport
  # v31: Groesse von Papierkorb und Downloads (nur Zahlen, keine Namen) { recycleBinGb, recycleBinOldGb, downloads, partial }
  userData         = $userData
  # v25: Ergebnisse der Selbstheilung seit dem letzten Bericht [{ id, ok, detail }]
  selfHealResults  = @((Get-AgentState).selfHealResults | Where-Object { $_ })
  agent            = [pscustomobject]@{
    path          = $PSScriptRoot
    dataDir       = $agentDirState
    commandsLocal = $(if (Test-CommandsLocallyOff) { "off" } else { "on" })
    rustdeskLocal = $(if (Safe { Test-RustDeskLocallyOff } $false) { "off" } else { "on" })
    selfHealLocal = $(if (Safe { Test-SelfHealLocallyOff } $false) { "off" } else { "on" })
    networkScan   = [bool]$scanEnabled
  }
} | ConvertTo-Json -Depth 7 -Compress

if ($SelfTest) {
  # Genau diese Zeile wertet die laufende Version beim Update aus.
  Write-Output "SELFTEST-OK $CollectorVersion"
  exit 0
}
if ($DryRun) {
  Write-Output $payload
  Write-Output "DryRun: nichts gesendet (Sammeldauer $([math]::Round(((Get-Date) - $started).TotalSeconds, 1)) s, $($payload.Length) Zeichen)."
  exit 0
}

try {
  $resp = Invoke-RestMethod -Method Post -Uri $cfg.reportUrl `
    -Headers @{ Authorization = "Bearer $($cfg.token)" } `
    -ContentType "application/json; charset=utf-8" `
    -Body ([System.Text.Encoding]::UTF8.GetBytes($payload)) -TimeoutSec 30
} catch {
  $err = $_.Exception.Message
  $code = 0
  try { $code = [int]$_.Exception.Response.StatusCode } catch {}
  if ($code -eq 409) { $err = "Vom CRM abgelehnt: der Token gehoert zu einem anderen Rechnernamen (Geraet umbenannt?)" }
  Safe { Write-AgentStatus "error" ("Bericht nicht gesendet: " + $err) $null }
  Write-Warning ("Bericht nicht gesendet: " + $err)
  # Eigener Exitcode: "gesammelt, aber nicht zugestellt" ist kein Fehler der Version (siehe Self-Update).
  exit $ExitReportNotSent
}
Safe { Write-AgentStatus "ok" "Bericht gesendet" $resp }

# Einstellungen vom CRM uebernehmen (v20): Netzwerk-Scan je Kunde.
Safe {
  if ($resp -and $resp.settings -and $resp.settings.PSObject.Properties["networkScan"]) {
    $want = [bool]$resp.settings.networkScan
    $have = -not ($cfg.PSObject.Properties["networkScan"] -and $cfg.networkScan -eq $false)
    if ($want -ne $have) {
      if ($cfg.PSObject.Properties["networkScan"]) { $cfg.networkScan = $want } else { $cfg | Add-Member -NotePropertyName "networkScan" -NotePropertyValue $want }
      Save-AgentConfig
    }
  }
}

Write-Output "Report gesendet: $($env:COMPUTERNAME) -> $($cfg.reportUrl)"

# RustDesk (v21): erst nach dem Bericht und nur, wenn die Antwort das Feld "rustdesk" hat (fehlt es, hatte das
# CRM eine Stoerung oder ist aelter - dann bleibt alles, wie es ist). Der Stand geht mit dem naechsten Bericht
# raus. Fehler hier aendern den Exitcode nicht (sonst nimmt das Self-Update eine neue Version zurueck).
if ($resp -and $resp.PSObject.Properties["rustdesk"]) {
  try { Invoke-RustDesk $resp.rustdesk } catch {
    $rdErr = "RustDesk: " + [string]$_.Exception.Message
    Safe { Set-RustDeskStateValues @{ state = "error"; error = $rdErr } }
    Write-Warning $rdErr
  }
}

# Selbstheilung (v25): nur wenn die Antwort das Feld "selfHeal" hat (fehlt es, tut der Agent nichts). Eigener
# try - Fehler aendern den Exitcode nicht (sonst nimmt das Self-Update eine neue Version zurueck).
# Das Feld ist zugleich die Quittung: das CRM hat die mitgeschickten Ergebnisse gespeichert - erst dann leeren.
# Fehlt es (Stoerung im CRM), bleiben sie stehen und gehen mit dem naechsten Bericht noch einmal raus (das CRM
# traegt nur Laeufe ohne Ergebnis ein, doppelt schadet nicht).
if ($resp -and $resp.PSObject.Properties["selfHeal"]) {
  Safe { if (@((Get-AgentState).selfHealResults | Where-Object { $_ }).Count -gt 0) { Set-AgentStateValue "selfHealResults" @() } }
  try { Invoke-SelfHeal $resp.selfHeal } catch { Write-Warning ("Selbstheilung: " + [string]$_.Exception.Message) }
}
