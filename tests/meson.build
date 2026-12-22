# Local fixtures create and delete many temporary files. Keep their metadata
# operations off the user's session bus, including in non-graphical builds.
add_test_setup('local_files', env: ['GIO_USE_VFS=local'], is_default: true)

helper_tests = executable('test-helper', backend_sources + files('test_helper.vala'), dependencies: backend_deps)
link_tests = executable('test-links', link_sources + files('test_links.vala'), dependencies: [gio],
  c_args: ['-DGETTEXT_PACKAGE="anthology"'])
test('YouTube links and timestamps', link_tests, timeout: 15)
library_tests = executable('test-library', files('test_library.vala'), dependencies: storage_dep, include_directories: include_directories('../src/storage'))
package_seed = executable('seed-package', files('seed-package.vala'), dependencies: storage_dep, include_directories: include_directories('../src/storage'))
test('local library persistence', library_tests, timeout: 30)
verification_tests = executable('test-file-verification', files('test_file_verification.vala', 'verification-reads.c'),
  dependencies: storage_dep, link_args: ['-Wl,--wrap=read'])
test('cached playback verification and file changes', verification_tests, timeout: 15)
backup_tests = executable('test-backup', files('test_backup.vala'), dependencies: storage_dep, include_directories: include_directories('../src/storage'))
test('portable library backup and atomic restore', backup_tests, timeout: 30)
playlist_artwork_tests = executable('test-playlist-artwork', files('test_playlist_artwork.vala'), dependencies: storage_dep)
test('local playlist covers ranked by listening history', playlist_artwork_tests, timeout: 30)
sync_storage_tests = executable('test-sync', files('test_sync.vala'), dependencies: storage_dep, include_directories: include_directories('../src/storage'))
test('durable sync protocol, causal history and shared schema', sync_storage_tests, args: [files('../shared/protocol-v1-fixtures.json')[0]], timeout: 30)
test('cross-platform shared sync SQL and schema drift', python, args: [files('test_shared_sync.py')[0]], timeout: 30)
test('helper lifecycle and protocol', helper_tests, args: [python.full_path(), files('mock_helper.py')[0]], timeout: 30)
test('bounded music pagination', python, args: [files('test_pagination.py')[0]])
test('music normalization and requests', python, args: [files('test_music.py')[0]])
test('native package inputs', python, args: [files('test_packaging.py')[0]], timeout: 30)
test('managed yt-dlp installation and fallback', python, args: [files('test_managed_extractor.py')[0]], timeout: 30)
test('download progress and outputs', python, args: [files('test_downloads.py')[0]])
download_tests = executable('test-download-job', backend_sources + download_sources + files('test_download_job.vala'), dependencies: backend_deps)
test('download staging and cancellation', download_tests, args: [python.full_path(), files('mock_download.py')[0]], timeout: 15)
test('video normalization', deno, args: ['test', '--cached-only', '--frozen', '--allow-read',
  '--config', files('../deno.json')[0], '--lock', files('../deno.lock')[0], files('test_video.js')[0]])
test('video protocol framing', python, args: [files('test_video_protocol.py')[0], deno.full_path()])
test('bounded storyboard preview parsing', deno, args: ['test', '--cached-only', '--frozen', '--allow-read',
  '--config', files('../deno.json')[0], '--lock', files('../deno.lock')[0], files('test_preview.js')[0]])
test('explicit helper proxy routing and credential isolation', python, args: [files('test_proxy_helpers.py')[0]])
test('explicit video-helper proxy routing', deno, args: ['test', '--cached-only', '--frozen', '--allow-read',
  '--config', files('../deno.json')[0], '--lock', files('../deno.lock')[0], files('test_proxy_video.js')[0]])
