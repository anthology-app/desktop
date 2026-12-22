namespace Anthology {
    internal class McpTools : Object {
        private PlaybackCoordinator player;
        private Provider provider;
        private LibraryService saved;
        private DownloadManager downloads;
        private McpDiscovery discovery;
        private McpMedia media_details;
        private MprisPlayer transport;
        private Json.Array? definitions;
        private GenericSet<string> tool_names = new GenericSet<string> (str_hash, str_equal);
        private HashTable<string, MediaItem> recent = new HashTable<string, MediaItem> (str_hash, str_equal);
        private Queue<string> recent_keys = new Queue<string> ();
        private const int MAX_ITEMS = 50;
        internal const int MAX_MUSIC_PAGE_CURSOR = 940000;
        internal const string PLAYBACK_URI = "anthology://playback";
        internal const string MUSIC_QUEUE_URI = "anthology://queue/music";
        internal const string VIDEO_QUEUE_URI = "anthology://queue/video";
        internal const string DOWNLOADS_URI = "anthology://downloads";
        internal const string MUSIC_LIBRARY_URI = "anthology://library/music";
        internal const string VIDEO_LIBRARY_URI = "anthology://library/video";
        internal const string PLAYLIST_PREFIX = "anthology://playlist/";
        internal uint64 library_revision;
        internal uint64 downloads_revision;
        internal int permissions;


        public McpTools (PlaybackCoordinator player, Provider provider, LibraryService saved, DownloadManager downloads) {
            this.player = player;
            this.provider = provider;
            this.saved = saved;
            this.downloads = downloads;
            discovery = new McpDiscovery (player, provider, saved.library);
            media_details = new McpMedia (provider);
            transport = new MprisPlayer (player);
        }

        public void clear () {
            definitions = null;
            recent.remove_all ();
            recent_keys.clear_full (GLib.free);
        }

        private bool allowed (int mask) { return (permissions & mask) == mask; }

        // Fail closed for new tools. Mixed tools also check the requested action
        // here, before resolving any IDs, sending requests or opening storage.
        private bool permitted (string name, Json.Object? args = null) {
            switch (name) {
                case "search": case "browse": case "media_details": case "now_playing":
                case "list_queue": case "playback_details": case "community_metadata":
                    return true;
                case "library": case "search_library":
                    string? category = McpSession.string_member (args, "category");
                    if (category == "history") return allowed (McpServer.HISTORY);
                    if (category == "downloads") return allowed (McpServer.DOWNLOADS);
                    return true;
                case "control_playback": case "edit_queue": case "edit_queue_bulk":
                    return allowed (McpServer.PLAYBACK);
                case "edit_playlist":
                    if (args == null) return allowed (McpServer.PLAYBACK) || allowed (McpServer.LIBRARY);
                    string? action = McpSession.string_member (args, "action");
                    if (action in new string[] {"play", "shuffle_play", "enqueue"}) return allowed (McpServer.PLAYBACK);
                    return allowed (McpServer.LIBRARY);
                case "edit_playlist_bulk": case "set_like": case "set_follow": case "music_feedback":
                    return allowed (McpServer.LIBRARY);
                case "list_downloads": case "edit_downloads":
                    return allowed (McpServer.DOWNLOADS);
                case "recommend_music":
                    return allowed (McpServer.HISTORY);
                case "play_personalized":
                    return allowed (McpServer.HISTORY | McpServer.PLAYBACK);
                case "edit_watch_state":
                    return allowed (McpServer.HISTORY | McpServer.LIBRARY);
                default: return false;
            }
        }

        public Json.Object list () {
            if (definitions == null) {
                try {
                    definitions = Json.from_string (SCHEMAS).dup_array ();
                    for (int i = (int) definitions.get_length () - 1; i >= 0; i--) {
                        var definition = definitions.get_object_element (i);
                        string name = definition.get_string_member ("name");
                        tool_names.add (name);
                        if (!permitted (name)) { definitions.remove_element (i); continue; }
                        if (!(name in new string[] {"edit_playlist", "library", "search_library"})) continue;
                        string field = name == "edit_playlist" ? "action" : "category";
                        var properties = definition.get_object_member ("inputSchema").get_object_member ("properties");
                        var choices = properties.get_object_member (field).get_array_member ("enum");
                        var args = new Json.Object ();
                        for (int k = (int) choices.get_length () - 1; k >= 0; k--) {
                            args.set_string_member (field, choices.get_string_element (k));
                            if (!permitted (name, args)) choices.remove_element (k);
                        }
                    }
                } catch (Error e) { assert_not_reached (); }
            }
            var result = new Json.Object ();
            result.set_array_member ("tools", definitions);
            return result;
        }

        internal bool valid_resource (string? uri) {
            if (uri == null) return false;
            if (uri == DOWNLOADS_URI) return allowed (McpServer.DOWNLOADS);
            if (uri.has_prefix (PLAYLIST_PREFIX)) return Uuid.string_is_valid (uri.substring (PLAYLIST_PREFIX.length));
            return uri in new string[] {PLAYBACK_URI, MUSIC_QUEUE_URI, VIDEO_QUEUE_URI, MUSIC_LIBRARY_URI, VIDEO_LIBRARY_URI};
        }

        internal static Json.Object resource_templates () {
            var templates = new Json.Array ();
            var playlist = new Json.Object ();
            playlist.set_string_member ("uriTemplate", PLAYLIST_PREFIX + "{playlist_id}");
            playlist.set_string_member ("name", "Playlist");
            playlist.set_string_member ("description", "First page of playlist entries. Use a local playlist UUID from library.");
            playlist.set_string_member ("mimeType", "application/json");
            templates.add_object_element (playlist);
            var result = new Json.Object ();
            result.set_array_member ("resourceTemplates", templates);
            return result;
        }

        internal Json.Object list_resources () {
            var resources = new Json.Array ();
            add_resource (resources, PLAYBACK_URI, "Playback", "Current track and playback state");
            add_resource (resources, MUSIC_QUEUE_URI, "Music queue", "First page of the local Music queue");
            add_resource (resources, VIDEO_QUEUE_URI, "Video queue", "First page of the local Video queue");
            add_resource (resources, MUSIC_LIBRARY_URI, "Music library", "First pages of Music playlists, likes and follows");
            add_resource (resources, VIDEO_LIBRARY_URI, "Video library", "First pages of Video playlists, likes and follows");
            if (allowed (McpServer.DOWNLOADS)) add_resource (resources, DOWNLOADS_URI, "Downloads", "First page of download states and byte counts");
            var result = new Json.Object ();
            result.set_array_member ("resources", resources);
            return result;
        }

        private static void add_resource (Json.Array resources, string uri, string name, string description) {
            var resource = new Json.Object ();
            resource.set_string_member ("uri", uri);
            resource.set_string_member ("name", name);
            resource.set_string_member ("description", description);
            resource.set_string_member ("mimeType", "application/json");
            resources.add_object_element (resource);
        }

        internal async Json.Object read_resource (string uri, Cancellable cancel) throws Error {
            if (!valid_resource (uri)) throw new McpError.INVALID ("Unknown or restricted resource.");
            var args = new Json.Object ();
            Json.Object payload;
            if (uri == PLAYBACK_URI) payload = now_playing ();
            else if (uri == DOWNLOADS_URI) payload = yield list_downloads (args, cancel);
            else if (uri.has_prefix (PLAYLIST_PREFIX)) {
                args.set_string_member ("category", "playlist");
                args.set_string_member ("playlist_id", uri.substring (PLAYLIST_PREFIX.length));
                payload = yield library_page (args, cancel);
            } else if (uri == MUSIC_LIBRARY_URI || uri == VIDEO_LIBRARY_URI) {
                string mode = uri == MUSIC_LIBRARY_URI ? "music" : "video";
                payload = new Json.Object ();
                yield saved.library.run_read ((r) => {
                    foreach (string category in new string[] {"playlists", "likes", "follows"})
                        payload.set_object_member (category, library_snapshot (r, category, mode, 20, 0));
                }, cancel, "library-page");
            } else {
                args.set_string_member ("mode", uri == MUSIC_QUEUE_URI ? "music" : "video");
                payload = list_queue (args);
            }
            var contents = new Json.Array ();
            var value = new Json.Object ();
            value.set_string_member ("uri", uri);
            value.set_string_member ("mimeType", "application/json");
            value.set_string_member ("text", McpSession.encode (payload));
            contents.add_object_element (value);
            var result = new Json.Object ();
            result.set_array_member ("contents", contents);
            return result;
        }

        internal string resource_version (string uri) {
            if (uri == DOWNLOADS_URI) return downloads_revision.to_string ();
            if (uri == MUSIC_LIBRARY_URI || uri == VIDEO_LIBRARY_URI || uri.has_prefix (PLAYLIST_PREFIX))
                return library_revision.to_string ();
            if (uri == MUSIC_QUEUE_URI || uri == VIDEO_QUEUE_URI)
                return player.queue (uri == MUSIC_QUEUE_URI ? "music" : "video").display_revision.to_string ();
            return playback_version ();
        }

        public async Json.Object call (string name, Json.Object args, Cancellable cancel) throws Error {
            cancel.set_error_if_cancelled ();
            if (!permitted (name, args)) {
                if (definitions == null) list ();
                if (!tool_names.contains (name))
                    throw new McpError.UNKNOWN_TOOL ("Unknown Anthology tool. Check tools/list.");
                throw new McpError.FAILED ("Access denied. Check MCP permissions in Preferences and reconnect.");
            }
            switch (name) {
                case "search": return yield search (args, cancel);
                case "browse": return yield browse (args, cancel);
                case "now_playing": return now_playing ();
                case "playback_details": return playback_details (args);
                case "community_metadata": return yield community_metadata (args, cancel);
                case "control_playback": return yield control_playback (args, cancel);
                case "list_queue": return list_queue (args);
                case "edit_queue": return yield edit_queue (args, cancel);
                case "library": return yield library_page (args, cancel);
                case "search_library": return yield search_library (args, cancel);
                case "edit_queue_bulk": return yield edit_queue_bulk (args, cancel);
                case "edit_playlist_bulk": return yield edit_playlist_bulk (args, cancel);
                case "play_personalized": return yield discovery.play (args, cancel);
                case "recommend_music": return yield discovery.recommend (args, cancel);
                case "music_feedback": return yield music_feedback (args, cancel);
                case "media_details": return yield media_details.details (args, cancel);
                case "edit_playlist": return yield edit_playlist (args, cancel);
                case "set_like": return yield set_like (args, cancel);
                case "set_follow": return yield set_follow (args, cancel);
                case "edit_watch_state": return yield edit_watch_state (args, cancel);
                case "list_downloads": return yield list_downloads (args, cancel);
                case "edit_downloads": return yield edit_downloads (args, cancel);
                default: throw new McpError.UNKNOWN_TOOL ("Unknown Anthology tool.");
            }
        }

        private async Json.Object search (Json.Object args, Cancellable cancel) throws Error {
            string mode = section (args, "video");
            string query = search_query (args);
            string filter = mode == "music"
                ? choice (args, "filter", {"songs", "artists", "albums", "playlists", "videos"}, "songs")
                : choice (args, "filter", {"all", "video", "channel", "playlist"}, "all");
            var options = new Json.Object ();
            options.set_string_member ("filter", filter);
            return yield provider_page (args, mode, mode == "music" ? "music_search" : "video_search", query, options, cancel);
        }

        private async Json.Object browse (Json.Object args, Cancellable cancel) throws Error {
            string mode = section (args, "video");
            string kind = choice (args, "kind", {"video", "song", "album", "playlist", "channel", "artist"});
            string id = public_id (required (args, "id"), kind, mode);
            string operation = kind;
            if (kind == "playlist") {
                id = LibraryService.playlist_id (id);
                operation = mode == "music" ? "music_playlist" : "video_playlist";
            } else if (kind == "video" || kind == "song") operation = "related";
            return yield provider_page (args, mode, operation, id, new Json.Object (), cancel);
        }

        private async Json.Object provider_page (Json.Object args, string mode, string operation, string value,
                                                 Json.Object options, Cancellable cancel) throws Error {
            int limit = page_limit (args), offset = page_offset (args);
            bool music_cursor = Protocol.uses_music_cursor (operation);
            int continuation_limit = music_cursor ? Protocol.MAX_MUSIC_CURSOR : 4096;
            string? continuation = optional (args, "continuation", continuation_limit);
            string scope = Checksum.compute_for_string (ChecksumType.SHA256,
                mode + "\n" + operation + "\n" + value + "\n" + McpSession.encode (options));
            var cursor = read_cursor (args, scope, music_cursor ? MAX_MUSIC_PAGE_CURSOR : 9000);
            if (cursor != null) {
                offset = page_offset (cursor);
                continuation = optional (cursor, "continuation", continuation_limit);
            }
            if (continuation != null) options.set_string_member ("continuation", continuation);
            var response = yield provider.request_page (mode, operation, value, options, cancel);
            cancel.set_error_if_cancelled ();
            ResultValidator.validate (response, operation);
            var items = new Json.Array ();
            var source = response.get_array_member ("items");
            for (int i = offset; i < page_end (offset, limit, (int) source.get_length ()); i++) {
                var item = new MediaItem.from_json (source.get_object_element (i));
                remember (mode, item);
                items.add_object_element (describe (item, mode));
            }
            var result = page (items, offset, limit, (int) source.get_length ());
            if (response.has_member ("metadata")) {
                var metadata = new MediaItem.from_json (response.get_object_member ("metadata"));
                remember (mode, metadata);
                result.set_object_member ("metadata", describe (metadata, mode));
            }
            string? next = McpSession.string_member (response, "continuation");
            if (next != null && next != continuation) result.set_string_member ("continuation", next);
            if (result.has_member ("next_offset") || (next != null && next != continuation)) {
                var position = new Json.Object ();
                position.set_string_member ("scope", scope);
                bool more_in_page = result.has_member ("next_offset");
                position.set_int_member ("offset", more_in_page ? offset + limit : 0);
                string? token = more_in_page ? continuation : next;
                if (token != null) position.set_string_member ("continuation", token);
                result.set_string_member ("next_cursor", encode_cursor (position));
            }
            return result;
        }

        private void remember (string mode, MediaItem item) {
            string key = mode + ":" + item.kind + ":" + item.id;
            if (!recent.contains (key)) {
                if (recent_keys.length >= 256) recent.remove (recent_keys.pop_head ());
                recent_keys.push_tail (key);
            }
            recent[key] = item;
        }

        private async MediaItem media (string raw_id, string mode, Cancellable cancel) throws Error {
            string kind = mode == "music" ? "song" : "video";
            string id = public_id (raw_id, kind, mode);
            MediaItem? item = recent_media (id, mode);
            if (item == null) {
                yield saved.library.run ((r) => { item = stored_media (r, id, mode); }, cancel);
            }
            if (item == null) item = placeholder_media (id, mode);
            if (!item.playable) throw new McpError.INVALID ("This item is unavailable for playback.");
            return item;
        }

        private MediaItem? recent_media (string id, string mode) {
            string kind = mode == "music" ? "song" : "video";
            return recent.lookup (mode + ":" + kind + ":" + id) ??
                recent.lookup (mode + ":live:" + id) ?? recent.lookup (mode + ":video:" + id);
        }

        internal static MediaItem? stored_media (Storage.Repositories r, string id, string mode) throws Error {
            var found = r.catalog.find_media (id);
            return found == null ? null : LibraryService.load_item (r, found, mode);
        }

        internal static MediaItem placeholder_media (string id, string mode) {
            return new MediaItem (id, mode == "music" ? "song" : "video",
                mode == "music" ? _("YouTube Music track") : _("YouTube video"));
        }

        // No diagnostic queries are made to compare subscription versions.
        // Position, bitrate and cache levels are snapshots on explicit reads.
        private string playback_version () {
            var q = player.queue (player.mode);
            return string.join ("|", player.mode, q.current ?? "", q.display_revision.to_string (),
                playback_state (), player.busy.to_string (), player.pending_mode ?? "", player.pending_item?.id ?? "",
                player.recovering.to_string (), player.recovery_count.to_string (), player.video_height.to_string (),
                player.selected_subtitle.to_string (), player.subtitle_labels.length.to_string (),
                chapter_index ().to_string (), player.sponsor_segments.length.to_string (),
                player.highlight_position.to_string (), player.video_suggestion?.id ?? "",
                transport.volume.to_string (), transport.rate.to_string (), transport.can_seek.to_string (),
                player.backend.video_pixel_height.to_string (), playback_events.to_string ());
        }

        internal uint64 playback_events;

        private string playback_state () {
            if (player.loaded && player.backend.paused) return "paused";
            if (player.loaded && player.backend.buffering) return "buffering";
            if ((!player.loaded && (player.can_cancel_opening || player.recovering)) ||
                (player.loaded && !player.playback_ready)) return "loading";
            return transport.playback_status.ascii_down ();
        }

        private Json.Array? chapters () {
            return player.loaded && player.current_item != null ? player.chapters_for (player.current_item) : null;
        }

        private int chapter_index () {
            var source = chapters ();
            if (source == null) return -1;
            double position = player.backend.position;
            for (int i = 0; i < source.get_length (); i++) {
                var chapter = source.get_object_element (i);
                if (position >= chapter.get_double_member ("start_seconds") &&
                    position < chapter.get_double_member ("end_seconds")) return i;
            }
            return -1;
        }

        private Json.Object chapter_at (int index) {
            var stamp = new MediaTimestamp.chapter (chapters ().get_object_element (index));
            var result = new Json.Object ();
            result.set_int_member ("index", index);
            result.set_string_member ("title", stamp.text);
            result.set_double_member ("start_seconds", stamp.start);
            result.set_double_member ("end_seconds", stamp.end);
            return result;
        }

        internal Json.Object now_playing () {
            var result = new Json.Object ();
            var queue = player.queue (player.mode);
            result.set_string_member ("mode", player.mode);
            result.set_string_member ("state", playback_state ());
            result.set_boolean_member ("busy", player.busy);
            result.set_boolean_member ("loaded", player.loaded);
            result.set_boolean_member ("buffering", player.loaded && player.backend.buffering);
            result.set_boolean_member ("recovering", player.recovering);
            result.set_int_member ("retry_count", player.recovery_count);
            result.set_boolean_member ("seekable", transport.can_seek);
            result.set_double_member ("position_seconds", nonnegative (player.loaded ? player.backend.position : queue.seconds));
            result.set_double_member ("volume", nonnegative (transport.volume));
            result.set_double_member ("speed", nonnegative (transport.rate));
            result.set_boolean_member ("shuffle", queue.shuffle);
            result.set_string_member ("repeat", queue.repeat_mode);
            result.set_int_member ("requested_height", player.video_height);
            if (player.current_item != null) {
                result.set_object_member ("item", describe (player.current_item, player.mode));
                result.set_string_member ("entry_id", queue.current);
            } else result.set_null_member ("item");
            if (player.pending_item != null && player.pending_mode != null) {
                var pending = describe (player.pending_item, player.pending_mode);
                pending.set_string_member ("mode", player.pending_mode);
                result.set_object_member ("pending", pending);
            } else result.set_null_member ("pending");
            if (player.loaded) {
                var statistics = player.backend.statistics ();
                result.set_object_member ("statistics", statistics);
                if (statistics.has_member ("height")) result.set_int_member ("current_height", statistics.get_int_member ("height"));
                result.set_double_member ("buffered_seconds", nonnegative (player.backend.buffered_seconds));
                int current = chapter_index ();
                if (current >= 0) result.set_object_member ("chapter", chapter_at (current));
                result.set_int_member ("chapter_count", chapters ()?.get_length () ?? 0);
                result.set_int_member ("subtitle_count", int.max (0, player.subtitle_labels.length - 1));
                result.set_int_member ("selected_subtitle", player.selected_subtitle);
                if (player.selected_subtitle > 0 && player.selected_subtitle < player.subtitle_labels.length)
                    result.set_string_member ("subtitle", player.subtitle_labels[player.selected_subtitle]);
                if (player.highlight_position >= 0) result.set_double_member ("highlight_seconds", player.highlight_position);
            }
            var upcoming = new Json.Array ();
            foreach (int index in queue.peek_upcoming (5)) {
                var track = queue.tracks[index];
                var value = describe (track.item, player.mode);
                value.set_string_member ("entry_id", track.entry.id);
                upcoming.add_object_element (value);
            }
            result.set_array_member ("upcoming", upcoming);
            if (player.mode == "video" && player.video_suggestion != null)
                result.set_object_member ("suggestion", describe (player.video_suggestion, "video"));
            return result;
        }

        private Json.Object playback_details (Json.Object args) throws Error {
            string kind = choice (args, "kind", {"chapters", "subtitles", "segments", "statistics"});
            if (!player.loaded) throw new McpError.FAILED ("Wait for media to load. Check now_playing.");
            int limit = page_limit (args), offset = page_offset (args);
            var items = new Json.Array ();
            int count = 0;
            if (kind == "chapters") {
                count = (int) (chapters ()?.get_length () ?? 0);
                for (int i = offset; i < page_end (offset, limit, count); i++)
                    items.add_object_element (chapter_at (i));
            } else if (kind == "subtitles") {
                count = int.max (0, player.subtitle_labels.length - 1);
                for (int i = offset; i < page_end (offset, limit, count); i++) {
                    var track = new Json.Object ();
                    track.set_int_member ("index", i + 1);
                    track.set_string_member ("label", player.subtitle_labels[i + 1]);
                    track.set_boolean_member ("selected", i + 1 == player.selected_subtitle);
                    items.add_object_element (track);
                }
            } else if (kind == "segments" && player.community.sponsorblock) {
                count = player.sponsor_segments.length;
                for (int i = offset; i < page_end (offset, limit, count); i++) {
                    var segment = player.sponsor_segments[i];
                    var value = new Json.Object ();
                    value.set_string_member ("category", segment.category);
                    value.set_string_member ("action", segment.action == "poi" ? "highlight" :
                        segment.category in player.community.manual_categories ? "manual" : "automatic");
                    value.set_double_member ("start_seconds", segment.start);
                    value.set_double_member ("end_seconds", segment.end);
                    items.add_object_element (value);
                }
            }
            var result = page (items, offset, limit, count);
            result.set_string_member ("entry_id", player.queue (player.mode).current);
            result.set_string_member ("kind", kind);
            if (kind == "statistics") result.set_object_member ("statistics", player.backend.statistics ());
            if (kind == "segments") result.set_boolean_member ("enabled", player.community.sponsorblock);
            return result;
        }

        private async Json.Object community_metadata (Json.Object args, Cancellable cancel) throws Error {
            string source = choice (args, "source", {"original", "dearrow", "dislikes", "all"}, "all");
            var item = player.current_item;
            if (!player.loaded || item == null) throw new McpError.FAILED ("Wait for media to load. Check now_playing.");
            string entry = player.queue (player.mode).current;
            var service = player.community;
            bool eligible = player.mode == "video" && item.kind == "video" && !item.live && !item.unavailable;
            var result = new Json.Object ();
            result.set_string_member ("entry_id", entry);
            var original = describe (item, player.mode);
            if (item.canonical_thumbnail_uri != null) original.set_string_member ("thumbnail", item.canonical_thumbnail_uri);
            result.set_object_member ("original", original);
            VideoBranding? branding = null;
            VoteCounts? votes = null;
            bool titles = service.dearrow_titles, thumbnails = service.dearrow_thumbnails;
            if (eligible && (source == "dearrow" || source == "all") && (titles || thumbnails)) {
                try { branding = yield service.branding (item.id, cancel, true); }
                catch (Error ignored) { cancel.set_error_if_cancelled (); }
            }
            if (eligible && (source == "dislikes" || source == "all") && service.dislikes && player.current_item == item) {
                try { votes = yield service.vote_counts (item.id, cancel); }
                catch (Error ignored) { cancel.set_error_if_cancelled (); }
            }
            cancel.set_error_if_cancelled ();
            if (!player.loaded || player.current_item != item || entry != player.queue (player.mode).current)
                throw new McpError.FAILED ("Playback changed. Read now_playing and retry.");
            var replacement = new Json.Object ();
            if (branding != null) {
                if (titles && service.dearrow_titles && branding.title != null)
                    replacement.set_string_member ("title", branding.title);
                if (thumbnails && service.dearrow_thumbnails && branding.timestamp >= 0)
                    replacement.set_double_member ("thumbnail_seconds", branding.timestamp);
            }
            result.set_object_member ("dearrow", replacement);
            result.set_boolean_member ("dearrow_enabled", service.dearrow_titles || service.dearrow_thumbnails);
            result.set_boolean_member ("dislikes_enabled", service.dislikes);
            if (votes != null && service.dislikes) {
                result.set_int_member ("estimated_dislikes", votes.dislikes);
                if (votes.likes >= 0) result.set_int_member ("likes", votes.likes);
            }
            return result;
        }

        private async Json.Object control_playback (Json.Object args, Cancellable cancel) throws Error {
            string action = choice (args, "action", {"play", "pause", "stop", "next", "previous", "seek", "volume", "speed", "shuffle", "repeat", "start_radio", "stop_radio", "chapter", "subtitle", "quality", "highlight"});
            string mode = section (args, player.mode);
            MediaItem? seed = null;
            if (action == "start_radio") seed = yield media (required (args, "id"), "music", cancel);
            cancel.set_error_if_cancelled ();
            if (player.busy && action != "stop" && !(action == "pause" && player.preparing_switch))
                throw new McpError.FAILED ("The player is busy. Check now_playing and wait for the transition to finish.");
            if (args.has_member ("entry_id") && uuid (args, "entry_id") != player.queue (player.mode).current)
                throw new McpError.FAILED ("Playback changed. Refresh now_playing before controlling this item.");
            var queue = player.queue (mode);
            switch (action) {
                case "play":
                    if (mode != player.mode && queue.tracks.length > 0) yield player.play_queue (mode);
                    else if (mode == player.mode && transport.can_play) yield transport.play ();
                    else throw new McpError.FAILED ("This queue is empty. Add something to play first.");
                    break;
                case "chapter":
                    int chapter = integer (args, "index", -1, 0, 199);
                    var available = chapters ();
                    if (!transport.can_seek || available == null || chapter < 0 || chapter >= available.get_length ())
                        throw new McpError.INVALID ("Choose a seekable chapter index from playback_details.");
                    player.seek (available.get_object_element (chapter).get_double_member ("start_seconds"));
                    break;
                case "subtitle":
                    int index = integer (args, "index", -1, 0, int.MAX);
                    if (!player.loaded || index < 0 || index >= player.subtitle_labels.length)
                        throw new McpError.INVALID ("Choose a subtitle index from playback_details or 0 for off.");
                    player.subtitle ((uint) index);
                    break;
                case "quality":
                    int quality = integer (args, "height", -1, 0, 4320);
                    if (!(quality in PlaybackCoordinator.VIDEO_HEIGHTS))
                        throw new McpError.INVALID ("Choose a supported height, or 0 for automatic quality.");
                    yield player.configure_video_quality (quality);
                    if (quality != player.video_height) throw new McpError.FAILED ("Could not save the video quality.");
                    break;
                case "highlight":
                    if (!transport.can_seek || !player.playback_ready || player.highlight_position < 0)
                        throw new McpError.FAILED ("No seekable highlight. Check SponsorBlock preferences and playback_details.");
                    player.jump_highlight ();
                    break;
                case "pause": transport.pause (); break;
                case "stop": yield transport.stop (); break;
                case "next":
                    if (!transport.can_go_next) throw new McpError.FAILED ("No next item. Add a track to this queue.");
                    yield transport.next ();
                    break;
                case "previous":
                    if (!transport.can_go_previous) throw new McpError.FAILED ("No previous item in this queue.");
                    yield transport.previous ();
                    break;
                case "seek":
                    if (!transport.can_seek) throw new McpError.FAILED ("Seeking is unavailable for the current item.");
                    player.seek (number (args, "seconds", double.MAX));
                    break;
                case "volume": transport.volume = number (args, "volume", 1); break;
                case "speed":
                    double speed = number (args, "speed", transport.maximum_rate);
                    if (speed < transport.minimum_rate) throw new McpError.INVALID ("Playback speed must be between 0.25 and 2.");
                    transport.rate = speed;
                    break;
                case "shuffle": yield player.options (mode, boolean (args, "enabled"), queue.repeat_mode); break;
                case "repeat": yield player.options (mode, queue.shuffle, choice (args, "repeat", {"off", "one", "all"})); break;
                case "start_radio": yield player.start_radio (seed); break;
                case "stop_radio": player.stop_radio (); break;
            }
            return now_playing ();
        }

        internal Json.Object list_queue (Json.Object args) throws Error {
            string mode = section (args, player.mode);
            int offset = page_offset (args), limit = page_limit (args);
            var queue = player.queue (mode);
            var items = new Json.Array ();
            for (int i = offset; i < page_end (offset, limit, queue.tracks.length); i++) {
                var track = queue.tracks[i];
                var item = describe (track.item, mode);
                item.set_string_member ("entry_id", track.entry.id);
                item.set_boolean_member ("suggested", track.suggested);
                items.add_object_element (item);
            }
            var result = page (items, offset, limit, queue.tracks.length);
            result.set_string_member ("mode", mode);
            result.set_boolean_member ("shuffle", queue.shuffle);
            result.set_string_member ("repeat", queue.repeat_mode);
            if (queue.current == null) result.set_null_member ("current_entry_id");
            else result.set_string_member ("current_entry_id", queue.current);
            return result;
        }

        private async Json.Object edit_queue (Json.Object args, Cancellable cancel) throws Error {
            string mode = section (args, player.mode);
            string action = choice (args, "action", {"append", "next", "play", "select", "remove", "move_up", "move_down"});
            var queue = player.queue (mode);
            if (action in new string[] {"append", "next", "play"}) {
                var item = yield media (required (args, "id"), mode, cancel);
                cancel.set_error_if_cancelled ();
                queue = player.queue (mode);
                if (player.busy || queue.tracks.length >= Storage.QueueSnapshot.MAX_ENTRIES) throw new McpError.FAILED ("The queue is busy or full.");
                var existing = new GenericSet<string> (str_hash, str_equal);
                foreach (var track in queue.tracks) if (track.item.id == item.id) existing.add (track.entry.id);
                if (action == "next") yield player.enqueue_next (item, mode);
                else yield player.add (item, mode, action == "play");
                bool added = false;
                foreach (var track in queue.tracks) {
                    if (track.item.id == item.id && !existing.contains (track.entry.id)) { added = true; break; }
                }
                if (!added) throw new McpError.FAILED ("Anthology could not update the queue.");
            } else {
                string entry = uuid (args, "entry_id");
                int index = queue.entry_index (entry);
                if (index < 0) throw new McpError.INVALID ("Queue entry was not found.");
                if (player.busy) throw new McpError.FAILED ("The player is busy.");
                if (action == "select") yield player.select (mode, index);
                else {
                    int target = index + (action == "move_up" ? -1 : 1);
                    bool remove = action == "remove";
                    if (!remove && (target < 0 || target >= queue.tracks.length))
                        throw new McpError.INVALID ("The queue entry is already at the end of that direction.");
                    yield player.edit (mode, index, target - index, remove);
                    if (queue.entry_index (entry) != (remove ? -1 : target))
                        throw new McpError.FAILED ("Anthology could not update the queue.");
                }
            }
            if (action == "play" || action == "select") return now_playing ();
            return success ();
        }

        private async Json.Object library_page (Json.Object args, Cancellable cancel) throws Error {
            string category = choice (args, "category", {"playlists", "playlist", "likes", "history", "follows"});
            string mode = section (args, "video");
            int limit = page_limit (args), offset = page_offset (args);
            string id = category == "playlist" ? uuid (args, "playlist_id") : "";
            if (id == "" && args.has_member ("cursor"))
                throw new McpError.INVALID ("Library cursors are available for playlist entries.");
            string scope = "playlist:" + id;
            var cursor = read_cursor (args, scope);
            int? ordinal = null;
            if (cursor != null) {
                offset = page_offset (cursor);
                ordinal = integer (cursor, "ordinal", 0, 0, 100000);
            }
            Json.Object? result = null;
            yield saved.library.run_read ((r) => {
                result = library_snapshot (r, category, mode, limit, offset, id, ordinal);
            }, cancel, "library-page");
            return result;
        }

        private static Json.Object library_snapshot (Storage.Repositories r, string category, string mode, int limit,
                                                     int offset, string id = "", int? ordinal = null) throws Error {
            var items = new Json.Array ();
            Json.Object? playlist = null;
            int next_ordinal = -1;
            switch (category) {
                case "playlists":
                    foreach (var value in r.playlists.page (mode, "", "recent", limit + 1, offset))
                        items.add_object_element (describe_playlist (value));
                    break;
                case "playlist":
                    var value = r.playlists.get_playlist (id);
                    playlist = describe_playlist (value);
                    foreach (var entry in r.playlists.entry_page (id, limit + 1, ordinal == null ? offset : 0, ordinal)) {
                        if (items.get_length () == limit) { next_ordinal = entry.ordinal; break; }
                        var item = entry.media_id == null ? new Json.Object () :
                            describe_saved (r, r.catalog.get_media (entry.media_id), value.mode);
                        if (!item.has_member ("title")) item.set_string_member ("title", entry.title);
                        item.set_string_member ("entry_id", entry.id);
                        item.set_boolean_member ("unavailable", entry.unavailable);
                        items.add_object_element (item);
                    }
                    break;
                case "likes":
                    foreach (var liked in r.catalog.library_page (mode, "likes", "", "recent", limit + 1, offset))
                        items.add_object_element (describe_saved (r, liked, mode));
                    break;
                case "history":
                    foreach (var history in r.activity.history (mode, limit + 1, offset)) {
                        var item = describe_saved (r, r.catalog.get_media (history.media_id), mode);
                        item.set_int_member ("play_count", history.plays);
                        item.set_int_member ("last_played_unix_seconds", history.played_at / 1000000);
                        items.add_object_element (item);
                    }
                    break;
                case "follows":
                    foreach (var creator in r.catalog.follows (mode == "music" ? "artist" : "channel", limit + 1, offset)) {
                        items.add_object_element (describe (new MediaItem (creator.service_id, creator.kind, creator.name), mode));
                    }
                    break;
            }
            int count = (int) items.get_length ();
            if (count > limit) items.remove_element (limit);
            var result = page (items, offset, limit, offset + count + (next_ordinal >= 0 ? 1 : 0));
            if (next_ordinal >= 0) {
                var position = new Json.Object ();
                position.set_string_member ("scope", "playlist:" + id);
                position.set_int_member ("ordinal", next_ordinal);
                position.set_int_member ("offset", offset + limit);
                result.set_string_member ("next_cursor", encode_cursor (position));
            }
            if (playlist != null) result.set_object_member ("playlist", playlist);
            return result;
        }

        private async Json.Object search_library (Json.Object args, Cancellable cancel) throws Error {
            string mode = section (args, player.mode), query = search_query (args);
            string category = choice (args, "category", {"all", "likes", "history", "playlists", "downloads"}, "all");
            int limit = page_limit (args), offset = page_offset (args);
            var items = new Json.Array ();
            bool more = false;
            bool history = allowed (McpServer.HISTORY), jobs = allowed (McpServer.DOWNLOADS);
            yield saved.library.run_read ((r) => {
                var hits = r.search.library_items (mode, category, query, limit + 1, offset, history, jobs);
                more = hits.length > limit;
                for (int i = 0; i < int.min (hits.length, limit); i++) {
                    var hit = hits[i];
                    var row = hit.sources == "playlists" ? describe_playlist (r.playlists.get_playlist (hit.id)) :
                        describe_saved (r, r.catalog.get_media (hit.id), mode);
                    var sources = new Json.Array ();
                    foreach (string source in hit.sources.split (",")) sources.add_string_element (source);
                    row.set_array_member ("sources", sources);
                    if (hit.sources == "playlists") row.set_string_member ("kind", "playlist");
                    items.add_object_element (row);
                }
            }, cancel, "library-search");
            return page (items, offset, limit, offset + (int) items.get_length () + (more ? 1 : 0));
        }

        private async Json.Object edit_queue_bulk (Json.Object args, Cancellable cancel) throws Error {
            string mode = choice (args, "mode", {"video", "music"});
            string request_id = uuid (args, "request_id"), fingerprint;
            var ids = batch_ids (args, mode);
            fingerprint = batch_fingerprint ("queue", mode, "", ids);
            MediaItem[] items = recent_batch (ids, mode);
            var entries = yield player.add_collection_checked (items, mode, request_id, fingerprint, cancel,
                (r) => { hydrate_batch (r, items, ids, mode); return items; });
            return batch_result (entries);
        }

        private async Json.Object edit_playlist_bulk (Json.Object args, Cancellable cancel) throws Error {
            string action = choice (args, "action", {"append", "create"}, "append");
            string target = action == "append" ? uuid (args, "playlist_id") : required (args, "title").strip ();
            if (target == "") throw new McpError.INVALID ("Playlist title cannot be empty.");
            string request_id = uuid (args, "request_id");
            string mode = section (args, "music");
            var ids = batch_ids (args, mode);
            string fingerprint = batch_fingerprint ("playlist:" + action, action == "create" ? mode : "", target, ids);
            MediaItem[] video = recent_batch (ids, "video");
            MediaItem[] music = recent_batch (ids, "music");
            Json.Object? result = null;
            bool changed = false;
            bool manage_downloads = allowed (McpServer.DOWNLOADS);
            yield saved.library.run ((r) => {
                string? receipt = r.mcp.receipt (request_id, fingerprint);
                if (receipt != null) { result = Json.from_string (receipt).dup_object (); return; }
                var playlist = action == "create" ? r.playlists.create (target, mode) : r.playlists.get_playlist (target);
                if (playlist.is_mirror) throw new Storage.StorageError.READ_ONLY ("Service playlists are read-only");
                if (action == "append") require_playlist_access (r, playlist.id, manage_downloads);
                var items = playlist.mode == "music" ? music : video;
                hydrate_batch (r, items, ids, playlist.mode);
                string[] media_ids = new string[items.length];
                for (int i = 0; i < items.length; i++)
                    media_ids[i] = LibraryService.save_item (r, items[i], playlist.mode).id;
                result = batch_result (r.playlists.append_many (playlist.id, media_ids));
                result.set_object_member ("playlist", describe_playlist (r.playlists.get_playlist (playlist.id)));
                r.mcp.save_receipt (request_id, fingerprint, McpSession.encode (result));
                changed = true;
            }, cancel);
            if (changed) saved.changed ();
            return result;
        }

        private static string[] batch_ids (Json.Object args, string mode) throws Error {
            var node = args.get_member ("ids");
            if (node == null || node.get_node_type () != Json.NodeType.ARRAY ||
                node.get_array ().get_length () < 1 || node.get_array ().get_length () > 50)
                throw new McpError.INVALID ("Provide between 1 and 50 media IDs.");
            string[] ids = {};
            foreach (var value in node.get_array ().get_elements ()) {
                if (value.get_node_type () != Json.NodeType.VALUE || value.get_value_type () != typeof (string))
                    throw new McpError.INVALID ("Each media ID must be a string.");
                ids += public_id (value.get_string (), mode == "music" ? "song" : "video", mode);
            }
            return ids;
        }

        private static string batch_fingerprint (string operation, string mode, string target, string[] ids) {
            return Checksum.compute_for_string (ChecksumType.SHA256,
                operation + "\n" + mode + "\n" + string.joinv (",", ids) + "\n" + target);
        }

        private static Json.Object batch_result (string[] ids) {
            var entries = new Json.Array ();
            foreach (string id in ids) entries.add_string_element (id);
            var result = success ();
            result.set_array_member ("entry_ids", entries);
            return result;
        }

        private MediaItem[] recent_batch (string[] ids, string mode) {
            var items = new MediaItem[ids.length];
            for (int i = 0; i < ids.length; i++) items[i] = recent_media (ids[i], mode);
            return items;
        }

        private static void hydrate_batch (Storage.Repositories r, MediaItem[] items, string[] ids, string mode) throws Error {
            for (int i = 0; i < ids.length; i++) {
                if (items[i] == null) items[i] = stored_media (r, ids[i], mode) ?? placeholder_media (ids[i], mode);
                if (!items[i].playable) throw new McpError.INVALID ("The batch contains an unavailable item.");
            }
        }

        private async Json.Object edit_playlist (Json.Object args, Cancellable cancel) throws Error {
            string action = choice (args, "action", {"create", "save", "rename", "append", "remove", "move_up", "move_down", "refresh", "play", "shuffle_play", "enqueue", "delete"});
            string id = action in new string[] {"create", "save"} ? "" : uuid (args, "playlist_id");
            bool manage_downloads = allowed (McpServer.DOWNLOADS);
            if (action == "delete") {
                if (manage_downloads) yield downloads.delete_playlist (id, true, cancel);
                else yield saved.library.run ((r) => {
                    require_playlist_access (r, id, false);
                    r.playlists.delete_playlist (id);
                }, cancel);
                saved.changed ();
                return success ();
            }
            if (action == "refresh") {
                if (!manage_downloads)
                    yield saved.library.run_read ((r) => { require_playlist_access (r, id, false); }, cancel);
                cancel.set_error_if_cancelled ();
                yield saved.refresh_playlist (id, true, cancel);
                return success ();
            }
            string? title = action == "create" || action == "rename" ? required (args, "title").strip () : null;
            if (title == "") throw new McpError.INVALID ("Playlist title cannot be empty.");
            string? upstream = action == "save" ? LibraryService.playlist_id (required (args, "id")) : null;
            MediaItem? addition = null;
            string mode = section (args, "video");
            if (action == "append") {
                yield saved.library.run ((r) => { mode = r.playlists.get_playlist (id).mode; }, cancel);
                addition = yield media (required (args, "id"), mode, cancel);
            }
            string entry = action in new string[] {"remove", "move_up", "move_down"} ? uuid (args, "entry_id") : "";
            bool play = action in new string[] {"play", "shuffle_play", "enqueue"};
            MediaItem[] tracks = {};
            Storage.Playlist? playlist = null;
            yield saved.library.run ((r) => {
                if (action == "create" || action == "save") {
                    playlist = r.playlists.create (title ?? _("YouTube playlist"), mode, upstream);
                    if (action == "save") require_playlist_access (r, playlist.id, manage_downloads);
                    return;
                }
                playlist = r.playlists.get_playlist (id);
                if (action == "append" || action == "remove") require_playlist_access (r, id, manage_downloads);
                if (play) {
                    foreach (var value in r.playlists.entries (id)) {
                        if (value.unavailable || value.media_id == null) continue;
                        var item = LibraryService.load_item (r, r.catalog.get_media (value.media_id), playlist.mode);
                        if (item.playable) tracks += item;
                    }
                } else if (action == "rename") {
                    r.playlists.rename (id, title);
                    playlist = r.playlists.get_playlist (id);
                } else if (action == "append") {
                    r.playlists.append (id, LibraryService.save_item (r, addition, playlist.mode).id);
                } else if (action == "remove") r.playlists.remove_entry (id, entry);
                else r.playlists.move_adjacent (id, entry, action == "move_up" ? -1 : 1);
            }, cancel);
            cancel.set_error_if_cancelled ();
            if (play) {
                if (tracks.length == 0) throw new McpError.FAILED ("The playlist has no playable items.");
                if (player.busy) throw new McpError.FAILED ("The player is busy.");
                var queue = player.queue (playlist.mode);
                uint64 revision = queue.display_revision;
                if (action == "enqueue") yield player.add_collection (tracks, playlist.mode);
                else yield player.play_collection (tracks, playlist.mode, action == "shuffle_play");
                if (queue == player.queue (playlist.mode) && queue.display_revision == revision)
                    throw new McpError.FAILED ("Anthology could not queue the playlist.");
            } else {
                saved.changed ();
                if (action == "save") saved.refresh_playlist.begin (playlist.id);
            }
            var result = success ();
            result.set_object_member ("playlist", describe_playlist (playlist));
            return result;
        }

        private static void require_playlist_access (Storage.Repositories r, string id, bool manage_downloads) throws Error {
            if (!manage_downloads && r.downloads.has_playlist_downloads (id))
                throw new McpError.FAILED ("Access denied. Editing this playlist also requires Manage Downloads.");
        }

        private async Json.Object set_like (Json.Object args, Cancellable cancel) throws Error {
            string mode = section (args, "video");
            bool enabled = boolean (args, "enabled");
            var item = yield media (required (args, "id"), mode, cancel);
            cancel.set_error_if_cancelled ();
            yield saved.set_media_liked (item, mode, enabled, cancel);
            return success ();
        }

        private async Json.Object music_feedback (Json.Object args, Cancellable cancel) throws Error {
            string action = choice (args, "action", {"less_like_this", "hide_artist"});
            bool enabled = !args.has_member ("enabled") || boolean (args, "enabled");
            bool artist = action == "hide_artist";
            string? id = optional (args, "id");
            if (id == null && !artist) id = player.mode == "music" ? player.current_item?.id : null;
            if (id == null) throw new McpError.INVALID ("Provide the artist or track ID to update.");
            id = public_id (id, artist ? "artist" : "song", "music");
            var known = artist ? recent.lookup ("music:artist:" + id) : recent_media (id, "music");
            if (!artist && known == null && player.mode == "music" && player.current_item?.id == id)
                known = player.current_item;
            yield saved.library.run_browsing ((r) => {
                if (artist) {
                    var existing = r.catalog.creator_by_service (id, "artist");
                    if (existing == null && enabled) existing = r.catalog.save_creator (id, "artist", known?.title ?? id);
                    if (existing != null) r.activity.hide_creator (existing.id, "music", enabled);
                } else {
                    var existing = r.catalog.find_media (id);
                    if (existing == null && enabled)
                        existing = LibraryService.save_item (r, known ?? placeholder_media (id, "music"), "music");
                    if (existing != null) r.activity.dismiss_media (existing.id, "music", enabled);
                }
            }, cancel);
            if (player.recommendations != null) player.recommendations.changed ();
            return success ();
        }

        private async Json.Object set_follow (Json.Object args, Cancellable cancel) throws Error {
            string mode = section (args, "video");
            string kind = mode == "music" ? "artist" : "channel";
            string id = public_id (required (args, "id"), kind, mode);
            bool enabled = boolean (args, "enabled");
            var creator = recent.lookup (mode + ":" + kind + ":" + id);
            if (creator == null) {
                yield saved.library.run ((r) => {
                    foreach (var followed in r.catalog.follows (kind))
                        if (followed.service_id == id) creator = new MediaItem (id, kind, followed.name);
                }, cancel);
            }
            if (creator == null) {
                if (!enabled) return success ();
                var result = yield provider.request (mode, kind == "artist" ? "artist" : "channel_profile", id, cancel);
                string title = McpSession.string_member (result, "title") ?? id;
                creator = new MediaItem (id, kind, title);
            }
            cancel.set_error_if_cancelled ();
            yield saved.set_creator_followed (creator, enabled, cancel);
            return success ();
        }

        private async Json.Object edit_watch_state (Json.Object args, Cancellable cancel) throws Error {
            string mode = section (args, "video");
            string action = choice (args, "action", {"watched", "unwatched", "reset"});
            var item = yield media (required (args, "id"), mode, cancel);
            cancel.set_error_if_cancelled ();
            if (player.busy) throw new McpError.FAILED ("The player is busy.");
            if (item.kind != "video" || item.live) throw new McpError.INVALID ("Watch state is available for finished videos.");
            if (!(yield player.edit_watch_state (item, mode, action, cancel)))
                throw new McpError.FAILED ("Anthology could not update watch status.");
            return success ();
        }

        private async Json.Object list_downloads (Json.Object args, Cancellable cancel) throws Error {
            int offset = page_offset (args), limit = page_limit (args);
            var items = new Json.Array ();
            Storage.DownloadListEntry[] rows = {};
            yield saved.library.run_read ((r) => {
                rows = r.downloads.page (limit + 1, null, Storage.DownloadFilter.ALL, offset);
            }, cancel, "downloads-list");
            for (int i = 0; i < int.min (limit, rows.length); i++) {
                var row = rows[i];
                var item = new Json.Object ();
                item.set_string_member ("job_id", row.job.id);
                item.set_string_member ("title", row.title);
                item.set_string_member ("state", row.job.state);
                item.set_string_member ("variant", row.job.variant);
                item.set_int_member ("quality", row.job.quality);
                item.set_int_member ("downloaded_bytes", row.job.downloaded_bytes);
                item.set_int_member ("total_bytes", row.job.total_bytes);
                items.add_object_element (item);
            }
            return page (items, offset, limit, offset + rows.length);
        }

        private async Json.Object edit_downloads (Json.Object args, Cancellable cancel) throws Error {
            string action = choice (args, "action", {"add", "add_playlist", "cancel", "retry", "remove", "remove_playlist"});
            if (action == "add" || action == "add_playlist") {
                string mode = section (args, "video");
                string variant = choice (args, "variant", {"audio", "video"}, mode == "music" ? "audio" : "video");
                int quality = variant == "audio" ? 0 : integer (args, "quality", downloads.height, 144, 4320);
                if (variant == "video" && !(quality in PlaybackCoordinator.VIDEO_HEIGHTS))
                    throw new McpError.INVALID ("Choose a supported video quality in pixels.");
                if (action == "add_playlist") yield downloads.playlist (uuid (args, "playlist_id"), variant, quality, downloads.directory, cancel);
                else {
                    var item = yield media (required (args, "id"), mode, cancel);
                    cancel.set_error_if_cancelled ();
                    yield downloads.add (item, mode, variant, quality, downloads.directory, cancel);
                }
            } else if (action == "remove_playlist") yield downloads.remove_playlist_downloads (uuid (args, "playlist_id"), cancel);
            else {
                string id = uuid (args, "job_id");
                if (action == "cancel") yield downloads.cancel_job (id, cancel);
                else if (action == "retry") yield downloads.retry (id, cancel);
                else yield downloads.release (id, cancel);
            }
            return success ();
        }

        private static Json.Object describe_saved (Storage.Repositories r, Storage.Media media, string mode) throws Error {
            string? byline = mode == "music" ? media.music_byline : media.video_byline;
            var item = byline == null || byline == "" ? LibraryService.load_item (r, media, mode) :
                new MediaItem.from_media (media, mode);
            return describe (item, mode);
        }

        internal static Json.Object describe (MediaItem item, string mode) {
            var value = new Json.Object ();
            value.set_string_member ("id", item.id);
            value.set_string_member ("kind", item.kind);
            value.set_string_member ("title", item.title);
            value.set_string_member ("byline", item.byline);
            value.set_boolean_member ("playable", item.playable);
            if (item.duration != null) value.set_double_member ("duration_seconds", nonnegative (item.duration));
            try { value.set_string_member ("url", LinkTarget.public_url (item.id, item.kind, mode)); } catch (LinkError e) {}
            return value;
        }

        private static Json.Object describe_playlist (Storage.Playlist playlist) {
            var result = new Json.Object ();
            result.set_string_member ("id", playlist.id);
            result.set_string_member ("title", playlist.title);
            result.set_string_member ("mode", playlist.mode);
            result.set_boolean_member ("mirrored", playlist.is_mirror);
            result.set_string_member ("refresh_state", playlist.refresh_state);
            if (playlist.service_id != null) result.set_string_member ("youtube_id", playlist.service_id);
            return result;
        }

        private static Json.Object success () {
            var result = new Json.Object ();
            result.set_boolean_member ("ok", true);
            return result;
        }

        private static int page_end (int offset, int limit, int count) { return int.min (offset + limit, count); }

        private static Json.Object? read_cursor (Json.Object args, string scope, int limit = 9000) throws McpError {
            string? cursor = optional (args, "cursor", limit);
            if (cursor == null) return null;
            if (args.has_member ("offset") || args.has_member ("continuation"))
                throw new McpError.INVALID ("Pass cursor without offset or continuation.");
            try {
                var decoded = Base64.decode (cursor);
                if (decoded.length == 0 || Base64.encode (decoded) != cursor)
                    throw new McpError.INVALID ("Invalid cursor encoding.");
                var parser = new Json.Parser ();
                parser.load_from_data ((string) decoded, decoded.length);
                var node = parser.get_root ();
                if (node == null || node.get_node_type () != Json.NodeType.OBJECT ||
                    McpSession.string_member (node.get_object (), "scope") != scope)
                    throw new McpError.INVALID ("Cursor does not match the requested page.");
                return node.dup_object ();
            } catch (Error e) { throw new McpError.INVALID ("Invalid cursor for this request."); }
        }

        private static string encode_cursor (Json.Object position) {
            return Base64.encode (McpSession.encode (position).data);
        }

        private static Json.Object page (Json.Array items, int offset, int limit, int count) {
            var result = new Json.Object ();
            result.set_array_member ("items", items);
            if (offset + limit < count) result.set_int_member ("next_offset", offset + limit);
            return result;
        }

        internal static int page_limit (Json.Object args) throws McpError { return integer (args, "limit", 20, 1, MAX_ITEMS); }
        internal static int page_offset (Json.Object args) throws McpError { return integer (args, "offset", 0, 0, 1000000); }

        internal static string? optional (Json.Object args, string name, int max_bytes = 1024) throws McpError {
            if (!args.has_member (name)) return null;
            string? value = McpSession.string_member (args, name);
            if (value == null || value == "" || value.length > max_bytes || !value.validate ())
                throw new McpError.INVALID ("Invalid value for " + name + ".");
            return value;
        }

        internal static string required (Json.Object args, string name) throws McpError {
            string? value = optional (args, name);
            if (value == null) throw new McpError.INVALID ("Missing " + name + ".");
            return value;
        }

        internal static string search_query (Json.Object args) throws McpError {
            string query = required (args, "query").strip ();
            if (!Storage.SearchRepository.valid_query (query))
                throw new McpError.INVALID ("Enter a search query of up to 256 characters.");
            return query;
        }

        private static string choice (Json.Object args, string name, string[] choices, string? fallback = null) throws McpError {
            string? value = optional (args, name) ?? fallback;
            if (value == null || !(value in choices)) throw new McpError.INVALID ("Invalid " + name + ". Choose " + string.joinv (", ", choices) + ".");
            return value;
        }

        internal static string section (Json.Object args, string fallback) throws McpError {
            return choice (args, "mode", {"video", "music"}, fallback);
        }

        private static int integer (Json.Object args, string name, int fallback, int min, int max) throws McpError {
            var value = args.get_member (name);
            if (value == null) return fallback;
            if (value.get_value_type () != typeof (int64) || value.get_int () < min || value.get_int () > max)
                throw new McpError.INVALID ("Invalid integer for " + name + ".");
            return (int) value.get_int ();
        }

        internal static double number (Json.Object args, string name, double max) throws McpError {
            var value = args.get_member (name);
            if (value == null || !(value.get_value_type () == typeof (int64) || value.get_value_type () == typeof (double)))
                throw new McpError.INVALID ("Expected a number for " + name + ".");
            double result = value.get_double ();
            if (!result.is_finite () || result < 0 || result > max) throw new McpError.INVALID ("Out of range: " + name + ".");
            return result;
        }

        internal static bool boolean (Json.Object args, string name) throws McpError {
            var value = args.get_member (name);
            if (value == null || value.get_value_type () != typeof (bool))
                throw new McpError.INVALID ("Expected a boolean for " + name + ".");
            return value.get_boolean ();
        }

        private static double nonnegative (double value) { return value.is_finite () ? double.max (0, value) : 0; }

        private static string uuid (Json.Object args, string name) throws McpError {
            string value = required (args, name);
            if (!Uuid.string_is_valid (value)) throw new McpError.INVALID ("Invalid " + name + ".");
            return value;
        }

        internal static string public_id (string id, string kind, string mode) throws McpError {
            try { LinkTarget.public_url (id, kind, mode); }
            catch (LinkError e) { throw new McpError.INVALID ("Expected a public YouTube or YouTube Music ID."); }
            return id;
        }

        private const string SCHEMAS = """
[
  {
    "name": "search",
    "description": "Search public YouTube or YouTube Music without adding to search history. Use play_personalized for requests to play a genre or mood.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "query": {"type":"string","description":"Search text.","minLength":1,"maxLength":256},
        "mode": {"type":"string","description":"YouTube (video) or YouTube Music (music).","enum":["video","music"]},
        "filter": {"type":"string","description":"Video filters: all, video, channel, playlist. Music filters: songs, artists, albums, playlists, videos."},
        "limit": {"type":"integer","description":"Number of results. Defaults to 20.","minimum":1,"maximum":50},
        "cursor": {"type":"string","description":"Opaque next_cursor from the previous result. Use it by itself with the same query, mode and filter. Only Music cursors may exceed 9000 characters.","maxLength":940000},
        "offset": {"type":"integer","description":"Legacy pagination offset from next_offset.","minimum":0,"maximum":1000000},
        "continuation": {"type":"string","description":"Provider continuation from the previous page. Start the new provider page at offset zero. Only Music continuations may exceed 4096 characters.","maxLength":700000}
      },
      "required": ["query"]
    },
    "annotations": {"readOnlyHint":true,"openWorldHint":true}
  },
  {
    "name": "browse",
    "description": "Browse a public album, playlist, creator, or related media by its YouTube ID.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "mode": {"type":"string","description":"YouTube (video) or YouTube Music (music).","enum":["video","music"]},
        "kind": {"type":"string","description":"Kind of public item. Use music mode for artists and albums.","enum":["video","song","album","playlist","channel","artist"]},
        "id": {"type":"string","description":"Public ID from search results."},
        "limit": {"type":"integer","description":"Number of results. Defaults to 20.","minimum":1,"maximum":50},
        "cursor": {"type":"string","description":"Opaque next_cursor from the previous result. Use it by itself with the same target and mode. Only Music playlist cursors may exceed 9000 characters.","maxLength":940000},
        "offset": {"type":"integer","description":"Legacy pagination offset from next_offset.","minimum":0,"maximum":1000000},
        "continuation": {"type":"string","description":"Provider continuation from the previous page. Start the new provider page at offset zero. Only Music playlist continuations may exceed 4096 characters.","maxLength":700000}
      },
      "required": ["kind","id"]
    },
    "annotations": {"readOnlyHint":true,"openWorldHint":true}
  },
  {
    "name": "play_personalized",
    "description": "Start music for a genre, mood, or taste request. Anthology chooses a familiar relevant track locally when possible, then fills radio in the background. If status is needs_seed, ask the listener for an artist or track and pass a song ID as seed_id.",
    "inputSchema": {
      "type":"object",
      "properties": {
        "query":{"type":"string","description":"Genre, style or artist, such as French rap.","minLength":1,"maxLength":256},
        "seed_id":{"type":"string","description":"An explicit YouTube Music song ID given or approved by the listener.","pattern":"^[A-Za-z0-9_-]{11}$"}
      },
      "anyOf":[{"required":["query"]},{"required":["seed_id"]}]
    },
    "annotations":{"readOnlyHint":false,"destructiveHint":true,"idempotentHint":false,"openWorldHint":true}
  },
  {
    "name":"recommend_music",
    "description":"Find locally ranked songs related to a taste-matched genre or an explicit song. Returns reasons and respects hidden tracks and artists.",
    "inputSchema":{
      "type":"object",
      "properties":{
        "query":{"type":"string","minLength":1,"maxLength":256},
        "seed_id":{"type":"string","pattern":"^[A-Za-z0-9_-]{11}$"},
        "exclude_queue":{"type":"boolean","default":true},
        "exclude_recent":{"type":"boolean","description":"Exclude tracks played in the last seven days if history is enabled.","default":false},
        "limit":{"type":"integer","minimum":1,"maximum":50,"default":20}
      },
      "anyOf":[{"required":["query"]},{"required":["seed_id"]}]
    },
    "annotations":{"readOnlyHint":true,"openWorldHint":true}
  },
  {
    "name":"music_feedback",
    "description":"Apply explicit taste feedback. less_like_this dismisses a song and lowers similar artist picks. hide_artist excludes a specific credited artist. Set enabled to false to undo.",
    "inputSchema":{
      "type":"object",
      "properties":{
        "action":{"type":"string","enum":["less_like_this","hide_artist"]},
        "id":{"type":"string","description":"Public artist or song ID. For less_like_this, defaults to the current Music track."},
        "enabled":{"type":"boolean","default":true}
      },
      "required":["action"]
    },
    "annotations":{"readOnlyHint":false,"destructiveHint":false,"idempotentHint":true,"openWorldHint":false}
  },
  {
    "name":"search_library",
    "description":"Search saved titles and artist credits across Anthology’s local playlists, playlist tracks, likes, history and downloads. Each track includes its matching sources.",
    "inputSchema":{
      "type":"object",
      "properties":{
        "query":{"type":"string","minLength":1,"maxLength":256},
        "mode":{"type":"string","enum":["video","music"]},
        "category":{"type":"string","enum":["all","likes","history","playlists","downloads"],"default":"all"},
        "limit":{"type":"integer","minimum":1,"maximum":50,"default":20},
        "offset":{"type":"integer","minimum":0,"maximum":1000000}
      },
      "required":["query"]
    },
    "annotations":{"readOnlyHint":true,"openWorldHint":false}
  },
  {
    "name":"edit_queue_bulk",
    "description":"Append ordered media IDs to the queue in one transaction and return occurrence IDs. Reuse the same request_id and arguments after a timeout.",
    "inputSchema":{
      "type":"object",
      "properties":{
        "ids":{"type":"array","minItems":1,"maxItems":50,"items":{"type":"string","pattern":"^[A-Za-z0-9_-]{11}$"}},
        "request_id":{"type":"string","format":"uuid"},
        "mode":{"type":"string","enum":["video","music"]}
      },
      "required":["ids","request_id","mode"]
    },
    "annotations":{"readOnlyHint":false,"destructiveHint":false,"idempotentHint":true,"openWorldHint":false}
  },
  {
    "name":"edit_playlist_bulk",
    "description":"Create a local playlist with ordered media IDs or append them to an existing local playlist in one transaction. Returns occurrence IDs. Reuse request_id after a timeout.",
    "inputSchema":{
      "type":"object",
      "properties":{
        "action":{"type":"string","enum":["create","append"]},
        "ids":{"type":"array","minItems":1,"maxItems":50,"items":{"type":"string","pattern":"^[A-Za-z0-9_-]{11}$"}},
        "request_id":{"type":"string","format":"uuid"},
        "playlist_id":{"type":"string","format":"uuid","description":"Existing local playlist for append."},
        "title":{"type":"string","description":"Title for create.","maxLength":1024},
        "mode":{"type":"string","enum":["video","music"],"default":"music","description":"Section for create. Append uses the existing playlist’s section."}
      },
      "required":["action","ids","request_id"],
      "oneOf":[{"properties":{"action":{"const":"create"}},"required":["title"]},
               {"properties":{"action":{"const":"append"}},"required":["playlist_id"]}]
    },
    "annotations":{"readOnlyHint":false,"destructiveHint":false,"idempotentHint":true,"openWorldHint":false}
  },
  {
    "name":"media_details",
    "description":"Get public video or song metadata and paged timestamped chapters for a YouTube URL or ID.",
    "inputSchema":{
      "type":"object",
      "properties":{
        "id_or_url":{"type":"string","maxLength":1024},
        "mode":{"type":"string","enum":["video","music"]},
        "include_description":{"type":"boolean","default":true},
        "limit":{"type":"integer","minimum":1,"maximum":50,"default":20},
        "offset":{"type":"integer","minimum":0,"maximum":1000000}
      },
      "required":["id_or_url"]
    },
    "annotations":{"readOnlyHint":true,"openWorldHint":true}
  },
  {
    "name": "playback_details",
    "description": "Read current chapters, subtitle tracks, SponsorBlock segments and highlights, or decoder statistics. Use the returned entry_id and index with control_playback.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "kind":{"type":"string","enum":["chapters","subtitles","segments","statistics"]},
        "offset":{"type":"integer","minimum":0,"maximum":1000000},
        "limit":{"type":"integer","minimum":1,"maximum":50,"default":20}
      },
      "required":["kind"]
    },
    "annotations":{"readOnlyHint":true,"openWorldHint":false}
  },
  {
    "name":"community_metadata",
    "description":"Read the current item's original metadata separately from optional DeArrow replacements and estimated dislikes. Only enabled services can receive requests.",
    "inputSchema":{"type":"object","properties":{"source":{"type":"string","enum":["original","dearrow","dislikes","all"],"default":"all"}}},
    "annotations":{"readOnlyHint":true,"openWorldHint":true}
  },
  {
    "name": "now_playing",
    "description": "Get the current item separately from pending playback, transport and recovery status, chapter, subtitles, quality, decoder statistics and upcoming queue entries.",
    "inputSchema": {
      "type": "object",
      "properties": {},
      "required": []
    },
    "annotations": {"readOnlyHint":true,"openWorldHint":false}
  },
  {
    "name": "control_playback",
    "description": "Play, pause, stop, skip, seek, set volume or speed, change queue shuffle/repeat, control Music radio, seek to a chapter or next highlight, select subtitles or change quality.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "action": {"type":"string","description":"Use mode to choose a queue for play, shuffle and repeat.","enum":["play","pause","stop","next","previous","seek","volume","speed","shuffle","repeat","start_radio","stop_radio","chapter","subtitle","quality","highlight"]},
        "entry_id":{"type":"string","description":"Optional current occurrence guard from now_playing or playback_details."},
        "index":{"type":"integer","minimum":0,"description":"For chapter or subtitle, use the index from playback_details. Subtitle 0 turns captions off."},
        "height":{"type":"integer","enum":[0,144,240,360,480,720,1080,1440,2160,4320],"description":"For quality, save this video height or 0 for automatic quality."},
        "mode": {"type":"string","description":"YouTube (video) or YouTube Music (music).","enum":["video","music"]},
        "seconds": {"type":"number","minimum":0,"description":"Target position for seek."},
        "volume": {"type":"number","minimum":0,"maximum":1,"description":"Volume for volume, from 0 (silent) to 1 (full)."},
        "speed": {"type":"number","minimum":0.25,"maximum":2,"description":"Playback rate for speed. Use 1 for normal speed."},
        "enabled": {"type":"boolean","description":"Shuffle state for shuffle."},
        "repeat": {"type":"string","description":"Repeat state for repeat.","enum":["off","one","all"]},
        "id": {"type":"string","description":"Public 11-character YouTube video ID, including YouTube Music tracks.","minLength":11,"maxLength":11}
      },
      "required": ["action"]
    },
    "annotations": {"readOnlyHint":false,"openWorldHint":true,"destructiveHint":false,"idempotentHint":false}
  },
  {
    "name": "list_queue",
    "description": "Read the video or music queue, including the selected entry and shuffle/repeat state.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "mode": {"type":"string","description":"YouTube (video) or YouTube Music (music).","enum":["video","music"]},
        "limit": {"type":"integer","description":"Number of results. Defaults to 20.","minimum":1,"maximum":50},
        "offset": {"type":"integer","description":"Pagination offset from next_offset.","minimum":0,"maximum":1000000}
      },
      "required": []
    },
    "annotations": {"readOnlyHint":true,"openWorldHint":false}
  },
  {
    "name": "edit_queue",
    "description": "Add, select, move or remove video or music queue entries. Playing a video by ID uses Anthology's normal single-video playback.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "action": {"type":"string","description":"Use id for append, next or play, and entry_id for all other actions.","enum":["append","next","play","select","remove","move_up","move_down"]},
        "mode": {"type":"string","description":"YouTube (video) or YouTube Music (music).","enum":["video","music"]},
        "id": {"type":"string","description":"Public 11-character YouTube video ID, including YouTube Music tracks.","minLength":11,"maxLength":11},
        "entry_id": {"type":"string","description":"Occurrence ID returned as entry_id."}
      },
      "required": ["action"]
    },
    "annotations": {"readOnlyHint":false,"openWorldHint":true,"destructiveHint":true,"idempotentHint":false}
  },
  {
    "name": "library",
    "description": "Read saved playlists and playlist items, likes, follows, and viewing or listening history.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "category": {"type":"string","description":"Use playlist with playlist_id to read one playlist.","enum":["playlists","playlist","likes","history","follows"]},
        "cursor": {"type":"string","description":"For playlist entries, pass next_cursor without offset to seek directly to the next page.","maxLength":9000},
        "mode": {"type":"string","description":"YouTube (video) or YouTube Music (music).","enum":["video","music"]},
        "playlist_id": {"type":"string","description":"Local playlist ID from the library tool."},
        "limit": {"type":"integer","description":"Number of results. Defaults to 20.","minimum":1,"maximum":50},
        "offset": {"type":"integer","description":"Pagination offset from next_offset.","minimum":0,"maximum":1000000}
      },
      "required": ["category"]
    },
    "annotations": {"readOnlyHint":true,"openWorldHint":false}
  },
  {
    "name": "edit_playlist",
    "description": "Create, rename, edit, play, enqueue, or delete a local playlist. Save or refresh a public YouTube playlist. Deleting a playlist keeps its downloads.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "action": {"type":"string","description":"Use title for create and rename, id for save and append, and entry_id for remove or move. Use playlist_id except for create and save.","enum":["create","save","rename","append","remove","move_up","move_down","refresh","play","shuffle_play","enqueue","delete"]},
        "mode": {"type":"string","description":"YouTube (video) or YouTube Music (music).","enum":["video","music"]},
        "playlist_id": {"type":"string","description":"Local playlist ID from the library tool."},
        "id": {"type":"string","description":"For save, a public YouTube playlist ID or URL. For append, a public video or song ID."},
        "title": {"type":"string","description":"Playlist name."},
        "entry_id": {"type":"string","description":"Occurrence ID returned as entry_id."}
      },
      "required": ["action"]
    },
    "annotations": {"readOnlyHint":false,"openWorldHint":true,"destructiveHint":true,"idempotentHint":false}
  },
  {
    "name": "set_like",
    "description": "Like or unlike a video or song in Anthology.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "mode": {"type":"string","description":"YouTube (video) or YouTube Music (music).","enum":["video","music"]},
        "id": {"type":"string","description":"Public 11-character YouTube video ID, including YouTube Music tracks.","minLength":11,"maxLength":11},
        "enabled": {"type":"boolean","description":"True to like. False to unlike."}
      },
      "required": ["id","enabled"]
    },
    "annotations": {"readOnlyHint":false,"openWorldHint":false,"destructiveHint":false,"idempotentHint":true}
  },
  {
    "name": "set_follow",
    "description": "Follow or unfollow a YouTube channel or YouTube Music artist in Anthology.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "mode": {"type":"string","description":"YouTube (video) or YouTube Music (music).","enum":["video","music"]},
        "id": {"type":"string","description":"Public channel or artist ID."},
        "enabled": {"type":"boolean","description":"True to follow. False to unfollow."}
      },
      "required": ["id","enabled"]
    },
    "annotations": {"readOnlyHint":false,"openWorldHint":true,"destructiveHint":false,"idempotentHint":true}
  },
  {
    "name": "edit_watch_state",
    "description": "Mark an item watched or unwatched, or reset its saved playback progress.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "mode": {"type":"string","description":"YouTube (video) or YouTube Music (music).","enum":["video","music"]},
        "id": {"type":"string","description":"Public 11-character YouTube video ID, including YouTube Music tracks.","minLength":11,"maxLength":11},
        "action": {"type":"string","description":"The watch-state change to apply.","enum":["watched","unwatched","reset"]}
      },
      "required": ["id","action"]
    },
    "annotations": {"readOnlyHint":false,"openWorldHint":false,"destructiveHint":true,"idempotentHint":true}
  },
  {
    "name": "list_downloads",
    "description": "Read Anthology's download jobs and progress.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "limit": {"type":"integer","description":"Number of results. Defaults to 20.","minimum":1,"maximum":50},
        "offset": {"type":"integer","description":"Pagination offset from next_offset.","minimum":0,"maximum":1000000}
      },
      "required": []
    },
    "annotations": {"readOnlyHint":true,"openWorldHint":false}
  },
  {
    "name": "edit_downloads",
    "description": "Start, cancel, retry, or remove downloads using Anthology's configured download folders. Remove can delete Anthology-owned files.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "action": {"type":"string","description":"Use id to add media, playlist_id for playlist actions, and job_id for cancel, retry and remove.","enum":["add","add_playlist","cancel","retry","remove","remove_playlist"]},
        "mode": {"type":"string","description":"YouTube (video) or YouTube Music (music).","enum":["video","music"]},
        "id": {"type":"string","description":"Public 11-character YouTube video ID, including YouTube Music tracks.","minLength":11,"maxLength":11},
        "playlist_id": {"type":"string","description":"Local playlist ID from the library tool."},
        "job_id": {"type":"string","description":"Job ID from list_downloads."},
        "variant": {"type":"string","description":"Defaults to audio for music and video otherwise.","enum":["audio","video"]},
        "quality": {"type":"integer","description":"Optional video download height in pixels.","minimum":144,"maximum":4320}
      },
      "required": ["action"]
    },
    "annotations": {"readOnlyHint":false,"openWorldHint":true,"destructiveHint":true,"idempotentHint":false}
  }
]
""";
    }
}
