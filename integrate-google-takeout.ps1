Set-StrictMode -Version Latest

$utf8 = New-Object System.Text.UTF8Encoding $false

function Get-Field($Json, [string[]]$Names) {
    foreach ($name in $Names) {
        if ($null -eq $Json -or $Json.PSObject.Properties.Name -notcontains $name) { return $null }
        $Json = $Json.$name
    }
    $Json
}

function ConvertTo-ExifDate([string]$UnixTime) {
    if ([string]::IsNullOrWhiteSpace($UnixTime)) { return $null }
    [DateTimeOffset]::FromUnixTimeSeconds([int64]$UnixTime).ToString('yyyy:MM:dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
}

# Takeout names a sidecar "photo.jpg.supplemental-metadata.json" and may cut it short.
# The sidecar of "photo(1).jpg" is "photo.jpg.supplemental-metadata(1).json".
# Both files of a live photo share the sidecar of one of them.
function Find-Sidecar($Media, $JsonFiles) {
    if (-not $JsonFiles) { return }

    $stem = $Media.BaseName
    $copy = ''
    if ($stem -match '^(.+)(\(\d+\))$') {
        $stem = $Matches[1]
        $copy = $Matches[2]
    }

    $fullName = [regex]::Escape($Media.Name)
    $stem = [regex]::Escape($stem)
    $copy = [regex]::Escape($copy)
    $extension = [regex]::Escape($Media.Extension)
    $patterns = @(
        "^$stem$extension\.supp[^.()]*$copy\.json$",
        "^$fullName\.supp[^.()]*\.json$",
        "^$stem(\.[^.]+)?\.supp[^.()]*$copy\.json$"
    )

    foreach ($pattern in $patterns) {
        $found = $JsonFiles | Where-Object { $_.Name -match $pattern } | Select-Object -First 1
        if ($found) { return $found }
    }
}

function Get-ExifToolArguments($Media, $Json) {
    $taken = ConvertTo-ExifDate (Get-Field $Json 'photoTakenTime', 'timestamp')
    $created = ConvertTo-ExifDate (Get-Field $Json 'creationTime', 'timestamp')
    $modified = if ($taken) { $taken } else { $created }

    '-overwrite_original'
    '-P'
    '-m'

    if ($taken) {
        "-DateTimeOriginal=$taken"
        "-CreateDate=$taken"
        if ($Media.Extension -match '^\.(mov|mp4)$') { "-TrackCreateDate=$taken" }
    }
    if ($created) {
        "-XMP:CreateDate=$created+00:00"
        "-FileCreateDate=$created+00:00"
    }
    if ($modified) { "-FileModifyDate=$modified+00:00" }

    $description = Get-Field $Json 'description'
    if ($description) {
        "-ImageDescription=$description"
        "-XMP-dc:Description=$description"
    }

    $title = Get-Field $Json 'title'
    if ($title) { "-XMP-dc:Title=$title" }

    $url = Get-Field $Json 'url'
    if ($url) {
        "-XMP:Identifier=$url"
        "-XMP:Source=$url"
    }

    $latitude = Get-Field $Json 'geoData', 'latitude'
    $longitude = Get-Field $Json 'geoData', 'longitude'
    $altitude = Get-Field $Json 'geoData', 'altitude'
    if ($latitude -or $longitude) {
        "-GPSLatitude=$latitude"
        "-GPSLatitudeRef=$latitude"
        "-GPSLongitude=$longitude"
        "-GPSLongitudeRef=$longitude"
        if ($altitude) {
            "-GPSAltitude=$altitude"
            "-GPSAltitudeRef=$altitude"
        }
    }
}

# Arguments go through a UTF-8 file, one per line, so that no letter or quote is lost on a command line.
# -E lets a line break travel as &#10;.
function Invoke-ExifTool([string[]]$Arguments, [string]$File) {
    $lines = @('-E', '-charset', 'utf8', '-charset', 'filename=utf8', '-api', 'WindowsWideFile=1')
    $lines += $Arguments | ForEach-Object {
        $_.Replace('&', '&amp;').Replace("`r", '&#13;').Replace("`n", '&#10;')
    }
    $lines += $File

    $argumentFile = [IO.Path]::GetTempFileName()
    try {
        [IO.File]::WriteAllLines($argumentFile, [string[]]$lines, $utf8)
        & exiftool '-@' $argumentFile | Out-Host
        $LASTEXITCODE -eq 0
    }
    finally { [IO.File]::Delete($argumentFile) }
}

if (-not (Get-Command exiftool -ErrorAction SilentlyContinue)) {
    Write-Host 'ExifTool was not found. Install it from https://exiftool.org and add it to PATH.'
    exit 1
}

$path = Read-Host 'Enter full path to folder with media and JSON files'

if (-not (Test-Path -LiteralPath $path -PathType Container)) {
    Write-Host 'Path does not exist.'
    exit 1
}

$mediaFiles = @(Get-ChildItem -LiteralPath $path -File -Recurse |
    Where-Object { $_.Extension -match '^\.(jpg|jpeg|png|heic|heif|tif|tiff|webp|mov|mp4)$' })
Write-Host ('Found {0} media files.' -f $mediaFiles.Count)

$jsonByFolder = @{}
Get-ChildItem -LiteralPath $path -File -Recurse |
    Where-Object { $_.Extension -eq '.json' } |
    Group-Object DirectoryName |
    ForEach-Object { $jsonByFolder[$_.Name] = $_.Group }

$integrated = 0
$failed = @()
$usedSidecars = @{}
$neededSidecars = @{}

foreach ($media in $mediaFiles) {
    $sidecar = Find-Sidecar $media $jsonByFolder[$media.DirectoryName]
    if (-not $sidecar) { continue }

    $written = $false
    try {
        $json = Get-Content -LiteralPath $sidecar.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        $written = Invoke-ExifTool (Get-ExifToolArguments $media $json) $media.FullName
    }
    catch { Write-Host ('{0}: {1}' -f $sidecar.FullName, $_.Exception.Message) }

    if ($written) {
        $integrated++
        $usedSidecars[$sidecar.FullName] = $true
    }
    else {
        $failed += $media.FullName
        $neededSidecars[$sidecar.FullName] = $true
    }
}

Write-Host ('Integrated metadata into {0} files.' -f $integrated)
if ($failed) {
    Write-Host ('Failed: {0}. Their JSON files will be kept.' -f $failed.Count)
    $failed | ForEach-Object { Write-Host "  $_" }
}

$finished = @($usedSidecars.Keys | Where-Object { -not $neededSidecars.ContainsKey($_) })
if (-not $finished) { exit }

$delete = Read-Host ('Delete the {0} JSON files that were integrated? (yes/no)' -f $finished.Count)

if ($delete -match '^(yes|y)$') {
    $finished | ForEach-Object { Remove-Item -LiteralPath $_ -Force }
    Write-Host ('Deleted {0} JSON files.' -f $finished.Count)
}
else {
    Write-Host 'JSON files were NOT deleted.'
}
