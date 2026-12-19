-- Anthology shared library schema 8. Desktop is the authoritative owner.

-- Device infrastructure tables are included for matching constraints; they are never synchronized.

-- Each statement is also published as schema-v8.statements.json for Android.

CREATE TABLE changes(seq INTEGER PRIMARY KEY AUTOINCREMENT, entity TEXT NOT NULL,
                    record_id TEXT NOT NULL, revision INTEGER NOT NULL, modified_at INTEGER NOT NULL,
                    deleted INTEGER NOT NULL CHECK(deleted IN (0,1)));

CREATE TABLE media(id TEXT PRIMARY KEY, provider TEXT NOT NULL CHECK(provider='youtube'),
                    service_id TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('video','song','live')),
                    title TEXT NOT NULL, duration REAL CHECK(duration>=0), is_live INTEGER NOT NULL CHECK(is_live IN (0,1)),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1, artwork_uri TEXT, view_count_text TEXT, published_text TEXT, published_at INTEGER NOT NULL DEFAULT 0, music_byline TEXT, video_byline TEXT,
                    UNIQUE(provider,service_id));

CREATE TABLE creators(id TEXT PRIMARY KEY, provider TEXT NOT NULL CHECK(provider='youtube'),
                    service_id TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('channel','artist')), name TEXT NOT NULL,
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1, artwork_uri TEXT,
                    UNIQUE(provider,service_id,kind));

CREATE TABLE media_creators(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    creator_id TEXT NOT NULL REFERENCES creators(id), created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL,
                    revision INTEGER NOT NULL DEFAULT 1, UNIQUE(media_id,creator_id));

CREATE TABLE follows(id TEXT PRIMARY KEY, creator_id TEXT NOT NULL UNIQUE REFERENCES creators(id),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1);

CREATE TABLE playlists(id TEXT PRIMARY KEY, title TEXT NOT NULL,
                    mode TEXT NOT NULL CHECK(mode IN ('video','music')),
                    source TEXT NOT NULL CHECK(source IN ('local','mirror')), service_id TEXT,
                    snapshot_at INTEGER, refresh_state TEXT NOT NULL DEFAULT 'never'
                        CHECK(refresh_state IN ('never','ok','failed','incomplete','unavailable')),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    CHECK((source='local' AND service_id IS NULL) OR (source='mirror' AND service_id IS NOT NULL)),
                    UNIQUE(mode,service_id));

CREATE TABLE playlist_entries(id TEXT PRIMARY KEY, playlist_id TEXT NOT NULL REFERENCES playlists(id),
                    media_id TEXT REFERENCES media(id), upstream_id TEXT, title TEXT NOT NULL DEFAULT '',
                    unavailable INTEGER NOT NULL DEFAULT 0 CHECK(unavailable IN (0,1)), ordinal INTEGER NOT NULL CHECK(ordinal>=0),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    CHECK(media_id IS NOT NULL OR unavailable=1), UNIQUE(playlist_id,ordinal));

CREATE TABLE likes(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    mode TEXT NOT NULL CHECK(mode IN ('video','music')), created_at INTEGER NOT NULL,
                    modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1, UNIQUE(media_id,mode));

CREATE TABLE history(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    mode TEXT NOT NULL CHECK(mode IN ('video','music')), played_at INTEGER NOT NULL, plays INTEGER NOT NULL DEFAULT 1,
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    UNIQUE(media_id,mode));

CREATE TABLE positions(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    mode TEXT NOT NULL CHECK(mode IN ('video','music')), seconds REAL NOT NULL CHECK(seconds>=0),
                    completed INTEGER NOT NULL CHECK(completed IN (0,1)), created_at INTEGER NOT NULL,
                    modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1, UNIQUE(media_id,mode));

CREATE TABLE feedback(id TEXT PRIMARY KEY, media_id TEXT REFERENCES media(id), creator_id TEXT REFERENCES creators(id),
                    mode TEXT NOT NULL CHECK(mode IN ('video','music')),
                    action TEXT NOT NULL CHECK(action IN ('not_interested','hide_creator')),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    CHECK((action='not_interested' AND media_id IS NOT NULL AND creator_id IS NULL) OR
                          (action='hide_creator' AND creator_id IS NOT NULL AND media_id IS NULL)),
                    UNIQUE(media_id,mode), UNIQUE(creator_id,mode));

CREATE TABLE settings(id TEXT PRIMARY KEY, value TEXT NOT NULL, created_at INTEGER NOT NULL,
                    modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1);

