#!/usr/bin/env python3
"""Generate swift/prowser.php from the vendored PHP reference (Swift-only site copy)."""

from __future__ import annotations

import argparse
import plistlib
import re
from pathlib import Path

SWIFT_ROOT = Path(__file__).resolve().parents[1]
SOURCE = Path(__file__).resolve().parent / "prowser_php_reference.php"
DEST = SWIFT_ROOT / "prowser.php"
INFO_PLIST = SWIFT_ROOT / "Prowser" / "Resources" / "Info.plist"

SWIFT_DMG_LATEST = "latest.dmg"
SWIFT_GITHUB_URL = "https://github.com/Waltz49/swiftie"
PYTHON_GITHUB_URL = "https://github.com/Waltz49/Prowser"


def read_app_version() -> str:
    with INFO_PLIST.open("rb") as handle:
        plist = plistlib.load(handle)
    version = plist.get("CFBundleShortVersionString")
    if not isinstance(version, str) or not version:
        raise SystemExit(f"Missing CFBundleShortVersionString in {INFO_PLIST}")
    return version


def php_head(app_version: str) -> str:
    """PHP preamble: stable latest DMG URL; SEO version from Swift Info.plist at generate time."""
    safe_version = app_version.replace("\\", "\\\\").replace("'", "\\'")
    version_lines = (
        "<?php\n"
        f"$swift_dmg_basename = '{SWIFT_DMG_LATEST}';\n"
        f"$seo_app_version = '{safe_version}';\n"
        "\n"
        "$download_variants = [\n"
        "    'swift' => [\n"
        "        'path' => './' . $swift_dmg_basename,\n"
        "        'filename' => $swift_dmg_basename,\n"
        "        'summary' => 'Native build for Apple silicon.',\n"
        "    ],\n"
        "];\n"
        "\n"
    )
    return version_lines + PHP_HEAD_SUFFIX


