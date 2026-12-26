BeforeAll {
    $script:scriptPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'integrate-google-takeout.ps1'
    $script:shell = (Get-Process -Id $PID).Path
    $script:onWindows = [Environment]::OSVersion.Platform -eq 'Win32NT'
    $script:utf8 = New-Object System.Text.UTF8Encoding $false
    $script:tinyJpeg = [Convert]::FromBase64String('/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAP//////////////////////////////////////////////////////////////////////////////////////wgALCAABAAEBAREA/8QAFBABAAAAAAAAAAAAAAAAAAAAAP/aAAgBAQABPxA=')

    $script:tinyMp4 = [Convert]::FromBase64String('AAAAGGZ0eXBpc29tAAACAGlzb21tcDQxAAAAdG1vb3YAAABsbXZoZAAAAAAAAAAAAAAAAAAAA+gAAAPoAAEAAAEAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIAAAAQbWRhdAAAAAAAAAAA')

    function Add-Video([string]$Name) {
        [IO.File]::WriteAllBytes((Join-Path $folder $Name), $tinyMp4)
    }

    function Add-Photo([string]$Name) {
        $file = Join-Path $folder $Name
        New-Item -ItemType Directory -Force -Path (Split-Path $file -Parent) | Out-Null
        [IO.File]::WriteAllBytes($file, $tinyJpeg)
    }

    function Add-BrokenPhoto([string]$Name) {
        [IO.File]::WriteAllText((Join-Path $folder $Name), 'not an image')
    }

    function Add-Sidecar([string]$Name, [long]$Taken = 1500000000, [hashtable]$Extra = @{}) {
        $content = @{
            title          = ''
            description    = ''
            url            = ''
            photoTakenTime = @{ timestamp = "$Taken" }
            creationTime   = @{ timestamp = "$Taken" }
            geoData        = @{ latitude = 0; longitude = 0; altitude = 0 }
        }
        foreach ($key in $Extra.Keys) { $content[$key] = $Extra[$key] }
        [IO.File]::WriteAllText((Join-Path $folder $Name), ($content | ConvertTo-Json -Depth 5), $utf8)
    }

    function Invoke-Integration([string]$DeleteAnswer = 'no') {
        $ErrorActionPreference = 'Continue'
        ($folder, $DeleteAnswer | & $shell -NoProfile -ExecutionPolicy Bypass -File $scriptPath 2>&1) -join "`n"
    }

    function Read-Tag([string]$Name, [string]$Tag) {
        $list = Join-Path $TestDrive 'read.args'
        [IO.File]::WriteAllLines($list, [string[]]@('-charset', 'filename=utf8', '-charset', 'utf8', '-b', '-n', "-$Tag", (Join-Path $folder $Name)), $utf8)
        $encoding = [Console]::OutputEncoding
        try {
            [Console]::OutputEncoding = $utf8
            (& exiftool -@ $list) -join "`n"
        }
        finally { [Console]::OutputEncoding = $encoding }
    }

    function Test-InFolder([string]$Name) { Test-Path -LiteralPath (Join-Path $folder $Name) }

    function Get-FileInFolder([string]$Name) { Get-Item -LiteralPath (Join-Path $folder $Name) }
}

