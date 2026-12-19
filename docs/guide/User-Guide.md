# User Guide

### First launch

On the welcome screen, choose **Set Up Playback** to get yt-dlp or **Do This Later** to set it up when playback or a download first needs it. You can cancel setup and retry if it fails. To revisit the guide, open **Help → Take the Tour**. Anthology checks for reviewed yt-dlp updates in the background after use.

### Watching and listening

1. Choose **Video** or **Music** from navigation, open **Search** in the header or press Ctrl+F, enter a query, and press Enter. New profiles show a labeled sidebar. Use the sidebar button or F9 to hide or show the full sidebar. If you previously used compact icons, the sidebar starts hidden. In narrow windows, the navigation button opens the full-page navigation view. Use the category selector on the results page to search for videos, songs, artists, albums, channels, or playlists as available.
2. Open a video to watch immediately, or a song to listen while staying on the current page. Albums, playlists, channels, and artists open their contents.
3. Use a card's menu to add it to the queue, like it, save it to a playlist, download it, share it, or view its details. Open the same actions by right-clicking, touching and holding, or pressing Shift+F10/Menu while media is focused. In a Browse row with several cards, move focus to the card you want before using the shortcut. You can also open the focused download row’s actions with Shift+F10 or Menu. Text fields, selectable text, and links retain their usual context menus. Choose **Cancel** in the full player to stop a video or song that is opening. Selecting another song or video takes priority over the pending request.
4. While browsing, songs use the bottom player bar and videos use a floating player at the bottom right. The floating player has play/pause, seeking, volume, expand, and close controls. Closing it stops playback. Right-click or touch and hold the video surface to open its actions. With the surface focused, you can also press Shift+F10 or Menu. Use its expand control or Ctrl+P to return to the video watch page without losing your position. Expand the music bar for its cover view. Use Back to return to the same page and scroll position. The music player exposes **Like** and **Add to playlist** directly. **Song options** groups radio, details, link copying, playback speed, and retry. In narrow music mini-players, open **More Song Options** for Up Next, Shuffle, Repeat, and volume. Ctrl+J opens **Up Next** beside the content on wide windows and on its own page on narrow windows. Short windows use smaller artwork, and Ctrl+F returns to provider search. Narrow video windows place elapsed and total time beside a full-width timeline above the transport controls. In the full video player, use a mouse click to pause or resume, or double-click for fullscreen. Double-clicking the floating video player returns to the watch page. On touchscreens, tap to reveal controls, double-tap the left or right third to seek backward or forward ten seconds, and double-tap the center for fullscreen. Repeating a side gesture adds another ten seconds. Seeking and muting show brief feedback that respects reduced motion. Loading status appears inside the player.
5. An ordinary video click starts a fresh watch session. Use **Add to queue** to append a video without interrupting playback, **Play next** to put it first, or play a playlist to keep its order. The watch page shows an explicit **Queue** or playlist above **Suggestions**, with a limited height, its own scrollbar, and the current position. Select a row to play it; drag upcoming videos into order or use their menus to move or remove them. In stacked layouts, the queue and **Up Next** follow the video details and **Comments**. Ctrl+J opens the Music queue. Both compact players offer a current-item menu for sharing, likes, playlist saves, downloads, and creator navigation when available; songs also offer Start radio. Both queues show the actual upcoming order, including shuffle and repeat-all cycles. Large queues remain responsive and playback state changes retain keyboard focus.

For videos, **Up next** shows one recommendation separately from your chosen queue. Up next and Suggestions use matching headings and responsive thumbnail sizes, while the queue uses compact rectangular thumbnails with duration badges. When queued videos leave no recommendation to preview, the empty Up next section is hidden and Autoplay remains available in the queue header. Explicit queued videos play first even when Autoplay is off. Once the queue finishes, enabled Autoplay shows a five-second countdown with **Play now** and **Cancel**; Escape also cancels it. Disabling Autoplay prevents recommended videos from starting.

In **Preferences**, choose whether to remember the last video/song and whether to keep queues between sessions. Both options start enabled. Turning either off leaves current playback running. Autoplay is off by default in both sections. Explicit queue entries take precedence over suggestions, and restoring a queue does not start playback automatically. Video cards show a Watched badge on the thumbnail and an inset progress bar only for unfinished videos, plus views and publication time when supplied by YouTube. Their menus let you mark a video watched or unwatched, or reset its progress. A manual status change on the currently playing video lasts until you start a new playback session. Mixed results group videos, music, playlists, and creators separately. Livestreams play at the live edge and do not save resume positions.