PHP_HEAD_SUFFIX = r'''
function log_download_invisible()
{
    $logfile = __DIR__ . '/log.txt';
    $date = date("Y-m-d H:i:s");
    $ip = $_SERVER['REMOTE_ADDR'] ?? '';
    $ua = $_SERVER['HTTP_USER_AGENT'] ?? '';
    $referer = $_SERVER['HTTP_REFERER'] ?? '';
    file_put_contents($logfile, "$date\t$ip\t$ua\t$referer\n", FILE_APPEND | LOCK_EX);
}

function format_time_ago($filetime)
{
    $now = time();
    $diff = $now - $filetime;
    $days = floor($diff / 86400);
    $hours = floor(($diff % 86400) / 3600);
    $minutes = floor(($diff % 3600) / 60);
    $ago_parts = [];
    if ($days > 0) {
        $ago_parts[] = $days . ' day' . ($days !== 1 ? 's' : '');
    }
    if ($hours > 0) {
        $ago_parts[] = $hours . ' hr' . ($hours !== 1 ? 's' : '');
    }
    if ($minutes > 0 || empty($ago_parts)) {
        $ago_parts[] = $minutes . ' min' . ($minutes !== 1 ? 's' : '');
    }
    return implode(', ', $ago_parts) . ' ago';
}

function resolve_swift_dmg_release_version(string $latestPath): ?string
{
    $latestFsPath = $latestPath;
    if (strncmp($latestPath, './', 2) === 0) {
        $latestFsPath = __DIR__ . substr($latestPath, 1);
    } elseif ($latestPath !== '' && $latestPath[0] !== '/') {
        $latestFsPath = __DIR__ . '/' . $latestPath;
    }
    if (!is_file($latestFsPath)) {
        return null;
    }
    $size = filesize($latestFsPath);
    $mtime = filemtime($latestFsPath);
    if ($size === false || $mtime === false) {
        return null;
    }
    $patterns = [
        __DIR__ . '/swift-prowser-*.dmg',
        __DIR__ . '/prowser-swift-*.dmg',
        __DIR__ . '/Prowser-swift-*.dmg',
    ];
    foreach ($patterns as $pattern) {
        foreach (glob($pattern) ?: [] as $path) {
            $base = basename($path);
            if (preg_match('/-latest\.dmg$/i', $base) || strcasecmp($base, 'latest.dmg') === 0) {
                continue;
            }
            if (strpos($base, '-min.dmg') !== false) {
                continue;
            }
            if (preg_match('/^swift-prowser-(\d+\.\d+\.\d+)\.dmg$/i', $base, $match)) {
                // current naming
            } elseif (!preg_match('/^(?:prowser|Prowser)-swift-(\d+\.\d+\.\d+)\.dmg$/i', $base, $match)) {
                continue;
            }
            $candidateSize = @filesize($path);
            $candidateMtime = @filemtime($path);
            if ($candidateSize === false || $candidateMtime === false) {
                continue;
            }
            if ((int) $candidateSize === (int) $size && (int) $candidateMtime === (int) $mtime) {
                return $match[1];
            }
        }
    }
    return null;
}

function get_dmg_info($path)
{
    if (!file_exists($path)) {
        return [
            'available' => false,
            'date' => 'File not found',
            'ago' => '',
            'size_bytes' => 0,
            'size_mb' => '',
            'md5sum' => '',
        ];
    }

    $filetime = filemtime($path);
    $size_bytes = filesize($path);

    return [
        'available' => true,
        'date' => date("Y-m-d H:i", $filetime),
        'ago' => format_time_ago($filetime),
        'size_bytes' => $size_bytes,
        'size_mb' => number_format($size_bytes / (1024 * 1024), 0) . ' MB',
        'md5sum' => md5_file($path),
    ];
}

if ($_SERVER['REQUEST_METHOD'] === 'POST' && isset($_POST['download_dmg'])) {
    $variant = $_POST['download_dmg'];
    if ($variant === 'swift' && isset($download_variants['swift'])) {
        $chosen = $download_variants['swift'];
        if (file_exists($chosen['path'])) {
            log_download_invisible();
            header('Location: ./' . $chosen['filename']);
            exit;
        }
    }
}

foreach ($download_variants as $key => $variant) {
    $download_variants[$key] = array_merge($variant, get_dmg_info($variant['path']));
}

$swift_dmg_release_version = $seo_app_version;
if (!empty($download_variants['swift']['available'])) {
    $resolved_swift_version = resolve_swift_dmg_release_version($download_variants['swift']['path']);
    if ($resolved_swift_version !== null) {
        $swift_dmg_release_version = $resolved_swift_version;
        $seo_app_version = $resolved_swift_version;
    }
}

$dmg_available = !empty($download_variants['swift']['available']);

$settings_sim_display_width = (int) round(640 * 1.2);
$settings_sim_ref_width = 1550;
$settings_sim_ref_height = 1416;
$settings_sim_default_image = 'settings_general.webp';
$settings_sim_tab_left = 11;
$settings_sim_tab_right = 148;
$settings_sim_tab_top0 = 53;
$settings_sim_tab_height = 20;
$settings_sim_tab_step = 26.5;
$settings_sim_tabs = [
    ['label' => 'General', 'image' => 'settings_general.webp'],
    ['label' => 'Favorites', 'image' => 'settings_favorites.webp'],
    ['label' => 'Directories', 'image' => 'settings_directories.webp'],
    ['label' => 'File Types', 'image' => 'settings_filetypes.webp'],
    ['label' => 'Destinations', 'image' => 'settings_destinations.webp'],
    ['label' => 'Excludes', 'image' => 'settings_excludes.webp'],
    ['label' => 'Theme', 'image' => 'settings_theme.webp'],
    ['label' => 'Maps and Editor', 'image' => 'settings_maps_and_editor.webp'],
    ['label' => 'Slideshow', 'image' => 'settings_slideshow.webp'],
    ['label' => 'Models for Search', 'image' => 'settings_search_models.webp'],
    ['label' => 'Face Recognition', 'image' => 'settings_face_recognition.webp'],
    ['label' => 'Image Generation', 'image' => 'settings_captioning.webp'],
    ['label' => 'LoRA', 'image' => 'settings_LoRA.webp'],
    ['label' => 'Caches', 'image' => 'settings_caches.webp'],
];

$settings_sim_native_width = $settings_sim_ref_width;
$settings_sim_native_height = $settings_sim_ref_height;
$settings_sim_probe = @getimagesize(__DIR__ . '/' . $settings_sim_default_image);
if ($settings_sim_probe !== false) {
    $settings_sim_native_width = (int) $settings_sim_probe[0];
    $settings_sim_native_height = (int) $settings_sim_probe[1];
}
$settings_sim_scale_x = $settings_sim_native_width / $settings_sim_ref_width;
$settings_sim_scale_y = $settings_sim_native_height / $settings_sim_ref_height;

// Bust browser/CDN cache when screenshot files are replaced after tab reorders.
function settings_sim_image_url($image)
{
    $path = __DIR__ . '/' . $image;
    $version = is_file($path) ? (string) filemtime($path) : '1';
    return $image . '?v=' . rawurlencode($version);
}

foreach ($settings_sim_tabs as $i => $tab) {
    $settings_sim_tabs[$i]['url'] = settings_sim_image_url($tab['image']);
}
$settings_sim_default_url = settings_sim_image_url($settings_sim_default_image);
$settings_sim_preload_images = [];
foreach ($settings_sim_tabs as $tab) {
    if ($tab['image'] !== $settings_sim_default_image) {
        $settings_sim_preload_images[] = $tab['url'];
    }
}

'''