if get_option('native_app')
  mcp_tests = executable('test-mcp', files('playback-doubles.vala', 'test_mcp.vala'),
    dependencies: core_dep, c_args: app_c_args)
  test('local MCP stdio, tool calls and server lifecycle', mcp_tests, args: [app.full_path()], depends: app, timeout: 30)
  performance_counters = files('performance-counters.c')
  performance_links = ['-Wl,--wrap=read', '-Wl,--wrap=__read_chk', '-Wl,--wrap=g_file_get_contents', '-Wl,--wrap=g_compute_checksum_for_data',
    '-Wl,--wrap=sqlite3_prepare_v2', '-Wl,--wrap=g_file_enumerate_children_async', '-Wl,--wrap=g_timeout_add_full']
  budget_tests = executable('test-request-budget', files('test_request_budget.vala') + performance_counters,
    dependencies: core_dep, c_args: app_c_args, link_args: performance_links,
    include_directories: include_directories('.', '../src', '../src/storage'))
  test('browsing request order, cancellation and wakeups', budget_tests, timeout: 15)
  search_tests = executable('test-search', files('test_search.vala'),
    dependencies: core_dep, c_args: app_c_args,
    include_directories: include_directories('../src', '../src/storage'))
  test('local search history and optional live suggestions', search_tests, timeout: 30)
  autoplay_context_tests = executable('test-autoplay-context', files('playback-doubles.vala', 'test_autoplay_context.vala'),
    dependencies: core_dep, c_args: app_c_args,
    include_directories: include_directories('../src', '../src/storage'))
  test('session-aware autoplay and repeat avoidance', autoplay_context_tests, timeout: 45)
  normalization_tests = executable('test-normalization', files('playback-doubles.vala', 'test_normalization.vala'),
    dependencies: core_dep, c_args: app_c_args,
    include_directories: include_directories('../src', '../src/storage'))
  test('optional Music loudness normalization and mode isolation', normalization_tests, timeout: 30)
  proxy_tests = executable('test-proxy', files('test_proxy.vala'),
    dependencies: core_dep, c_args: app_c_args,
    include_directories: include_directories('../src', '../src/storage'))
  test('network proxy routing, secrets and preference persistence', proxy_tests, timeout: 30)
  feedback_tests = executable('test-library-feedback', files('test_library_feedback.vala'),
    dependencies: core_dep, c_args: app_c_args,
    include_directories: include_directories('../src', '../src/storage'))
  test('local action receipts and version-checked undo', feedback_tests, timeout: 30)
  feedback_ui_tests = executable('test-action-feedback-ui', files('playback-doubles.vala', 'test_action_feedback_ui.vala'),
    dependencies: ui_dep, c_args: app_c_args,
    include_directories: include_directories('../src', '../src/storage'))
  continuity_tests = executable('test-artwork-continuity', files('test_artwork_continuity.vala'),
    dependencies: ui_dep, c_args: app_c_args,
    include_directories: include_directories('../src', '../src/storage'))
  decode_links = ['-Wl,--wrap=gdk_pixbuf_new_from_stream_at_scale', '-Wl,--wrap=gdk_texture_new_for_pixbuf']
  hover_tests = executable('test-hover-preview', files('test_hover_preview.vala', 'artwork-decode-probe.c'),
    dependencies: ui_dep, c_args: app_c_args, link_args: decode_links,
    include_directories: include_directories('../src', '../src/storage'))
  network_preferences_tests = executable('test-network-preferences', files('test_network_preferences.vala'),
    dependencies: ui_dep, c_args: app_c_args,
    include_directories: include_directories('../src', '../src/storage'))
  backend_proxy_tests = executable('test-backend-proxy', files('test_backend_proxy.vala'),
    dependencies: core_dep, c_args: app_c_args,
    include_directories: include_directories('../src', '../src/storage'))
  mini_player_tests = executable('test-mini-player-actions', files('playback-doubles.vala', 'test_mini_player_actions.vala'),
    dependencies: ui_dep, c_args: app_c_args,
    include_directories: include_directories('../src', '../src/storage'))
  search_ui_tests = executable('test-search-ui', files('test_search_ui.vala'),
    dependencies: ui_dep, c_args: app_c_args,
    include_directories: include_directories('../src', '../src/storage'))
  help_tests = executable('test-help', files('playback-doubles.vala', 'test_help.vala'),
    dependencies: ui_dep, c_args: app_c_args,
    include_directories: include_directories('../src', '../src/storage'))
  native_playback_tests = executable('test-native-playback', files('test_native_playback.vala', 'normalization-faults.c', '../src/playback/mpv-native.vapi'),
    dependencies: [gio, gtk], link_with: playback_bridge, include_directories: include_directories('.', '../src'),
    link_args: ['-Wl,--wrap=mpv_create', '-Wl,--wrap=mpv_command_async', '-Wl,--wrap=mpv_command',
      '-Wl,--wrap=mpv_wait_event', '-Wl,--wrap=mpv_set_property', '-Wl,--wrap=mpv_set_option_string'])
  test('native playback wakeups and prepared audio', native_playback_tests, timeout: 20)
  native_proxy_probe = executable('native-proxy-probe', files('native_proxy_probe.vala', 'proxy-inspect.c'),
    dependencies: core_dep, c_args: app_c_args,
    include_directories: include_directories('.', '../src', '../src/storage'), link_args: ['-Wl,--wrap=mpv_create'])
  test('native HTTPS proxy routing and no direct fallback', python,
    args: [files('test_native_proxy.py')[0], native_proxy_probe.full_path()], timeout: 30)
  video_fixture_properties = static_library('video-fixture-properties', 'playback-cache-properties.c',
    dependencies: [gio, mpv, dependency('libavformat'), dependency('libavutil')])
  video_buffer_tests = executable('test-video-buffer', files('test_video_buffer.vala', '../src/playback/mpv-native.vapi'),
    dependencies: [gio, gtk, soup], link_with: [playback_bridge, video_fixture_properties],
    include_directories: include_directories('.', '../src'), link_args: ['-Wl,--wrap=mpv_create'])
  test('video read-ahead disk cache and bounded HTTP ranges', video_buffer_tests, timeout: 30)
  improvement_tests = executable('test-playback-improvements', files('playback-doubles.vala', 'test_playback_improvements.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('prepared transitions and bounded playback recovery', improvement_tests, args: [
    '-x', '/playback/improvements/interruption', '-x', '/playback/improvements/automatic-video-quality'], timeout: 45)
  test('automatic quality during sustained and recovering stalls', improvement_tests,
    args: ['-p', '/playback/improvements/automatic-video-quality'], timeout: 40)
  test('early EOF and frozen playback recovery', improvement_tests, args: ['-p', '/playback/improvements/interruption'], timeout: 55)
  health_tests = executable('test-helper-health', files('test_helper_health.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('offline playback helper diagnostics', health_tests, timeout: 30)
  helper_preferences_tests = executable('test-helper-preferences', files('playback-doubles.vala', 'test_helper_preferences.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  measure_playback = executable('measure-playback', files('measure_playback.vala', 'measurement-seek.vala', 'measurement-poll.c'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  controls_tests = executable('test-playback-controls', files('playback-doubles.vala', 'test_playback_controls.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  comments_tests = executable('test-comments', files('test_comments.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  window_state_tests = executable('test-window-state', files('playback-doubles.vala', 'test_window_state.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args,
    vala_args: gtk.version().version_compare('>=4.20') ? ['--define=GTK_HAS_TOPLEVEL_CAPABILITIES'] : [])
  library_refresh_tests = executable('test-library-refresh', files('playback-doubles.vala', 'test_library_refresh.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('incremental library model retention', library_refresh_tests, timeout: 30)
  queue_view_tests = executable('test-queue-view', files('playback-doubles.vala', 'test_queue_view.vala'),
    dependencies: ui_dep, c_args: app_c_args)
  download_ui_tests = executable('test-download-ui', files('playback-doubles.vala', 'test_download_ui.vala', 'file-path-probe.c'),
    dependencies: ui_dep,
    link_args: ['-Wl,--wrap=g_file_new_for_path', '-Wl,--wrap=g_file_get_path',
      '-Wl,--wrap=g_app_info_launch_default_for_uri', '-Wl,--wrap=g_app_info_launch_default_for_uri_async'],
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  share_tests = executable('test-share', files('playback-doubles.vala', 'test_share.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  creator_follow_tests = executable('test-creator-follow', files('playback-doubles.vala', 'test_creator_follow.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  media_actions_tests = executable('test-media-actions', files('playback-doubles.vala', 'test_media_actions.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  menu_context_tests = executable('test-menu-contexts', files('playback-doubles.vala', 'test_menu_contexts.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  subscriptions_tests = executable('test-subscriptions', files('playback-doubles.vala', 'test_subscriptions.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  description_tests = executable('test-description', files('playback-doubles.vala', 'test_description.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  music_cache_tests = executable('test-music-cache', files('test_music_cache.vala') + performance_counters,
    dependencies: core_dep,
    include_directories: include_directories('.', '../src', '../src/storage'), c_args: app_c_args, link_args: performance_links)
  test('persistent music cache and shared playback bytes', music_cache_tests, timeout: 60)
  artwork_tests = executable('test-artwork', files('test_artwork.vala', 'artwork-decode-probe.c') + performance_counters,
    dependencies: ui_dep,
    include_directories: include_directories('.', '../src', '../src/storage'), c_args: app_c_args, link_args: performance_links + decode_links)
  test('artwork cache and cancellation', artwork_tests, timeout: 30)
  download_artwork_tests = executable('test-download-artwork', files('test_download_artwork.vala'),
    dependencies: core_dep, c_args: app_c_args)
  test('offline downloaded artwork and thumbnail retention', download_artwork_tests, timeout: 30)
  installed_probe = executable('check-installed', files('check-installed.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  desktop_seed = executable('seed-desktop', files('seed_desktop.vala'),
    dependencies: library_deps, link_with: library, include_directories: include_directories('../src/storage'))
  desktop_tests = executable('test-desktop', files('playback-doubles.vala', 'test_desktop.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  dbus_run_session = find_program('dbus-run-session')
  test('desktop protocols and lifecycle', dbus_run_session, args: ['--', desktop_tests.full_path()],
    depends: desktop_tests, timeout: 30)
  recommendation_tests = executable('test-recommendations', files('playback-doubles.vala', 'test_recommendations.vala') + performance_counters,
    dependencies: core_dep,
    include_directories: include_directories('.', '../src', '../src/storage'), c_args: app_c_args, link_args: performance_links)
  test('local recommendations and autoplay', recommendation_tests, timeout: 30)
  video_queue_tests = executable('test-video-queue', files('playback-doubles.vala', 'test_video_queue.vala'),
    dependencies: core_dep, c_args: app_c_args)
  test('video sessions explicit queues and autoplay countdown', video_queue_tests, timeout: 30)
  radio_tests = executable('test-radio', files('playback-doubles.vala', 'test_radio.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('music radio and queue lifecycle', radio_tests, timeout: 30)
  manager_tests = executable('test-download-manager', files('test_download_manager.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('download manager and safe ownership', manager_tests, timeout: 30)
  cleanup_tests = executable('test-download-cleanup', files('test_download_cleanup.vala', 'cleanup-faults.c'),
    dependencies: core_dep,
    include_directories: include_directories('.', '../src', '../src/storage'), c_args: app_c_args,
    link_args: ['-Wl,--wrap=fsync', '-Wl,--wrap=renameat2'])
  test('durable download cleanup and restart recovery', cleanup_tests, timeout: 30)
  downloads_live = executable('test-downloads-live', files('live_downloads.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  refresh_tests = executable('test-library-service', files('test_library_service.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('library refresh and restart', refresh_tests, timeout: 30)
  subscription_refresh_tests = executable('test-subscription-refresh', files('test_subscription_refresh.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('subscription provider refresh cache and unsubscribe races', subscription_refresh_tests, timeout: 45)
  subscription_paging_tests = executable('test-subscription-paging', files('test_subscription_paging.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('older subscription pages and bounded cache checkpoints', subscription_paging_tests, timeout: 45)
  playback_tests = executable('test-playback', files('playback-doubles.vala', 'test_playback.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('playback coordination and restoration', playback_tests, timeout: 30)
  preload_tests = executable('test-preloading', files('playback-doubles.vala', 'test_preloading.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('music preloading and bounded temporary audio', preload_tests, timeout: 30)
  music_fallback_tests = executable('test-music-fallback', files('playback-doubles.vala', 'test_music_fallback.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('music recording fallback matching cache and cancellation', music_fallback_tests, timeout: 30)
  community_tests = executable('test-community', files('test_community.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('optional community services and response validation', community_tests, timeout: 30)
  application_tests = executable('test-application', files('playback-doubles.vala', 'test_application.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  playlist_loading_tests = executable('test-playlist-loading', files('playback-doubles.vala', 'test_playlist_loading.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  playlist_artwork_ui_tests = executable('test-playlist-artwork-ui', files('test_playlist_artwork_ui.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  community_live = executable('test-community-live', files('live_community.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  library_live = executable('test-library-live', files('live_library.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  application_live = executable('test-application-live', files('live_application.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  if get_option('ui_tests')
    carousel_tests = executable('test-carousel', files('test_carousel.vala'), dependencies: ui_dep, c_args: app_c_args)
    test('carousel releases cards and controls', carousel_tests, suite: 'ui')
    icon_tests = executable('test-icons', files('test_icons.vala'), dependencies: ui_dep, c_args: app_c_args)
    test('symbolic icons resolve in Adwaita', icon_tests, args: [meson.project_source_root()], suite: 'ui')
    browse_tests = executable('test-browse', files('test_browse.vala'), dependencies: ui_dep, c_args: app_c_args)
    test('provider retry buttons and virtual browse paging', browse_tests, timeout: 45, suite: 'ui', is_parallel: false)
    test('search deduplication and repeated continuation', browse_tests, args: ['--cursor-cycle'], timeout: 15, suite: 'ui')
    test('Watch suggestions stop at repeated continuation', browse_tests, args: ['--watch-cursor-cycle'],
      timeout: 15, suite: 'ui', is_parallel: false)
    timeline_tests = executable('test-watch-timeline', files('playback-doubles.vala', 'test_watch_timeline.vala'),
      dependencies: ui_dep, c_args: app_c_args)
    test('watch page chapter navigation', timeline_tests, timeout: 45, suite: 'ui', is_parallel: false)
    test('saved playlist loading retry and refresh continuity', playlist_loading_tests,
      timeout: 30, suite: 'ui', is_parallel: false)
    test('playlist cover collage layouts and cancellation', playlist_artwork_ui_tests,
      timeout: 30, suite: 'ui', is_parallel: false)
    test('mini-player shared actions, keyboard access and responsive layout', mini_player_tests,
      timeout: 45, suite: 'ui', is_parallel: false)
    test('native playback proxy preparation, mode and generation guards', backend_proxy_tests,
      timeout: 30, suite: 'ui', is_parallel: false)
    test('network preferences proxy modes, credentials and narrow layout', network_preferences_tests,
      timeout: 30, suite: 'ui', is_parallel: false)
    test('responsive hover previews, caching and cancellation', hover_tests,
      timeout: 30, suite: 'ui', is_parallel: false)
    test('local action feedback, Undo and keyboard focus', feedback_ui_tests,
      timeout: 30, suite: 'ui', is_parallel: false)
    test('warm artwork continuity and stale-response protection', continuity_tests,
      timeout: 30, suite: 'ui', is_parallel: false)
    test('Help menu guidance shortcuts and appearance', help_tests,
      timeout: 30, suite: 'ui', is_parallel: false)
    welcome_tests = executable('test-welcome-dialog', files('test_welcome_dialog.vala'), dependencies: ui_dep, c_args: app_c_args)
    test('first-run playback setup, skip, cancellation and retry', welcome_tests,
      timeout: 30, suite: 'ui', is_parallel: false)
    test('search suggestions keyboard navigation and privacy settings', search_ui_tests,
      timeout: 30, suite: 'ui', is_parallel: false)
    test('header search toggle and media view teardown', application_tests, env: ['ANTHOLOGY_UI_CHECK=search-toggle'],
      timeout: 30, suite: 'ui', is_parallel: false)
    test('independent playback and search history preferences', application_tests, env: ['ANTHOLOGY_UI_CHECK=history-preferences'],
      timeout: 30, suite: 'ui', is_parallel: false)
    test('MCP preferences switch keyboard access and appearance', application_tests, env: ['ANTHOLOGY_UI_CHECK=mcp-preferences'],
      timeout: 30, suite: 'ui', is_parallel: false)
    test('top comments paging text layout cancellation and retry', comments_tests, timeout: 30, suite: 'ui', is_parallel: false)
    test('automatic playback helper information and session cache', helper_preferences_tests,
      timeout: 30, suite: 'ui', is_parallel: false)
    test('bounded square cards in sparse and full grids', application_tests, env: ['ANTHOLOGY_UI_CHECK=card-sizing'],
      timeout: 60, suite: 'ui', is_parallel: false)
    test('large virtual queues and keyboard focus retention', queue_view_tests,
      timeout: 30, suite: 'ui', is_parallel: false)
    test('community titles thumbnails categories and watchable lists', application_tests, env: ['ANTHOLOGY_UI_CHECK=community'],
      timeout: 60, suite: 'ui', is_parallel: false)
    video_rendering_tests = executable('test-video-rendering', files('test_video_rendering.vala', 'decoder-probe.c'),
      link_args: ['-Wl,--wrap=mpv_get_property_async', '-Wl,--wrap=mpv_wait_event'],
      dependencies: ui_dep, c_args: app_c_args, include_directories: include_directories('../src', '../src/storage'))
    test('video rendering across resize fullscreen and reparenting', video_rendering_tests, timeout: 30, suite: 'ui', is_parallel: false)
    test('sidebar rapid selection keyboard and reactivation', application_tests, env: ['ANTHOLOGY_UI_CHECK=sidebar'],
      timeout: 30, suite: 'ui', is_parallel: false)
    test('touch seeking feedback and reduced motion', application_tests, env: ['ANTHOLOGY_UI_CHECK=motion'],
      timeout: 45, suite: 'ui', is_parallel: false)
    test('window state shortcuts and notification placement', window_state_tests, timeout: 30, suite: 'ui', is_parallel: false)
    test('loading placeholders refresh retention and cancellation', application_tests, env: ['ANTHOLOGY_UI_CHECK=loading'],
      timeout: 45, suite: 'ui', is_parallel: false)
    test('artwork visibility while scrolling and uniform creator cards', application_tests, env: ['ANTHOLOGY_UI_CHECK=artwork'],
      timeout: 30, suite: 'ui', is_parallel: false)
    test('description truncation and responsive expansion', description_tests, timeout: 30, suite: 'ui', is_parallel: false)
    test('video share links and timestamp dialog', share_tests, timeout: 30, suite: 'ui', is_parallel: false)
    test('creator follow state and detail actions', creator_follow_tests, timeout: 60, suite: 'ui', is_parallel: false)
    test('shared media menus and liked-state synchronization', media_actions_tests, timeout: 30, suite: 'ui', is_parallel: false)
    test('subscriptions loading navigation and uniform cards', subscriptions_tests, timeout: 30, suite: 'ui', is_parallel: false)
    test('media menus across library playlist and suggestions', menu_context_tests, timeout: 30, suite: 'ui', is_parallel: false)
    test('download row focus and hardware preferences', download_ui_tests, timeout: 60, suite: 'ui', is_parallel: false)
    test('playback seeking and buffer controls', controls_tests, timeout: 30, suite: 'ui', is_parallel: false)
    test('local library search sorting and virtualized paging', application_tests, env: ['ANTHOLOGY_UI_CHECK=library-search'],
      timeout: 60, suite: 'ui', is_parallel: false)
    test('music Home picks mixes and collection history', application_tests, env: ['ANTHOLOGY_UI_CHECK=music-home'],
      timeout: 60, suite: 'ui', is_parallel: false)
    test('video collaborator channel links', application_tests, env: ['ANTHOLOGY_UI_CHECK=collaborators'],
      timeout: 30, suite: 'ui', is_parallel: false)
    test('artist portrait lookup and persistence', application_tests, env: ['ANTHOLOGY_UI_CHECK=portraits'],
      timeout: 30, suite: 'ui', is_parallel: false)
    test('adaptive video watch page and theater mode', application_tests, env: ['ANTHOLOGY_UI_CHECK=video-layout'],
      timeout: 60, suite: 'ui', is_parallel: false)
    test('music detail pages and adaptive navigation', application_tests, env: ['ANTHOLOGY_UI_CHECK=music-details'],
      timeout: 90, suite: 'ui', is_parallel: false)
    test('video Home completion sections', application_tests, env: ['ANTHOLOGY_UI_CHECK=home-history'],
      timeout: 30, suite: 'ui', is_parallel: false)
    test('first-use saves and section navigation', application_tests, env: ['ANTHOLOGY_UI_CHECK=user-flows'],
      timeout: 90, suite: 'ui', is_parallel: false)
    test('expanded music player layout', application_tests, env: ['ANTHOLOGY_UI_CHECK=music-layout'],
      timeout: 90, suite: 'ui', is_parallel: false)
    test('native application UI', application_tests, timeout: 120, suite: 'ui', is_parallel: false)
    test('native application startup locales', dbus_run_session,
      args: ['--', python.full_path(), files('test_startup.py')[0], app.full_path()],
      timeout: 120, suite: 'ui', is_parallel: false)
  endif
endif
if get_option('live_probes')
  if get_option('native_app')
    test('live community services', community_live, args: ['--live'], suite: 'live', timeout: 60)
    test('live full downloads', downloads_live, args: ['--live'], suite: 'live', timeout: 600)
    test('live library refresh', library_live, args: ['--live'], suite: 'live', timeout: 300)
    test('live native application', application_live, args: ['--live'],
      workdir: meson.project_source_root(), suite: 'live', timeout: 600, is_parallel: false)
  endif
  test('live pagination', python, args: [files('live_pagination.py')[0], '--live'],
    workdir: meson.project_source_root(), suite: 'live', timeout: 600)
  test('live providers', python, args: [files('live_probes.py')[0], '--live', probe.full_path()],
    workdir: meson.project_source_root(), suite: 'live', timeout: 600)
  if get_option('playback_experiment')
    test('live playback and downloads', python, args: [files('live_playback.py')[0], '--live', meson.project_build_root() / 'src'],
      workdir: meson.project_source_root(), suite: 'live', timeout: 900, is_parallel: false)
  endif
endif

if get_option('native_app')
  sync_host_tests = executable('test-sync-host', files('test_sync_host.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  test('HTTPS sync authentication pairing revocation and disable', sync_host_tests, timeout: 30)
endif
if get_option('native_app')
  sync_fixture_host = executable('sync-fixture-host', files('sync_fixture_host.vala'),
    dependencies: core_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
endif

if get_option('native_app')
  sync_ui_tests = executable('test-sync-ui', files('test_sync_ui.vala'),
    dependencies: ui_dep,
    include_directories: include_directories('../src', '../src/storage'), c_args: app_c_args)
  if get_option('ui_tests')
    test('sync settings privacy defaults keyboard and appearance', sync_ui_tests, timeout: 30, suite: 'ui', is_parallel: false)
  endif
endif

measurement_seek = executable('test-measurement-seek', files('test_measurement_seek.vala', 'measurement-seek.vala'),
  dependencies: gio)
test('loopback seek progress and premature EOF', measurement_seek)
test('controlled HTTP playback fixture and interruption', python, args: [files('test_measure_playback_network.py')[0]], timeout: 15)
test('per-device playback measurement summaries', python, args: [files('test_measure_gpu.py')[0]])
