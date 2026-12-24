# ShortsMix 2.0 playback repair

This update makes the playback path safer. It does not redesign the app or change the downloader.

## Changes
- Waits for imported-folder security bookmarks to be restored before activating the feed player.
- Re-activates the selected item once folder access restoration finishes.
- Checks that a media URL is a readable local file before creating an AVPlayer.
- Shows a recoverable error card when a file is missing or unreadable.
- Avoids pre-rolling every neighbouring player, reducing simultaneous decoder work.
- Invalidates the previous presentation-size KVO observer before attaching a new one.
- Snapshots player dictionary keys before removing players, avoiding mutation during key iteration.
- Detaches the periodic time observer when stopping the player pool.

## Important testing note
The source changes can be inspected in this ZIP, but an iOS build and playback test on a physical iPhone have not been run here. Use the existing GitHub Actions workflow to build a fresh IPA, then test with one known-good MP4 first. If the app still crashes, export the ShortsMix crash report from iPhone Analytics Data; the exact exception is needed to identify any remaining cause.