MENU_SIM_MOVE_DESTINATIONS = '''$menu_sim_move_destinations_items = [
    menu_sim_item('Move to Directory…'),
    menu_sim_divider(),
    menu_sim_item('Move to Destination 1', '⌘1'),
    menu_sim_item('… more destinations …'),
    menu_sim_item('Move to Destination 9', '⌘9'),
    menu_sim_divider(),
    menu_sim_item('Move to Last Drop Location', '⌘0'),
    menu_sim_item('Move Work Files…'),
    menu_sim_divider(),
    menu_sim_item('Edit Destinations…'),
];
'''

MENU_SIM_SORT = '''$menu_sim_sort_items = [
    menu_sim_item('Date (Newest First)', 'D'),
    menu_sim_item('Date (Oldest First)', '⇧D'),
    menu_sim_item('EXIF Date (Newest First)', 'X'),
    menu_sim_item('EXIF Date (Oldest First)', '⇧X'),
    menu_sim_item('EXIF Year (Newest First)', 'Y'),
    menu_sim_item('EXIF Year (Oldest First)', '⇧Y'),
    menu_sim_item('Name (A-Z)', 'N'),
    menu_sim_item('Name (Z-A)', '⇧N'),
    menu_sim_item('Size (Largest First)', 'Z'),
    menu_sim_item('Size (Smallest First)', '⇧Z'),
    menu_sim_divider(),
    menu_sim_item('Reverse Sort Order', '⌘T'),
    menu_sim_item('Random Sort'),
    menu_sim_item('Custom Sort', 'C'),
];
'''

