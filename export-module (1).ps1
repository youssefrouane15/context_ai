<#
  Met le contenu d'un dossier dans des fichiers texte, pour Claude Code.
  Compatible Windows PowerShell 5.1. Lecture seule : rien n'est modifie dans le dossier.

  Utilisation la plus simple : se placer dans le dossier, puis lancer le script.
    cd C:\dev\microservice-onboarding-pp
    powershell -ExecutionPolicy Bypass -File C:\dev\export-module.ps1

  - Dossier d'un projet Maven (avec des modules) : un fichier par module + un fichier _racine.
  - Tout autre dossier (un module, un package...) : un seul fichier.
  - -OneFile : force un seul fichier pour tout le dossier.
  - -Modules a,b : seulement ces modules.
#>
param(
    [Alias('Repo')][string]$Folder = (Get-Location).Path,
    [string[]]$Modules = @(),
    [switch]$OneFile,
    [string]$Out = (Join-Path $env:USERPROFILE 'Desktop\export-claude')
)
$ErrorActionPreference = 'Stop'
trap {
    Write-Host "`nERREUR : $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Ligne $($_.InvocationInfo.ScriptLineNumber) : $($_.InvocationInfo.Line.Trim())" -ForegroundColor Red
    Write-Host "Envoie une capture de ces 2 lignes." -ForegroundColor Red
    exit 1
}

