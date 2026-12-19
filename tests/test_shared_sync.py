#!/usr/bin/env python3
"""Cross-platform protocol fixture checks against the SQL shipped to both apps."""
import json, pathlib, sqlite3, subprocess, sys, unittest
ROOT = pathlib.Path(__file__).resolve().parents[1]
SHARED = ROOT / 'shared'

class Library:
    def __init__(self,actor):
        self.db=sqlite3.connect(':memory:')
        self.db.execute('PRAGMA foreign_keys=ON')
        self.db.executescript((SHARED/'schema-v8.sql').read_text())
        self.db.executescript((SHARED/'sync-v1.sql').read_text())
        self.db.execute('UPDATE sync_meta SET actor=?',(actor,))
    def __del__(self):
        self.db.close()
    def sql(self,sql,args=()):return self.db.execute(sql,args)
    def scalar(self,sql,args=()):return self.sql(sql,args).fetchone()[0]
    def media(self,id='aaaaaaaaaaa'):
        existing=self.sql('SELECT id FROM media WHERE service_id=?',(id,)).fetchone()
        if existing:return existing[0]
        local=self.scalar('SELECT actor FROM sync_meta')+id
        self.sql("INSERT INTO media(id,provider,service_id,kind,title,duration,is_live,created_at,modified_at) VALUES(?,'youtube',?,'video','Synthetic media',300,0,1,1)",(local,id));return local
    def like(self,media):
        self.sql("INSERT INTO likes(id,media_id,mode,created_at,modified_at) VALUES(? ,?,'video',1,1) ON CONFLICT(media_id,mode) DO NOTHING",(media+'like',media))
    def play(self,media,amount=1):
        self.session(media)
        self.sql("INSERT INTO history(id,media_id,mode,played_at,plays,created_at,modified_at) VALUES(?,?,'video',1,?,1,1) ON CONFLICT(media_id,mode) DO UPDATE SET plays=history.plays+excluded.plays,played_at=played_at+1,revision=revision+1",(media+'history',media,amount))
    def session(self,media):
        session=self.scalar('SELECT lower(hex(randomblob(16)))')
        self.sql("INSERT INTO sync_sessions(media_id,mode,session) VALUES(?,'video',?) ON CONFLICT(media_id,mode) DO UPDATE SET session=excluded.session,sequence=0",(media,session))
        self.sql("INSERT INTO sync_local(entity,record_key,data) SELECT 'sessions',?,json_object('media_id','youtube:'||service_id,'mode','video','session',?) FROM media WHERE id=?",(session,session,media));return session
    def position(self,media,seconds,completed=0):
        self.sql("UPDATE sync_sessions SET sequence=sequence+1 WHERE media_id=? AND mode='video'",(media,))
        self.sql("INSERT INTO positions(id,media_id,mode,seconds,completed,created_at,modified_at) VALUES(?,?,'video',?,?,1,1) ON CONFLICT(media_id,mode) DO UPDATE SET seconds=excluded.seconds,completed=excluded.completed,modified_at=modified_at+1,revision=revision+1",(media+'position',media,seconds,completed))
    def clear(self,media=None,history=True,resume=True):
        payload=json.dumps({'mode':None,'media_id':None if media is None else 'youtube:'+self.scalar('SELECT service_id FROM media WHERE id=?',(media,)),'resume':0})
        if history:self.sql("INSERT INTO sync_local(entity,record_key,data) VALUES('history_clear',lower(hex(randomblob(16))),?)",(payload,))
        if resume:self.sql("INSERT INTO sync_local(entity,record_key,data) VALUES('resume_reset',lower(hex(randomblob(16))),?)",(payload,))
        self.apply([])
    def operations(self,entity=None):
        rows=self.sql('SELECT id,actor,counter,clock,entity,record_key,deleted,data,context FROM sync_ops ORDER BY seq')
        out=[dict(zip(['id','actor','counter','clock','entity','key','deleted','data','context'],r)) for r in rows]
        for op in out:op['data']=json.loads(op['data']);op['context']=json.loads(op['context']);op['deleted']=bool(op['deleted'])
        return out if entity is None else [o for o in out if o['entity']==entity]
    def apply(self,ops,materialize=True):
        self.sql('SAVEPOINT incoming')
        try:
            for o in ops:
                self.sql('INSERT INTO sync_ops(id,actor,counter,clock,entity,record_key,deleted,data,context,acked) VALUES(?,?,?,?,?,?,?,?,?,1) ON CONFLICT(id) DO NOTHING',(o['id'],o['actor'],o['counter'],o['clock'],o['entity'],o['key'],int(o['deleted']),json.dumps(o['data']),json.dumps(o['context'])))
            if materialize:
                for statement in json.loads((SHARED/'materialize-v1.statements.json').read_text()):self.sql(statement)
            self.sql('RELEASE incoming')
        except Exception:
            self.sql('ROLLBACK TO incoming');self.sql('RELEASE incoming');raise
    def merge(self,other):self.apply(other.operations());other.apply(self.operations())

