#pragma once
#include <glib.h>
void anthology_test_normalization_reset(void);
void anthology_test_normalization_hold_enable(void);
gboolean anthology_test_normalization_late_ready(void);
void anthology_test_normalization_release_failure(void);
void anthology_test_normalization_fail_remove(void);
void anthology_test_normalization_deferred_failure(void);
int anthology_test_normalization_filter_count(const char *label);
int anthology_test_normalization_rewrites(void);
char *anthology_test_normalization_diagnostics(void);
void anthology_test_ytdl_unavailable(gboolean missing);
void anthology_test_late_http_error(gboolean next_file);