$Folder = (Resolve-Path -LiteralPath $Folder).Path.TrimEnd('\', '/')
# Les chemins sont ecrits par rapport a la racine du depot git (pour reconstruire au bon endroit)
$Repo = $Folder
try {
    $top = (git -C $Folder rev-parse --show-toplevel 2>$null)
    if ($LASTEXITCODE -eq 0 -and $top) { $Repo = (Resolve-Path $top).Path.TrimEnd('\', '/') }
} catch {}
$repoName = Split-Path $Repo -Leaf
$Out      = Join-Path $Out $repoName
New-Item -ItemType Directory -Force -Path $Out | Out-Null

$extensions  = @('.java', '.xml', '.yaml', '.yml', '.properties', '.sql', '.wsdl', '.xsd', '.json', '.md', '.ftl', '.html', '.txt', '.sh', '.cmd')
$namedFiles  = @('Jenkinsfile', 'Dockerfile', '.gitignore')
$configExt   = @('.yaml', '.yml', '.properties', '.json')
$excludeNames = @('target', '.idea', '.git', '.mvn', '.vscode', 'node_modules', 'logs', 'out', 'bin', 'build', 'dist', '.angular')
$secretWords = '(password|passwd|pwd|secret|token|api[-_.]?key|client[-_.]?secret|private[-_.]?key|credential)'
$maxBytes    = 1MB

$utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
$utf8NoBom  = New-Object System.Text.UTF8Encoding($false)
$latin      = [System.Text.Encoding]::GetEncoding(1252)
$sha        = [System.Security.Cryptography.SHA256]::Create()

# Chemins de plus de 260 caracteres : Windows PowerShell 5.1 (.NET Framework) les refuse,
# sauf avec le prefixe \\?\ . On l'ajoute pour lire, on l'enleve pour ecrire les chemins.
$isWindows51 = ($env:OS -eq 'Windows_NT')
function Get-Long([string]$p) {
    if ($isWindows51 -and -not $p.StartsWith('\\?\')) { return '\\?\' + $p }
    return $p
}
function Get-Short([string]$p) {
    if ($p.StartsWith('\\?\')) { return $p.Substring(4) }
    return $p
}

function Get-Rel([string]$full) {
    return (Get-Short $full).Substring($Repo.Length + 1).Replace('\', '/')
}

function Read-Source([string]$path) {
    $bytes = [System.IO.File]::ReadAllBytes((Get-Long $path))
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $nb = New-Object byte[] ($bytes.Length - 3); [Array]::Copy($bytes, 3, $nb, 0, $nb.Length); $bytes = $nb
    }
    if ([Array]::IndexOf($bytes, [byte]0) -ge 0) { return $null }   # binaire
    try { return @{ Text = $utf8Strict.GetString($bytes); Encoding = 'UTF-8' } } catch {}
    # Fichier non UTF-8 : decodage ligne par ligne (UTF-8 si valide, sinon Windows-1252)
    $sb = New-Object System.Text.StringBuilder; $start = 0; $mixed = $false
    for ($i = 0; $i -le $bytes.Length; $i++) {
        if ($i -eq $bytes.Length -or $bytes[$i] -eq 10) {
            $len = $i - $start
            if ($len -gt 0) {
                try   { [void]$sb.Append($utf8Strict.GetString($bytes, $start, $len)); $mixed = $true }
                catch { [void]$sb.Append($latin.GetString($bytes, $start, $len)) }
            }
            if ($i -lt $bytes.Length) { [void]$sb.Append("`n") }
            $start = $i + 1
        }
    }
    $enc = 'WINDOWS-1252'; if ($mixed) { $enc = 'MIXED-UTF8-1252' }
    return @{ Text = $sb.ToString(); Encoding = $enc }
}

function Hide-Secrets([string[]]$lines, [bool]$isConfig, [ref]$count) {
    for ($i = 0; $i -lt $lines.Length; $i++) {
        $l = $lines[$i]
        # identifiants dans une URL : scheme://user:motdepasse@hote
        if ($l -match '://[^:/\s@]+:[^@\s]+@') {
            $l = $l -replace '(://[^:/\s@]+:)[^@\s]+@', '$1***MASKED***@'; $count.Value++
        }
        if ($isConfig -and $l -notmatch '^\s*[#!]' -and $l -match ('^(?<k>[^:=]*' + $secretWords + '[^:=]*[:=]\s*)(?<v>\S.*)$')) {
            $k = $Matches['k']; $raw = $Matches['v']
            if ($raw -match '^(?<q>["''])(?<val>.*?)\k<q>(?<rest>.*)$') {
                # valeur entre guillemets : on ne masque que le contenu, le reste de la ligne est garde
                if ($Matches['val'] -notmatch '^\$\{[A-Za-z0-9_.\-]+\}$') {
                    $l = $k + $Matches['q'] + '***MASKED***' + $Matches['q'] + $Matches['rest']; $count.Value++
                }
            } elseif ($raw.Trim() -notmatch '^\$\{[A-Za-z0-9_.\-]+\}$' -and $raw.Trim() -ne '***MASKED***') {
                $l = $k + '***MASKED***'; $count.Value++
            }
        }
        $lines[$i] = $l
    }
    return , $lines
}

function Export-Files([string]$label, [System.IO.FileInfo[]]$files) {
    $branch = '?'; $commit = '?'
    try { $branch = (git -C $Repo rev-parse --abbrev-ref HEAD 2>$null); $commit = (git -C $Repo rev-parse --short HEAD 2>$null) } catch {}
    $body = New-Object System.Text.StringBuilder
    $index = New-Object System.Collections.Generic.List[string]
    $skipped = New-Object System.Collections.Generic.List[string]
    $maskedTotal = 0

    foreach ($f in ($files | Sort-Object { Get-Short $_.FullName })) {
        $rel = Get-Rel $f.FullName
        if ($f.Length -gt $maxBytes) { $skipped.Add("$rel (taille > 1 Mo)"); continue }
        try { $src = Read-Source $f.FullName }
        catch { $skipped.Add("$rel (illisible : $($_.Exception.Message))"); Write-Host "  ignore : $rel" -ForegroundColor Yellow; continue }
        if ($null -eq $src) { $skipped.Add("$rel (binaire)"); continue }

        $text = $src.Text -replace "`r`n", "`n" -replace "`r", "`n"
        $finalNl = $text.EndsWith("`n")
        if ($finalNl) { $text = $text.Substring(0, $text.Length - 1) }
        if ($text.Length -eq 0 -and -not $finalNl) { $lines = [string[]]@() } else { $lines = $text.Split("`n") }

        $isConfig = ($configExt -contains $f.Extension.ToLower()) -or ($f.Name -eq 'Jenkinsfile')
        $masked = 0
        $lines = Hide-Secrets $lines $isConfig ([ref]$masked)
        $maskedTotal += $masked

        $content = [string]::Join("`n", $lines)
        if ($finalNl) { $content += "`n" }
        $hash = ([BitConverter]::ToString($sha.ComputeHash($utf8NoBom.GetBytes($content)))).Replace('-', '').ToLower()
        $n = $lines.Length

        $index.Add("#   $rel | lines=$n | encoding=$($src.Encoding) | masked=$masked")
        [void]$body.Append("<<<<<< FILE: $rel | lines=$n | sha256=$hash | encoding=$($src.Encoding) | final_newline=$($finalNl.ToString().ToLower()) | masked=$masked >>>>>>`n")
        [void]$body.Append($content)
        if (-not $finalNl) { [void]$body.Append("`n") }
        [void]$body.Append("<<<<<< END FILE >>>>>>`n")
    }

    $head = New-Object System.Text.StringBuilder
    [void]$head.Append("# EXPORT CLAUDE | repo=$repoName | module=$label | branch=$branch | commit=$commit | date=$((Get-Date).ToString('yyyy-MM-dd HH:mm'))`n")
    [void]$head.Append("# FILES=$($index.Count) | MASKED_VALUES=$maskedTotal | SKIPPED=$($skipped.Count)`n")
    foreach ($i in $index)   { [void]$head.Append("$i`n") }
    foreach ($s in $skipped) { [void]$head.Append("# SKIPPED: $s`n") }
    [void]$head.Append("`n")

    $target = Join-Path $Out ("$repoName" + '__' + $label + '.txt')
    [System.IO.File]::WriteAllText($target, $head.ToString() + $body.ToString(), $utf8NoBom)
    Write-Host ("{0,-45} {1,4} fichiers  {2,3} valeurs masquees  {3,2} ignores" -f (Split-Path $target -Leaf), $index.Count, $maskedTotal, $skipped.Count)
}

function Get-SourceFiles([string]$dir, [bool]$recurse) {
    # Parcours manuel : on n'entre jamais dans target, node_modules... et un dossier illisible
    # (droits, chemin trop long) est signale puis ignore au lieu d'arreter le script.
    $result = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($dir)
    while ($stack.Count -gt 0) {
        $d = $stack.Pop()
        try {
            $di = New-Object System.IO.DirectoryInfo((Get-Long $d))
            foreach ($f in $di.GetFiles()) {
                if (($extensions -contains $f.Extension.ToLower()) -or ($namedFiles -contains $f.Name)) { $result.Add($f) }
            }
            if ($recurse) {
                foreach ($sub in $di.GetDirectories()) {
                    if ($excludeNames -notcontains $sub.Name.ToLower()) { $stack.Push((Get-Short $sub.FullName)) }
                }
            }
        } catch {
            Write-Host "  dossier ignore : $d ($($_.Exception.Message))" -ForegroundColor Yellow
        }
    }
    return ,$result.ToArray()
}

# modules = sous-dossiers de premier niveau qui contiennent un pom.xml
$allModules = @(Get-ChildItem -LiteralPath $Folder -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'pom.xml') } | ForEach-Object { $_.Name })
$folderLabel = Split-Path $Folder -Leaf
if ($Folder -ne $Repo) { $folderLabel = $Folder.Substring($Repo.Length + 1).Replace('\', '_').Replace('/', '_') }

if ($OneFile -or $allModules.Count -eq 0) {
    $label = '_tout'; if ($Folder -ne $Repo) { $label = $folderLabel }
    Export-Files $label (Get-SourceFiles $Folder $true)
} else {
    if ($Modules.Count -eq 0) { $selected = $allModules } else {
        $selected = $Modules
        foreach ($m in $selected) { if ($allModules -notcontains $m) { throw "Module introuvable : $m. Modules : $($allModules -join ', ')" } }
    }
    $prefix = ''; if ($Folder -ne $Repo) { $prefix = $folderLabel + '_' }
    Export-Files ($prefix + '_racine') (Get-SourceFiles $Folder $false)
    foreach ($m in $selected) { Export-Files ($prefix + $m) (Get-SourceFiles (Join-Path $Folder $m) $true) }
}
Write-Host "`nExport termine : $Out"
Write-Host "Avant de partager : ouvre chaque fichier, Ctrl+F MASKED, et verifie qu'aucun secret ne reste."
