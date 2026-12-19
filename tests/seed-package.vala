// A genuine version-1 library for installed-package migration checks.
int main (string[] args) {
    if (args.length != 2) return 2;
    try {
        var db = new Anthology.Storage.Database (args[1], 1);
        db.exec ("""
            INSERT INTO media(id,provider,service_id,kind,title,duration,is_live,created_at,modified_at)
                VALUES('package-media','youtube','aaaaaaaaaaa','video','Package fixture',60,0,1,1);
            INSERT INTO likes(id,media_id,mode,created_at,modified_at)
                VALUES('package-like','package-media','video',1,1);
            """);
        return 0;
    } catch (Error e) {
        stderr.printf ("Cannot create package migration fixture\n");
        return 1;
    }
}
