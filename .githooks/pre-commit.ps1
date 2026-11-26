$DebugPreference = 'Continue'

# ─── Sage-Installationspfad ermitteln ─────────────────────────────────────────
# Sucht in der Registry nach der neuesten installierten Sage Office Line Version
# und gibt den Pfad zum Shared/Metadata-Verzeichnis zurück.
# Unterstützt sowohl 32-bit (WOW6432Node) als auch 64-bit Registry-Zweige.
function Get-SagePath {
    if (Test-Path -Path 'HKLM:\SOFTWARE\Sage') {
        $SageRootKey = 'HKLM:\SOFTWARE\Sage\Office Line';
    } elseif (Test-Path -Path 'HKLM:\SOFTWARE\WOW6432Node\Sage') {
        $SageRootKey = 'HKLM:\SOFTWARE\WOW6432Node\Sage\Office Line';
    } else {
        Write-Warning "Sage Schlüssel in Registry nicht gefunden"
        exit 1;
    }
    $Latest = Get-ChildItem -Path $SageRootKey |
        Where-Object {$_.PSChildName -as [version]} |
        Sort-Object -Property { [version] $_.PSChildName } -Descending |
        Select-Object -First 1
    if (-not $Latest) {
        Write-Debug "Registry: $SageRootKey"
        Write-Warning "Keine Sage-Version gefunden"
        exit 1;
    }

    $path = $Latest | Get-ItemPropertyValue -Name Root
    $path = Join-Path $path 'Shared/Metadata'
    if (Test-Path $path) { return $path; }
    Write-Debug "Registry: $SageRootKey"
    Write-Debug "OfficeLine-Pfad: $path"
    Write-Warning "Sage Pfad nicht angelegt"
    exit 1
}

# ─── Pfade ────────────────────────────────────────────────────────────────────
# $RepoRoot       Wurzelverzeichnis des Git-Repositories
# $MirrorDir      Zielverzeichnis im Repo, in das Sage-Metadaten gespiegelt werden
# $SageWorkingDir Quellverzeichnis der Sage-Installation (aus Registry ermittelt)
$RepoRoot       = (& git rev-parse --show-toplevel).Trim()
$MirrorDir      = Join-Path $RepoRoot 'MetadataSource'
$SageWorkingDir = Get-SagePath
Write-Debug "Sage-Metadata-Dir: $($SageWorkingDir)"

# ─── Dateiname parsen ─────────────────────────────────────────────────────────
# Erwartet Dateinamen nach dem Schema: <PartnerId>.<Anpassung>[.<Version>].metadata
# Gibt ein Objekt mit PartnerId und Anpassung zurück.
function Get-AnpassungFromEntry($entry) {
    $fileName = [System.IO.Path]::GetFileNameWithoutExtension($entry)
    $parts = $fileName.Split('.', 3)
    if ($parts.Count -lt 2) {
        Write-Error "Dateiname '$fileName' entspricht nicht dem Muster <PartnerId>.<Anpassung>"
        exit 1
    }
    return [pscustomobject]@{ PartnerId = $parts[0]; Anpassung = $parts[1] }
}

# ─── Gestagete Änderungen ermitteln ───────────────────────────────────────────
# Getrennte Listen für hinzugefügte/geänderte und gelöschte .metadata-Dateien,
# um die jeweilige Synchronisierungslogik separat anzuwenden.
$upserts  = & git -c core.quotePath=false diff --cached --name-only --diff-filter=ACMR -- '*.metadata'
$deletes  = & git -c core.quotePath=false diff --cached --name-only --diff-filter=D    -- '*.metadata'

# ─── Gelöschte Einträge ───────────────────────────────────────────────────────
# Wird eine .metadata-Datei aus dem Repo entfernt, wird der zugehörige
# Spiegel-Ordner ebenfalls per git rm aus dem Repo entfernt.
foreach ($entry in $deletes) {
    $info = Get-AnpassungFromEntry $entry
    $targetPath = Join-Path $MirrorDir $info.Anpassung
    if (Test-Path -LiteralPath $targetPath) {
        & git rm -rf --quiet -- "$targetPath"
    }
}

# ─── Neue und geänderte Einträge ──────────────────────────────────────────────
# Für jede geänderte .metadata-Datei wird der zugehörige Quellordner aus der
# Sage-Installation per robocopy in den Mirror-Ordner gespiegelt und gestaged.
foreach ($entry in $upserts) {
    $info = Get-AnpassungFromEntry $entry

    $sourcePath = Join-Path $SageWorkingDir (Join-Path $info.PartnerId $info.Anpassung)
    $targetPath = Join-Path $MirrorDir     $info.Anpassung
    if (-not (Test-Path -LiteralPath $sourcePath)) {
        Write-Debug "Datei '$entry'"
        Write-Debug "-> PartnerId '$($info.PartnerId)'"
        Write-Debug "-> Package-Ordner '$($info.Anpassung)'"
        Write-Warning "Quellordner nicht gefunden: $sourcePath\nBitte ueberpruefen ob die Metadaten Datei dem Format <partnerId>.<anpassung>[.<version>].metadata entspricht"
        exit 1
    }
    if (Test-Path -LiteralPath $targetPath) {
        Remove-Item -LiteralPath $targetPath -Recurse -Force
    }
    $null = New-Item -ItemType Directory -Path $targetPath -Force
    # /MIR spiegelt inkl. Löschungen, /NFL /NDL /NJH /NJS /NP unterdrücken Logspam, /R:2 /W:1 robuster bei kurzen File-Locks
    & robocopy $sourcePath $targetPath /MIR /NFL /NDL /NJH /NJS /NP /R:2 /W:1 | Out-Null
    # Robocopy nutzt Exitcodes 0-7 für Erfolg, ab 8 ist es ein echter Fehler
    if ($LASTEXITCODE -ge 8) {
        Write-Error "robocopy fehlgeschlagen ($LASTEXITCODE) für $sourcePath -> $targetPath"
        exit 1
    }
    & git add -- "$targetPath"
}
exit 0