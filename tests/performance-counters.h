#pragma once
#include <gio/gio.h>
void anthology_test_reset_counters(void);
int anthology_test_audio_reads(void);
int anthology_test_hashes(void);
int anthology_test_sql_prepares(void);
int anthology_test_directory_scans(void);
int anthology_test_timers(void);