Open **Chapters** in the video details when chapters are available. Scroll the chapter strip horizontally and select a chapter with the mouse or keyboard to jump to its timestamp. Use the player settings to turn available subtitles on or off.

### Search and Help

The **Search** button opens the field over the current page. Press Escape to dismiss it before submitting. On the results page, edit the submitted query or change its category. Use Back to return to the previous page. Choose **Your Library** from the scope selector to search likes, history, playlist names and entries, and downloads on this device. Open search to choose a recent query, or type to match liked items and saved playlist titles before submitting a provider search. Suggestions support keyboard navigation, and recent queries have individual removal controls. Optional live YouTube suggestions can be enabled in **Preferences → Privacy → Search**; they are off by default. See [Search settings](Settings-and-Local-Data.md#search) for privacy and clearing controls.

**Try Again** repeats the failed request on searches, public collections, and watch suggestions. If the provider supplies a retry time, Anthology shows when another attempt is available.

Open **Help** in the main menu or press F1 for guidance on playback setup, search, downloads, privacy, Android sync, MCP clients, and shortcuts.

### Opening YouTube links

With the YouTube scope selected, paste a public YouTube link into the search field and press Enter. Videos and songs start playback; playlists, channels, artists, and albums open their contents. Supported links include `youtube.com/watch`, `youtu.be`, YouTube Music links, and channel handles. Recognized Shorts and unsupported pages show a clear error.

You can also pass a link on the command line:

```bash
anthology 'https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=30s'
```

Links sent while Anthology is opening wait for the library and player. A second invocation forwards links to the running application. An explicit timestamp overrides the saved resume position; a link without one resumes normally.

The installed desktop entry advertises HTTP/HTTPS support for an explicit **Open With → Anthology** choice where your desktop offers it. Your default browser continues handling ordinary browser links; installing Anthology does not change browser associations.

### Your library

Open **Subscriptions** or **Artist follows**, **Liked videos** or **Liked songs**, **History**, or **Playlists** directly from the navigation sidebar. Filter and sort these local collections without contacting a provider. Fields such as **Filter liked songs** affect only the current local collection; the header searches YouTube, YouTube Music, or **Your Library**, depending on the selected scope. Media search matches titles, displayed credits, and linked creators; playlist search keeps track order and editing identities. Cached-song Play and Shuffle use the full filtered collection, while playlist Play uses the full playlist. More items load as you scroll, and visible rows are recycled to keep large collections responsive.

Subscribe or follow from creator-card menus or detail-page buttons. The actions change to **Unsubscribe** or **Unfollow** when saved and update across visible views. Like media or add it to a playlist from a card's menu or its details; liked state stays synchronized between menus and detail buttons. Artist and channel cards use consistent sizes, and artwork stays visible while scrolling. Subscriptions shows a loading message while reading saved channels. Detail playback actions use icons and labels. The watch description initially shows up to four rendered lines, preserving paragraph breaks and links. **Show more** reveals the remaining text and **Show less** restores the preview. The preview adapts when the window is resized, and no button appears when the full description fits. The playback settings popover shows the loaded resolution and your quality preference alongside speed and subtitles. **Automatic** can lower quality after sustained buffering or repeated stream failures on on-demand videos. A manually selected quality stays in effect. Playlist pages provide Play and Shuffle actions; secondary editing and download actions are in their menus.

Subscribed channels and followed artists appear in a horizontal carousel. Subscriptions opens from its local cache while new uploads refresh in the background. Successful checks stay fresh for 30 minutes, including after restarting the app. Video subscription checks use channel listings through the shared browsing provider. New uploads merge at the top without waiting for every channel. Publication dates use the channel listing metadata; relative dates are anchored when fetched, and items without a date appear last.

In **Video → Subscriptions**, scroll down near the end to load a small batch of older uploads, or choose **Load older uploads**. Loaded pages are deduplicated and merged by publication date while keeping your visible card in place. Saved pagination bookmarks can resume from retained cached pages on a later visit. Automatic older loading applies to the unfiltered **Recent first** view; filters and other sort orders work on uploads already loaded, with the button available to request more. A batch containing no new visible uploads pauses automatic loading until you choose the button again. If loading fails, existing uploads remain available and the button offers **Try again**. Leaving the page or changing filters or categories cancels the pending older load.

**Unsubscribe** removes that channel's entries from the subscription feed immediately. A refresh already in progress cannot add them back after you unsubscribe or reopen the page. Subscription caches and bookmarks stay on your device and can be removed through **Clear Browsing Cache** in [Settings and local data](Settings-and-Local-Data.md#caches).

Use **Add playlist** beside the Playlists heading to create a local playlist or save a public service playlist. An empty Playlists page also offers **Create Playlist** and **Save Public Playlist** directly. Other empty library pages offer a relevant search action, or **Clear Filter** when no local items match. Empty Cached songs pages hide Play and Shuffle. Local playlists can be renamed, reordered, and edited. Saved service playlists are read-only mirrors. The first import shows its progress and offers **Try Again** after a failure. Saved tracks stay playable during refresh. Local playlist covers combine up to four covers from the playlist, favoring tracks you play most often.

Home groups recommendations from your follows, likes, saved playlists, and local activity. In narrow windows, Music Home initially shows four Quick picks. **Show all** expands the remaining picks and **Show less** collapses them, keeping mixes and collections easier to reach. Music starts with quick picks, **Favorites mix**, and **Discovery mix** when suitable songs are available, followed by recent albums and playlists, artists, and discovery songs. Favorites draws from liked and frequently played music; discovery uses unplayed, unsaved suggestions. Recent collections appear after successful playback; saved playlists fill the shelf before then. Video places unfinished videos with saved progress in **Continue watching**, immediately above **Watch again** for completed videos, including manually watched marks. **Picked for you** and **From your subscriptions** in Video Home exclude videos marked watched, previously played, or carrying a saved playback position. Marking a video unwatched makes it eligible again. Use a card's menu to dismiss an item or hide its creator. **Reset recommendations** in **Preferences** clears recommendation feedback and Home candidate caches; library content and history remain available.

### Watchable videos and community tools

The 0.2.8 upgrade clears old Video discovery caches once to remove Shorts inherited from earlier feeds. Subscriptions and saved playlists, likes, history, queues, downloads, and Music caches remain. Channel listings rebuild the Video caches and filter explicit Shorts entries; duration and title alone do not determine whether a video is a Short.

Anthology hides videos whose listings explicitly identify them as members-only, paid, private, deleted, age-restricted, unplayable, or upcoming. Newly unavailable entries are also removed from discovery caches when encountered again. Saved playlist placeholders remain stored for refresh reconciliation but are hidden from the track list. Sparse public listings remain visible, so a regional restriction or a later availability change can still cause a playback error.

Enable **DeArrow titles** or **DeArrow thumbnails** in **Preferences → Privacy → Community services** to reduce clickbait with trusted community replacements. Originals remain available when there is no suitable replacement, and turning the options off restores them. Expand **SponsorBlock categories** to choose additional automatic skips or enable the manual **Jump to highlight** button. These new options default to off. See [Settings and Local Data](Settings-and-Local-Data.md#privacy-and-history) for categories, privacy details, and cache clearing.

### Sharing media

Below a video, **…** offers **Add to queue**, **Share**, **Copy link**, and watched-state actions. Queue and watched-state actions pause while playback changes are in progress; sharing and link copying remain available. Open **… → Share** to see the canonical YouTube link. Enable **Include timestamp** to start at the playback position captured when you opened the dialog, then choose **Copy link**. Timestamps are unavailable for live or unseekable media. In the expanded music player, open **Song options → Copy song link** to copy the YouTube Music link without opening a dialog.

### Downloads

Choose **Download** from media details, or **Download playlist** from a saved playlist. Select audio or video and the maximum video resolution. Open **Offline → Downloads** in Video or Music to track jobs and play files you saved. Filter the collection by **Active**, **Needs Attention**, or **Ready to Play**. Find folder and removal actions in the row menu. **Offline → Cached Songs** shows temporary songs that the cache may remove to free space. **Preferences → Storage** lets you verify saved files, choose separate Music and Video download folders, move existing managed downloads to a new folder, and set the maximum quality.

**Play Downloaded Media** opens the copy selected in Downloads. If Anthology remembers the queue entry across restarts, it also remembers which download you selected. During ordinary playback, Anthology can try another saved copy, a cached song, or a stream if a download cannot be read.

Downloads and the player show embedded covers and thumbnails when available. Anthology creates a thumbnail from a local frame for a downloaded video without one. For songs without embedded covers, open **Downloads** or **Cached Songs** while connected to fill in available covers. The image cache keeps this artwork for offline use. Set **Maximum cached images** to **0** in **Preferences → Storage** to use memory only.

Temporary connection failures retry automatically. If a job still fails, its download row explains whether to check the connection, free space, or folder permissions before using **Retry Download**. For missing download tools, open **Troubleshooting** from the row menu and choose **Run Check** under **Public Playback Check**. Supported segmented downloads finish only after every part arrives.

Suitable identical requests share an intact file. **Remove playlist downloads** appears only when a download plan or ownership exists and asks before removing completed files. Removing a playlist item keeps files needed by another download owner. Moved, edited, replaced, and unrelated files are preserved. Unfinished transfers restart when Anthology reopens; failed and cancelled jobs wait for an explicit retry.

### Desktop controls

Anthology exposes playback controls over MPRIS as `org.mpris.MediaPlayer2.Anthology`. With artwork disk caching enabled, the desktop controls can show the current cover even while the window is hidden. Anthology’s tray menu provides **Show Anthology**, **Play/Pause**, and **Quit**.

Enable **Close to tray** in **Preferences** to keep playback, downloads, and refreshes running while the window is hidden. Without an active tray host, closing the window quits normally. Quitting stops playback and owned helpers and saves accepted local state.

| Shortcut | Action |
| --- | --- |
| Ctrl+1 / Ctrl+2 | Select Video / Music |
| Ctrl+F | Open and focus search |
| Ctrl+J | Open the Music queue |
| Ctrl+P | Show the player |
| F11 / Escape | Toggle / leave fullscreen |
| Space (video surface) | Pause or resume |
| Left / Right (video surface) | Seek backward / forward 5 seconds |
| M / F (video surface) | Mute / toggle fullscreen |
| Ctrl+Space | Play or pause |
| Ctrl+Alt+Left / Ctrl+Alt+Right | Previous / next item |
| Alt+Left | Go back |
| Ctrl+? | Show keyboard shortcuts |
| F1 | Show Help |
| Shift+F10 / Menu | Open focused media actions |
| Mouse button 8 | Go back |
| F9 | Toggle sidebar |
| Ctrl+Q | Quit |

### Navigation and expanded music player

Use the **Video / Music** switch at the top of the sidebar to change modes. **Home** stands above the **Library** group. Both apply to the selected mode. New profiles use a labeled desktop sidebar. Use the sidebar button or F9 to hide or show it. The main menu moves to the content header while the sidebar is hidden. Use the Up and Down arrow keys while the sidebar is focused to open the selected destination. Activating the current destination returns to it from the player. At narrow widths the navigation button opens a full-page view; choosing a destination returns to content. Each mode retains its page and scroll position, and switching modes leaves playback running. Library filters clear when you navigate away. Watch opens with the navigation sidebar hidden. Use the sidebar button or F9 to bring it back. Leaving Watch restores the browsing sidebar layout. Fullscreen keeps sidebar gestures disabled.

To add a shortcut, open the menu on a saved playlist, followed artist, or subscribed channel and choose **Pin to Sidebar**. The shortcut appears under **Pinned** in the selected mode. Use the same item menu or the shortcut’s remove button to unpin it. Pins stay on this device.

Click the mini-player artwork or use Ctrl+P to open **Now Playing**. Open **Up Next** with Ctrl+J or the Up Next button. The player centers its song metadata and balanced columns using native theme colors, with volume beside the timeline. Choose **Song options → Collapse player** to return to browsing. The **Up next** heading and Autoplay control stay visible while songs scroll. Its rows and Music Home quick picks omit durations. The queue opens as a panel beside the current page on wide windows and as a dedicated page on narrow windows. The compact player shows elapsed and total time beside its seek bar, or Live for a livestream. Open **Song options → Song details** to see details. Click an upcoming song to play it; its menu can move or remove it.

### Creator and collection pages

Artist pages show popular songs, albums, singles/EPs, related artists, monthly listeners, and an expandable biography when supplied by the service. **Show more** opens the popular-song collection when available. Album pages show track counts, credits, release year, and total runtime when known. Song headers include artist and album links when available and keep the current song out of its own suggestions. Biography URLs are clickable. In Quick Picks, click an artist credit to open the artist page or look up the credit in artist search.

Channel pages expose **Videos**, **Live**, and **Playlists** tabs when available. Choose **Newest**, **Popular**, or **Oldest** where the channel supports sorting. More content loads as you scroll. Play, Shuffle, and collection queue actions prepare the remaining pages before changing the queue; cancelling or failing preparation preserves the existing queue.

Artist, release, and playlist pages group the title, credits, and playback actions beside the artwork. Narrow windows stack the artwork and details and wrap the actions. Singles and EPs are labeled when the service supplies the release type. On a public playlist page, choose **Save Playlist** to keep a local copy. The same button becomes **Open Saved Playlist** once the copy exists. Creator links highlight independently from the surrounding card. Home and followed-feed pages retain refresh controls; local likes, history, playlists, and cached songs update automatically. Saved service playlists have **Refresh playlist** in their own menu.

Square artwork cards stay consistently sized in sparse and full grids and shelves. Page changes, shelf paging, hover feedback, and keyboard focus use consistent transitions. Shelf movement can be interrupted by input, and system reduced-motion settings take effect immediately.

Likes and follows show feedback while saving and offer **Undo** after completion. A later local or synced edit takes precedence over an older Undo action.

### Radio and suggestions

Use **Start radio** from a song menu or the player to replace the Music queue with that song and related tracks. Radio respects hidden artists and dismissed songs, avoids duplicates, and fetches another batch at the end. A failed initial request leaves the current queue intact. **Stop radio** keeps the queued songs; restoring a queue after restart does not resume an active radio session.

Turn on **Autoplay** in the Music queue to keep listening after your queued songs finish. Anthology prefers fresh tracks related to the song you chose and the song currently playing. When a manually queued song starts, new suggestions follow that song and your other manual entries stay in the queue. Suggestions carried over from queues saved before 0.2.18 may appear as manual entries.

If fresh results are slow or run out, Anthology prepares an eligible track from the same run and can replay the current song when it is the only option. Permanently unavailable suggestions are skipped up to five times in a row. Only individual public song IDs are sent for related lookups. History and feedback stay on your device. Shuffle sits before Previous, and Repeat after Next cycles through off, all, and one.

If YouTube explicitly requires age confirmation for a song, Music playback may try a closely matching official recording by the same artists. Versions with different titles, durations, or known clean/explicit differences are excluded. The original song title, artwork, queue, and history identity remain. Video playback and downloads retain the requested recording.

### Video layout and subtitles

Open **Comments** on a non-live video to load up to five top comments with author names, posting times, likes, and pinned or creator labels. **Load More** adds more comments. **Try Again** retries after an error and keeps any earlier pages. You can select or expand comment text. Comments are cached in memory for the session.

Wide watch pages use the available width for both the video and proportionally larger suggestion cards; smaller windows place suggestions below the description. Theater details and suggestions also use the available width. Toggle **Theater mode** beside fullscreen, or press T while the video is focused, for a larger viewing area. Anthology remembers the choice. F11 fullscreen restores the selected layout when you leave. Version 0.2.5 keeps video and paused frames visible while resizing the window, changing between narrow and wide layouts, or entering and leaving fullscreen. Video credits show the primary channel, including videos opened from Music. Songs retain all artist credits. **Hide channel** targets the displayed primary video channel; **Hide artists** applies to the artists of a song.

The timeline shows buffered progress. Dragging previews the target time and seeks precisely when released; keyboard or scroll changes are coalesced. Recoverable streaming failures receive up to three automatic attempts while preserving position and pause state. Certificate, proxy, and output failures have their own messages. Stop or a new selection cancels recovery. Upcoming preloaded songs can transition without stopping the playback engine; different audio formats or unavailable preloads can still leave a gap.

Subtitle options include English and French, including regional variants. Manual captions take priority over automatic captions when both are available. Each language has one playable format. Public subtitle endpoints can still be unavailable independently of video playback.

## Sync with Android

Open **Preferences → Sync** to pair Android devices and choose whether history and playback progress are shared. Sync is optional and off by default; ordinary use remains account-free and offline library edits are kept. Leave Anthology running on this computer, including in tray mode, for devices to connect. [Pairing and recovery](Sync-with-Android.md) explains QR/text codes, automatic LAN/VPN address selection, manual addresses, device revocation, and privacy controls.
