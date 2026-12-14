# Prowser Swift Parity Checklist

Gate for removing the Python PySide6 UI. Check items only when behavior matches the Python app.

Legend: `[ ]` not started · `[~]` partial · `[x]` done

Python references: `menu_manager.py`, `thumbnail_context_menu.py`, `tree_tools_menu.py`, `information_tools_menu.py`, `jobs_tools_menu.py`, `chat_tools_menu.py`, `status_bar_config.py`, `files/file_tree_handler.py`.

**Face search UI labels:** Swift uses **Search for Known Person** (⌘P) and **Search for Person in Current Image** (⌃⌘P). The Python UI still uses **Search by Person…** and **Quick Person Search** for the same flows.

## App shell

- [~] Single-instance lock (`data/instance.lock`) + named-pipe forward/listen (`NamedPipeListener`)
- [~] CLI: paths, `-f`/`--filter`, `-p`/`--profile`, `--no-fullscreen`, `--debug`, `--min`
- [~] Apple Events / Finder open-with (`AppDelegate.openFiles`, `Info.plist` document types)
- [~] Default OS fullscreen on launch (unless `--no-fullscreen`; restores `last_macos_space_mode`)
- [~] 3-pane layout: left sidebar | main stack | right sidebar (`ProwserMainSplitView` / NSSplitView; inner pane titlebar drag/double-click fit; persisted splitter sizes + outer column widths)
- [~] Chrome hide/show all panes (F4, `.`, ⌃.` — `AppState.toggleChrome()`; View → Hide/Show Panes)
- [~] Sidebar column collapse when last pane on a side closes (`noteSidebarLayoutChanged`, `right_sidebar_visible` sync)
- [~] Main content relayout on sidebar hide (`mainContentLayoutChanged` → thumbnail grid viewport refresh)
- [~] No window toolbar (navigation by menu + keys only)
- [~] Status bar (`StatusBarView` — image count; `NotificationBubbleOverlay` for transient messages)

## View modes

- [~] Thumbnail grid (`ThumbnailGridNSView` — cache-backed, selection, arrow/return keyboard nav + wrap-around + menu sync + drag-reorder → `.prsort`, browse-exit scroll restore; ⌘X session filter via `exclude_directories` + `ThumbnailExcludeService`; filename overlay wraps full basename with variable row heights in standard/duplicate/EXIF/reference-graph layouts)
- [~] List view (`ImageListView` with thumbnails)
- [~] Browse (`BrowseImageNSView` — zoom, pan, pinch, checkerboard, actual size toggle A + persist across images). **Session rotate/flip (⇧←→↑↓):** matches Python in-memory `image_transformations` per path (`BrowseImageSessionTransformStore`); checkerboard/transparency composited inside the transform (Python `apply_transformations_to_pixmap` + `_apply_transparency_color_to_pixmap`); layout uses post-rotation bounds; thumbnail grid repaints at draw time (no cache rewrite, no file I/O). **Gap:** left preview pane does not yet apply session transform (Python `preview_widget.update_preview(force=True)`). **Trackpad pinch:** Python `QGestureEvent` on the main widget (`browse_view_handler.handle_gesture_event`). Swift implements zoom in `BrowseImageNSView.magnify(with:)` but **must** forward events via `BrowseView` (`NSEvent.addLocalMonitorForEvents(.magnify)` → `browseImageHost`); `NSHostingView` in the center stack does not deliver `.magnify` to the representable (scroll wheel still reaches the view). Two-finger scroll pans only when zoomed in (`canPan()` / Python `can_pan_image()`); ⌃/⌘ scroll zooms when fitted.
- [~] Slideshow (multiple images — `SlideshowView`, Tools → Slideshow / S key)
- [~] Slideshow2 (panning — `Slideshow2View`, ⇧S)
- [~] Slideshow3 (floating frames — `Slideshow3View` MVP; full Qt parity deferred)

## Left sidebar panes

- [~] File tree (`FileTreeView` — lazy NSOutlineView, root dirs from settings; filtered-tree disclosure + discovery batching perf pass; expansion preserved across settings-driven reload)
- [~] Preview (`PreviewPaneView` — click opens browse; does not reflect browse session rotate/flip yet)
- [~] Chat (`ChatPaneView` + `ChatController` via `ChatBridge`; persistence when preserve enabled)
- [x] Jobs — N/A on left; Python jobs pane is on the right sidebar only (Swift: `RightSidebarView` / `JobQueuePanelView`)

## Right sidebar panes

- [~] Shortcuts (`ShortcutsSidebarView` — favorites + destinations, Click Mode, gear → settings, path tooltips, scroll position persist)
- [~] Information (EXIF, metadata, actions — native SwiftUI `InformationPaneView`, no WebKit)
- [x] Jobs queue panel (`JobQueuePanelView` — strip/one/all size modes, ^J cycle, ⌥[/]\\, floating panel ⌘J, progressive preview image)

## Pane titlebars & inline toolbars

Swift panes have **+/−** collapse only. Python `HeaderWidget` panes also expose gear/tools menus and optional action bars.

### All panes (shared)

- [~] Titlebar minus/plus hide/show pane (`SidebarPaneChrome`, config keys per pane)
- [~] Titlebar drag resize (preview, chat, information, jobs)
- [~] Titlebar double-click fit / jobs size cycle
- [x] Titlebar **context menu** (right-click / control-click on empty titlebar → pane tools menu; Python wires per-pane)
- [x] Titlebar **gear / tools button** menu (tree, information, jobs, chat)

### File tree pane

- [x] Inline toolbar: collapse all, rename status, settings, filter presets (all / images only / use filter)
- [x] Toolbar visibility toggle (“Show Toolbar”) in tools/context menu
- [x] Tree pane empty-area context menu → same as tools menu (`tree_tools_menu.py`)
- [x] **Keyboard focus:** tree-context shortcuts (⇧F, ⇧A, F2, ⌘C directory path) require file-tree first responder; selecting a folder claims focus (`fileTreeKeyboardFocused`, titlebar highlight)

### Preview pane

- [ ] Preview-specific titlebar tools (if any beyond drag/fit)

### Chat pane

- [x] Toolbar actions: system prompt, copy images, clear chat (`chat_tools_menu.py`)
- [x] Menu extras: preserve chat across sessions, tips dialog, show toolbar toggle
- [x] Inline message edit: double-click; Escape cancel; ⌘Return save (`chat_message_widgets.py` event filter)
- [~] `{}` selection-image trigger — attach/replace images from browse/thumbnail selection (see intentional difference on submit below)
- [x] LM Studio chat stream rejected-phrase retry (max 5; abort stream and restart on match)

### Information pane

- [x] Action bar / menu: edit user comment, copy, speak, create image from comment, edit with AI, delete comment (`information_tools_menu.py`)
- [x] “Show Menu Bar” toggle in context menu

### Job Control pane

- [x] Toolbar actions: intermediate images, hold queue, skip copy (`jobs_toolbar.py`); MFLUX CLI stepwise dir + bundled Python worker stderr progress (`ImageGenPipelineWorkerRunner`, `StepwiseProgressWatcher`)
- [x] Floating panel: “Always on Top” (when opened as panel)
- [~] “Show Toolbar” toggle in context menu
- [x] Job cards with structured status rows, drag reorder, edit/cancel, selection + action bar, active progress strip
- [x] Header queue count (`+N` / `=N`) and hold suffix (` - HOLD` / ` - Quiesce`)

### Organize pane

- [~] Favorites/destination links + settings gear (HTML parity)
- [x] Suppress default WebKit/link context menus on organize links (Python `_NoContextMenuLabel`)

## Context menus

Swift uses AppKit `NSMenu` builders (`ThumbnailContextMenu`, `FileTreeContextMenu`, `SidebarPaneContextMenus`, `StatusBarMenus`).

### Thumbnail grid & list view

Source: `browser_window/managers/thumbnail_context_menu.py`, `thumbnail_canvas.py`, `list_canvas.py`, `list_models.py`.

Trigger: **control-click** on thumbnail (not ⌘-click; multiselect uses ⌘). List rows use same handler.

- [x] Rename (F2 — inline rename in thumbnail grid and file tree; click filename overlay in thumbnails)
- [~] Delete / Delete… (`ThumbnailContextMenu` + `confirm_delete`)
- [~] Copy pathname (⌘C)
- [~] Copy image (⌃C, single selection)
- [~] Duplicate file(s) (`FileOperationsService.duplicateFiles`)
- [~] Find Similar Images… (⌘K) — native Core ML + consent download
- [~] Show in Directory (⇧⌘H — `showImageInDirectory()`)
- [x] Edit in \<external editor\> (⌘E; Pixelmator Pro multi-select opens one doc with extra files as layers)
- [~] Edit EXIF User Comment… (⇧⌘E)
- [~] Convert Format… (⌘M — `ConvertFormatSheet`)
- [~] Extract Faces (single file via `FaceBridge.scanDirectory` imagePaths)
- [~] Show Location on Map (⌘G, when GPS in EXIF)
- [~] Show Reference Graph (`ReferenceGraphView` sheet)
- [~] Find References to This Image…
- [~] Open in Finder (single)
- [~] Set as Wallpaper submenu (fit/fill/width/height, zoomed display, ⇧W resize window)
- [~] Multiselect disabled-items note at bottom
- [~] List view row context menu (`ImageListNSView` → `ThumbnailContextMenu`)

### File tree — directory entries

Source: `files/file_tree_handler.py` `contextMenuEvent`. Menu in `FileTreeContextMenu.swift`.

- [~] Rename… (F2, permission-checked)
- [~] Search by Text… (⌘F / ⌘⇧K) — `ClipSearchSheet` + native Core ML
- [x] Search for Known Person… (⌘P) — native dlib + shared `face_cache` (Python: Search by Person…)
- [~] Copy Directory Path (⌘C)
- [~] Open in Finder
- [~] Show All Images inc. Subdirs (⇧A)
- [x] Find Duplicate Image Files (⇧F — file tree keyboard focus only; highlighted folder)
- [x] Find Visually Similar Image Files (tree context menu — pixel MSE; distinct from ⌘K CNN search). **Swift:** buckets by 128px-wide compare aspect (cross-resolution resizes with same aspect); **Python** still buckets by exact oriented pixel size.
- [~] Clear Cache (folder subtree)

### Status bar

Source: `status_bar_config.py`. Sort/filter/date menus in `StatusBarMenus.swift`.

- [~] Filter section menu: Edit…, No Filter (\*), saved filter presets with checkmarks
- [~] Sort section menu: all sort modes + random + custom (mirrors keyboard sort keys)
- [x] Image count section menu (background CLIP/CNN toggle when Core ML models installed; ●/○ idle indicator); filename/dimensions display-only
- [x] Status bar peek-on-hover chrome behavior

## Settings tabs (⌘, — window title **Prowser Preferences**)

Mac-style collapsible groups (`CollapsibleSettingsSection`, `SettingsPreferenceControls`). Path fields: `~/…` display, expand on save, shorten on blur (`SettingsPathTextField` / `SettingsPathValidation`).

- [~] General (`GeneralSettingsTab`)
- [~] Favorites (`FavoritesSettingsTab` — 9 slots, ~/ display, path validation)
- [~] Directories (`DirectoriesSettingsTab` — root grid column-major sort, ignore dirs, temp files)
- [~] File Types (`ExtensionsSettingsTab`)
- [~] Destinations (`DestinationsSettingsTab` — 9 slots, ~/ display, path validation)
- [x] Excludes (`ExcludesSettingsTab` — 9 enabled rules → `exclude_directories`; thumbnail ⌘X filter, not tree `ignore_directories`; directory ✓/✗ indicator)
- [x] Theme (`ThemeSettingsTab` + `ThemeService` — full color editor, custom themes, browse transparency)
- [x] Maps and Editor — `MapsEditorSettingsTab` (map app, external editor)
- [~] Slideshow (`SlideshowSettingsTab` — core timing fields)
- [~] Models for Search — `ModelsSearchSettingsTab` (similarity metric/threshold; background CLIP toggles moved to Caches tab)
- [x] Face Recognition — `FaceRecognitionSettingsTab` (native dlib; `--min` hidden; remove installed models + cache coordination)
- [x] Captioning — `CaptioningSettingsTab` (`--min` hidden)
- [x] Prompt Defaults — `PromptDefaultsSettingsTab` (per-workflow reset templates for image-gen and caption system prompts; Swift-only; gated like Image Generation)
- [~] LoRA — disk-first (LoRA files found → works with base model → in Create menu). `LoRASettingsTab` unified list + filters; Test LoRAs; `LoRABridge`, run-dialog stack picker, Map LoRAs (Debug)
- [~] Caches (`CacheSettingsTab` — clear thumbnails, image rec, scrub; scrub drops orphan thumbs and sizes ≠ target (manual cell size or 150px default); face model artifacts excluded from generic cache clear when appropriate; idle CLIP/CNN indexing toggles when models installed)

## Menus — File

- [~] Open Directory… (⌘O)
- [~] Open File… (⌘⇧O)
- [~] Recent… (`directory_menu_history`; dynamic labels on show)
- [~] Favorites submenu (^1–9 slots)
- [~] Back / Forward (⌘[ / ⌘])
- [x] Move to submenu removed from File (destinations live in top-level Move/Copy menu)
- [x] Preferences… (⌘, — **Prowser Preferences** window)
- [~] Reveal in Finder (⇧⌘R)
- [~] Move File to Trash (⌘Delete; `confirm_delete`)
- [~] Refresh (⌘R) — light refresh reloads undersized thumbs after +/- cell/row resize (Python force-refreshes all pixmaps)
- [x] View Copy of Trash… (⌘⇧T, when trash has images)
- [x] Last Image (⌘; browse history swap)
- [x] Image History (F3)
- [~] Close Window (⌘W) / Quit (⌘Q)
- [x] About (File + Help menus — non-modal window, License/Credits HTML popups)

## Menus — Edit

- [x] Undo delete (⌘Z — `TrashRestore`)
- [~] Undo move (⌘Z after move — `FileUndoStack`)
- [~] Select All (⌘A) / Deselect All
- [x] Copy Path (⌘C) / Copy Image (⌃C)
- [~] Copy Image (⌘C in Swift; Python ⌃C copies image)
- [x] Copy user comment
- [~] Lock / Unlock files (⌘L / ⇧⌘L — in Edit menu; Python also in Tools)
- [x] Edit with external editor (⌘E)
- [x] Rename with Custom Prefix… (⌘N) — `RenamePrefixSheet` + `RenamePrefixService`/`RenamePrefixPlanner` (names, 3-phase plan, dates, .prsort locks, metadata migration, CNN/CLIP/Vision/face/thumbnail cache hand-off via `RenameCacheHandoff`)
- [~] Convert Image Format… (⌘M)
- [x] Resize… (⌘⇧Z)

## Menus — View

- [~] Thumbnail / List / Browse (⌘1–3)
- [~] Toggle file tree (View menu + **T** key)
- [~] Toggle preview (**P**)
- [~] Toggle organize / shortcuts sidebar (**O**)
- [~] Toggle information sidebar (**I**; ⌘I still cycles overlay in browse)
- [~] Toggle jobs pane (**J**; ⌘J opens floating panel)
- [x] Show one sidebar pane only (**⌥T**, **⌥P**, **⌥O**, **⌥I** — hide siblings on that column)
- [x] Show Chat (View menu + **,** + **F9**; keyboard handler + menu shortcuts)
- [~] Toggle status bar (**B**)
- [~] Hide/Show Panes (**F4**, **.**, **⌃.** — `toggleChrome`)
- [x] Toggle list view (**F12**)
- [x] Enter / Exit Image Viewer (**F**)
- [x] Cycle thumbnail overlay (⌘I — filename/size states; centered below thumb, name before size)
- [~] Actual Size toggle (**A** in browse)
- [~] Sort By submenu (static list; Python adds separators, reverse, dynamic checkmarks)
- [x] Theme actions (Theme submenu + custom theme entries)
- [~] macOS Space toggle (⌃⌘F)
- [x] View Last Image (⌘;, browse-only menu item)
- [~] Dynamic `aboutToShow` enable/check states (`MenuRefreshState` + dynamic menu buttons)

## Menus — Move / Copy (top-level)

Top-level **Move to** / **Copy to** menu (title follows `destination_menu_action`; between Search and Tools, matching Python).

- [~] Destination slots 1–9 (⌘1–9 move; ⌥⌘1–9 copy via keyboard)
- [~] Last drop location (⌘0 / ⌥⌘0)
- [x] Move Work Files…
- [x] Edit Destinations… (opens Settings → Destinations)
- [x] Dynamic visibility when `destination_menu_action` is `none`
- [~] Per-slot labels from configured paths on menu open

## Menus — Search

- [~] Find Similar Image Files… (⌘K — CNN worker)
- [x] Search by Text… (⌘F / ⌘⇧K — CLIP reorder)
- [x] Search for Known Person… (⌘P) — native dlib + shared `face_cache` (Python: Search by Person…)
- [x] Search for Person in Current Image (⌃⌘P) (Python: Quick Person Search)
- [~] Extract Faces (⇧⌘P in Python Search menu)
- [x] Find Duplicate Image Files — in directory
- [x] Find Duplicate Image Files — recursive (Search menu, click only; no ⇧F — use tree context menu or tree focus + ⇧F)
- [x] Find Similar Image Files submenu (pixel MSE; in directory / recursive)
- [x] Show Image in Directory (⇧⌘H)
- [~] Dynamic `aboutToShow` (`update_search_menu_states`)

## Menus — Image (generation)

WithGen: gated by `BundleCapabilities.imageGenUIEnabled`, registry bridge, and imagegen venv. Default generation uses persistent `workers.imagegen_generate_worker` (optimized pipelines); optional **MFLUX CLI** backend in Settings → Image Generation.

- [x] Create an image from text… (`ImageGenUnifiedDialog` — intro, scroll fields, collapsible AI + custom size with pipeline dim limits)
- [~] Fast create / preset submenu entries (`image_gen_menu.py` — ⇧⌥/ fast-open; per-function submenu partial)
- [~] Edit / Expand / Infill dialogs (unified shell: icon switcher, source nav, footer Cancel/Close/Replace/Generate)
- [~] Cancel generation (Image menu + information pane)
- [x] Download models / LoRAs help (Help → Downloading AI Models… — HTML toggles, per-model and bulk scripts; Check LoRAs in Debug)
- [~] Show Job Queue (⌘J floating panel)
- [~] Job queue in right sidebar pane (AppKit cards + drag reorder)
- [~] Progressive preview path display (tap opens browse)
- [~] Job shortcuts: J pane, ⌘J panel, ⌃J size cycle, ⌥[/]\\ (⌘[/]\\ not bound), ⌥/, ⇧⌥/, ⌘⌥/
- [~] LoRA stack picker UI — `ImageGenLoraPicker` + MFLUX `--lora-paths` via submit snapshot

## Menus — Tools

- [x] Quick Mass Rename… (⌘⇧M)
- [x] Exclude Thumbs from View (⌘X — thumbnail view only; visible when enabled `exclude_directories` rules; `ThumbnailExcludeService`)
- [x] Backup Custom Sort / Restore Custom Sort
- [~] Lock / Unlock (see Edit)
- [x] EXIF and Dates submenu (reset dates, edit/delete user comment, delete EXIF date)
- [~] Slideshows submenu (S / ⇧S / ⇧⌃S)
- [~] Create Screen Size Copy submenu
- [~] Wallpaper submenu (⇧⌘W last used, fit modes, zoomed display, ⇧W resize window)
- [~] Find References to This Image…
- [ ] LM Studio / voice / transcription tools (when enabled)
- [~] Debug submenu (⇧⌘D debug, ⌃D view log, ⇧⌘I number overlay, Check LoRAs Swift UI)

## Menus — Help

- [~] Keyboard shortcuts (`/` — `KeyboardShortcutsHelpView`)
- [x] Downloading AI Models… (`DownloadingModelsHelpView` — catalog scripts, bulk all-models footer)
- [x] About (`AboutDialogController` — icon, version, Python version, build date, background jobs, License/Credits HTML windows)

## Dynamic menu & shortcut infrastructure

- [~] Dynamic `aboutToShow` handlers refresh labels, checkmarks, enabled state (`MenuRefreshState` + dynamic SwiftUI menu buttons; exclude ⌘X visibility on view mode + exclude rules)
- [ ] Window-level QAction shortcuts for focus-independent keys (Python adds actions to `main_window`)
- [ ] Menu section headers (UI Elements, Thumbnail Control, etc. — `TextSeparator` widgets)
- [ ] Edit menu macOS system-item stripping (`_clean_edit_menu_periodically`)
- [x] Destination menu title follows move/copy/none setting
- [ ] Favorites/Recent menus rebuild from config on each open

## Sorting & order

- [~] SortMode: date, exif_date, exif_year, name, size, filesize, dimensions, permissions, custom, random, duplicates (`SortingService`)
- [x] `.prsort` custom order read/write (`PrsortIO`; drag-drop write + directory refresh suppress)
- [~] Drag-drop thumbnail reorder with mtime adjustment (date sort + `drag_drop_auto_date_change`)

## EXIF

- [~] Read/display in Information pane (`ExifService.loadRecord`)
- [~] Edit UserComment (full dialog: actions, Recaption, image-gen; sheet not non-modal yet)
- [~] Reset file date to EXIF / reset EXIF to file date (Tools menu)
- [~] Delete UserComment (pane + Tools menu)
- [x] Delete EXIF date from file
- [~] Batch EXIF confirmation dialogs (`ExifBatchConfirmationSheet`)
- [~] Write UserComment on generated images (`ImageGenController` on completion)
- [x] Speak user comment (information pane / menu)
- [x] Reference graph viewer (context menu + EXIF refs)

## File operations

- [~] Move, copy to destinations, delete (Trash)
- [x] Inline thumbnail rename (F2)
- [x] Duplicate file
- [x] Convert image format
- [x] Resize images (dimensions + percent modes, copy/replace, EXIF UserComment, batch progress+cancel)
- [x] Quick mass rename (`RenamePrefixService.quickMassRename`, gated by `allow_quick_mass_rename`)
- [~] Lock / unlock files (⌘L / ⇧⌘L)
- [x] Undo delete (⌘Z)
- [~] Undo move
- [x] External editor (⌘E)
- [~] Find references dialog (`FindReferencesSheet`)
- [x] Show image in directory (specific-files workflow)
- [x] Move work files dialog
- [~] GPS / map display (⌘G)

## Persistence (`settings.json` and related)

Swift reads/writes the same profile `settings.json` as Python. Items marked **done** are saved/restored in Swift; **partial** has gaps; **missing** is not implemented.

### Window & layout

| Key / area | Python | Swift |
|------------|--------|-------|
| `sidebar_width`, `right_sidebar_width` | done | done |
| `left_splitter_sizes`, `shortcuts_splitter_sizes` | done | done |
| Pane visibility (`file_tree_visible`, `preview_visible`, `chat_visible`, `jobs_visible`, `shortcuts_sidebar_visible`, `information_sidebar_visible`, `status_bar_visible`, `left_sidebar_visible`, `right_sidebar_visible`) | done | done |
| Pane toolbar visibility (`file_tree_show_toolbar`, etc.) | done | done |
| `shortcuts_sidebar_scroll_position` | done | done (`PersistedScrollOffsetReader`) |
| `information_section_expanded` | done | done (`InformationSectionState`) |
| Main window geometry / position | not persisted (Qt fullscreen) | not persisted |
| `window_size` (browse thumb size memory) | done | done (browse return state) |

### Session restore

| Key / area | Python | Swift |
|------------|--------|-------|
| `restore_state` nested dict (`last_file`, `last_directory`, `last_view_mode`, `last_macos_space_mode`, `enabled`) | done | done |
| `last_macos_space_mode` | done | done (`WindowFullscreen`) |

### Dialog geometry (`*_dialog_geometry` hex)

| Dialog | Python | Swift |
|--------|--------|-------|
| Settings | done | done |
| Filter | done | done |
| Image-gen unified (`dialog_geometry` in `imagegen`) | done | done |
| Job queue panel (`job_queue_geometry`) | done | done |
| Edit EXIF user comment | done | done |
| Similarity / known-person search | done | done |
| Find references | done | done |
| Keyboard help / About | done | done |
| EXIF batch confirmation | done | done |
| Generation timing | done | missing |
| Download models / LoRAs debug dialogs | done | missing (image-gen tooling) |

### View & browsing preferences

| Key | Python | Swift |
|-----|--------|-------|
| `thumbnail_filename_visible`, `show_image_size`, `show_extensions` | done | done |
| `thumbnail_cell_size`, `manual_thumbnail_size` | done | done |
| `list_view_row_height` | done | done |
| `browse_view_actual_size` | done | done |
| Session browse rotate/flip per image (`image_transformations` dict) | done (in-memory only; not in `settings.json`) | done (`BrowseImageSessionTransformStore`; ⇧ arrows; reset shortcut clears current image) |
| `browse_preserve_zoom_on_image_change` | done | pending |
| `sort_mode`, `sort_reversed`, `use_exif_date`, `ignore_exif_rotation` | done | done |
| `filter_pattern`, `filtered_tree`, `saved_filters` | done | done |
| `space_key_mode`, `browse_image_history_save_after_ms` | done | done |
| Slideshow presets / rates / slideshow2/3 tuning | done | done |
| `wrap_around`, `confirm_delete`, `debug_mode` | done | done |
| `raise_status_bar_on_cursor_near_bottom` | done | done (status bar peek) |

### Settings UI state

| Key | Python | Swift |
|-----|--------|-------|
| `theme_settings_groups_expanded`, `general_settings_groups_expanded`, `directories_settings_groups_expanded` | done | done (`CollapsibleSettingsSection`) |
| Path field display (`~/` in UI, expanded paths in JSON) | done | done (`SettingsPathValidation`, picker helpers) |
| `settings_dialog_size` fallback | done | partial (geometry hex only) |
| `edit_exif_usercomment_splitter_sizes`, instructions fields | done | partial (geometry + instructions; no splitter) |

### Directories, destinations, theme

| Key | Python | Swift |
|-----|--------|-------|
| `root_directories`, `favorite_directories`, `move_destinations` | done | done |
| `exclude_directories`, `ignore_directories` | done | done (`exclude_directories` = thumbnail ⌘X rules; `ignore_directories` = scan/tree skip on Directories tab) |
| `image_creation_directory`, `temporary_files_directory` | done | partial (temp path in Directories tab; `image_creation_directory` in JSON only — no Swift settings field; image-gen UI not ported) |
| `ui_theme`, `*_theme_colors`, `custom_themes`, `browse_transparency_settings` | done | done |
| `shift_cmd_depth` | done | done (`FileTreeView` ⌘⇧↩ expand) |

### Image-gen & jobs (nested `imagegen` + job JSON files)

| Key / file | Python | Swift |
|------------|--------|-------|
| Per-plugin dialog values / `last_function` | done | done |
| `imagegen_fast_open_action`, queue UI prefs | done | done |
| `imagegen_job_cooldown_seconds`, `imagegen_inter_copy_cooldown_seconds` | done | done (`ImageGenDimLimits` + controller) |
| `imagegen_output_format` | done | done (output path extension) |
| `imagegen_max_generation_dimension`, `imagegen_low_ram` | done | done (Python worker/registry reads shared settings; Swift UI reclamps dims on change) |
| `resize_preserve_aspect`, `resize_resample_method`, `resize_delete_original`, `resize_preserve_dates`, `resize_anchor_is_width` | done | done |
| `imagegen_unload_models_when_queue_held` | done | done (`ModelTasksBridge.unloadImageModel`) |
| `imagegen_unload_image_models_during_ai_refinement` | — | done (`ImageGenController.runJobAIStage`; Optimized only; default off) |
| `imagegen_unload_lmstudio_models_before_generation` | always on in worker | done (`LmStudioCaptionService` before `startGenerate`; default on) |
| `use_prompt_filter_exits`, text/image exit scripts, prefix/postfix | done | partial (runtime on Python bridges for prompts) |
| `chat_use_rejected_response_phrases`, `chat_rejected_response_phrases.json` | hardcoded phrases in chat worker only | done (settings UI + JSON; matcher/retry helper for chat LM Studio stream, not flux/caption) |
| `say_exit` | done | done (`SpeechReader` + `use_read_aloud_exit` + `ExitScriptUtils.buildSayExitArgv`; AVSpeech when off/unset) |
| `jobs_pane_compact`, `jobs_display_mode` | done | done |
| `jobs_pane_mini_option_bracket_mode` (Mini ⌥[ Mode) | — | done (Swift-only) |
| Job queue / active job JSON (`job_step_persistence`) | done | done |

### Chat & search

| Key | Python | Swift |
|-----|--------|-------|
| Chat messages / system prompts (`chat_system_prompts.json`) | done | done |
| LM Studio rejected response phrases (`CHAT_REJECTED_RESPONSE_PHRASES`) | hardcoded; chat worker retry (max 5) | Swift: editable list + enable toggle; `ChatRejectedPhraseStreamRetry` for chat stream only |
| `{}` in stored user message after **new** submit | removed (`keep_selection_trigger=False` in `prepare_user_message_for_storage`) | done (same; LM Studio payload strips `{}` at send time) |
| `{}` on edit save / redo | kept in text (`keep_selection_trigger=True`) | same |
| CNN / known-person search last directory settings (`find_person_*`) | done | done |

### On-disk caches (not in `settings.json`)

| Cache | Python | Swift |
|-------|--------|-------|
| Thumbnail MD5 cache | done | done (load priority / restore-state pass Sep 2026) |
| Metadata JSON cache | done | done |
| `.prsort` custom order | done | done |

## Caches & profile compatibility

- [~] Read/write `~/.prowser/data/settings.json`
- [~] Thumbnail disk cache key parity (MD5)
- [~] Metadata cache JSON compatibility
- [~] Chat session persistence

## Python worker bridges

- [~] `ModelTasksBridge` — generate, caption, flux_prompt, progress, cancel
- [~] `ImageGenRegistryBridge` — list_plugins, build_payload, normalize_values, materialize_steps
- [~] `foregroundModelTasks` — second worker for flux_prompt during generation
- [~] `CLIPBridge` — Unix socket IPC
- [~] `ChatBridge` — streaming chat worker
- [~] `FaceBridge` — directory scan worker
- [~] `SimilaritySearchBridge` — CNN search worker
- [~] `PersonSearchBridge` — face match worker
- [~] `WhisperBridge` — WAV transcription worker
- [~] `workers/ipc_json.py`
- [~] ImageGen UI wiring (create sheet, job queue)
- [~] Chat pane; Search for Known Person dialog (Python: Search by person)

## Keyboard shortcuts

- [~] `KeyboardHandlerController` — core navigation, sort keys, sidebars, F/F12/F5/F10, Home/End
- [~] Browse zoom, actual size, overlay, ⌘+arrow pan, ^W fit width
- [x] Browse session rotate/flip — ⇧←/⇧→ rotate, ⇧↑/⇧↓ flip (`BrowseImageSessionTransformStore`); thumbnails show transform; no save prompt / no disk write
- [~] ⌘1–9 destinations, ^1–^9 favorites, / help, ⌘K similar search
- [~] ⌘+arrow multiselect, ⇧-range select, ⇧Home/End range
- [~] Thumbnail cell size +/- / 0; list row height +/- / 0; Page Up/Down
- [x] ⌘X exclude thumbs from view (Tools; thumbnail mode + enabled exclude rules)
- [~] Slideshow keys (mode 1–3 partial; overlap/presets 7/8/0/9 ported for mode 1)
- [x] F2 rename (inline in thumbnail + file tree), F12 list toggle, ⌘Return tree collapse/expand
- [~] F3 browse image history; ⇧Space browse space mode toggle
- [~] ⌘⇧H show image in directory
- [~] ⌘; last image swap (`BrowseImageHistoryController.swapFirstTwoAndShow`)
- [~] ⌘F CLIP search (`ClipSearchSheet`)
- [x] ⌘P Search for Known Person; ⌃⌘P Search for Person in Current Image (native dlib)
- [x] ⌘G map, ⌘O open directory, ⌘⇧O open file, browse double-tap T/P
- [x] Double-tap I hides organize + jobs (Swift-only; 2.4s window)
- [x] ⌘N rename prefix (done), ⌘M convert, ⌘⇧Z resize (full dialog)

## Suggested implementation order (M10+)

1. **Gate testing** — profile round-trip, `--min` build, PySide6 UI removal
2. **Slideshow3 full parity** (floating frames)
3. ~~**Rename-prefix CNN/CLIP/face MD5 cache hand-off** after bulk rename~~ (done — `RenameCacheHandoff`)
4. **PF Keys / Hidden Gems help** dialogs
5. **Image-gen voice input** (stub remains in `ImageGenActionButtons`; favorite user prompts library ported)
## Build variants

- [~] Full build (all AI features)
- [~] `--min` build (browser + search only, no imagegen/LM Studio/voice UI)

## Information pane (exact Python layout)

Swift renders via structured SwiftUI (`InformationPaneContentView`); Python uses `QTextBrowser` HTML.

Source: `thumbnails/information_sidebar.py`, `information_action_nav.py`.

- [~] Collapsible sections with `information_section_expanded` persistence (9 keys)
- [~] Monospace two-column table layout (Courier 12pt, 18×15px margins)
- [~] Bordered EXIF grid vs borderless basic fields
- [~] Seed `copyseed://` links (copy to clipboard, hover styling)
- [~] Reference `reflevel://` links → reference graph sheet
- [~] Image Model param table (Seed, Steps, LoRA, Elapsed, etc.)
- [~] User comment h4 sections (Prompt, Title, References, Negative prompt)
- [~] "Add user comment" empty placeholder
- [~] Active job Input/Output headings with accent border
- [~] Action bar: edit → copy → speak → create → editai → delete
- [~] Option+click copy full comment; speak highlight while TTS active
- [~] Live refresh on `fileMetadataChanged` and theme change
- [~] Python-format field strings (dates, GPS 3dp, file size, MP line)

## Menu parity matrix (Python `menu_manager.py` ↔ Swift `ProwserCommands.swift`)

| Python menu | Swift status | Notes |
|---|---|---|
| File: Open, Recent, Favorites, Back/Forward | done | Dynamic favorite/destination labels via `MenuStateHelpers` |
| File: Settings, Last Image, Delete, Trash view | done | View Copy of Trash when readable trash has images |
| Edit: copy path/image, lock, rename prefix, convert, resize | done | Resize: CG vs Pillow filters (functional, not bit-identical) |
| View: pane toggles, sort (checkmarks), theme, chrome | done | Hide/Show dynamic labels |
| Search: similar, CLIP, person, duplicates, show in dir | done | Search for Known Person (⌘P); Search for Person in Current Image (⌃⌘P) |
| Move/Copy top-level menu | done | Title follows `destination_menu_action` |
| Image: create/edit/expand/infill, job queue | partial | Fast-open ⇧⌥/; Check LoRAs + Downloading Models help added |
| Tools: EXIF, slideshows, wallpaper, screen copy, org | done | Mass rename gated by setting; Exclude Thumbs (⌘X) |
| Tools: Debug | partial | Check LoRAs Swift UI; MLX probes via `lora_bridge` |
| Help: shortcuts, about, docs | partial | About complete; PF Keys / Hidden Gems placeholders |

## Intentional Swift differences (documented)

- Chat **new submit** keeps the `{}` selection trigger in stored user message text (Python strips it on first submit; both keep it on edit save and redo). Images still come from the current selection when `{}` is present; LM Studio requests omit the token via `stripTrigger` / `userTextForChatLLM`.
- Resize appears in thumbnail **context menu** (Swift-only; Python Edit menu only).
- Resize resampling uses Core Graphics interpolation (Python: Pillow); filter names match, output may differ slightly.
- Image-gen submit still delegates final dim alignment to Python `buildPayload`; Swift UI now mirrors live limit math.
- Preferences window uses **Prowser Preferences** title; app menu item **Preferences…** (⌘,).
- `exclude_directories` rules filter the **current** thumbnail list (session `displayed_images`); they do not remove paths from disk or from tree scans (`ignore_directories` is separate).
- Browse combined rotate **and** flip uses CG draw order flip-then-rotate (legacy Swift). Python bakes with `QTransform.rotate` then flip scales on the pixmap; pure 90° rotates and single flips match; exotic flip+rotate combos may differ slightly.

## Remaining gate items (manual sign-off)

- Side-by-side screenshot compare: information pane collapsed/expanded, seed link, Image Model table
- Profile round-trip: open settings.json in Python after Swift session
- `--min` build hides imagegen/chat/faces UI end-to-end
- Remove PySide6 `ImageBrowserWindow` launch (keep `prowser.py` workers only)
- Chat named system prompt library (favorite user prompts library ported in Swift)
