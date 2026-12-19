namespace Anthology {
    internal class McpDiscovery : Object {
        private PlaybackCoordinator player;
        private Provider provider;
        private Storage.Library library;

        public McpDiscovery (PlaybackCoordinator player, Provider provider, Storage.Library library) {
            this.player = player; this.provider = provider; this.library = library;
        }

        public async Json.Object play (Json.Object args, Cancellable cancel) throws Error {
            var seed = yield choose_seed (args, cancel);
            if (seed == null) return needs_seed ();
            if (!(yield player.start_personalized_radio (seed.item, cancel)))
                throw new McpError.FAILED ("Could not start the selected track. Check playback status and try again.");
            var result = new Json.Object ();
            result.set_string_member ("status", "started");
            result.set_object_member ("item", describe_card (seed));
            return result;
        }

        public async Json.Object recommend (Json.Object args, Cancellable cancel) throws Error {
            int limit = McpTools.page_limit (args);
            bool exclude_recent = args.has_member ("exclude_recent") && McpTools.boolean (args, "exclude_recent");
            bool exclude_queue = !args.has_member ("exclude_queue") || McpTools.boolean (args, "exclude_queue");
            var seed = yield choose_seed (args, cancel);
            if (seed == null) return needs_seed ();
            string[] excluded = {seed.item.id};
            if (exclude_queue) foreach (var track in player.queue ("music").tracks) excluded += track.item.id;
            var cards = yield RecommendationService.personalized_related (library, provider, seed.item.id, excluded,
                limit, exclude_recent, cancel);
            var result = new Json.Object ();
            var items = new Json.Array ();
            foreach (var card in cards) items.add_object_element (describe_card (card));
            result.set_string_member ("status", "ok");
            result.set_object_member ("seed", describe_card (seed));
            result.set_array_member ("items", items);
            return result;
        }

        private async HomeCard? choose_seed (Json.Object args, Cancellable cancel) throws Error {
            string? id = McpTools.optional (args, "seed_id");
            if (id != null) {
                id = McpTools.public_id (id, "song", "music");
                MediaItem? item = null;
                yield library.run ((r) => { item = McpTools.stored_media (r, id, "music"); }, cancel);
                if (item != null && (!item.playable || item.live)) throw new McpError.INVALID ("Choose a finished music track.");
                if (item != null && item.kind == "song") return new HomeCard (item, "explicit_seed");
                return new HomeCard (McpTools.placeholder_media (id, "music"), "explicit_seed");
            }
            string query = McpTools.search_query (args);
            HomeCard? seed = null;
            var terms = music_terms (query);
            yield library.run ((r) => {
                bool use_history = !r.activity.history_paused ();
                int best_score = 0;
                foreach (var known in r.mcp.music_seeds (terms, use_history)) {
                    if ((known.music_kind ?? known.kind) != "song") continue;
                    var taste = r.mcp.music_taste (known.service_id, {}, use_history);
                    if (taste.blocked || taste.score () <= best_score) continue;
                    best_score = taste.score ();
                    seed = new HomeCard (LibraryService.load_item (r, known, "music"), taste.reason ());
                }
            }, cancel);
            if (seed != null) return seed;

            var options = new Json.Object ();
            options.set_string_member ("filter", "songs");
            var lookup = new Cancellable ();
            ulong handler = cancel.connect (() => { lookup.cancel (); });
            uint deadline = Timeout.add (4500, () => { lookup.cancel (); return Source.REMOVE; });
            try {
                var response = yield provider.request_page ("music", "music_search", query, options, lookup);
                var cards = yield RecommendationService.rank_music_page (library, response, "music_search",
                    {}, 1, false, true, lookup);
                return cards.length == 0 ? null : cards[0];
            } catch (IOError.CANCELLED e) {
                cancel.set_error_if_cancelled ();
                return null;
            } catch (HelperError e) {
                if (!(e is HelperError.NETWORK || e is HelperError.TIMEOUT || e is HelperError.UNAVAILABLE)) throw e;
                return null;
            } finally {
                var source = MainContext.default ().find_source_by_id (deadline);
                if (source != null) source.destroy ();
                if (handler != 0) cancel.disconnect (handler);
            }
        }

        private static string[] music_terms (string query) {
            string folded = query.casefold ();
            // Known spellings of the same request, including common saved-playlist titles.
            string[] french_rap = {"french rap", "rap français", "rap francais", "rap fr", "french hip hop", "french hip-hop"};
            return folded in french_rap ? french_rap : new string[] {folded};
        }

        private static Json.Object describe_card (HomeCard card) {
            var result = McpTools.describe (card.item, "music");
            result.set_string_member ("reason", card.reason);
            return result;
        }

        private static Json.Object needs_seed () {
            var result = new Json.Object ();
            result.set_string_member ("status", "needs_seed");
            result.set_string_member ("message", "I couldn’t find a confident match in your tastes. Ask for one track or artist the listener likes, then pass a track ID as seed_id.");
            return result;
        }
    }
}
