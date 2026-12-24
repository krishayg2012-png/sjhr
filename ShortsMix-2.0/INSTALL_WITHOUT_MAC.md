# Install ShortsMix on iPhone (iOS 26) without a Mac

The app targets iOS 17+, so it runs on iOS 26.

## A. Build the app for free on GitHub's Macs
1. Create a free account at github.com and make a new repository (public = unlimited free build minutes; private also works within the free monthly quota).
2. Upload the *contents* of `ShortsMix-2.0` (including the hidden `.github` folder) with "Add file > Upload files".
   Tip: if the web uploader skips `.github`, create the file manually: "Add file > Create new file", name it
   `.github/workflows/build-ipa.yml`, and paste the file's contents.
3. Open the **Actions** tab. The build starts automatically (or click *Build ShortsMix IPA* > *Run workflow*).
4. After about 5–10 minutes, open the finished run and download the **ShortsMix-unsigned-ipa** artifact (a zip containing `ShortsMix-unsigned.ipa`).
   If it fails, download **build-log** and send me the errors so I can fix the code.

## B. Install it from Windows with Sideloadly (free Apple ID)
1. On Windows, install **iTunes** and **iCloud** from Apple's website (the non-Microsoft Store versions are recommended), then install **Sideloadly** (sideloadly.io).
2. Connect the iPhone with a USB cable, unlock it and tap **Trust**.
3. In Sideloadly, drag in `ShortsMix-unsigned.ipa`, enter your Apple ID and click **Start**. Sideloadly signs the app with your Apple ID.
4. On the iPhone:
   - Settings > Privacy & Security > **Developer Mode** > On (it restarts).
   - Settings > General > **VPN & Device Management** > your Apple ID > **Trust**.
5. Open ShortsMix.

## Free Apple ID limits
- The app expires after **7 days**. Re-run Sideloadly to refresh it (your library, watched history and comments stay). Sideloadly can also auto-refresh over Wi-Fi while the PC is on.
- You can have up to 3 sideloaded apps at a time.
- A paid Apple Developer account (US$99/year) extends this to 1 year.

## Get your videos onto the iPhone
Copy the downloader's `ShortsMix` folder to iCloud Drive or OneDrive (and mark it "Keep Downloaded" / available offline), or use iTunes > File Sharing on Windows. Then in ShortsMix: Library > Add Folder.
