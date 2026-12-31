backend_sources = files('extraction/protocol.vala', 'extraction/result-validator.vala', 'extraction/helper-client.vala')
link_sources = files('links.vala')
backend_deps = [gio, json, vala_posix]
subdir('storage')
library_command = executable('anthology-library', 'library-main.vala',
  dependencies: library_deps, link_with: library, include_directories: include_directories('storage'), install: true)
probe = executable('anthology-probe', backend_sources + files('main.vala'), dependencies: backend_deps)
download_sources = files('extraction/download-job.vala')
download_probe = executable('anthology-download-probe', backend_sources + download_sources + files('download-main.vala'), dependencies: backend_deps)
if get_option('playback_experiment') or get_option('native_app')
  playback_sources = files('playback/backend.vala', 'playback/mpv-native.vapi')
  gtk = dependency('gtk4', version: '>=4.12')
  mpv = dependency('mpv', version: '>=2.5')
  epoxy = dependency('epoxy', version: '>=1.5')
  playback_bridge = static_library('anthology-mpv-bridge', 'playback/mpv-bridge.c', dependencies: [gtk, mpv, epoxy,
    dependency('libavformat'), dependency('libavutil')])
endif
if get_option('playback_experiment') and not get_option('native_app')
  soup = dependency('libsoup-3.0', version: '>=3.0')
  secret = dependency('libsecret-1', version: '>=0.20')
  playback_probe = executable('anthology-playback-probe', backend_sources + playback_sources + files('network/proxy.vala', 'playback-main.vala'),
    include_directories: include_directories('.', 'storage'), dependencies: backend_deps + [storage_dep, gtk, soup, secret],
    c_args: ['-DGETTEXT_PACKAGE="anthology"'], link_with: playback_bridge)
endif
if get_option('native_app')
  gio_unix = dependency('gio-unix-2.0', version: '>=2.74')
  libm = meson.get_compiler('c').find_library('m', required: true)
  adwaita = dependency('libadwaita-1', version: '>=1.5')
  soup = dependency('libsoup-3.0', version: '>=3.0')
  secret = dependency('libsecret-1', version: '>=0.20')
  gnutls = dependency('gnutls', version: '>=3.7')
  qrencode = dependency('libqrencode', version: '>=4.1')
  sync_crypto = static_library('anthology-sync-crypto', ['sync/crypto.c', 'sync/network.c'], dependencies: [gio, gnutls])
  sync_qr = static_library('anthology-sync-qr', 'ui/sync-qr.c', dependencies: [gtk, qrencode])
  config = configuration_data()
  config.set('VERSION', meson.project_version())
  config.set('FLATPAK', get_option('flatpak') ? 'true' : 'false')
  config.set('SOURCE_ROOT', get_option('installed_helpers') ? '' : meson.project_source_root())
  config.set('LOCALEDIR', get_option('prefix') / get_option('localedir'))
  config.set('INSTALLED_HELPERS', get_option('installed_helpers') ? 'true' : 'false')
  config.set('HELPERDIR', get_option('prefix') / get_option('libexecdir') / 'anthology')
  app_config = configure_file(input: 'config.vala.in', output: 'config.vala', configuration: config)
  sync_host_sources = files('sync/host.vala')
  core_sources = sync_host_sources + backend_sources + link_sources + playback_sources + files('extraction/request-budget.vala', 'extraction/helper-health.vala', 'extraction/extractor-updates.vala', 'extraction/public-media.vala',
    'mcp/server.vala', 'mcp/session.vala', 'mcp/tools.vala', 'mcp/discovery.vala', 'mcp/media.vala',
    'desktop/mpris.vala', 'desktop/tray.vala', 'desktop/integration.vala', 'artwork-cache.vala',
    'playback/media-item.vala', 'playback/coordinator.vala', 'playback/song-preloader.vala', 'playback/music-cache.vala', 'playback/music-fallback.vala', 'community/community-service.vala', 'network/proxy.vala', 'search/service.vala', 'library-service.vala', 'subscriptions/pager.vala', 'recommendations/service.vala', 'downloads/manager.vala', 'downloads/artwork.vala') + [app_config]
  artwork_sources = files('ui/artwork.vala', 'ui/aspect-content.vala')
  sync_ui_sources = files('ui/sync-preferences.vala')
  ui_sources = sync_ui_sources + artwork_sources + files('ui/icons.vala', 'ui/motion.vala', 'ui/loading-state.vala', 'ui/share-dialog.vala', 'ui/backup-dialog.vala', 'ui/virtual-media-view.vala', 'ui/window.vala', 'ui/navigation-pane.vala', 'ui/browse-pane.vala', 'ui/library-pane.vala', 'ui/download-pane.vala', 'ui/home-pane.vala',
    'ui/network-preferences.vala', 'ui/search-suggestions.vala', 'ui/help-dialog.vala', 'ui/welcome-dialog.vala', 'ui/context-menu.vala', 'ui/media-card.vala', 'ui/media-library-actions.vala', 'ui/hover-preview.vala', 'ui/preferences-dialog.vala', 'ui/player-pane.vala', 'ui/playback-statistics.vala', 'ui/queue-view.vala', 'ui/music-queue.vala', 'ui/video-queue.vala', 'ui/watch-details.vala', 'ui/watch-timeline.vala', 'ui/watch-comments.vala')
  app_deps = backend_deps + [storage_dep, gio_unix, gtk, adwaita, soup, secret, libm]
  app_c_args = ['-DGETTEXT_PACKAGE="anthology"']
  core = static_library('anthology-core', core_sources,
    dependencies: app_deps, link_with: [library, playback_bridge, sync_crypto],
    include_directories: include_directories('.', 'storage'), c_args: app_c_args,
    vala_header: 'anthology-core.h', vala_vapi: 'anthology-core.vapi',
    vala_args: ['--internal-vapi=' + meson.current_build_dir() / 'anthology-core.vapi',
      '--internal-header=' + meson.current_build_dir() / 'anthology-core-internal.h'])
  core_dep = declare_dependency(link_with: core, dependencies: app_deps,
    sources: files('playback/mpv-native.vapi'),
    include_directories: include_directories('.', 'storage'),
    compile_args: ['-include', meson.current_build_dir() / 'anthology-core-internal.h'])
  if get_option('playback_experiment')
    playback_probe = executable('anthology-playback-probe', 'playback-main.vala', dependencies: core_dep,
      include_directories: include_directories('.', 'storage'), c_args: app_c_args)
  endif
  resources = static_library('anthology-resources', app_resources, dependencies: gio)
  ui_vala_args = []
  if gtk.version().version_compare('>=4.14')
    ui_vala_args += ['--define=GTK_HAS_ACCESSIBLE_ANNOUNCE']
  endif
  ui = static_library('anthology-ui', ui_sources,
    dependencies: core_dep, link_with: sync_qr, c_args: app_c_args,
    vala_header: 'anthology-ui.h', vala_vapi: 'anthology-ui.vapi',
    vala_args: ui_vala_args + ['--internal-vapi=' + meson.current_build_dir() / 'anthology-ui.vapi',
      '--internal-header=' + meson.current_build_dir() / 'anthology-ui-internal.h'])
  ui_dep = declare_dependency(link_with: ui, link_whole: resources, dependencies: core_dep,
    compile_args: ['-include', meson.current_build_dir() / 'anthology-ui-internal.h'])
  app = executable('anthology', 'application.vala',
    dependencies: ui_dep, c_args: app_c_args, install: true)
endif