CREATE TABLE queue_entries(id TEXT PRIMARY KEY, mode TEXT NOT NULL CHECK(mode IN ('video','music')),
                    media_id TEXT NOT NULL REFERENCES media(id), ordinal INTEGER NOT NULL CHECK(ordinal>=0),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    UNIQUE(mode,ordinal));

CREATE TABLE queue_state(id TEXT PRIMARY KEY CHECK(id IN ('video','music')),
                    current_entry TEXT REFERENCES queue_entries(id) DEFERRABLE INITIALLY DEFERRED,
                    seconds REAL NOT NULL DEFAULT 0 CHECK(seconds>=0), shuffle INTEGER NOT NULL DEFAULT 0 CHECK(shuffle IN (0,1)),
                    repeat_mode TEXT NOT NULL DEFAULT 'off' CHECK(repeat_mode IN ('off','all','one')),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1);

CREATE TABLE cache_entries(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    expires_at INTEGER NOT NULL, created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL,
                    revision INTEGER NOT NULL DEFAULT 1);

CREATE TABLE download_jobs(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    variant TEXT NOT NULL CHECK(variant IN ('audio','video')), quality INTEGER NOT NULL CHECK(quality BETWEEN 0 AND 4320),
                    state TEXT NOT NULL CHECK(state IN ('pending','running','interrupted','completed','failed','cancelled')),
                    downloaded_bytes INTEGER NOT NULL DEFAULT 0 CHECK(downloaded_bytes>=0),
                    total_bytes INTEGER NOT NULL DEFAULT 0 CHECK(total_bytes>=0),
                    file_id TEXT REFERENCES download_files(id),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1, staging_identity TEXT, destination TEXT NOT NULL DEFAULT '', final_path TEXT, fingerprint TEXT,
                    CHECK((state='completed')=(file_id IS NOT NULL)));

CREATE TABLE download_files(id TEXT PRIMARY KEY, media_id TEXT NOT NULL REFERENCES media(id),
                    variant TEXT NOT NULL CHECK(variant IN ('audio','video')), quality INTEGER NOT NULL CHECK(quality BETWEEN 0 AND 4320),
                    path TEXT NOT NULL UNIQUE, bytes INTEGER NOT NULL CHECK(bytes>=0), anthology_owned INTEGER NOT NULL CHECK(anthology_owned IN (0,1)),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1, fingerprint TEXT,
                    UNIQUE(media_id,variant,quality));

CREATE TABLE download_owners(id TEXT PRIMARY KEY, file_id TEXT NOT NULL REFERENCES download_files(id),
                    kind TEXT NOT NULL CHECK(kind IN ('individual','playlist')), playlist_id TEXT REFERENCES playlists(id),
                    created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                    CHECK((kind='individual' AND playlist_id IS NULL) OR (kind='playlist' AND playlist_id IS NOT NULL)));

CREATE TABLE playlist_downloads(playlist_id TEXT PRIMARY KEY REFERENCES playlists(id) ON DELETE CASCADE,
                    variant TEXT NOT NULL CHECK(variant IN ('audio','video')), quality INTEGER NOT NULL,
                    destination TEXT NOT NULL);

CREATE TABLE download_requests(id TEXT PRIMARY KEY, job_id TEXT NOT NULL REFERENCES download_jobs(id),
                    playlist_id TEXT REFERENCES playlists(id) ON DELETE CASCADE);

CREATE TABLE recent_collections(id TEXT PRIMARY KEY, identity TEXT NOT NULL,
                            kind TEXT NOT NULL CHECK(kind IN ('album','playlist')),
                            mode TEXT NOT NULL CHECK(mode IN ('video','music')),
                            is_local INTEGER NOT NULL CHECK(is_local IN (0,1)), title TEXT NOT NULL,
                            byline TEXT NOT NULL, artwork_uri TEXT, played_at INTEGER NOT NULL,
                            created_at INTEGER NOT NULL, modified_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
                            UNIQUE(identity,kind,mode,is_local));

CREATE INDEX history_recent ON history(played_at DESC);

CREATE INDEX playlist_media ON playlist_entries(media_id);

CREATE INDEX cache_expiry ON cache_entries(expires_at);

CREATE UNIQUE INDEX individual_owner ON download_owners(file_id) WHERE kind='individual';

CREATE UNIQUE INDEX playlist_owner ON download_owners(file_id,playlist_id) WHERE kind='playlist';

CREATE INDEX download_job_variant ON download_jobs(media_id,variant,quality);

CREATE UNIQUE INDEX individual_request ON download_requests(job_id) WHERE playlist_id IS NULL;

CREATE UNIQUE INDEX playlist_request ON download_requests(job_id,playlist_id) WHERE playlist_id IS NOT NULL;

