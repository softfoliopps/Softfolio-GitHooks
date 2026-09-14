# ─── Konfiguration ────────────────────────────────────────────────────────────
# $TtlHours  Mindestabstand zwischen Update-Prüfungen in Stunden.
#            0 = kein Throttling, jeder Commit löst einen Update-Versuch aus.
#            z.B. 24 = maximal einmal täglich prüfen, unabhängig von Commit-Frequenz.
# $BaseUrl   Pfad zum Verzeichnis der Hook-Dateien im GitHub-Repository.
# $Files     Liste der Dateien die heruntergeladen und ersetzt werden sollen.
$TtlHours  = 0
$BaseUrl = 'https://raw.githubusercontent.com/softfoliopps/Softfolio-GitHooks/refs/heads/main/.githooks'
$Files = @(
    @{ Name = 'update.ps1';     Url = "$BaseUrl/update.ps1" },
    @{ Name = 'pre-commit.ps1'; Url = "$BaseUrl/pre-commit.ps1" }
)

# ─── Environment ──────────────────────────────────────────────────────────────

$ErrorActionPreference = 'Stop'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$MetaPath  = Join-Path $ScriptDir 'update.meta'

# ─── TTL-Prüfung ──────────────────────────────────────────────────────────────
# Liest den Zeitstempel des letzten Checks aus update.meta und vergleicht ihn
# mit $TtlHours. Fehlt die Datei oder ist sie unlesbar, wird immer true zurückgegeben.
function Should-Update {
    if (-not (Test-Path -LiteralPath $MetaPath)) { return $true }
    try {
        $meta = Get-Content -LiteralPath $MetaPath -Raw | ConvertFrom-Json
        $age = (Get-Date) - [datetime]::Parse($meta.LastCheck)
        return $age.TotalHours -ge $TtlHours
    } catch { return $true }
}

# ─── Zeitstempel schreiben ────────────────────────────────────────────────────
# Wird sowohl bei Erfolg als auch bei Fehler aufgerufen, damit der TTL-Timer
# in jedem Fall weiterläuft und kein Commit dauerhaft blockiert wird.
function Write-Meta {
    $meta = [pscustomobject]@{ LastCheck = (Get-Date).ToString('o') }
    $meta | ConvertTo-Json | Set-Content -LiteralPath $MetaPath -Encoding UTF8
}

# ─── Einstiegspunkt ───────────────────────────────────────────────────────────
if (-not (Should-Update)) { exit 0 }

# ─── Download & Validierung ───────────────────────────────────────────────────
# Alle Dateien werden zunächst in .tmp-Dateien gespeichert und auf Plausibilität
# geprüft. Erst wenn alle Downloads erfolgreich waren, werden sie atomisch
# verschoben, um einen inkonsistenten Zwischenzustand zu vermeiden.
$downloads = @()
try {
    foreach ($file in $Files) {
        $target = Join-Path $ScriptDir $file.Name
        $tmp    = "$target.tmp"
        Invoke-WebRequest -Uri $file.Url -OutFile $tmp -Headers $Headers -UseBasicParsing -TimeoutSec 10 | Out-Null
        $content = Get-Content -LiteralPath $tmp -Raw
        if ([string]::IsNullOrWhiteSpace($content) -or $content.Length -lt 50) {
            throw "Heruntergeladene Datei '$($file.Name)' wirkt ungueltig"
        }
        $downloads += [pscustomobject]@{ Tmp = $tmp; Target = $target }
    }

    # ─── Aktivierung ──────────────────────────────────────────────────────────
    foreach ($d in $downloads) {
        Move-Item -LiteralPath $d.Tmp -Destination $d.Target -Force
        & git add -- $d.Target
    }
    Write-Meta

# ─── Fehlerbehandlung ─────────────────────────────────────────────────────────
# Temporäre Dateien werden bereinigt. Der Zeitstempel wird dennoch gesetzt,
# damit nicht bei jedem nachfolgenden Commit erneut ein fehlschlagender
# Download-Versuch stattfindet.
} catch {
    foreach ($d in $downloads) {
        if (Test-Path -LiteralPath $d.Tmp) { Remove-Item -LiteralPath $d.Tmp -Force }
    }
    Write-Meta
    Write-Warning "Hook-Update fehlgeschlagen: $($_.Exception.Message)"
}
exit 0