Describe 'integrate-google-takeout' {
    BeforeEach {
        $script:folder = Join-Path $TestDrive ([Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $folder | Out-Null
    }

    Context 'writing metadata' {
        It 'writes the date a photo was taken' {
            Add-Photo 'a.jpg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json'
            Invoke-Integration
            Read-Tag 'a.jpg' 'DateTimeOriginal' | Should -Be '2017:07:14 02:40:00'
        }

        It 'writes the date a video was taken in UTC' {
            Add-Video 'a.mp4'
            Add-Sidecar 'a.mp4.supplemental-metadata.json'
            Invoke-Integration
            Read-Tag 'a.mp4' 'UserData:DateTimeOriginal' | Should -Be '2017:07:14 02:40:00+00:00'
            Read-Tag 'a.mp4' 'QuickTime:CreateDate' | Should -Be '2017:07:14 02:40:00'
        }

        It 'processes photos in subfolders' {
            Add-Photo 'Album/a.jpg'
            Add-Sidecar 'Album/a.jpg.supplemental-metadata.json'
            Invoke-Integration
            Read-Tag 'Album/a.jpg' 'DateTimeOriginal' | Should -Be '2017:07:14 02:40:00'
        }

        It 'keeps the hemisphere of a location' {
            Add-Photo 'a.jpg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json' -Extra @{ geoData = @{ latitude = -33.5; longitude = -70.5; altitude = 0 } }
            Invoke-Integration
            Read-Tag 'a.jpg' 'Composite:GPSLatitude' | Should -Be '-33.5'
            Read-Tag 'a.jpg' 'Composite:GPSLongitude' | Should -Be '-70.5'
        }

        It 'sets the modified time of the file to the moment the photo was taken' {
            Add-Photo 'a.jpg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json'
            Invoke-Integration
            (Get-FileInFolder 'a.jpg').LastWriteTimeUtc | Should -Be ([datetime]'2017-07-14 02:40:00')
        }

        It 'sets the created time of the file on Windows' {
            if (-not $onWindows) { Set-ItResult -Skipped -Because 'only Windows stores it'; return }
            Add-Photo 'a.jpg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json'
            Invoke-Integration
            (Get-FileInFolder 'a.jpg').CreationTimeUtc | Should -Be ([datetime]'2017-07-14 02:40:00')
        }

        It 'keeps line breaks, special characters and Polish letters in a description' {
            $description = "Za$([char]0x17C)$([char]0xF3)$([char]0x142)$([char]0x107) `"5`$`" a@b &lt; #1`nC:\new"
            Add-Photo 'a.jpg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json' -Extra @{ description = $description }
            Invoke-Integration
            Read-Tag 'a.jpg' 'XMP-dc:Description' | Should -Be $description
        }

        It 'handles Polish letters in a file name' {
            $name = "$([char]0x17B)$([char]0xF3)$([char]0x142)w.jpg"
            Add-Photo $name
            Add-Sidecar "$name.supplemental-metadata.json"
            Invoke-Integration
            Read-Tag $name 'DateTimeOriginal' | Should -Be '2017:07:14 02:40:00'
        }
    }

    Context 'finding the sidecar' {
        It 'does not borrow the sidecar of a photo with a longer name' {
            Add-Photo 'IMG_1.jpg'
            Add-Photo 'IMG_10.jpg'
            Add-Sidecar 'IMG_10.jpg.supplemental-metadata.json'
            Invoke-Integration
            Read-Tag 'IMG_1.jpg' 'DateTimeOriginal' | Should -BeNullOrEmpty
        }

        It 'tells a numbered copy from its original' {
            Add-Photo 'a.jpg'
            Add-Photo 'a(1).jpg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json' 1500000000
            Add-Sidecar 'a.jpg.supplemental-metadata(1).json' 1600000000
            Invoke-Integration
            Read-Tag 'a.jpg' 'DateTimeOriginal' | Should -Be '2017:07:14 02:40:00'
            Read-Tag 'a(1).jpg' 'DateTimeOriginal' | Should -Be '2020:09:13 12:26:40'
        }

        It 'accepts a shortened sidecar name' {
            Add-Photo 'a.jpg'
            Add-Sidecar 'a.jpg.suppleme.json'
            Invoke-Integration
            Read-Tag 'a.jpg' 'DateTimeOriginal' | Should -Be '2017:07:14 02:40:00'
        }

        It 'uses one sidecar for both files of a live photo' {
            Add-Photo 'a.jpg'
            Add-Photo 'a.jpeg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json'
            Invoke-Integration
            Read-Tag 'a.jpeg' 'DateTimeOriginal' | Should -Be '2017:07:14 02:40:00'
        }
    }

    It 'passes over folders without any JSON' {
        Add-Photo 'Empty/a.jpg'
        Add-Photo 'b.jpg'
        Add-Sidecar 'b.jpg.supplemental-metadata.json'
        $output = Invoke-Integration
        $output | Should -Match 'Integrated metadata into 1 files'
        $output | Should -Not -Match 'cannot be found'
    }

    Context 'deleting sidecars' {
        It 'deletes a sidecar once its metadata is in the photo' {
            Add-Photo 'a.jpg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json'
            Invoke-Integration -DeleteAnswer 'yes'
            Test-InFolder 'a.jpg.supplemental-metadata.json' | Should -BeFalse
        }

        It 'keeps the sidecar of a photo that could not be written' {
            Add-BrokenPhoto 'a.jpg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json'
            Invoke-Integration -DeleteAnswer 'yes'
            Test-InFolder 'a.jpg.supplemental-metadata.json' | Should -BeTrue
        }

        It 'keeps a shared sidecar when one of its files could not be written' {
            Add-Photo 'a.jpg'
            Add-BrokenPhoto 'a.jpeg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json'
            Invoke-Integration -DeleteAnswer 'yes'
            Test-InFolder 'a.jpg.supplemental-metadata.json' | Should -BeTrue
        }

        It 'keeps JSON files that belong to no photo' {
            Add-Photo 'a.jpg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json'
            Add-Sidecar 'metadata.json'
            Add-Sidecar 'missing.jpg.supplemental-metadata.json'
            Invoke-Integration -DeleteAnswer 'yes'
            Test-InFolder 'metadata.json' | Should -BeTrue
            Test-InFolder 'missing.jpg.supplemental-metadata.json' | Should -BeTrue
        }

        It 'deletes nothing when the answer is no' {
            Add-Photo 'a.jpg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json'
            Invoke-Integration
            Test-InFolder 'a.jpg.supplemental-metadata.json' | Should -BeTrue
        }

        It 'reports photos that could not be written' {
            Add-Photo 'a.jpg'
            Add-Sidecar 'a.jpg.supplemental-metadata.json'
            Add-BrokenPhoto 'b.jpg'
            Add-Sidecar 'b.jpg.supplemental-metadata.json'
            $output = Invoke-Integration
            $output | Should -Match 'Integrated metadata into 1 files'
            $output | Should -Match 'Failed: 1'
        }
    }

    It 'stops before touching anything when ExifTool is missing' {
        Add-Photo 'a.jpg'
        Add-Sidecar 'a.jpg.supplemental-metadata.json'
        $path = $env:PATH
        try {
            $env:PATH = "$TestDrive"
            $output = Invoke-Integration -DeleteAnswer 'yes'
        }
        finally { $env:PATH = $path }
        $output | Should -Match 'ExifTool was not found'
        Test-InFolder 'a.jpg.supplemental-metadata.json' | Should -BeTrue
    }
}
