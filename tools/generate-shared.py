#!/usr/bin/env python3
"""Generate identical SQLite sync machinery and embedded Vala from the shared model.

schema-v8.sql is the canonical relational schema. sync-model.json declares the
explicit portable allowlist and natural identities. Generated files are checked
in so neither build needs the sibling repository or a code generator installed.
"""
import argparse, hashlib, json, pathlib, sqlite3, sys
ROOT = pathlib.Path(__file__).resolve().parents[1]
SHARED = ROOT / 'shared'

def statements(sql):
    pending = ''
    result = []
    for line in sql.splitlines(True):
        pending += line
        if sqlite3.complete_statement(pending):
            if pending.strip(): result.append(pending.strip())
            pending = ''
    if pending.strip(): raise ValueError('incomplete shared SQL')
    return result

def build():
    schema = (SHARED / 'schema-v8.sql').read_text()
    db = sqlite3.connect(':memory:'); db.executescript(schema)
    tables = ['media','creators','media_creators','follows','playlists','playlist_entries','likes','feedback','recent_collections']
    columns = {t:[r[1] for r in db.execute('PRAGMA table_info('+t+')')] for t in tables}
    def media(row, field='media_id'):
        return "(SELECT 'youtube:'||service_id FROM media WHERE id="+row+'.'+field+')'
    def creator(row):
        return "(SELECT 'youtube:'||kind||':'||service_id FROM creators WHERE id="+row+'.creator_id)'
    def playlist(row, field='playlist_id'):
        return "(SELECT CASE WHEN source='local' THEN id ELSE mode||':'||service_id END FROM playlists WHERE id="+row+'.'+field+')'
    def key(table, row, deleted=False):
        if table=='playlist_entries':
            occurrence=f"(SELECT count(*) FROM playlist_entries occurrence WHERE occurrence.playlist_id={row}.playlist_id AND occurrence.media_id={row}.media_id AND occurrence.ordinal<={row}.ordinal)"+('+1' if deleted else '')
            derived=f"CASE WHEN (SELECT source FROM playlists WHERE id={row}.playlist_id)='mirror' THEN CASE WHEN {row}.upstream_id IS NOT NULL THEN "+playlist(row)+f"||'/upstream:'||{row}.upstream_id WHEN {row}.media_id IS NOT NULL THEN "+playlist(row)+"||'/media:'||"+media(row)+"||'/occurrence:'||("+occurrence+f") ELSE {row}.id END ELSE {row}.id END"
            if deleted:
                return "COALESCE((SELECT record_key FROM sync_state WHERE entity='playlist_entries' AND json_extract(data,'$.id')="+row+".id ORDER BY clock DESC,actor DESC LIMIT 1),"+derived+')'
            return derived
        return {'media':f"'youtube:'||{row}.service_id", 'creators':f"'youtube:'||{row}.kind||':'||{row}.service_id", 'media_creators':media(row)+"||'/'||"+creator(row), 'follows':creator(row), 'playlists':f"CASE WHEN {row}.source='local' THEN {row}.id ELSE {row}.mode||':'||{row}.service_id END", 'playlist_entries':row+'.id', 'likes':row+".mode||':'||"+media(row), 'feedback':row+".mode||':'||COALESCE("+media(row)+','+creator(row)+')', 'recent_collections':f"{row}.mode||':'||{row}.kind||':'||{row}.is_local||':'||CASE WHEN {row}.is_local=1 THEN "+playlist(row,'identity')+f" ELSE {row}.identity END"}[table]
    def value(table,row,column):
        if column=='media_id': return media(row)
        if column=='creator_id': return creator(row)
        if column=='playlist_id': return playlist(row)
        return row+'.'+column
    def payload(table,row,canonical=False):
        def field(c):
            if c=='id' and canonical:
                return "COALESCE((SELECT json_extract(data,'$.id') FROM sync_state WHERE entity='"+table+"' AND record_key=("+key(table,row,row=='OLD')+")),"+row+'.id)'
            return value(table,row,c)
        return 'json_object('+','.join("'"+c+"',"+field(c) for c in columns[table])+')'
    model={'schema_version':9,'protocol_version':1,'sqlite_minimum':'3.35.0','custom_functions':{'anthology_fold':'Unicode casefold for local search; not used by sync SQL'},'portable_tables':tables+['history','positions'],'local_tables':['settings','queue_entries','queue_state','download_jobs','download_files','download_owners','download_requests','playlist_downloads','cache_entries','changes'],'portable_settings':[],'wire_entities':tables+['plays','sessions','positions','history_clear','resume_reset']}
    sql=[]
    def emit(s):sql.append(s.strip())
    emit('''CREATE TABLE sync_meta(singleton INTEGER PRIMARY KEY CHECK(singleton=1),actor TEXT NOT NULL,counter INTEGER NOT NULL DEFAULT 0,clock INTEGER NOT NULL DEFAULT 0,importing INTEGER NOT NULL DEFAULT 0,enabled INTEGER NOT NULL DEFAULT 0,share_history INTEGER NOT NULL DEFAULT 0,share_resume INTEGER NOT NULL DEFAULT 0,group_id TEXT NOT NULL,epoch TEXT NOT NULL,host_cursor INTEGER NOT NULL DEFAULT 0);
''')
    emit("INSERT INTO sync_meta(singleton,actor,group_id,epoch) VALUES(1,lower(hex(randomblob(16))),lower(hex(randomblob(16))),lower(hex(randomblob(16))));")
    emit('CREATE TABLE sync_seen(actor TEXT PRIMARY KEY,counter INTEGER NOT NULL);')
    emit('''CREATE TABLE sync_ops(seq INTEGER PRIMARY KEY AUTOINCREMENT,id TEXT NOT NULL UNIQUE,actor TEXT NOT NULL,counter INTEGER NOT NULL CHECK(counter>0),clock INTEGER NOT NULL CHECK(clock>0),entity TEXT NOT NULL,record_key TEXT NOT NULL,deleted INTEGER NOT NULL CHECK(deleted IN (0,1)),data TEXT NOT NULL CHECK(json_valid(data)),context TEXT NOT NULL CHECK(json_valid(context)),acked INTEGER NOT NULL DEFAULT 0,UNIQUE(actor,counter));''')
    emit('CREATE INDEX sync_outgoing ON sync_ops(actor,acked,seq);')
    emit('CREATE INDEX sync_record_ops ON sync_ops(entity,record_key,clock DESC,actor DESC);')
    emit('CREATE TABLE sync_state(entity TEXT NOT NULL,record_key TEXT NOT NULL,actor TEXT NOT NULL,counter INTEGER NOT NULL,clock INTEGER NOT NULL,op_id TEXT NOT NULL,deleted INTEGER NOT NULL,data TEXT NOT NULL,context TEXT NOT NULL,PRIMARY KEY(entity,record_key));')
    emit("CREATE INDEX sync_state_row_id ON sync_state(entity,json_extract(data,'$.id'));")
    emit('CREATE TABLE sync_graves(entity TEXT NOT NULL,record_key TEXT NOT NULL,op_id TEXT NOT NULL,actor TEXT NOT NULL,counter INTEGER NOT NULL,data TEXT NOT NULL,PRIMARY KEY(entity,record_key,op_id));')
    emit('CREATE TABLE sync_dirty(entity TEXT NOT NULL,record_key TEXT NOT NULL,PRIMARY KEY(entity,record_key));')
    emit('CREATE TABLE sync_local(entity TEXT NOT NULL,record_key TEXT NOT NULL,deleted INTEGER NOT NULL DEFAULT 0,data TEXT NOT NULL,context_override TEXT);')
    emit('CREATE TABLE sync_sessions(media_id TEXT NOT NULL,mode TEXT NOT NULL,session TEXT NOT NULL,sequence INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(media_id,mode));')
    emit('CREATE TABLE sync_devices(device_id TEXT PRIMARY KEY,token_hash TEXT NOT NULL UNIQUE,name TEXT NOT NULL,revoked INTEGER NOT NULL DEFAULT 0,last_sync INTEGER NOT NULL DEFAULT 0,cursor INTEGER NOT NULL DEFAULT 0);')
    emit('''CREATE TRIGGER sync_emit AFTER INSERT ON sync_local BEGIN
      UPDATE sync_meta SET counter=counter+1,clock=clock+1 WHERE singleton=1;
      INSERT INTO sync_ops(id,actor,counter,clock,entity,record_key,deleted,data,context)
      SELECT lower(hex(randomblob(16))),actor,counter,clock,NEW.entity,NEW.record_key,NEW.deleted,NEW.data,
        COALESCE(NEW.context_override,(SELECT COALESCE(json_group_object(actor,counter),'{}') FROM sync_seen)) FROM sync_meta WHERE singleton=1;
      DELETE FROM sync_local;
    END;''')
    # Compare causal vector knowledge first. Concurrent deletes win. Immutable playlist
    # graves are checked independently so stale updates can never revive an occurrence.
    emit('''CREATE TRIGGER sync_receive AFTER INSERT ON sync_ops BEGIN
      INSERT INTO sync_graves(entity,record_key,op_id,actor,counter,data) SELECT NEW.entity,NEW.record_key,NEW.id,NEW.actor,NEW.counter,NEW.data WHERE NEW.deleted=1 AND NEW.entity IN ('playlists','playlist_entries') ON CONFLICT(entity,record_key,op_id) DO NOTHING;
      UPDATE sync_meta SET clock=MAX(clock,NEW.clock) WHERE singleton=1;
      INSERT INTO sync_seen(actor,counter) VALUES(NEW.actor,NEW.counter) ON CONFLICT(actor) DO UPDATE SET counter=MAX(counter,excluded.counter);
      INSERT INTO sync_seen(actor,counter) SELECT key,value FROM json_each(NEW.context) WHERE true ON CONFLICT(actor) DO UPDATE SET counter=MAX(counter,excluded.counter);
      INSERT INTO sync_state(entity,record_key,actor,counter,clock,op_id,deleted,data,context)
      VALUES(NEW.entity,NEW.record_key,NEW.actor,NEW.counter,NEW.clock,NEW.id,NEW.deleted,NEW.data,NEW.context)
      ON CONFLICT(entity,record_key) DO UPDATE SET actor=excluded.actor,counter=excluded.counter,clock=excluded.clock,op_id=excluded.op_id,deleted=excluded.deleted,data=excluded.data,context=excluded.context
      WHERE COALESCE(json_extract(excluded.context,'$."'||sync_state.actor||'"'),0)>=sync_state.counter OR
        (COALESCE(json_extract(sync_state.context,'$."'||excluded.actor||'"'),0)<excluded.counter AND
          (excluded.deleted>sync_state.deleted OR (excluded.deleted=sync_state.deleted AND
            (excluded.clock>sync_state.clock OR (excluded.clock=sync_state.clock AND excluded.actor>sync_state.actor)))));
      INSERT INTO sync_dirty(entity,record_key) VALUES(NEW.entity,NEW.record_key) ON CONFLICT(entity,record_key) DO NOTHING;
    END;''')
    for table in tables:
        for operation in ['INSERT','UPDATE','DELETE']:
            # Metadata eviction never erases portable records; collection retention is local.
            if operation=='DELETE' and table in ['media','creators','media_creators','recent_collections']:continue
            row='OLD' if operation=='DELETE' else 'NEW'
            when='(SELECT importing=0 FROM sync_meta WHERE singleton=1)'
            if operation=='UPDATE': when+=' AND NEW.revision>OLD.revision'
            emit(f"CREATE TRIGGER sync_{table}_{operation} AFTER {operation} ON {table} WHEN {when} BEGIN INSERT INTO sync_local(entity,record_key,deleted,data) VALUES('{table}',{key(table,row,operation=='DELETE')},{int(operation=='DELETE')},{payload(table,row,operation!='INSERT')}); END;")
    # History is an immutable additive play-event ledger; checkpoint writes cannot add plays.
    for op,amount in [('INSERT','NEW.plays'),('UPDATE','NEW.plays-OLD.plays')]:
        when="(SELECT importing=0 FROM sync_meta WHERE singleton=1)" + (" AND NEW.plays>OLD.plays" if op=='UPDATE' else '')
        emit(f"CREATE TRIGGER sync_history_{op} AFTER {op} ON history WHEN {when} BEGIN INSERT INTO sync_local(entity,record_key,data) VALUES('plays',lower(hex(randomblob(16))),json_object('id',NEW.id,'media_id',{media('NEW')},'mode',NEW.mode,'amount',{amount},'played_at',NEW.played_at,'created_at',NEW.created_at)); END;")
    emit(f"CREATE TRIGGER sync_history_DELETE AFTER DELETE ON history WHEN (SELECT importing=0 FROM sync_meta WHERE singleton=1) BEGIN INSERT INTO sync_local(entity,record_key,data) VALUES('history_clear',lower(hex(randomblob(16))),json_object('mode',OLD.mode,'media_id',{media('OLD')},'resume',0)); END;")
    for op in ['INSERT','UPDATE']:
        emit(f"CREATE TRIGGER sync_positions_{op} AFTER {op} ON positions WHEN (SELECT importing=0 FROM sync_meta WHERE singleton=1) BEGIN INSERT INTO sync_local(entity,record_key,data) SELECT 'positions',NEW.mode||':'||{media('NEW')}||':'||s.session,json_object('id',NEW.id,'media_id',{media('NEW')},'mode',NEW.mode,'seconds',NEW.seconds,'completed',NEW.completed,'session',s.session,'sequence',s.sequence,'created_at',NEW.created_at,'modified_at',NEW.modified_at) FROM sync_sessions s WHERE s.media_id=NEW.media_id AND s.mode=NEW.mode; END;")
    emit(f"CREATE TRIGGER sync_positions_DELETE AFTER DELETE ON positions WHEN (SELECT importing=0 FROM sync_meta WHERE singleton=1) BEGIN INSERT INTO sync_local(entity,record_key,data) VALUES('resume_reset',lower(hex(randomblob(16))),json_object('mode',OLD.mode,'media_id',{media('OLD')})); END;")
    # Seed pre-existing libraries once. Treat each device's prior count as one baseline event.
    for t in tables:
        visible=" WHERE r.is_local=0 OR EXISTS(SELECT 1 FROM playlists p WHERE p.id=r.identity)" if t=='recent_collections' else ''
        emit(f"INSERT INTO sync_local(entity,record_key,data) SELECT '{t}',{key(t,'r')},{payload(t,'r')} FROM {t} r{visible};")
    emit("INSERT INTO sync_local(entity,record_key,data) SELECT 'plays',lower(hex(randomblob(16))),json_object('id',h.id,'media_id','youtube:'||m.service_id,'mode',h.mode,'amount',h.plays,'played_at',h.played_at,'created_at',h.created_at) FROM history h JOIN media m ON m.id=h.media_id;")
    emit("INSERT INTO sync_sessions(media_id,mode,session) SELECT media_id,mode,lower(hex(randomblob(16))) FROM positions;")
    emit("INSERT INTO sync_local(entity,record_key,data) SELECT 'sessions',s.session,json_object('media_id','youtube:'||m.service_id,'mode',s.mode,'session',s.session) FROM sync_sessions s JOIN media m ON m.id=s.media_id;")
    emit("INSERT INTO sync_local(entity,record_key,data) SELECT 'positions',p.mode||':youtube:'||m.service_id||':'||s.session,json_object('id',p.id,'media_id','youtube:'||m.service_id,'mode',p.mode,'seconds',p.seconds,'completed',p.completed,'session',s.session,'sequence',0,'created_at',p.created_at,'modified_at',p.modified_at) FROM positions p JOIN media m ON m.id=p.media_id JOIN sync_sessions s ON s.media_id=p.media_id AND s.mode=p.mode;")
    emit('DELETE FROM sync_dirty;')
    sync='-- Generated by tools/generate-shared.py. Do not edit. Protocol 1, schema 9.\n\n'+'\n\n'.join(sql)+'\n'
    # Materialization is intentionally a separate bounded transaction step. The worker
    # inserts a whole batch first, then resolves foreign keys, so network order is irrelevant.
    mat=['UPDATE sync_meta SET importing=1 WHERE singleton=1;',
         "DELETE FROM recent_collections WHERE EXISTS(SELECT 1 FROM sync_dirty WHERE entity IN ('recent_collections','history_clear'));"]
    # Dirty children retain their marks until their dependencies are available.
    # Only their parent snapshots need to be materialized again.
    for entity,field in [('media','media_id'),('creators','creator_id'),('playlists','playlist_id')]:
        mat.append(f"INSERT INTO sync_dirty(entity,record_key) SELECT '{entity}',json_extract(s.data,'$.{field}') FROM sync_state s JOIN sync_dirty d ON d.entity=s.entity AND d.record_key=s.record_key WHERE json_extract(s.data,'$.{field}') IS NOT NULL ON CONFLICT(entity,record_key) DO NOTHING;")
    def extract(c): return "json_extract(s.data,'$."+c+"')"
    def local_media(c='media_id'):return "(SELECT id FROM media WHERE 'youtube:'||service_id="+extract(c)+')'
    def local_creator():return "(SELECT id FROM creators WHERE 'youtube:'||kind||':'||service_id="+extract('creator_id')+')'
    def local_playlist(c='playlist_id'):return "(SELECT id FROM playlists WHERE (CASE WHEN source='local' THEN id ELSE mode||':'||service_id END)="+extract(c)+')'
    def local_id(t):
        if t=='media':return "(SELECT id FROM media WHERE provider="+extract('provider')+' AND service_id='+extract('service_id')+')'
        if t=='creators':return "(SELECT id FROM creators WHERE provider="+extract('provider')+' AND service_id='+extract('service_id')+' AND kind='+extract('kind')+')'
        if t=='media_creators':return '(SELECT id FROM media_creators WHERE media_id='+local_media()+' AND creator_id='+local_creator()+')'
        if t=='follows':return '(SELECT id FROM follows WHERE creator_id='+local_creator()+')'
        if t=='likes':return '(SELECT id FROM likes WHERE media_id='+local_media()+' AND mode='+extract('mode')+')'
        if t=='feedback':return '(SELECT id FROM feedback WHERE (media_id='+local_media()+' OR creator_id='+local_creator()+') AND mode='+extract('mode')+')'
        if t=='playlists':return "(SELECT id FROM playlists WHERE (CASE WHEN source='local' THEN id ELSE mode||':'||service_id END)=s.record_key)"
        if t=='recent_collections':return '(SELECT id FROM recent_collections WHERE identity='+extract('identity')+' AND kind='+extract('kind')+' AND mode='+extract('mode')+' AND is_local='+extract('is_local')+')'
        return '(SELECT id FROM '+t+' WHERE id='+extract('id')+')'
    grave_block="EXISTS(SELECT 1 FROM sync_graves g WHERE g.entity=s.entity AND g.record_key=s.record_key AND (json_extract(g.data,'$.id')=json_extract(s.data,'$.id') OR COALESCE(json_extract(s.context,'$.\"'||g.actor||'\"'),0)<g.counter))"
    for t in tables:
        if t=='playlist_entries':continue
        cols=columns[t]
        vals=[]
        for c in cols:
            if c=='id':v='COALESCE('+local_id(t)+','+extract(c)+')'
            elif c=='media_id':v=local_media()
            elif c=='creator_id':v=local_creator()
            elif (t=='media' and c in ['music_byline','video_byline','artwork_uri','view_count_text','published_text','published_at']) or (t=='creators' and c=='artwork_uri'):
                # Desktop catalog writes intentionally preserve independently
                # learned credits/artwork when another mode lacks that metadata.
                known="json_extract(fieldop.data,'$."+c+"')"
                predicate=known+'>0' if c=='published_at' else "NULLIF("+known+",'') IS NOT NULL"
                v="COALESCE((SELECT "+known+" FROM sync_ops fieldop WHERE fieldop.entity=s.entity AND fieldop.record_key=s.record_key AND "+predicate+" ORDER BY fieldop.clock DESC,fieldop.actor DESC,fieldop.id DESC LIMIT 1),"+extract(c)+')'
            else:v=extract(c)
            vals.append(v)
        valid="s.entity='"+t+"' AND s.deleted=0 AND NOT "+grave_block
        if 'media_id' in cols and t!='feedback':valid+=' AND '+local_media()+' IS NOT NULL'
        if 'creator_id' in cols and t!='feedback':valid+=' AND '+local_creator()+' IS NOT NULL'
        if t=='feedback':valid+=' AND ('+local_media()+' IS NOT NULL OR '+local_creator()+' IS NOT NULL)'
        if t=='recent_collections':valid+=" AND (json_extract(s.data,'$.is_local')=0 OR EXISTS(SELECT 1 FROM playlists p WHERE p.id=json_extract(s.data,'$.identity'))) AND NOT EXISTS(SELECT 1 FROM sync_state c WHERE c.entity='history_clear' AND (json_extract(c.data,'$.mode') IS NULL OR json_extract(c.data,'$.mode')=json_extract(s.data,'$.mode')) AND json_extract(c.data,'$.media_id') IS NULL AND COALESCE(json_extract(s.context,'$.\"'||c.actor||'\"'),0)<c.counter)"
        # Only changed winners need materializing. Creation of a missing parent also
        # marks pending children dirty; rows with unresolved references remain dirty.
        where=valid+' AND EXISTS(SELECT 1 FROM sync_dirty d WHERE d.entity=s.entity AND d.record_key=s.record_key)'
        if t=='recent_collections':where=valid+" AND EXISTS(SELECT 1 FROM sync_dirty WHERE entity IN ('recent_collections','history_clear'))"
        updates=','.join(c+'=excluded.'+c for c in cols if c not in ['id','created_at','revision'])+',revision='+t+'.revision+1'
        mat.append(f"INSERT INTO {t}({','.join(cols)}) SELECT {','.join(vals)} FROM sync_state s WHERE {where} ON CONFLICT(id) DO UPDATE SET {updates};")
        if t in ['likes','follows','feedback']:
            mat.append(f"DELETE FROM {t} WHERE id IN (SELECT {local_id(t)} FROM sync_state s WHERE s.entity='{t}' AND s.deleted=1);")
    dead_playlists="SELECT p.id FROM playlists p JOIN sync_state s ON s.entity='playlists' AND s.record_key=(CASE WHEN p.source='local' THEN p.id ELSE p.mode||':'||p.service_id END) WHERE s.deleted=1 OR "+grave_block
    mat += ["UPDATE download_owners SET kind='individual',playlist_id=NULL,modified_at=modified_at+1,revision=revision+1 WHERE id IN (SELECT MIN(o.id) FROM download_owners o WHERE o.playlist_id IN ("+dead_playlists+") AND NOT EXISTS(SELECT 1 FROM download_owners individual WHERE individual.file_id=o.file_id AND individual.kind='individual') GROUP BY o.file_id);",
            "UPDATE download_requests SET playlist_id=NULL WHERE id IN (SELECT MIN(q.id) FROM download_requests q WHERE q.playlist_id IN ("+dead_playlists+") AND NOT EXISTS(SELECT 1 FROM download_requests individual WHERE individual.job_id=q.job_id AND individual.playlist_id IS NULL) GROUP BY q.job_id);",
            "DELETE FROM download_owners WHERE playlist_id IN ("+dead_playlists+");",
            "DELETE FROM playlist_entries WHERE playlist_id IN ("+dead_playlists+");",
            "DELETE FROM recent_collections WHERE is_local=1 AND identity IN (SELECT record_key FROM sync_graves WHERE entity='playlists');",
            "DELETE FROM playlists WHERE id IN ("+dead_playlists+");"]
    # Rebuild only touched playlists. Rank by desired ordinal and immutable entry ID;
    # per-entry registers preserve all independent additions and duplicate occurrences.
    affected="SELECT json_extract(s.data,'$.playlist_id') FROM sync_state s JOIN sync_dirty d ON d.entity=s.entity AND d.record_key=s.record_key WHERE s.entity='playlist_entries'"
    mat.append("DELETE FROM playlist_entries WHERE playlist_id IN (SELECT id FROM playlists p WHERE (CASE WHEN p.source='local' THEN p.id ELSE p.mode||':'||p.service_id END) IN ("+affected+"));")
    cols=columns['playlist_entries'];vals=[]
    for c in cols:
        if c=='playlist_id':v=local_playlist()
        elif c=='media_id':v=local_media()
        elif c=='ordinal':v="ROW_NUMBER() OVER (PARTITION BY json_extract(s.data,'$.playlist_id') ORDER BY json_extract(s.data,'$.ordinal'),s.record_key)-1"
        else:v=extract(c)
        vals.append(v)
    parent_grave="EXISTS(SELECT 1 FROM sync_graves g WHERE g.entity='playlists' AND g.record_key=json_extract(s.data,'$.playlist_id') AND COALESCE(json_extract(s.context,'$.\"'||g.actor||'\"'),0)<g.counter)"
    mat.append("INSERT INTO playlist_entries("+','.join(cols)+") SELECT "+','.join(vals)+" FROM sync_state s WHERE s.entity='playlist_entries' AND s.deleted=0 AND "+local_playlist()+" IS NOT NULL AND ("+local_media()+" IS NOT NULL OR json_extract(s.data,'$.unavailable')=1) AND NOT "+grave_block+" AND NOT "+parent_grave+" AND json_extract(s.data,'$.playlist_id') IN ("+affected+");")
    # Valid plays must have observed every applicable clear. No wall-clock ordering.
    valid_play="s.entity='plays' AND s.deleted=0 AND NOT EXISTS(SELECT 1 FROM sync_state c WHERE c.entity='history_clear' AND (json_extract(c.data,'$.mode') IS NULL OR json_extract(c.data,'$.mode')=json_extract(s.data,'$.mode')) AND (json_extract(c.data,'$.media_id') IS NULL OR json_extract(c.data,'$.media_id')=json_extract(s.data,'$.media_id')) AND COALESCE(json_extract(s.context,'$.\"'||c.actor||'\"'),0)<c.counter)"
    mat.append('DELETE FROM history WHERE EXISTS(SELECT 1 FROM sync_dirty WHERE entity IN (\'plays\',\'history_clear\'));')
    mat.append("INSERT INTO history(id,media_id,mode,played_at,plays,created_at,modified_at) SELECT MIN(json_extract(s.data,'$.id')),"+local_media()+",json_extract(s.data,'$.mode'),MAX(json_extract(s.data,'$.played_at')),SUM(json_extract(s.data,'$.amount')),MIN(json_extract(s.data,'$.created_at')),MAX(json_extract(s.data,'$.played_at')) FROM sync_state s WHERE "+valid_play+' AND '+local_media()+" IS NOT NULL AND EXISTS(SELECT 1 FROM sync_dirty WHERE entity IN ('plays','history_clear')) GROUP BY json_extract(s.data,'$.media_id'),json_extract(s.data,'$.mode');")
    # Resume winners are selected by session creation, then the session-local sequence.
    # Delayed checkpoints can never make an older session newer than a reset/new play.
    valid_position="s.entity='positions' AND s.deleted=0 AND session.entity='sessions' AND session.record_key=json_extract(s.data,'$.session') AND NOT EXISTS(SELECT 1 FROM sync_state c WHERE c.entity='resume_reset' AND (json_extract(c.data,'$.mode') IS NULL OR json_extract(c.data,'$.mode')=json_extract(s.data,'$.mode')) AND (json_extract(c.data,'$.media_id') IS NULL OR json_extract(c.data,'$.media_id')=json_extract(s.data,'$.media_id')) AND COALESCE(json_extract(session.context,'$.\"'||c.actor||'\"'),0)<c.counter)"
    mat.append("DELETE FROM positions WHERE EXISTS(SELECT 1 FROM sync_dirty WHERE entity IN ('positions','sessions','resume_reset','history_clear'));")
    ranked="SELECT s.data,ROW_NUMBER() OVER(PARTITION BY json_extract(s.data,'$.media_id'),json_extract(s.data,'$.mode') ORDER BY session.clock DESC,session.actor DESC,json_extract(s.data,'$.sequence') DESC,s.op_id DESC) winner FROM sync_state s JOIN sync_state session ON "+valid_position
    mat.append("INSERT INTO positions(id,media_id,mode,seconds,completed,created_at,modified_at) SELECT json_extract(s.data,'$.id'),"+local_media()+",json_extract(s.data,'$.mode'),json_extract(s.data,'$.seconds'),json_extract(s.data,'$.completed'),json_extract(s.data,'$.created_at'),json_extract(s.data,'$.modified_at') FROM ("+ranked+") s WHERE winner=1 AND "+local_media()+" IS NOT NULL AND EXISTS(SELECT 1 FROM sync_dirty WHERE entity IN ('positions','sessions','resume_reset','history_clear'));")
    mat.append("DELETE FROM recent_collections WHERE id IN (SELECT id FROM (SELECT id,ROW_NUMBER() OVER(PARTITION BY mode ORDER BY played_at DESC,id) AS rank FROM recent_collections) WHERE rank>24);")
    # Unresolved children survive a batch boundary and are retried after their
    # parent arrives. Completed rows and durable deletions no longer need work.
    for t in tables:
        mat.append(f"DELETE FROM sync_dirty WHERE entity='{t}' AND record_key IN (SELECT s.record_key FROM sync_state s WHERE s.entity='{t}' AND (s.deleted=1 OR "+grave_block+f" OR {local_id(t)} IS NOT NULL));")
    mat.append("DELETE FROM sync_dirty WHERE entity IN ('history_clear','resume_reset','sessions');")
    mat.append("DELETE FROM sync_dirty WHERE entity IN ('plays','positions') AND record_key IN (SELECT s.record_key FROM sync_state s WHERE s.entity IN ('plays','positions') AND "+local_media()+" IS NOT NULL AND (s.entity='plays' OR EXISTS(SELECT 1 FROM sync_state session WHERE session.entity='sessions' AND session.record_key=json_extract(s.data,'$.session'))));")
    mat.append('UPDATE sync_meta SET importing=0 WHERE singleton=1;')
    materialize='-- Generated by tools/generate-shared.py. Apply after validating and inserting a complete batch.\n\n'+'\n\n'.join(mat)+'\n'
    outputs={'shared/schema-v8.sql':schema,'shared/sync-model.json':json.dumps(model,indent=2)+'\n','shared/sync-v1.sql':sync,'shared/materialize-v1.sql':materialize,'shared/schema-v8.statements.json':json.dumps(statements(schema),indent=2)+'\n','shared/sync-v1.statements.json':json.dumps(statements(sync),indent=2)+'\n','shared/materialize-v1.statements.json':json.dumps(statements(materialize),indent=2)+'\n'}
    outputs['src/storage/shared-schema.vala']='// Generated by tools/generate-shared.py; edit shared/schema-v8.sql or the generator.\nnamespace Anthology.Storage {\n    internal class SharedSchema : Object {\n        public const string BASE = """'+schema+'""";\n        public const string SYNC = """'+sync+'""";\n        public const string MATERIALIZE = """'+materialize+'""";\n    }\n}\n'
    fixtures=SHARED/'protocol-v1-fixtures.json'
    if fixtures.exists():outputs['shared/protocol-v1-fixtures.json']=fixtures.read_text()
    outputs['shared/manifest.json']=json.dumps({'schema_version':9,'protocol_version':1,'files':{p.removeprefix('shared/'):hashlib.sha256(v.encode()).hexdigest() for p,v in outputs.items() if p.startswith('shared/')}},indent=2)+'\n'
    return outputs

if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--check',action='store_true');args=parser.parse_args()
    bad=[]
    for path,value in build().items():
        dest=ROOT/path
        if args.check:
            if not dest.exists() or dest.read_text()!=value:bad.append(path)
        else:dest.parent.mkdir(parents=True,exist_ok=True);dest.write_text(value)
    if bad:sys.exit('Shared schema drift: '+', '.join(bad)+'; run tools/generate-shared.py')
