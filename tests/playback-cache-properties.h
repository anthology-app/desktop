#pragma once
#include <glib.h>
double anthology_test_player_number(const char *name);
int anthology_test_player_flag(const char *name);
gboolean anthology_test_video_driver(const char *name);
gboolean anthology_test_video_bounded_ranges(void);
gboolean anthology_test_lavf_ranges(void);