MENU_SIM_MENUS = r'''$menu_sim_menus = [
    [
        'title' => 'Prowser',
        'app' => true,
        'items' => [
            menu_sim_item('About Prowser'),
            menu_sim_divider(),
            menu_sim_item('Preferences…', '⌘,'),
            menu_sim_divider(),
            menu_sim_item('Quit Prowser', '⌘Q'),
        ],
    ],
    [
        'title' => 'File',
        'items' => [
            menu_sim_item('Open File…', '⇧⌘O'),
            menu_sim_item('Open Directory…', '⌘O'),
            menu_sim_item('Refresh', '⌘R'),
            menu_sim_divider(),
            menu_sim_item('Move File to Trash', '⌘⌫'),
            menu_sim_divider(),
            menu_sim_item('View Copy of Trash…', '⇧⌘T'),
            menu_sim_divider(),
            menu_sim_submenu('Recent…', [menu_sim_item('From your settings')]),
            menu_sim_submenu('Favorites', [menu_sim_item('From your settings')]),
            menu_sim_item('Last Image', '⌘;'),
            menu_sim_item('Image History', 'F3'),
            menu_sim_divider(),
            menu_sim_item('Back', '⌘['),
            menu_sim_item('Forward', '⌘]'),
            menu_sim_item('Reveal in Finder', '⇧⌘R'),
            menu_sim_divider(),
            menu_sim_item('Close Window', '⌘W'),
        ],
    ],
    [
        'title' => 'Edit',
        'items' => [
            menu_sim_item('Select All', '⌘A'),
            menu_sim_divider(),
            menu_sim_item('Copy Path', '⌘C'),
            menu_sim_item('Copy Image', '⌃C'),
            menu_sim_item('Copy User Comment'),
            menu_sim_divider(),
            menu_sim_item('Undo', '⌘Z'),
            menu_sim_divider(),
            menu_sim_item('Rename with Custom Prefix…', '⌘N'),
            menu_sim_item('Convert Image Format…', '⌘M'),
            menu_sim_item('Resize…', '⇧⌘Z'),
            menu_sim_divider(),
            menu_sim_item('Edit with {Editor of your choice}…', '⌘E'),
            menu_sim_divider(),
            menu_sim_item('Deselect All'),
        ],
    ],
    [
        'title' => 'View',
        'items' => [
            menu_sim_item('Enter Image Viewer', 'F'),
            menu_sim_divider(),
            menu_sim_item('Hide / Show File Tree', 'T'),
            menu_sim_item('Hide / Show Information Sidebar', 'I'),
            menu_sim_item('Hide / Show Preview', 'P'),
            menu_sim_item('Hide / Show Chat', 'F9, ,'),
            menu_sim_item('Hide / Show Jobs Pane', 'J'),
            menu_sim_item('Hide / Show Organize Sidebar', 'O'),
            menu_sim_item('Hide / Show Status Bar', 'B'),
            menu_sim_item('Hide / Show List View', 'F12'),
            menu_sim_divider(),
            menu_sim_submenu('Sort By', $menu_sim_sort_items),
            menu_sim_item('Actual Size'),
            menu_sim_item('Cycle Thumbnail Overlay', '⌘I'),
            menu_sim_divider(),
            menu_sim_submenu('Theme', $menu_sim_theme_items),
            menu_sim_item('Show in MacOS Space', '⌃⌘F'),
            menu_sim_item('Hide / Show Chrome', '., ⌃.'),
        ],
    ],
    [
        'title' => 'Search',
        'items' => [
            menu_sim_item('Search for Similar Images…', '⌘K'),
            menu_sim_item('Search by Text…', '⌘F'),
            menu_sim_item('Search for Known Person…', '⌘P'),
            menu_sim_item('Search for Person in Current Image…', '⌃⌘P'),
            menu_sim_item('Identify Faces in Current Image…', '⇧⌘P'),
            menu_sim_submenu('Find Duplicate Image Files', [
                menu_sim_item('Find in This Directory'),
                menu_sim_item('Find in This and Subdirectories'),
            ]),
            menu_sim_submenu('Find Similar Image Files', [
                menu_sim_item('Find in This Directory'),
                menu_sim_item('Find in This and Subdirectories'),
            ]),
            menu_sim_item('Show Image in Directory', '⇧⌘H'),
        ],
    ],
    [
        'title' => 'Move to',
        'items' => $menu_sim_move_destinations_items,
    ],
    [
        'title' => 'Filter',
        'items' => $menu_sim_filter_items,
    ],
    [
        'title' => 'Image',
        'items' => [
            menu_sim_item('Create an image from text…'),
            menu_sim_item('Fast Open Image Generation', '⇧⌥/'),
            menu_sim_divider(),
            menu_sim_item('Edit this image with AI…'),
            menu_sim_item('Expand this image…'),
            menu_sim_item('Infill / paint this image…'),
            menu_sim_divider(),
            menu_sim_item('Cancel Generation'),
            menu_sim_divider(),
            menu_sim_item('Toggle Job Queue', '⌘J'),
            menu_sim_divider(),
            menu_sim_item('Manage models…'),
            menu_sim_item('Test LoRAs…'),
            menu_sim_item('Map LoRAs…'),
        ],
    ],
    [
        'title' => 'Tools',
        'items' => [
            menu_sim_item('Quick Mass Rename…', '⇧⌘M'),
            menu_sim_item('Backup Custom Sort'),
            menu_sim_item('Restore Custom Sort'),
            menu_sim_item('Lock Selected File', '⌘L'),
            menu_sim_item('Unlock Selected File', '⇧⌘L'),
            menu_sim_submenu('EXIF and Dates', [
                menu_sim_item('Reset File Date to EXIF Timestamp…'),
                menu_sim_item('Reset EXIF Timestamp to File Date…'),
                menu_sim_item('Delete EXIF Date from File…'),
                menu_sim_divider(),
                menu_sim_item('Edit EXIF User Comment…', '⇧⌘E'),
                menu_sim_item('Delete User Comment from File…'),
                menu_sim_divider(),
                menu_sim_item('Find References to This Image…'),
            ]),
            menu_sim_item('Show GPS Location on Map', '⌘G'),
            menu_sim_submenu('Slideshows', [
                menu_sim_item('Multiple Images Slideshow', 'S'),
                menu_sim_item('Panning Slideshow', '⇧S'),
                menu_sim_item('Floating Frames Slideshow', '⇧⌃S'),
            ]),
            menu_sim_submenu('Wallpaper', [
                menu_sim_item('Set Wallpaper (Last Used)', '⇧⌘W'),
                menu_sim_item('Fit (Contain)'),
                menu_sim_item('Fill (Cover)'),
                menu_sim_item('Fit to Width'),
                menu_sim_item('Fit to Height'),
            ]),
            menu_sim_submenu('Create Screen Size Copy…', [
                menu_sim_item('Create Screen Size Copy (Last Used)', '⇧⌘U'),
                menu_sim_divider(),
                menu_sim_item('Fit (Contain)'),
                menu_sim_item('Fill (Cover)'),
                menu_sim_item('Fit to Width'),
                menu_sim_item('Fit to Height'),
            ]),
            menu_sim_item('Open Home Directory', '⌃H'),
            menu_sim_item('Favorite prompts…'),
            menu_sim_item('Prefix and Postfix text…'),
            menu_sim_item("Cache Subdirectories' Thumbnails", '⇧⌘C'),
            menu_sim_item("Cache Subdirectories' Faces", '⌘='),
            menu_sim_item('Exclude Thumbs from View', '⌘X'),
            menu_sim_submenu('Debug', [
                menu_sim_item('Random Images'),
                menu_sim_item('View log', '⌃L'),
                menu_sim_item('Show EXIF API Structure'),
                menu_sim_item('Documentation screencaps'),
                menu_sim_divider(),
                menu_sim_item('Reset window geometries…'),
                menu_sim_item('Enable Compatible LoRAs'),
                menu_sim_item('Import Lora Defaults'),
                menu_sim_item('Toggle Debug Mode', '⇧⌘D'),
                menu_sim_item('Remove Facial Rec Models'),
            ]),
        ],
    ],
    [
        'title' => 'Help',
        'items' => [
            menu_sim_item('Keyboard Shortcuts', '/'),
            menu_sim_item('Hidden Gems…'),
            menu_sim_item('Downloading AI Models…'),
            menu_sim_item('Image Search (Native)…'),
        ],
    ],
];
'''

