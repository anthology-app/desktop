library_sources = files('backup.vala', 'database.vala', 'models.vala', 'catalog.vala', 'playlists.vala',
  'activity.vala', 'search.vala', 'shared-schema.vala', 'sync.vala', 'sync-host-store.vala', 'recommendations.vala', 'mcp.vala', 'state.vala', 'downloads.vala', 'library.vala', 'file-safety.vala', 'file-guard.c')
library_deps = [gio, json, sqlite, vala_posix]
library = static_library('anthology-library', library_sources, dependencies: library_deps, include_directories: include_directories('.'),
  vala_header: 'anthology-library.h', vala_vapi: 'anthology-library.vapi',
  vala_args: ['--internal-vapi=' + meson.current_build_dir() / 'anthology-library.vapi',
    '--internal-header=' + meson.current_build_dir() / 'anthology-library-internal.h'])
storage_dep = declare_dependency(link_with: library, dependencies: library_deps,
  include_directories: include_directories('.'),
  compile_args: ['-include', meson.current_build_dir() / 'anthology-library-internal.h'])
