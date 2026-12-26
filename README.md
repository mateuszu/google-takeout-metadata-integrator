# Google Takeout Metadata Integrator

[![Test](https://github.com/mateuszu/google-takeout-metadata-integrator/actions/workflows/test.yml/badge.svg)](https://github.com/mateuszu/google-takeout-metadata-integrator/actions/workflows/test.yml)

Google Takeout exports your Google Photos with the dates, locations and descriptions in separate JSON files. This PowerShell script writes them back into the photos and videos, so that every app sorts them correctly again.

| | Straight from Takeout | After the script |
| --- | --- | --- |
| Created and modified dates in Windows | the day of the export | the day you took the photo |
| Date taken | often missing | restored |
| Location and description | only in the JSON file | inside the photo |

## How to use it

You need Windows and [ExifTool](https://exiftool.org) available in `PATH`. With [Chocolatey](https://chocolatey.org) that is `choco install exiftool`. The script works in Windows PowerShell 5.1 and in PowerShell 7.

1. Make a copy of your export. The script changes photos in place.
2. Download [`integrate-google-takeout.ps1`](integrate-google-takeout.ps1) and run it:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\integrate-google-takeout.ps1
   ```

3. Enter the path to the exported folder. Albums in subfolders are included.
4. At the end, choose whether to delete the JSON files that are no longer needed.

Supported files: `.jpg`, `.jpeg`, `.png`, `.heic`, `.heif`, `.tif`, `.tiff`, `.webp`, `.mov` and `.mp4`.

## What it keeps safe

- Photos and videos are never deleted, and their pixels are not touched.
- A JSON file is offered for deletion only when its metadata was written to every photo that uses it. If a photo fails, its JSON file stays and the photo is listed at the end.
- JSON files that belong to no photo, such as the `metadata.json` of an album, are left alone.

## What is written where

| Google JSON | Photo or video |
| --- | --- |
| `photoTakenTime` | `DateTimeOriginal`, `CreateDate` and the Windows modified date |
| `creationTime` | `XMP:CreateDate` and the Windows created date |
| `geoData` | GPS position and altitude |
| `description` | `ImageDescription`, `XMP-dc:Description` |
| `title` | `XMP-dc:Title` |
| `url` | `XMP:Identifier`, `XMP:Source` |

## How a photo finds its JSON file

- `photo.jpg` uses `photo.jpg.supplemental-metadata.json`, also when Takeout shortened the name, as in `photo.jpg.suppleme.json`.
- `photo(1).jpg` uses `photo.jpg.supplemental-metadata(1).json`.
- Both files of a live photo use the JSON file of one of them.

## Limits

- Takeout does not say in which time zone a photo was taken, so the date inside the photo is in UTC. The dates shown by Windows are correct for your time zone.
- Edited copies, such as `photo-edited.jpg`, have no JSON file of their own and are skipped.

## Tests

```powershell
Invoke-Pester tests
```

The tests need [Pester](https://pester.dev) 5 and run on real files with real ExifTool. GitHub Actions runs them on Windows in both versions of PowerShell.