SEO_BLOCK = '''// SEO: absolute URLs and shared copy
$seo_title = 'Prowser — macOS Image Browser';
$seo_description = 'Prowser (Personal Image Browser) for Apple silicon Macs: a native app to browse photo folders without importing, with search, organization, and local AI tools.';
$seo_keywords = 'Prowser, macOS, Apple silicon, image browser, photo viewer, similarity search, face search, duplicate photos, local AI image editing, photo organization, EXIF, keyboard shortcuts, free Mac software, Doug Nadel';
'''


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Generate swift/prowser.php from Scripts/prowser_php_reference.php (Swift-only site).",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "Used by: build_app.sh (--dmg / release upload).\n\n"
            f"Reads: {SOURCE}\n"
            f"Writes: {DEST}\n"
            f"Version: {INFO_PLIST} CFBundleShortVersionString"
        ),
    )
    parser.parse_args()

    app_version = read_app_version()
    text = SOURCE.read_text(encoding="utf-8")

    marker = "// --- Menu bar simulation"
    idx = text.index(marker)
    text = php_head(app_version) + "\n" + marker + text[idx + len(marker) :]

    text = re.sub(
        r"\$menu_sim_sort_items = \[.*?\];",
        MENU_SIM_SORT.strip(),
        text,
        count=1,
        flags=re.S,
    )

    if re.search(r"\$menu_sim_move_destinations_items = \[", text):
        text = re.sub(
            r"\$menu_sim_move_destinations_items = \[.*?\];",
            MENU_SIM_MOVE_DESTINATIONS.strip(),
            text,
            count=1,
            flags=re.S,
        )
    else:
        text = text.replace(
            "$menu_sim_menus = [",
            MENU_SIM_MOVE_DESTINATIONS.strip() + "\n\n$menu_sim_menus = [",
            1,
        )

    text = re.sub(
        r"\$menu_sim_menus = \[.*?\n\];\r?\n\r?\n// SEO:",
        MENU_SIM_MENUS.strip() + "\n\n// SEO:",
        text,
        count=1,
        flags=re.S,
    )

    text = re.sub(
        r"// SEO: absolute URLs and shared copy\n\$seo_title = .*?\$seo_keywords = '[^']*';",
        SEO_BLOCK.strip(),
        text,
        count=1,
        flags=re.S,
    )
    text = text.replace(PYTHON_GITHUB_URL, SWIFT_GITHUB_URL)

    text = text.replace("$seo_python_version", "$seo_app_version")
    text = text.replace("'name' => $is_swift ? 'Prowser (Swift)' : 'Prowser (Python)'", "'name' => 'Prowser'")
    text = text.replace(
        "'description' => $is_swift\n                ? 'Native Swift macOS image browser with robust image search, organization tools, and some local AI image generation.'\n                : 'Python-based macOS image browser with robust image search, organization tools, and some local AI image generation.'",
        "'description' => 'Native macOS image browser with robust image search, organization tools, and local AI image generation.'",
    )

    # Drop unavailable variants in JSON-LD (only swift remains).
    text = text.replace("$is_swift = ($variant_key === 'swift');\n        ", "")
    text = text.replace("$software_id = $seo_canonical . '#software-' . $variant_key;", "$software_id = $seo_canonical . '#software';")

    intro_html = '''                    <p>
                        Prowser (<b><u>P</u></b>ersonal Image B<b><u>rowser</u></b>) is a native, <b>open source</b>
                        image browser built for macOS on Apple silicon.
                    </p>
                    <p>It reads directly from your existing folders — no import step — and gives you keyboard-driven
                        navigation, powerful search, and practical organization tools in one app.
                    </p>
                    <p><span class="install-security-label">The app is under active development and should be considered beta software.</span></p>'''

    text = re.sub(
        r"<section class=\"card intro-card\"[^>]*>.*?<h2 id=\"about-prowser-heading\">About Prowser</h2>\s*.*?</section>",
        '<section class="card intro-card">\n' + intro_html + "\n                </section>",
        text,
        count=1,
        flags=re.S,
    )

    text = re.sub(
        r'<section class="card download-card" aria-labelledby="download-heading">\s*'
        r"<h2 id=\"download-heading\">Download</h2>\s*",
        '<section class="card download-card">\n                    ',
        text,
        count=1,
    )

    text = re.sub(
        r'<details class="download-min-details">\s*'
        r'<summary class="download-min-summary">\s*'
        r'<span class="expand-arrow" aria-hidden="true"><span class="when-closed">▶</span><span class="when-open">▼</span></span>\s*',
        '<div class="download-option-header download-min-summary download-min-summary--static">\n                                        ',
        text,
        flags=re.S,
    )
    text = text.replace(
        "</summary>\n                                    <div class=\"download-option download-option-inner\">",
        "</div>\n                                    <div class=\"download-option download-option-inner\">",
    )
    text = re.sub(
        r"(\s*</div>\s*)</details>(\s*<\?php \} \?>)",
        r"\1\2",
        text,
    )

    text = re.sub(
        r"\s*<\?php if \(!empty\(\$variant\['intro'\]\)\) \{ \?>\s*"
        r"<p class=\"download-intro download-min-note\">\s*"
        r"<\?php echo htmlspecialchars\(\$variant\['intro'\]\); \?>\s*"
        r"</p>\s*"
        r"<\?php \} \?>\s*",
        "\n",
        text,
        count=1,
        flags=re.S,
    )

    text = text.replace(
        '<span class="install-summary-title">Installation</span>',
        '<span class="install-summary-title">Installation and '
        '<span class="install-security-label">note about security</span></span>',
        1,
    )
    text = text.replace(
        '$install_app_name = ($variant_key === \'swift\') ? \'swift-prowser\' : \'Prowser\';',
        "$install_app_name = 'swift-prowser';",
    )
    text = re.sub(
        r"<p>To run from source instead, save the included source folder and\s*run<br>.*?</p>\s*",
        "",
        text,
        count=1,
        flags=re.S,
    )
    quarantine_cmd = "xattr -dr com.apple.quarantine /Applications/swift-prowser.app"
    copy_icon_svg = (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" '
        'stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" '
        'aria-hidden="true"><rect x="9" y="9" width="13" height="13" rx="2" ry="2"/>'
        '<path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/></svg>'
    )
    install_security_note = (
        '                                                <p><span class="install-security-label">Note about security:</span> '
        "This app is not signed by Apple. "
        "You can recompile from source, or after installation run the following in Terminal "
        "to enable the app to run:</p>\n"
        '                                                <div class="install-copy-row">\n'
        f'                                                    <code class="install-copy-cmd">{quarantine_cmd}</code>\n'
        '                                                    <button type="button" class="install-copy-btn" '
        f'data-copy-text="{quarantine_cmd}" '
        'aria-label="Copy command" title="Copy command">'
        f"{copy_icon_svg}</button>\n"
        "                                                </div>\n"
    )
    text = text.replace(
        "                                                <p><b>Source code is included in the disk image.</b></p>\n"
        "                                            </div>",
        "                                                <p><b>Source code is included in the disk image.</b></p>\n"
        + install_security_note
        + "                                            </div>",
        1,
    )

    text = text.replace(
        """        .install-details-body p:last-child {
            margin-bottom: 0;
        }""",
        """        .install-details-body p:last-child {
            margin-bottom: 0;
        }

        .install-copy-row {
            display: flex;
            align-items: center;
            gap: 0.4rem;
            margin: 0 0 0.6rem;
            padding: 0.45rem 0.55rem;
            background: var(--bg-elevated);
            border: 1px solid var(--download-card-border);
            border-radius: 6px;
            font-family: var(--mono);
            font-size: 0.8125rem;
        }

        .install-copy-cmd {
            flex: 1;
            min-width: 0;
            overflow-x: auto;
            white-space: nowrap;
            color: var(--text-muted);
        }

        .install-copy-btn {
            flex-shrink: 0;
            display: inline-flex;
            align-items: center;
            justify-content: center;
            width: 2rem;
            height: 2rem;
            padding: 0;
            border: 1px solid var(--download-card-border);
            border-radius: 6px;
            background: var(--bg-card);
            color: var(--text-muted);
            cursor: pointer;
        }

        .install-copy-btn:hover,
        .install-copy-btn:focus {
            color: var(--text);
            border-color: var(--accent);
            outline: none;
        }

        .install-copy-btn svg {
            width: 1rem;
            height: 1rem;
        }

        .install-security-label {
            color: var(--warning);
            font-weight: 500;
        }""",
        1,
    )

    install_copy_script = r"""
        (function () {
            document.querySelectorAll('.install-copy-btn').forEach(function (btn) {
                btn.addEventListener('click', function () {
                    var text = btn.getAttribute('data-copy-text') || '';
                    if (!text) {
                        return;
                    }
                    function flash(label) {
                        btn.setAttribute('aria-label', label);
                        btn.setAttribute('title', label);
                        window.setTimeout(function () {
                            btn.setAttribute('aria-label', 'Copy command');
                            btn.setAttribute('title', 'Copy command');
                        }, 2000);
                    }
                    if (navigator.clipboard && navigator.clipboard.writeText) {
                        navigator.clipboard.writeText(text).then(function () {
                            flash('Copied');
                        }).catch(function () {
                            flash('Copy failed');
                        });
                        return;
                    }
                    var ta = document.createElement('textarea');
                    ta.value = text;
                    ta.setAttribute('readonly', '');
                    ta.style.position = 'fixed';
                    ta.style.left = '-9999px';
                    document.body.appendChild(ta);
                    ta.select();
                    try {
                        flash(document.execCommand('copy') ? 'Copied' : 'Copy failed');
                    } catch (err) {
                        flash('Copy failed');
                    }
                    document.body.removeChild(ta);
                });
            });
        })();
"""
    text = text.replace(
        "    </script>\n</body>",
        install_copy_script + "    </script>\n</body>",
        1,
    )

    download_note = f'''        <p class="download-note">
            Source code is included in the disk image. Project home:
            <a href="{SWIFT_GITHUB_URL}" target="_blank" rel="noopener noreferrer">swiftie on GitHub</a>.
        </p>'''
    text = re.sub(
        r"<p class=\"download-note\">.*?</p>\s*<p> Questions",
        download_note + "\n        <p> Questions",
        text,
        count=1,
        flags=re.S,
    )

    text = text.replace(
        '<li class="features-section-label" role="presentation">——— Both Versions ———</li>',
        "",
    )

    text = text.replace(
        '<h2 id="menu-sim-heading">Quick Look (Python Version)</h2>',
        '<h2 id="menu-sim-heading">Quick Look - Screenshots</h2>',
    )
    text = text.replace(
        '<p class="subtitle menu-sim-hint">Note that these screenshots are slightly out of date.</p>\n',
        "",
    )

    # Scale settings tab hotspots for actual-size WebP captures.
    imagemap_coords = r'''                        <?php foreach ($settings_sim_tabs as $tab_index => $tab) {
                        $top = ($settings_sim_tab_top0 + ($tab_index * $settings_sim_tab_step)) * $settings_sim_scale_y;
                        $bottom = $top + ($settings_sim_tab_height * $settings_sim_scale_y);
                        $left = $settings_sim_tab_left * $settings_sim_scale_x;
                        $right = $settings_sim_tab_right * $settings_sim_scale_x;
                        $coords = round($left) . ',' . round($top) . ','
                            . round($right) . ',' . round($bottom);
                        ?>'''

    text = re.sub(
        r"<\?php foreach \(\$settings_sim_tabs as \$tab_index => \$tab\) \{\s*\$top = \$settings_sim_tab_top0.*?\?>",
        imagemap_coords.strip(),
        text,
        count=1,
        flags=re.S,
    )

    text = text.replace(
        "// --- Menu bar simulation (mirrors menu_manager.py + image_gen_menu.py) ---",
        "// --- Menu bar simulation (mirrors swift/Prowser/UI/Menus/ProwserCommands.swift) ---",
    )

    text = text.replace(
        """        .features-card ul {
            margin: 0;
            padding: 0 0 0 1.15rem;
            list-style: disc;
        }""",
        """        .features-scroll {
            overflow-y: auto;
            overscroll-behavior: contain;
        }

        .features-card ul {
            margin: 0;
            padding: 0 0 0 1.15rem;
            list-style: disc;
        }

        .features-card .features-note {
            margin: 0.75rem 0 0;
            padding-top: 0.75rem;
            border-top: 1px solid var(--text-muted);
        }""",
        1,
    )

    text = text.replace(
        """        .page-grid {
            display: grid;
            grid-template-columns: 1fr 320px;
            gap: 2rem;
            padding: 2.5rem 0;
            align-items: start;
        }""",
        """        .page-grid {
            display: grid;
            grid-template-columns: 1fr 320px;
            gap: 2rem;
            padding: 2.5rem 0 1rem;
            align-items: start;
        }

        .page-grid .card:last-child {
            margin-bottom: 0;
        }""",
        1,
    )

    text = text.replace(
        """            .page-grid {
                grid-template-columns: 1fr;
                gap: 1.5rem;
                padding: 1.5rem 0;
            }""",
        """            .page-grid {
                grid-template-columns: 1fr;
                gap: 1.5rem;
                padding: 1.5rem 0 0.75rem;
            }""",
        1,
    )

    text = re.sub(
        r"(<h2>Features <span style=\"font-size:0\.6em;color:var\(--text-muted\);\">\(Partial List\)</span></h2>\s*)\n\s*<ul>",
        r'\1\n                <div class="features-scroll">\n                <ul>',
        text,
        count=1,
    )
    text = re.sub(
        r"</ul>\s*<hr style=\"color:var\(--text-muted\);\">\s*<p class=\"download-note\">",
        '</ul>\n                <p class="download-note features-note">',
        text,
        count=1,
    )
    text = re.sub(
        r"(<p class=\"download-note features-note\">.*?</p>)\s*\n\s*</section>\s*\n\s*</aside>",
        r"\1\n                </div>\n\n            </section>\n        </aside>",
        text,
        count=1,
        flags=re.S,
    )

    text = text.replace(
        """        .download-min-summary {
            display: flex;
            flex-wrap: wrap;
            align-items: center;
            gap: 0.35rem 0.75rem;
            padding: 0.85rem 1.25rem;
            cursor: pointer;
            list-style: none;
            user-select: none;
        }""",
        """        .download-min-summary--static {
            cursor: default;
            margin: 0;
            padding: 0 0 0.65rem;
        }

        .download-option-header {
            border-bottom: none;
        }

        .download-min-summary {
            display: flex;
            flex-wrap: wrap;
            align-items: center;
            gap: 0.35rem 0.75rem;
            padding: 0.85rem 1.25rem;
            cursor: pointer;
            list-style: none;
            user-select: none;
        }""",
        1,
    )

    text = re.sub(
        r"(\.download-meta \.meta-row \{\s*display: flex;\s*flex-wrap: wrap;\s*)gap: 0\.35rem 0\.5rem;\s*"
        r"margin-bottom: 0\.35rem;\s*font-size: 0\.8125rem;",
        r"\1gap: 0.15rem 0.5rem;\n            margin-bottom: 0.12rem;\n            font-size: 0.8125rem;\n            line-height: 1.2;",
        text,
        count=1,
        flags=re.S,
    )
    text = re.sub(
        r"(\.meta-row \{\s*display: flex;\s*flex-wrap: wrap;\s*)gap: 0\.35rem 0\.5rem;\s*"
        r"margin-bottom: 0\.35rem;\s*font-size: 0\.8125rem;",
        r"\1gap: 0.15rem 0.5rem;\n            margin-bottom: 0.12rem;\n            font-size: 0.8125rem;\n            line-height: 1.2;",
        text,
        count=1,
        flags=re.S,
    )

    features_scroll_js = r"""
        (function () {
            var desktopMq = window.matchMedia('(min-width: 861px)');

            function syncFeaturesListScrollHeight() {
                var download = document.querySelector('.download-card');
                var scroll = document.querySelector('.features-card .features-scroll');
                if (!download || !scroll) {
                    return;
                }
                if (!desktopMq.matches) {
                    scroll.style.maxHeight = '';
                    return;
                }
                var maxPx = download.getBoundingClientRect().bottom - scroll.getBoundingClientRect().top;
                maxPx -= 38; /* ~1cm shorter than download block alignment */
                if (maxPx < 80) {
                    maxPx = 80;
                }
                scroll.style.maxHeight = Math.floor(maxPx) + 'px';
            }

            function scheduleSync() {
                window.requestAnimationFrame(syncFeaturesListScrollHeight);
            }

            window.addEventListener('load', scheduleSync);
            window.addEventListener('resize', scheduleSync);
            if (typeof ResizeObserver !== 'undefined') {
                var downloadCard = document.querySelector('.download-card');
                if (downloadCard) {
                    new ResizeObserver(scheduleSync).observe(downloadCard);
                }
            }
            document.querySelectorAll('.install-details').forEach(function (el) {
                el.addEventListener('toggle', scheduleSync);
            });
        })();
"""
    text = text.replace(
        "        (function () {\n            var bar = document.querySelector('.menu-sim-bar');",
        features_scroll_js + "\n        (function () {\n            var bar = document.querySelector('.menu-sim-bar');",
        1,
    )

    download_meta_version = '''                                            <div class="download-meta">
                                                <?php if ($variant_key === 'swift' && !empty($swift_dmg_release_version)) { ?>
                                                <div class="meta-row">
                                                    <span class="meta-label">Current version</span>
                                                    <span
                                                        class="meta-value"><?php echo htmlspecialchars($swift_dmg_release_version); ?></span>
                                                </div>
                                                <?php } ?>
                                                <div class="meta-row">
                                                    <span class="meta-label">Last updated</span>'''

    text = text.replace(
        '''                                            <div class="download-meta">
                                                <div class="meta-row">
                                                    <span class="meta-label">Last updated</span>''',
        download_meta_version,
        1,
    )

    required_fragments = (
        'class="features-scroll"',
        'class="download-note features-note"',
        "padding: 2.5rem 0 1rem",
        ".page-grid .card:last-child",
        'id="menu-sim-heading">Quick Look - Screenshots</h2>',
        ".features-card .features-scroll",
        "maxPx -= 38",
        "$swift_dmg_basename = 'latest.dmg'",
        f"$seo_github_url = '{SWIFT_GITHUB_URL}'",
    )
    missing = [frag for frag in required_fragments if frag not in text]
    if missing:
        raise SystemExit(
            "Generated prowser.php is missing Swift-site transforms "
            f"(update adapt_prowser_php_for_swift.py): {missing!r}"
        )
    if PYTHON_GITHUB_URL in text:
        raise SystemExit(
            f"Generated prowser.php still links to the Python project: {PYTHON_GITHUB_URL}"
        )

    DEST.write_text(text, encoding="utf-8")
    print(f"Wrote {DEST}")


if __name__ == "__main__":
    main()