class SharedSyncTest(unittest.TestCase):
    def test_generated_schema_drift(self):
        subprocess.run([sys.executable,str(ROOT/'tools/generate-shared.py'),'--check'],check=True)
    def test_initial_merge_counts_natural_keys_and_idempotency(self):
        a,b=Library('A'),Library('B');am,bm=a.media(),b.media()
        a.like(am);b.like(bm);a.play(am,4);b.play(bm,7)
        a.merge(b)
        for c in [a,b]:
            self.assertEqual(c.scalar('SELECT count(*) FROM media'),1)
            self.assertEqual(c.scalar('SELECT count(*) FROM likes'),1)
            self.assertEqual(c.scalar('SELECT plays FROM history'),11)
        count=a.scalar('SELECT count(*) FROM sync_ops');a.merge(b)
        self.assertEqual(a.scalar('SELECT count(*) FROM sync_ops'),count)
        self.assertEqual(a.scalar('SELECT plays FROM history'),11)
    def test_checkpoint_retries_do_not_add_plays(self):
        a,b=Library('A'),Library('B');m=a.media();a.play(m)
        for seconds in [10,30,20,50]:a.position(m,seconds)
        a.merge(b);a.merge(b)
        self.assertEqual(b.scalar('SELECT plays FROM history'),1)
        self.assertEqual(b.scalar('SELECT seconds FROM positions'),50)
    def test_clear_blocks_offline_events_then_accepts_causal_replay(self):
        a,b=Library('A'),Library('B');m=a.media();a.play(m,3);a.position(m,90);a.merge(b)
        bm=b.media();b.play(bm);b.position(bm,120)
        a.clear();a.merge(b)
        for c in [a,b]:
            self.assertEqual(c.scalar('SELECT count(*) FROM history'),0)
            self.assertEqual(c.scalar('SELECT count(*) FROM positions'),0)
        b.play(bm);b.position(bm,10);a.merge(b)
        self.assertEqual(a.scalar('SELECT plays FROM history'),1)
        self.assertEqual(a.scalar('SELECT seconds FROM positions'),10)
    def test_item_remove_and_reset_block_delayed_checkpoint(self):
        a,b=Library('A'),Library('B');m=a.media();a.play(m);a.position(m,180);a.merge(b)
        a.clear(m,False,True);b.position(b.media(),220);a.merge(b)
        self.assertEqual(a.scalar('SELECT count(*) FROM positions'),0)
        self.assertEqual(a.scalar('SELECT plays FROM history'),1)
    def test_new_session_beats_delayed_old_session_and_backward_seek(self):
        a,b=Library('A'),Library('B');m=a.media();a.play(m);a.position(m,300,1);a.merge(b)
        b.play(b.media());b.position(b.media(),60);a.apply(b.operations())
        a.position(m,299,1);b.apply(a.operations())
        self.assertEqual(b.scalar('SELECT seconds FROM positions'),60)
        b.position(b.media(),15);a.apply(b.operations())
        self.assertEqual(a.scalar('SELECT seconds FROM positions'),15)
        self.assertEqual(a.scalar('SELECT completed FROM positions'),0)
    def test_cross_batch_foreign_key_resolution(self):
        a,b=Library('A'),Library('B');m=a.media();a.like(m)
        b.apply(a.operations('likes'));self.assertEqual(b.scalar('SELECT count(*) FROM likes'),0)
        b.apply(a.operations('media'));self.assertEqual(b.scalar('SELECT count(*) FROM likes'),1)
        self.assertEqual(b.scalar('SELECT count(*) FROM pragma_foreign_key_check'),0)
    def test_concurrent_delete_and_readd_follows_causality(self):
        a,b=Library('A'),Library('B');m=a.media();a.like(m);a.merge(b)
        a.sql('DELETE FROM likes');b.sql("UPDATE likes SET modified_at=modified_at+1,revision=revision+1")
        a.merge(b);self.assertEqual(a.scalar('SELECT count(*) FROM likes'),0)
        b.like(b.media());a.merge(b);self.assertEqual(a.scalar('SELECT count(*) FROM likes'),1)
    def test_playlist_occurrences_concurrent_adds_reorder_and_graves(self):
        a,b=Library('A'),Library('B');m=a.media()
        a.sql("INSERT INTO playlists(id,title,mode,source,created_at,modified_at) VALUES('p','Playlist','video','local',1,1)")
        def entry(lib,id,ordinal):lib.sql("INSERT INTO playlist_entries(id,playlist_id,media_id,ordinal,created_at,modified_at) VALUES(?,'p',?,?,1,1)",(id,lib.media(),ordinal))
        entry(a,'e1',0);entry(a,'e2',1);a.merge(b)
        entry(a,'e3',2);entry(b,'e4',2);a.merge(b)
        for lib in [a,b]:self.assertEqual(lib.scalar('SELECT count(*) FROM playlist_entries'),4)
        old=b.operations();a.sql("DELETE FROM playlist_entries WHERE id='e1'");a.merge(b);a.apply(old)
        self.assertEqual(a.scalar("SELECT count(*) FROM playlist_entries WHERE id='e1'"),0)
        a.sql("DELETE FROM playlist_entries WHERE playlist_id='p'");a.sql("DELETE FROM playlists WHERE id='p'");a.merge(b);a.apply(old)
        self.assertEqual(a.scalar('SELECT count(*) FROM playlists'),0)
        self.assertEqual(a.scalar('SELECT count(*) FROM playlist_entries'),0)
    def test_recent_collection_clear_and_new_activity(self):
        a,b=Library('A'),Library('B')
        def recent(lib,title):lib.sql("INSERT INTO recent_collections(id,identity,kind,mode,is_local,title,byline,played_at,created_at,modified_at) VALUES('recent','album','album','music',0,?,'',1,1,1) ON CONFLICT(id) DO UPDATE SET title=excluded.title,played_at=played_at+1,revision=revision+1",(title,))
        recent(a,'Before');a.merge(b);a.clear();a.merge(b)
        self.assertEqual(b.scalar('SELECT count(*) FROM recent_collections'),0)
        recent(b,'After');a.merge(b)
        self.assertEqual(a.scalar('SELECT title FROM recent_collections'),'After')
    def test_shared_fixtures(self):
        fixture=json.loads((SHARED/'protocol-v1-fixtures.json').read_text())
        a=Library('fixture-client');a.apply(fixture['changes']);a.apply(fixture['changes'])
        self.assertEqual(a.scalar('SELECT plays FROM history'),fixture['expected']['plays'])
        self.assertEqual(a.scalar('SELECT seconds FROM positions'),fixture['expected']['seconds'])
        self.assertEqual(a.scalar('SELECT completed FROM positions'),fixture['expected']['completed'])
    def test_transitive_context_survives_delayed_clear(self):
        a,b,c=Library('A'),Library('B'),Library('C')
        a.play(a.media());a.clear();b.apply(a.operations());b.like(b.media())
        # C learns that A's clear preceded B's edit, before receiving the clear
        # payload itself. Its genuinely later playback must survive that clear.
        c.apply(b.operations('likes'));c.play(c.media());c.apply(a.operations())
        self.assertEqual(c.scalar('SELECT plays FROM history'),1)
    def test_filtered_and_out_of_order_delivery_does_not_restore_clear(self):
        a,b=Library('A'),Library('B');a.play(a.media());a.like(a.media())
        b.apply(a.operations('media')+a.operations('likes'));b.clear()
        # Private history was previously withheld. Enabling it must neither
        # restore an old play nor count any checkpoint as new playback.
        b.apply(list(reversed(a.operations())))
        self.assertEqual(b.scalar('SELECT count(*) FROM history'),0)
        a.apply(b.operations());a.play(a.media());b.apply(a.operations())
        self.assertEqual(b.scalar('SELECT plays FROM history'),1)
    def test_mirror_natural_occurrences_and_explicit_resave(self):
        a,b=Library('A'),Library('B');a.media();b.media()
        def mirror(lib,id):lib.sql("INSERT INTO playlists(id,title,mode,source,service_id,created_at,modified_at) VALUES(?,'Upstream','video','mirror','PLfixture',1,1)",(id,))
        def entry(lib,playlist,id,ordinal):lib.sql("INSERT INTO playlist_entries(id,playlist_id,media_id,ordinal,created_at,modified_at) VALUES(?,?,?,?,1,1)",(id,playlist,lib.media(),ordinal))
        mirror(a,'amirror');mirror(b,'bmirror')
        entry(a,'amirror','a1',0);entry(a,'amirror','a2',1)
        entry(b,'bmirror','b1',0);entry(b,'bmirror','b2',1)
        a.merge(b)
        self.assertEqual(a.scalar('SELECT count(*) FROM playlist_entries'),2)
        # B independently adds an old-incarnation occurrence while offline.
        entry(b,b.scalar('SELECT id FROM playlists'),'stale',2)
        old=b.operations()
        a.sql('DELETE FROM playlist_entries');a.sql('DELETE FROM playlists')
        mirror(a,'newmirror');entry(a,'newmirror','newentry',0)
        a.apply(old);b.apply(a.operations())
        for lib in [a,b]:
            self.assertEqual(lib.scalar('SELECT count(*) FROM playlists'),1)
            self.assertEqual(lib.scalar('SELECT count(*) FROM playlist_entries'),1)
            self.assertEqual(lib.scalar('SELECT id FROM playlist_entries'),'newentry')
        # A local alias must keep the accepted wire incarnation when refreshed,
        # and deleting it must remove the peer's corresponding incarnation.
        b.sql("UPDATE playlists SET title='Refreshed',revision=revision+1")
        a.apply(b.operations());self.assertEqual(a.scalar('SELECT title FROM playlists'),'Refreshed')
        b.sql('DELETE FROM playlist_entries');b.sql('DELETE FROM playlists');a.apply(b.operations())
        self.assertEqual(a.scalar('SELECT count(*) FROM playlists'),0)
    def test_video_and_music_credits_preserved_in_populated_merge(self):
        a,b=Library('A'),Library('B');a.media();b.media()
        a.sql("UPDATE media SET video_byline='Video channel',view_count_text='Public display count',revision=revision+1")
        b.sql("UPDATE media SET music_byline='Music artist',revision=revision+1")
        a.merge(b)
        for lib in [a,b]:
            self.assertEqual(lib.scalar('SELECT video_byline FROM media'),'Video channel')
            self.assertEqual(lib.scalar('SELECT music_byline FROM media'),'Music artist')
            self.assertEqual(lib.scalar('SELECT view_count_text FROM media'),'Public display count')
    def test_catchup_staging_and_barrier_first_upload_never_restore_cleared_history(self):
        source,pull,host=Library('A'),Library('B'),Library('C')
        media=source.media()
        for _ in range(150):source.play(media)
        source.position(media,100);source.clear()
        journal=source.operations()
        for start in range(0,len(journal),128):
            end=start+128
            pull.apply(journal[start:end],materialize=end>=len(journal))
            self.assertEqual(pull.scalar('SELECT count(*) FROM history'),0)
            self.assertEqual(pull.scalar('SELECT count(*) FROM positions'),0)
        barriers=lambda op:op['entity'] in ('history_clear','resume_reset') or (op['deleted'] and op['entity'] in ('playlists','playlist_entries'))
        uploads=sorted(journal,key=lambda op:not barriers(op))
        for start in range(0,len(uploads),128):
            host.apply(uploads[start:start+128])
            self.assertEqual(host.scalar('SELECT count(*) FROM history'),0)
            self.assertEqual(host.scalar('SELECT count(*) FROM positions'),0)
    def test_orphan_recent_collection_does_not_block_schema8_upgrade(self):
        db=sqlite3.connect(':memory:')
        try:
            db.executescript((SHARED/'schema-v8.sql').read_text())
            db.execute("INSERT INTO recent_collections(id,identity,kind,mode,is_local,title,byline,played_at,created_at,modified_at) VALUES('old-recent','deleted-playlist','playlist','music',1,'Hidden old playlist','',1,1,1)")
            db.executescript((SHARED/'sync-v1.sql').read_text())
            self.assertEqual(db.execute('SELECT COUNT(*) FROM recent_collections').fetchone()[0],1)
            self.assertEqual(db.execute("SELECT COUNT(*) FROM sync_state WHERE entity='recent_collections'").fetchone()[0],0)
        finally:db.close()
    def test_mirror_duplicate_deletes_keep_original_occurrence_keys(self):
        a,b=Library('A'),Library('B');media=a.media()
        a.sql("INSERT INTO playlists(id,title,mode,source,service_id,created_at,modified_at) VALUES('mirror','Upstream','video','mirror','PLfixture',1,1)")
        for ordinal in range(3):a.sql("INSERT INTO playlist_entries(id,playlist_id,media_id,ordinal,created_at,modified_at) VALUES(?,'mirror',?,?,1,1)",(f'e{ordinal+1}',media,ordinal))
        a.merge(b)
        a.sql("DELETE FROM playlist_entries WHERE id IN ('e2','e3')")
        tombstones=[o['key'] for o in a.operations('playlist_entries') if o['deleted']]
        self.assertEqual(set(tombstones),{'video:PLfixture/media:youtube:aaaaaaaaaaa/occurrence:2','video:PLfixture/media:youtube:aaaaaaaaaaa/occurrence:3'})
        b.apply(a.operations());self.assertEqual(b.scalar('SELECT count(*) FROM playlist_entries'),1)
        self.assertEqual(b.scalar('SELECT id FROM playlist_entries'),'e1')
    def test_remote_playlist_delete_preserves_device_download_ownership_and_intent(self):
        a,b=Library('A'),Library('B');a.media()
        a.sql("INSERT INTO playlists(id,title,mode,source,created_at,modified_at) VALUES('p','Local playlist','video','local',1,1)")
        a.merge(b);media=b.media()
        b.sql("INSERT INTO download_files(id,media_id,variant,quality,path,bytes,anthology_owned,created_at,modified_at) VALUES('f1',?,'audio',0,'/tmp/synthetic-owned.opus',123,1,1,1)",(media,))
        b.sql("INSERT INTO download_files(id,media_id,variant,quality,path,bytes,anthology_owned,created_at,modified_at) VALUES('f2',?,'video',720,'/tmp/synthetic-owned.webm',456,1,1,1)",(media,))
        b.sql("INSERT INTO download_owners(id,file_id,kind,playlist_id,created_at,modified_at) VALUES('individual','f1','individual',NULL,1,1),('playlist1','f1','playlist','p',1,1),('playlist2','f2','playlist','p',1,1)")
        b.sql("INSERT INTO download_jobs(id,media_id,variant,quality,state,downloaded_bytes,total_bytes,file_id,created_at,modified_at) VALUES('j1',?,'audio',0,'completed',123,123,'f1',1,1)",(media,))
        b.sql("INSERT INTO download_jobs(id,media_id,variant,quality,state,created_at,modified_at) VALUES('j2',?,'video',720,'pending',1,1)",(media,))
        b.sql("INSERT INTO download_requests(id,job_id,playlist_id) VALUES('r1','j1',NULL),('r2','j1','p'),('r3','j2','p')")
        a.sql("DELETE FROM playlists WHERE id='p'");b.apply(a.operations())
        self.assertEqual(b.scalar('SELECT COUNT(*) FROM download_files'),2)
        self.assertEqual(b.scalar('SELECT SUM(bytes) FROM download_files'),579)
        self.assertEqual(b.scalar("SELECT path FROM download_files WHERE id='f2'"),'/tmp/synthetic-owned.webm')
        self.assertEqual(b.scalar("SELECT COUNT(*) FROM download_owners WHERE kind='individual'"),2)
        self.assertEqual(b.scalar("SELECT COUNT(*) FROM download_owners WHERE file_id='f1'"),1)
        self.assertEqual(b.scalar("SELECT kind FROM download_owners WHERE id='playlist2'"),'individual')
        self.assertEqual(b.scalar("SELECT COUNT(*) FROM download_requests WHERE playlist_id IS NULL"),2)
        self.assertEqual(b.scalar("SELECT job_id FROM download_requests WHERE id='r3'"),'j2')
        self.assertEqual(b.scalar("SELECT state FROM download_jobs WHERE id='j1'"),'completed')
        self.assertEqual(b.scalar("SELECT state FROM download_jobs WHERE id='j2'"),'pending')
        self.assertEqual(b.scalar('SELECT COUNT(*) FROM pragma_foreign_key_check'),0)

if __name__=='__main__':unittest.main()
