# GTK diagnostic stacks

Captured with GDB on GTK 4.24.2 and libadwaita 1.10.0. Frames start at the log writer. Addresses, arguments, paths and process identifiers are omitted. Unresolved frames are marked `???`. See [diagnostics and reproductions](reliability.md#diagnostics-and-reproductions).

## Duplicate presentation feedback

```text
#0  g_log_writer_default  libglib-2.0.so.0
#1  g_log_structured_array  libglib-2.0.so.0
#2  g_log_structured_standard  libglib-2.0.so.0
#3  gdk_frame_timings_presented  gdkframetimings.c:549
#4  gdk_frame_clock_presented  gdkframeclock.c:1036
#5  gdk_wayland_presentation_feedback_presented  gdkwaylandpresentationtime.c:117
#6  ???  libffi.so.8
#7  ???  libffi.so.8
#8  ffi_call  libffi.so.8
#9  wl_closure_invoke  connection.c:1243
#10 dispatch_event  wayland-client.c:1732
#11 dispatch_queue  wayland-client.c:1878
#12 wl_display_dispatch_queue_pending  wayland-client.c:2243
#13 _gdk_wayland_display_queue_events  gdkeventsource.c:312
#14 gdk_display_get_event  gdkdisplay.c:512
#15 gdk_event_source_dispatch  gdkeventsource.c:371
#16 ???  libglib-2.0.so.0
#17 ???  libglib-2.0.so.0
#18 g_main_context_iteration  libglib-2.0.so.0
#19 g_application_run  libgio-2.0.so.0
#20 _vala_main  test_mini_player_actions.vala:376
#21 main  test_mini_player_actions.vala:356
```

## Popup throttling hint

```text
#0  g_log_writer_default  libglib-2.0.so.0
#1  g_log_structured_array  libglib-2.0.so.0
#2  g_log_default_handler  libglib-2.0.so.0
#3  g_logv  libglib-2.0.so.0
#4  g_log  libglib-2.0.so.0
#5  g_warn_message  libglib-2.0.so.0
#6  gdk_frame_timings_throttling_hint  gdkframetimings.c:443
#7  gdk_frame_clock_start  gdkframeclock.c:487
#8  gdk_surface_thaw_updates  gdksurface.c:1549
#9  gdk_surface_thaw_updates  gdksurface.c:1536
#10 show_popup  gdkpopup-wayland.c:1294
#11 gdk_wayland_surface_present_popup  gdkpopup-wayland.c:1352
#12 present_popup  gtkpopover.c:689
#13 gtk_popover_show  gtkpopover.c:1182
#14 ???  libgobject-2.0.so.0
#15 g_signal_emit_valist  libgobject-2.0.so.0
#16 g_signal_emit  libgobject-2.0.so.0
#17 gtk_widget_show  gtkwidget.c:2865
#18 gtk_menu_button_toggled  gtkmenubutton.c:326
#19 ???  libgobject-2.0.so.0
#20 g_signal_emit_valist  libgobject-2.0.so.0
#21 g_signal_emit  libgobject-2.0.so.0
#22 gtk_toggle_button_set_active  gtktogglebutton.c:450
#23 open_options_co  test_mini_player_actions.vala:110
#24 open_options  test_mini_player_actions.c:3114
#25 exercise_co  test_mini_player_actions.vala:210
#26 exercise_ready  test_mini_player_actions.vala:154
#27 ???  libgio-2.0.so.0
#28 delay_co  test_mini_player_actions.vala:24
#29 __lambda6_  test_mini_player_actions.vala:25
#30 ___lambda6__gsource_func  test_mini_player_actions.c:1851
#31 ???  libglib-2.0.so.0
#32 ???  libglib-2.0.so.0
#33 ???  libglib-2.0.so.0
#34 g_main_context_iteration  libglib-2.0.so.0
#35 g_application_run  libgio-2.0.so.0
#36 _vala_main  test_mini_player_actions.vala:376
#37 main  test_mini_player_actions.vala:356
```

## SVG clock reversal

```text
#0  g_log_writer_default  libglib-2.0.so.0
#1  g_log_structured_array  libglib-2.0.so.0
#2  g_log_structured_standard  libglib-2.0.so.0
#3  gtk_svg_advance  gtksvg.c:2422
#4  gtk_svg_advance  gtksvg.c:2415
#5  g_closure_invoke  libgobject-2.0.so.0
#6  ???  libgobject-2.0.so.0
#7  ???  libgobject-2.0.so.0
#8  g_signal_emit_valist  libgobject-2.0.so.0
#9  g_signal_emit  libgobject-2.0.so.0
#10 gdk_frame_clock_run_update  gdkframeclock.c:1187
#11 gdk_frame_clock_frame  gdkframeclock.c:1319
#12 gdk_frame_clock_source_cb  gdkframeclockidle.c:362
#13 ???  libglib-2.0.so.0
#14 ???  libglib-2.0.so.0
#15 ???  libglib-2.0.so.0
#16 g_main_context_iteration  libglib-2.0.so.0
#17 g_application_run  libgio-2.0.so.0
#18 _vala_main  test_application.vala:5159
#19 main  test_application.vala:5109
```

## Standalone clamp measurement

```text
#0  g_log_writer_default  libglib-2.0.so.0
#1  g_log_structured_array  libglib-2.0.so.0
#2  g_log_structured_standard  libglib-2.0.so.0
#3  gtk_widget_query_size_for_orientation  gtksizerequest.c:311
#4  _vala_main
#5  main
```
