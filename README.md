# PS3ISOdecrypt

A Windows PowerShell GUI wrapper for PS3Dec.

<img width="658" height="722" alt="image" src="https://github.com/user-attachments/assets/6bbc24fc-8a7e-4a9c-a608-a38d20f52802" />

## Features
- **Auto DKEY Lookup:** Automatically loads matching `.dkey` files from the `Keys` folder or the same directory as the `.iso`.
- **Pre-Decryption Check:** Verifies whether an `.iso` is already decrypted before running to prevent re-encrypting valid files.
- **Live Progress & Sector Map:** Reads Redump sector regions and tracks real-time write speed (`MB/s`), progress percentage, and `ETA`.
- **Post-Decryption Verification:** Confirms exact byte size and verifies a valid `SCE` header on `EBOOT.BIN`.
- **Optional Source Cleanup:** Prompts to delete or keep the encrypted source `.iso` after verification passes.
- **Persistent Settings:** Saves custom folder paths in `settings.json` (resettable via **File -> Reset Default Folders**).

## Requirements
- Windows 10 or Windows 11 (PowerShell 5.1+)
- `PS3Dec.exe` (not included)

## Setup & Usage
1. Clone or download this repository.
2. Place `PS3Dec.exe` in the root folder next to `PS3Dec_GUI.ps1`.
3. Put your `.dkey` files in the `Keys` folder with filenames matching your `.iso` files.
4. Run `Launch_PS3ISOdecrypt.bat` (keep the `.bat` in the root folder and use a shortcut if running it from elsewhere).
5. Select your encrypted `.iso`, confirm the 32-character DKEY loaded, and click **Decrypt ISO**.

## Disclaimer
This tool is intended only for decrypting backups of PlayStation 3 discs that you legally own. No copyrighted files, decryption keys, or third-party binaries are included in this repository.