CREATE INDEX recent_collection_played ON recent_collections(mode,played_at DESC);

CREATE TRIGGER track_media_INSERT AFTER INSERT ON media BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('media',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_media_UPDATE AFTER UPDATE ON media WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('media',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_media_DELETE AFTER DELETE ON media BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('media',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_creators_INSERT AFTER INSERT ON creators BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('creators',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_creators_UPDATE AFTER UPDATE ON creators WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('creators',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_creators_DELETE AFTER DELETE ON creators BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('creators',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_media_creators_INSERT AFTER INSERT ON media_creators BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('media_creators',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_media_creators_UPDATE AFTER UPDATE ON media_creators WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('media_creators',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_media_creators_DELETE AFTER DELETE ON media_creators BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('media_creators',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_follows_INSERT AFTER INSERT ON follows BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('follows',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_follows_UPDATE AFTER UPDATE ON follows WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('follows',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_follows_DELETE AFTER DELETE ON follows BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('follows',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_playlists_INSERT AFTER INSERT ON playlists BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('playlists',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_playlists_UPDATE AFTER UPDATE ON playlists WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('playlists',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_playlists_DELETE AFTER DELETE ON playlists BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('playlists',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_playlist_entries_INSERT AFTER INSERT ON playlist_entries BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('playlist_entries',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_playlist_entries_UPDATE AFTER UPDATE ON playlist_entries WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('playlist_entries',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_playlist_entries_DELETE AFTER DELETE ON playlist_entries BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('playlist_entries',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_likes_INSERT AFTER INSERT ON likes BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('likes',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_likes_UPDATE AFTER UPDATE ON likes WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('likes',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_likes_DELETE AFTER DELETE ON likes BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('likes',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_history_INSERT AFTER INSERT ON history BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('history',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_history_UPDATE AFTER UPDATE ON history WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('history',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_history_DELETE AFTER DELETE ON history BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('history',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_positions_INSERT AFTER INSERT ON positions BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('positions',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_positions_UPDATE AFTER UPDATE ON positions WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('positions',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_positions_DELETE AFTER DELETE ON positions BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('positions',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_feedback_INSERT AFTER INSERT ON feedback BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('feedback',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_feedback_UPDATE AFTER UPDATE ON feedback WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('feedback',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_feedback_DELETE AFTER DELETE ON feedback BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('feedback',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_recent_collections_INSERT AFTER INSERT ON recent_collections BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('recent_collections',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_recent_collections_UPDATE AFTER UPDATE ON recent_collections WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('recent_collections',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_recent_collections_DELETE AFTER DELETE ON recent_collections BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('recent_collections',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_settings_INSERT AFTER INSERT ON settings BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('settings',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_settings_UPDATE AFTER UPDATE ON settings WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('settings',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_settings_DELETE AFTER DELETE ON settings BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('settings',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_queue_entries_INSERT AFTER INSERT ON queue_entries BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('queue_entries',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_queue_entries_UPDATE AFTER UPDATE ON queue_entries WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('queue_entries',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_queue_entries_DELETE AFTER DELETE ON queue_entries BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('queue_entries',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_queue_state_INSERT AFTER INSERT ON queue_state BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('queue_state',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_queue_state_UPDATE AFTER UPDATE ON queue_state WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('queue_state',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_queue_state_DELETE AFTER DELETE ON queue_state BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('queue_state',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_download_jobs_INSERT AFTER INSERT ON download_jobs BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('download_jobs',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_download_jobs_UPDATE AFTER UPDATE ON download_jobs WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('download_jobs',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_download_jobs_DELETE AFTER DELETE ON download_jobs BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('download_jobs',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_download_files_INSERT AFTER INSERT ON download_files BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('download_files',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_download_files_UPDATE AFTER UPDATE ON download_files WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('download_files',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_download_files_DELETE AFTER DELETE ON download_files BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('download_files',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;

CREATE TRIGGER track_download_owners_INSERT AFTER INSERT ON download_owners BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('download_owners',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_download_owners_UPDATE AFTER UPDATE ON download_owners WHEN NEW.revision>OLD.revision BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('download_owners',NEW.id,NEW.revision,NEW.modified_at,0); END;

CREATE TRIGGER track_download_owners_DELETE AFTER DELETE ON download_owners BEGIN INSERT INTO changes(entity,record_id,revision,modified_at,deleted) VALUES('download_owners',OLD.id,OLD.revision+1,MAX(OLD.modified_at+1,CAST((julianday('now')-2440587.5)*86400000000 AS INTEGER)),1); END;
