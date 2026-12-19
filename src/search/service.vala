namespace Anthology {
    public class SearchService : Object {
        public Storage.Library library { get; private set; }
        private Provider provider;
        public SearchService (Storage.Library library, Provider provider) { this.library = library; this.provider = provider; }

        public async Storage.SearchSuggestion[] local (string mode, string query, Cancellable? cancel = null) throws Error {
            Storage.SearchSuggestion[] result = {};
            yield library.run ((r) => { result = r.search.suggestions (mode, query); }, cancel);
            return result;
        }

        public async Storage.SearchSuggestion[] live (string mode, string query, Cancellable? cancel = null) throws Error {
            if (!Storage.SearchRepository.valid_query (query) || query.char_count () < 2) return {};
            bool enabled = false;
            yield library.run ((r) => { enabled = r.state.setting ("live_search_suggestions") == "true"; }, cancel);
            if (!enabled) return {};
            var response = yield provider.request_background (mode, "search_suggestions", query, null, cancel);
            ResultValidator.validate (response, "search_suggestions");
            yield library.run ((r) => { enabled = r.state.setting ("live_search_suggestions") == "true"; }, cancel);
            if (!enabled) return {};
            Storage.SearchSuggestion[] result = {};
            var seen = new HashTable<string, bool> (str_hash, str_equal);
            foreach (var node in response.get_array_member ("suggestions").get_elements ()) {
                string text = node.get_string ().strip ();
                if (!Storage.SearchRepository.valid_query (text) || !seen.add (Storage.SearchRepository.fold (text))) continue;
                result += new Storage.SearchSuggestion (text, "youtube");
            }
            return result;
        }

        public static Storage.SearchSuggestion[] blend (Storage.SearchSuggestion[] local, Storage.SearchSuggestion[] remote) {
            const int LIMIT = Storage.SearchRepository.SUGGESTION_LIMIT;
            Storage.SearchSuggestion[] ranked_local = {};
            Storage.SearchSuggestion[] unique = {};
            var seen = new HashTable<string, bool> (str_hash, str_equal);
            foreach (var item in local) if (Storage.SearchRepository.valid_query (item.text) && seen.add (Storage.SearchRepository.fold (item.text))) {
                ranked_local += item;
            }
            foreach (var item in remote) if (Storage.SearchRepository.valid_query (item.text) && seen.add (Storage.SearchRepository.fold (item.text))) {
                unique += item;
            }
            int local_slots = int.min (ranked_local.length, LIMIT - int.min (3, unique.length));
            Storage.SearchSuggestion[] result = {};
            for (int i = 0; i < local_slots; i++) result += ranked_local[i];
            int remote_slots = int.min (3, unique.length);
            for (int i = 0; i < remote_slots && result.length < LIMIT; i++) result += unique[i];
            for (int i = local_slots; i < ranked_local.length && result.length < LIMIT; i++) result += ranked_local[i];
            for (int i = remote_slots; i < unique.length && result.length < LIMIT; i++) result += unique[i];
            return result;
        }

        public async void remember (string mode, string query, Cancellable? cancel = null) throws Error {
            bool recorded = false;
            yield library.run ((r) => { recorded = r.search.remember (mode, query); }, cancel);
            if (recorded) library.search_changed ();
        }

        public async void remove (string mode, string query, Cancellable? cancel = null) throws Error {
            yield library.run ((r) => { r.search.remove (mode, query); }, cancel);
            library.search_changed ();
        }
    }
}
