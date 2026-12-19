# Repository Guidelines

## Project Overview
Anthology is a lightweight, privacy-focused YouTube and YouTube Music client written in Vala using GTK and libadwaita. Keep application state local, minimize resource usage, and avoid telemetry. Use yt-dlp nightly for media extraction.

## Project Structure & Module Organization
The repository uses this layout:
- `src/`: Vala application code; separate UI, playback, extraction, and local storage responsibilities.
- `data/`: GtkBuilder UI definitions, GResources, icons, desktop metadata, and settings schemas.
- `tests/`: automated tests and sanitized extraction fixtures.
- `po/`: translations.
- `meson.build`: build definitions, with module-specific files in subdirectories.

## Build, Test, and Development Commands
Use Meson and Ninja for builds:
- `meson setup build`: configure the development build.
- `meson compile -C build`: compile the application and resources.
- `meson test -C build --print-errorlogs`: run registered tests with failure details.

Launch the development app with `build/src/anthology` from an activated development environment. Required versions, helper setup, and optional UI/live checks are documented in `docs/development.md`.

## Coding Style & Naming Conventions
Use four spaces for Vala indentation. Name types in `PascalCase`, methods and variables in `snake_case`, and constants in `UPPER_SNAKE_CASE`. Match surrounding formatting; no formatter or linter is configured yet. Keep UI responsive by performing network, extraction, and expensive file operations asynchronously. Prefer focused classes and explicit error handling.

## Testing Guidelines
Vala GLib.Test suites and Python/JavaScript fixture checks are registered with Meson. No coverage threshold is configured. Register new tests with Meson. Name test files `test_<feature>.vala`. Cover extraction parsing, subprocess failures, cancellation, and local persistence. Use recorded fixtures for routine tests; make live-network checks explicit and optional. Manually check UI changes for keyboard access and light/dark appearance.

## Commit & Pull Request Guidelines
The repository remote is `https://github.com/anthology-app/desktop`. Commit completed, verified changes in focused, descriptive commits and push them to this remote. Preserve a clear, readable history.

Use short, imperative commit subjects, such as `Add local playback queue`. Keep changes focused. Pull requests should explain behavior, link relevant issues, list validation performed, and include screenshots for UI changes.

When asked to create or push an Anthology release, compare the `extractor-updates` branch and `helpers/music/yt-dlp-nightly.json` with the latest official yt-dlp nightly before proceeding. Review any newer nightly using the update procedure in `docs/packaging.md`.

## Privacy & External Processes
Invoke yt-dlp nightly with argument arrays rather than shell interpolation. Handle missing executables and extraction failures clearly. Never commit cookies, credentials, listening history, or private URLs. Keep sensitive data out of logs and fixtures; make persistent caches removable.
