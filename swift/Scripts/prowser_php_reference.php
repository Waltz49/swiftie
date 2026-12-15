<?php
function resolve_python_dmg_basename()
{
    $best_path = null;
    $best_mtime = 0;
    foreach (glob(__DIR__ . '/Prowser-*.dmg') ?: [] as $path) {
        $base = basename($path);
        if ($base === 'Prowser-swift.dmg' || strpos($base, '-min.dmg') !== false) {
            continue;
        }
        $mtime = @filemtime($path);
        if ($mtime !== false && $mtime >= $best_mtime) {
            $best_mtime = $mtime;
            $best_path = $path;
        }
    }
    return $best_path !== null ? basename($best_path) : 'Prowser-0.9.4.dmg';
}

$python_dmg_basename = resolve_python_dmg_basename();
$seo_python_version = '0.9.4';
if (preg_match('/Prowser-(\d+\.\d+\.\d+)\.dmg$/', $python_dmg_basename, $python_version_match)) {
    $seo_python_version = $python_version_match[1];
}

$download_variants = [
    'swift' => [
        'path' => './Prowser-swift.dmg',
        'filename' => 'Prowser-swift.dmg',
        'summary' => 'Native Swift build — fast and small.',
        'intro' => 'Native Swift build. Fast and small.',
    ],
    'full' => [
        'path' => './' . $python_dmg_basename,
        'filename' => $python_dmg_basename,
        'summary' => 'Python-based build — larger download. More robust, slower.',
        'intro' => 'Python-based build, larger but maybe more cohesive.',
    ],
];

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
    if (isset($download_variants[$variant])) {
        $chosen = $download_variants[$variant];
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

$dmg_available = $download_variants['full']['available'] || $download_variants['swift']['available'];

$settings_sim_display_width = (int) round(640 * 1.2);
$settings_sim_native_width = 1642;
$settings_sim_native_height = 1300;
$settings_sim_default_image = 'settings_general.webp';
$settings_sim_tab_left = 12.5;
$settings_sim_tab_right = 157;
$settings_sim_tab_top0 = 56;
$settings_sim_tab_height = 23;
$settings_sim_tab_step = 30;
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
    ['label' => 'Captioning', 'image' => 'settings_captioning.webp'],
    ['label' => 'LoRA', 'image' => 'settings_LoRA.webp'],
    ['label' => 'Caches', 'image' => 'settings_caches.webp'],
];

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

// --- Menu bar simulation (mirrors menu_manager.py + image_gen_menu.py) ---
function menu_sim_item(string $label, ?string $shortcut = null): array
{
    return ['type' => 'item', 'label' => $label, 'shortcut' => $shortcut];
}

function menu_sim_divider(): array
{
    return ['type' => 'divider'];
}

function menu_sim_section(string $label): array
{
    return ['type' => 'section', 'label' => $label];
}

function menu_sim_submenu(string $label, array $items): array
{
    return ['type' => 'submenu', 'label' => $label, 'items' => $items];
}

function menu_sim_render_node(array $node): string
{
    $type = $node['type'] ?? 'item';
    if ($type === 'divider') {
        return '<li class="menu-sim-divider" role="separator"></li>';
    }
    if ($type === 'section') {
        $label = htmlspecialchars($node['label'], ENT_QUOTES, 'UTF-8');
        return '<li class="menu-sim-section-label" role="presentation">——— '
            . $label . ' ———</li>';
    }
    if ($type === 'submenu') {
        $label = htmlspecialchars($node['label'], ENT_QUOTES, 'UTF-8');
        $children = '';
        foreach ($node['items'] as $child) {
            $children .= menu_sim_render_node($child);
        }
        return '<li class="menu-sim-has-sub" role="none">'
            . '<span class="menu-sim-item" role="menuitem"><span class="menu-sim-label">'
            . $label . '</span><span class="menu-sim-arrow" aria-hidden="true">▶</span></span>'
            . '<ul class="menu-sim-submenu" role="menu">' . $children . '</ul></li>';
    }
    $label = htmlspecialchars($node['label'], ENT_QUOTES, 'UTF-8');
    $kbd = '';
    if (!empty($node['shortcut'])) {
        $kbd = '<kbd class="menu-sim-kbd">'
            . htmlspecialchars($node['shortcut'], ENT_QUOTES, 'UTF-8') . '</kbd>';
    }
    return '<li role="none"><span class="menu-sim-item" role="menuitem"><span class="menu-sim-label">'
        . $label . '</span>' . $kbd . '</span></li>';
}

function menu_sim_render_top(array $menu): string
{
    $title = htmlspecialchars($menu['title'], ENT_QUOTES, 'UTF-8');
    $is_app = !empty($menu['app']);
    $top_class = 'menu-sim-top' . ($is_app ? ' menu-sim-app' : '');
    $trigger_class = 'menu-sim-trigger' . ($is_app ? ' menu-sim-app-trigger' : '');
    $items_html = '';
    foreach ($menu['items'] as $node) {
        $items_html .= menu_sim_render_node($node);
    }
    return '<li class="' . $top_class . '">'
        . '<button type="button" class="' . $trigger_class . '" tabindex="0">' . $title . '</button>'
        . '<ul class="menu-sim-dropdown" role="menu">' . $items_html . '</ul></li>';
}

$menu_sim_sort_items = [
    menu_sim_item('Sort by Date (Newest First)', 'D'),
    menu_sim_item('Sort by Date (Oldest First)', '⇧D'),
    menu_sim_item('Sort by Month (Newest First)', 'X'),
    menu_sim_item('Sort by Month (Oldest First)', '⇧X'),
    menu_sim_item('Sort by Year (Newest First)', 'Y'),
    menu_sim_item('Sort by Year (Oldest First)', '⇧Y'),
    menu_sim_item('Sort by Name (A-Z)', 'N'),
    menu_sim_item('Sort by Name (Z-A)', '⇧N'),
    menu_sim_item('Sort by Image Size (Largest First)', 'Z'),
    menu_sim_item('Sort by Image Size (Smallest First)', '⇧Z'),
    menu_sim_item('Reverse Sort Order', '⌘T'),
    menu_sim_item('Random Sort', 'R'),
    menu_sim_item('Custom Sort', 'C'),
];

$menu_sim_theme_items = [
    menu_sim_item('Light'),
    menu_sim_item('Dark'),
    menu_sim_item('User'),
    menu_sim_divider(),
    menu_sim_item('Use System Setting'),
];

$menu_sim_menus = [
    [
        'title' => 'Prowser',
        'app' => true,
        'items' => [
            menu_sim_item('About Prowser...'),
            menu_sim_divider(),
            menu_sim_item('Preferences...', '⌘,'),
            menu_sim_divider(),
            menu_sim_item('Quit Prowser', '⌘Q'),
        ],
    ],
    [
        'title' => 'File',
        'items' => [
            menu_sim_item('Open File...', '⇧⌘O'),
            menu_sim_item('Open Directory...', '⌘O'),
            menu_sim_item('Refresh Directory', '⌘R'),
            menu_sim_divider(),
            menu_sim_item('Settings...', '⌘,'),
            menu_sim_divider(),
            menu_sim_item('Delete File', '⌘⌫'),
            menu_sim_divider(),
            menu_sim_item('View Copy of Trash...', '⇧⌘T'),
            menu_sim_item('About...'),
            menu_sim_divider(),
            menu_sim_submenu('Recent...', [menu_sim_item('From your settings')]),
            menu_sim_submenu('Favorites', [menu_sim_item('From your settings')]),
            menu_sim_item('Exit', '⌘Q'),
            menu_sim_item('Last Image', '⌘;'),
            menu_sim_item('Image History', 'F3'),
        ],
    ],
    [
        'title' => 'Edit',
        'items' => [
            menu_sim_item('Select All', '⌘A'),
            menu_sim_divider(),
            menu_sim_item('Copy File Path', '⌘C'),
            menu_sim_item('Copy Image', '⌃C'),
            menu_sim_item('Copy user comment'),
            menu_sim_divider(),
            menu_sim_item('Undo', '⌘Z'),
            menu_sim_divider(),
            menu_sim_item('Rename with Custom Prefix...', '⌘N'),
            menu_sim_item('Convert Image Format...', '⌘M'),
            menu_sim_item('Resize...', '⇧⌘Z'),
            menu_sim_divider(),
            menu_sim_item('Edit with {Editor of your choice}...', '⌘E'),
        ],
    ],
    [
        'title' => 'View',
        'items' => [
            menu_sim_section('UI Elements'),
            menu_sim_item('Hide / Show File Tree', 'T'),
            menu_sim_item('Hide / Show Preview', 'P'),
            menu_sim_item('Hide / Show Jobs Pane', 'J'),
            menu_sim_item('Hide / Show Chat', 'F9, \',\''),
            menu_sim_item('Information Sidebar Toggle', 'I'),
            menu_sim_item('Hide / Show Status Bar', 'B'),
            menu_sim_item('Hide / Show Panes', 'F4, ., ⌃.'),
            menu_sim_item('Hide / Show List View', 'F12'),
            menu_sim_item('Organize Sidebar Toggle', 'O'),
            menu_sim_submenu('Theme', $menu_sim_theme_items),
            menu_sim_section('Thumbnail Control'),
            menu_sim_item('Enter Image Viewer / Exit Image Viewer', 'F'),
            menu_sim_item('Information Overlay Toggle', '⌘I'),
            menu_sim_submenu('Sort', $menu_sim_sort_items),
            menu_sim_item('Actual Size', 'A'),
            menu_sim_item('View Last Image (browse only)', '⌘;'),
            menu_sim_section('macOS Display Mode'),
            menu_sim_item('Show in MacOS Space / Show in Windowed mode', '⌃⌘F'),
        ],
    ],
    [
        'title' => 'Search',
        'items' => [
            menu_sim_section('Image Content'),
            menu_sim_item('Search for Similar Images...', '⌘K'),
            menu_sim_item('Search by Text...', '⌘F, ⇧⌘K'),
            menu_sim_item('Search by Person...', '⌘P'),
            menu_sim_item('Quick Person Search', '⌃⌘P'),
            menu_sim_item('Extract Faces', '⇧⌘P'),
            menu_sim_section('Physical File'),
            menu_sim_submenu('Find Duplicate Image Files', [
                menu_sim_item('Find in This Directory'),
                menu_sim_item('Find in This and Subdirectories', '⇧F'),
            ]),
            menu_sim_submenu('Find Similar Image Files', [
                menu_sim_item('Find in This Directory'),
                menu_sim_item('Find in This and Subdirectories'),
            ]),
            menu_sim_divider(),
            menu_sim_item('Show Image in Directory', '⇧⌘H'),
        ],
    ],
    [
        'title' => 'Move to',
        'items' => [
            menu_sim_section('User Defined Destinations'),
            menu_sim_item('Move to Destination 1', '⌘1'),
            menu_sim_item('… more destinations …'),
            menu_sim_item('Move to Destination 9', '⌘9'),
            menu_sim_section('Dynamic Destination'),
            menu_sim_item('Move to Last Drop Location', '⌘0'),
            menu_sim_section('Move Work Files'),
            menu_sim_item('Move Work Files...'),
            menu_sim_section('Settings'),
            menu_sim_item('Edit Destinations...'),
        ],
    ],
    [
        'title' => 'Image',
        'items' => [
            menu_sim_item('Create or Modify — (last used function)...', '⌥/'),
            menu_sim_item('Modify current job', '⇧⌥/'),
            menu_sim_divider(),
            menu_sim_item('Create an image from text...'),
            menu_sim_item('Edit an image with AI...'),
            menu_sim_item('Expand existing image...'),
            menu_sim_item('Infill by painting...'),
            menu_sim_divider(),
            menu_sim_item('Job Queue...', '⌘J'),
            menu_sim_item('Cancel Generation / Caption'),
            menu_sim_divider(),
            menu_sim_item('Manage models...'),
            menu_sim_item('Download LoRAs...'),
        ],
    ],
    [
        'title' => 'Tools',
        'items' => [
            menu_sim_section('Organization'),
            menu_sim_item('Quick Mass Rename...', '⇧⌘M'),
            menu_sim_item('Backup Custom Sort'),
            menu_sim_item('Restore Custom Sort'),
            menu_sim_item('Lock Selected File', '⌘L'),
            menu_sim_item('Unlock Selected File', '⇧⌘L'),
            menu_sim_submenu('EXIF and Dates', [
                menu_sim_item('Reset File Date to Match EXIF Timestamp...'),
                menu_sim_item('Reset EXIF Timestamp to Match File Date...'),
                menu_sim_item('Delete EXIF Date from File...'),
                menu_sim_divider(),
                menu_sim_item('Edit EXIF User Comment...', '⇧⌘E'),
                menu_sim_item('Delete User Comment from File...'),
            ]),
            menu_sim_section('Miscellaneous'),
            menu_sim_item('Favorite prompts...'),
            menu_sim_item('Prefix/Postfix Strings...'),
            menu_sim_item('Show GPS Location on Map', '⌘G'),
            menu_sim_submenu('Slideshows', [
                menu_sim_item('Multiple Images Slideshow', 'S'),
                menu_sim_item('Panning Slideshow', '⇧S'),
                menu_sim_item('Floating Frames Slideshow', '⇧⌘S'),
            ]),
            menu_sim_submenu('Wallpaper', [
                menu_sim_item('Set Wallpaper (Last Used)', '⇧⌘W'),
                menu_sim_item('Fit (Contain)'),
                menu_sim_item('Fill (Cover)'),
                menu_sim_item('Fit to Width'),
                menu_sim_item('Fit to Height'),
                menu_sim_item('Use Current Zoomed Display'),
                menu_sim_item('Resize Window', '⇧W'),
            ]),
            menu_sim_submenu('Create Screen Size Copy...', [
                menu_sim_item('Create Screen Size Copy (Last Used)', '⇧⌘U'),
                menu_sim_item('Fit (Contain)'),
                menu_sim_item('Fill (Cover)'),
                menu_sim_item('Fit to Width'),
                menu_sim_item('Fit to Height'),
            ]),
            menu_sim_section('Convenience'),
            menu_sim_item('Open Home Directory', '⌃H'),
            menu_sim_item('Open LM Studio'),
            menu_sim_item("Cache Subdirectories' Thumbnails", '⇧⌘C'),
            menu_sim_item("Cache Subdirectories' Faces", '⌘='),
            menu_sim_item('Exclude Thumbs from View', '⌘X'),
            menu_sim_item('Show Naming Consistency in Tree', '⇧⌘N'),
            menu_sim_submenu('Debug', [
                menu_sim_item('Random Images'),
                menu_sim_item('View log', '⌃L'),
                menu_sim_divider(),
                menu_sim_item('List Models'),
                menu_sim_item('Check LoRAs'),
                menu_sim_item('Map LoRAs'),
                menu_sim_item('Reset All Gen Settings'),
                menu_sim_item('See timings'),
                menu_sim_item('Save Canvas'),
                menu_sim_item('Documentation screencaps'),
            ]),
        ],
    ],
    [
        'title' => 'Help',
        'items' => [
            menu_sim_item('Keyboard Shortcuts', 'F1, /'),
            menu_sim_item('PF Keys...'),
            menu_sim_item('Downloading AI Models...'),
            menu_sim_item('Hidden Gems...'),
            menu_sim_section("Developer's notes"),
            menu_sim_item('Quick Start, Notes and More...'),
            menu_sim_item('Command Line...'),
            menu_sim_item('API Documentation...'),
        ],
    ],
];

// SEO: absolute URLs and shared copy
$seo_title = 'Prowser — macOS Image Browser (Swift & Python)';
$seo_description = 'Prowser (Personal Image Browser) for Apple silicon Macs: browse photo folders without importing. Native Swift or Python builds with local AI editing, search, and organization.';
$seo_keywords = 'Prowser, macOS, Apple silicon, image browser, photo viewer, Swift, Python, similarity search, face search, duplicate photos, local AI image editing, photo organization, EXIF, keyboard shortcuts, free Mac software, Doug Nadel';
$seo_author = 'Doug Nadel';
$seo_site_name = 'Prowser';
$seo_github_url = 'https://github.com/Waltz49/Prowser';

$is_https = (!empty($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== 'off')
    || (isset($_SERVER['SERVER_PORT']) && (int) $_SERVER['SERVER_PORT'] === 443)
    || (isset($_SERVER['HTTP_X_FORWARDED_PROTO']) && $_SERVER['HTTP_X_FORWARDED_PROTO'] === 'https');
$seo_scheme = $is_https ? 'https' : 'http';
$seo_host = $_SERVER['HTTP_HOST'] ?? 'localhost';
$seo_script_dir = rtrim(dirname($_SERVER['SCRIPT_NAME'] ?? ''), '/\\');
$seo_base_url = $seo_scheme . '://' . $seo_host
    . (($seo_script_dir === '' || $seo_script_dir === '.') ? '' : $seo_script_dir);
$seo_request_path = strtok($_SERVER['REQUEST_URI'] ?? '/', '?') ?: '/';
if ($seo_request_path !== '/' && substr($seo_request_path, -1) === '/') {
    $seo_request_path = rtrim($seo_request_path, '/');
}
$seo_canonical = $seo_scheme . '://' . $seo_host . $seo_request_path;
$seo_sitemap_url = $seo_base_url . '/sitemap.php';

$seo_og_local_file = 'prowser.jpg';
$seo_og_image_type = 'image/jpeg';
foreach (['prowser.jpg', 'image-scr.webp'] as $og_candidate) {
    if (is_file(__DIR__ . '/' . $og_candidate)) {
        $seo_og_local_file = $og_candidate;
        $seo_og_image_type = (substr($og_candidate, -5) === '.webp') ? 'image/webp' : 'image/jpeg';
        break;
    }
}
$seo_og_image = $seo_base_url . '/' . $seo_og_local_file;
$seo_og_image_alt = 'Prowser main window on macOS with panes and status bar';
$seo_og_image_width = null;
$seo_og_image_height = null;
$og_local_path = __DIR__ . '/' . $seo_og_local_file;
if (is_file($og_local_path)) {
    $og_dimensions = @getimagesize($og_local_path);
    if ($og_dimensions !== false) {
        $seo_og_image_width = (int) $og_dimensions[0];
        $seo_og_image_height = (int) $og_dimensions[1];
    }
}

$seo_icon_image = $seo_base_url . '/Application.png';
$seo_last_modified = filemtime(__FILE__);
foreach ($download_variants as $variant) {
    if (!empty($variant['available']) && !empty($variant['path']) && is_file($variant['path'])) {
        $seo_last_modified = max($seo_last_modified, filemtime($variant['path']));
    }
}
$seo_last_modified_iso = gmdate('c', $seo_last_modified);

$seo_features_both = [
    'Browse existing folders without import',
    'Full keyboard control',
    'Sort, filter, and multi-select actions',
    'EXIF dates and user metadata',
    'Custom light, dark, and user themes',
    'Text, similarity, and face search',
    'Local AI image generation and editing',
    'Captions and prompts via LM Studio',
];
?>
<!DOCTYPE html>
<html lang="en">

<head>
    <meta charset="UTF-8">
    <title><?php echo htmlspecialchars($seo_title); ?></title>
    <meta name="description" content="<?php echo htmlspecialchars($seo_description); ?>">
    <meta name="keywords" content="<?php echo htmlspecialchars($seo_keywords); ?>">
    <meta name="author" content="<?php echo htmlspecialchars($seo_author); ?>">
    <meta name="robots" content="index, follow, max-image-preview:large, max-snippet:-1, max-video-preview:-1">
    <meta name="googlebot" content="index, follow">
    <meta name="application-name" content="<?php echo htmlspecialchars($seo_site_name); ?>">
    <meta name="apple-mobile-web-app-title" content="<?php echo htmlspecialchars($seo_site_name); ?>">
    <meta name="color-scheme" content="light dark">
    <meta name="theme-color" content="#f5f6f8" media="(prefers-color-scheme: light)">
    <meta name="theme-color" content="#0f1117" media="(prefers-color-scheme: dark)">
    <meta name="format-detection" content="telephone=no">
    <link rel="canonical" href="<?php echo htmlspecialchars($seo_canonical); ?>">
    <link rel="sitemap" type="application/xml" title="Sitemap" href="<?php echo htmlspecialchars($seo_sitemap_url); ?>">
    <link rel="icon" href="<?php echo htmlspecialchars($seo_icon_image); ?>" type="image/png">
    <link rel="apple-touch-icon" href="<?php echo htmlspecialchars($seo_icon_image); ?>">

    <!-- Open Graph -->
    <meta property="og:type" content="website">
    <meta property="og:site_name" content="<?php echo htmlspecialchars($seo_site_name); ?>">
    <meta property="og:locale" content="en_US">
    <meta property="og:title" content="<?php echo htmlspecialchars($seo_title); ?>">
    <meta property="og:description" content="<?php echo htmlspecialchars($seo_description); ?>">
    <meta property="og:url" content="<?php echo htmlspecialchars($seo_canonical); ?>">
    <meta property="og:updated_time" content="<?php echo htmlspecialchars($seo_last_modified_iso); ?>">
    <meta property="og:image" content="<?php echo htmlspecialchars($seo_og_image); ?>">
    <meta property="og:image:alt" content="<?php echo htmlspecialchars($seo_og_image_alt); ?>">
    <meta property="og:image:type" content="<?php echo htmlspecialchars($seo_og_image_type); ?>">
    <?php if ($seo_og_image_width && $seo_og_image_height) { ?>
    <meta property="og:image:width" content="<?php echo (int) $seo_og_image_width; ?>">
    <meta property="og:image:height" content="<?php echo (int) $seo_og_image_height; ?>">
    <?php } ?>

    <!-- Twitter / X -->
    <meta name="twitter:card" content="summary_large_image">
    <meta name="twitter:title" content="<?php echo htmlspecialchars($seo_title); ?>">
    <meta name="twitter:description" content="<?php echo htmlspecialchars($seo_description); ?>">
    <meta name="twitter:image" content="<?php echo htmlspecialchars($seo_og_image); ?>">
    <meta name="twitter:image:alt" content="<?php echo htmlspecialchars($seo_og_image_alt); ?>">

    <meta name="viewport" content="width=device-width, initial-scale=1.0">

    <script type="application/ld+json">
    <?php
    $json_ld_graph = [
        [
            '@type' => 'WebSite',
            '@id' => $seo_canonical . '#website',
            'url' => $seo_canonical,
            'name' => $seo_site_name,
            'description' => $seo_description,
            'inLanguage' => 'en-US',
            'publisher' => ['@id' => $seo_canonical . '#author'],
        ],
        [
            '@type' => 'WebPage',
            '@id' => $seo_canonical . '#webpage',
            'url' => $seo_canonical,
            'name' => $seo_title,
            'description' => $seo_description,
            'isPartOf' => ['@id' => $seo_canonical . '#website'],
            'dateModified' => $seo_last_modified_iso,
            'primaryImageOfPage' => [
                '@type' => 'ImageObject',
                'url' => $seo_og_image,
                'caption' => $seo_og_image_alt,
            ],
            'inLanguage' => 'en-US',
        ],
        [
            '@type' => 'Person',
            '@id' => $seo_canonical . '#author',
            'name' => $seo_author,
            'email' => 'mailto:sillysotsoftware@yahoo.com',
            'sameAs' => [
                $seo_github_url,
                'https://download.cnet.com/iconoid-64-bit/3000-2072_4-75784328.html',
            ],
        ],
    ];

    $software_about_ids = [];
    foreach ($download_variants as $variant_key => $variant) {
        if (empty($variant['available'])) {
            continue;
        }
        $is_swift = ($variant_key === 'swift');
        $software_id = $seo_canonical . '#software-' . $variant_key;
        $software_about_ids[] = ['@id' => $software_id];
        $json_ld_graph[] = [
            '@type' => 'SoftwareApplication',
            '@id' => $software_id,
            'name' => $is_swift ? 'Prowser (Swift)' : 'Prowser (Python)',
            'alternateName' => $seo_site_name,
            'description' => $is_swift
                ? 'Native Swift macOS image browser with robust image search, organization tools, and some local AI image generation.'
                : 'Python-based macOS image browser with robust image search, organization tools, and some local AI image generation.',
            'applicationCategory' => 'MultimediaApplication',
            'operatingSystem' => 'macOS',
            'processorRequirements' => 'Apple silicon',
            'softwareVersion' => $seo_python_version,
            'author' => ['@id' => $seo_canonical . '#author'],
            'image' => $seo_og_image,
            'screenshot' => $seo_og_image,
            'downloadUrl' => $seo_base_url . '/' . $variant['filename'],
            'featureList' => $seo_features_both,
            'isPartOf' => ['@id' => $seo_canonical . '#website'],
            'offers' => [
                '@type' => 'Offer',
                'price' => '0',
                'priceCurrency' => 'USD',
                'availability' => 'https://schema.org/InStock',
            ],
        ];
    }

    if (!empty($software_about_ids)) {
        foreach ($json_ld_graph as $i => $node) {
            if (($node['@type'] ?? '') === 'WebPage') {
                $json_ld_graph[$i]['about'] = $software_about_ids;
                break;
            }
        }
    }

    $json_ld = [
        '@context' => 'https://schema.org',
        '@graph' => $json_ld_graph,
    ];
    echo json_encode($json_ld, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_HEX_TAG | JSON_HEX_AMP);
    ?>
    </script>
    <style>
        :root {
            color-scheme: light dark;
            --bg: #f5f6f8;
            --bg-elevated: #ffffff;
            --bg-card: #ffffff;
            --border: #757b8a;


            --border-hover: #b8c0cc;
            --text: #1a1d23;
            --text-muted: #000000;
            --intro-text: #1a1d23;
            --text-tree: #000000;
            --text-dim: #6b7280;
            --accent: #2563eb;
            --accent-hover: #1d4ed8;
            --accent-glow: rgba(37, 99, 235, 0.22);
            --link-visited: #6d28d9;
            --success: #059669;
            --warning: #c2410c;
            --banner-bg: #e8eef7;
            --banner-text: #2c4a72;
            --banner-border: rgba(0, 0, 0, 0.06);
            --download-card-bg: linear-gradient(145deg, #e8eef8 0%, var(--bg-card) 100%);
            --download-card-border: #c5d0e4;
            --selection-bg: #bfdbfe;
            --selection-fg: #1e3a5f;
            --btn-text: #ffffff;
            --radius: 12px;
            --radius-lg: 16px;
            --shadow: 0 4px 24px rgba(0, 0, 0, 0.08);
            --font: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
            --mono: ui-monospace, "SF Mono", Menlo, Monaco, Consolas, monospace;
        }

        @media (prefers-color-scheme: dark) {
            :root {
                --bg: #0f1117;
                --bg-elevated: #171a22;
                --bg-card: #1c2029;
                --border: #2a3140;
                --border-hover: #3d4a60;
                --text: #e8eaed;
                --text-muted: #9aa0ad;
                --intro-text: #e8e8e8;
                --text-tree: #FFFFFFF;
                --text-dim: #abacbd;
                --accent: #4f8cff;
                --accent-hover: #6ba0ff;
                --accent-glow: rgba(79, 140, 255, 0.25);
                --link-visited: #8b9dff;
                --success: #34d399;
                --warning: #f59e0b;
                --banner-bg: #1a2d4a;
                --banner-text: #c8d8f0;
                --banner-border: rgba(255, 255, 255, 0.06);
                --download-card-bg: linear-gradient(145deg, #1a2235 0%, var(--bg-card) 100%);
                --download-card-border: #2d3a52;
                --selection-bg: #355277;
                --selection-fg: #ffffff;
                --shadow: 0 4px 24px rgba(0, 0, 0, 0.35);
            }
        }

        *,
        *::before,
        *::after {
            box-sizing: border-box;
        }

        html {
            scroll-behavior: smooth;
        }

        body {
            font-family: var(--font);
            color: var(--text);
            background: var(--bg);
            margin: 0;
            line-height: 1.6;
            -webkit-font-smoothing: antialiased;
        }

        a {
            color: var(--accent);
            text-decoration: none;
            transition: color 0.15s;
        }

        a:hover {
            color: var(--accent-hover);
        }

        a:visited {
            color: var(--link-visited);
        }

        ::selection {
            background: var(--selection-bg);
            color: var(--selection-fg);
        }

        /* Notice banner */
        .site-notice {
            background: var(--banner-bg);
            color: var(--banner-text);
            font-size: 0.8125rem;
            text-align: center;
            padding: 0.6rem 1rem;
            border-bottom: 1px solid var(--banner-border);
        }

        .container {
            max-width: 1080px;
            margin: 0 auto;
            padding: 0 1.5rem;
        }

        /* Header */
        .site-header {
            padding: 2.5rem 0 2rem;
            border-bottom: 1px solid var(--border);
        }

        .brand {
            display: flex;
            align-items: center;
            gap: 1.25rem;
        }

        .brand-icon {
            width: 72px;
            height: 72px;
            border-radius: 16px;
            box-shadow: var(--shadow);
            flex-shrink: 0;
        }

        .brand-icon:hover {
            opacity: 0.92;
        }

        .brand h1 {
            margin: 0;
            font-size: 1.75rem;
            font-weight: 700;
            letter-spacing: -0.02em;
            line-height: 1.2;
        }

        .brand .tagline {
            margin: 0.35rem 0 0;
            color: var(--text-muted);
            font-size: 1.05rem;
            font-weight: 400;
        }

        /* Layout */
        .page-grid {
            display: grid;
            grid-template-columns: 1fr 320px;
            gap: 2rem;
            padding: 2.5rem 0;
            align-items: start;
        }

        .main-col {
            min-width: 0;
        }

        .sidebar {
            position: sticky;
            top: 1.5rem;
        }

        /* Cards */
        .card {
            background: var(--bg-card);
            border: 1px solid var(--border);
            border-radius: var(--radius-lg);
            padding: 1.5rem;
            margin-bottom: 1.5rem;
        }

        .card h2 {
            margin: 0 0 0.75rem;
            font-size: 1.125rem;
            font-weight: 600;
            letter-spacing: -0.01em;
        }

        .card p {
            margin: 0 0 1rem;
            color: var(--text-muted);
        }

        .card p:last-child {
            margin-bottom: 0;
        }

        .download-option-inner .install-details {
            margin: 0.85rem 0 0;
            padding-top: 0.65rem;
            border-top: 1px solid var(--border);
        }

        .install-summary {
            display: flex;
            align-items: center;
            gap: 0.4rem;
            cursor: pointer;
            list-style: none;
            user-select: none;
            margin: 0;
            padding: 0.2rem 0;
        }

        .install-summary::-webkit-details-marker {
            display: none;
        }

        .install-summary::marker {
            content: "";
        }

        .download-option-inner .expand-arrow {
            font-size: 0.75rem;
        }

        .install-summary-title {
            margin: 0;
            font-size: 0.8125rem;
            font-weight: 600;
            color: var(--text-muted);
        }

        .install-details-body {
            margin: 0.35rem 0 0;
            padding-left: 1.1rem;
            font-size: 0.875rem;
        }

        .install-details-body p {
            margin: 0 0 0.6rem;
        }

        .install-details-body p:last-child {
            margin-bottom: 0;
        }

        .intro-card p {
            color: var(--intro-text);
        }

        /* Download block */
        .download-card {
            background: var(--download-card-bg);
            border-color: var(--download-card-border);
        }

        .download-card h2 {
            margin-bottom: 1rem;
        }

        .download-intro {
            margin: 0 0 1.25rem;
            color: var(--text-muted);
            font-size: 0.9375rem;
        }

        .download-options {
            display: grid;
            gap: 1.25rem;
        }

        .download-option {
            padding: 1.25rem;
            background: var(--bg-elevated);
            border: 1px solid var(--border);
            border-radius: var(--radius);
        }

        .download-option h3 {
            margin: 0 0 0.35rem;
            font-size: 1rem;
            font-weight: 600;
            color: var(--text);
        }

        .download-option .option-summary {
            margin: 0 0 0.75rem;
            font-size: 0.875rem;
            color: var(--text-muted);
            line-height: 1.45;
        }

        .download-action-row {
            display: flex;
            flex-wrap: wrap;
            align-items: flex-start;
            gap: 1rem 1.5rem;
        }

        .download-action-row form {
            flex: 0 0 auto;
            margin: 0;
        }

        .download-min-details {
            border: 1px solid var(--border);
            border-radius: var(--radius);
            background: var(--bg-elevated);
            overflow: hidden;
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
        }

        .download-min-summary::-webkit-details-marker {
            display: none;
        }

        .download-min-summary::marker {
            content: "";
        }

        .expand-arrow {
            flex-shrink: 0;
            color: var(--accent);
            font-size: 1rem;
            line-height: 1;
        }

        .expand-arrow .when-open {
            display: none;
        }

        .download-min-details[open] > .download-min-summary .expand-arrow .when-closed,
        .menu-map-details[open] > .menu-map-summary .expand-arrow .when-closed,
        .install-details[open] > .install-summary .expand-arrow .when-closed {
            display: none;
        }

        .download-min-details[open] > .download-min-summary .expand-arrow .when-open,
        .menu-map-details[open] > .menu-map-summary .expand-arrow .when-open,
        .install-details[open] > .install-summary .expand-arrow .when-open {
            display: inline;
        }

        .download-min-title {
            font-size: 1rem;
            font-weight: 600;
            color: var(--text);
        }

        .download-min-hint {
            font-size: 0.875rem;
            color: var(--text-muted);
        }

        .download-option-inner {
            padding: 0 1.25rem 1.25rem;
            border: none;
            border-radius: 0;
            background: transparent;
        }

        .download-min-note {
            margin: 0 0 0.75rem;
        }

        .download-btn {
            display: inline-flex;
            align-items: center;
            gap: 0.5rem;
            background: var(--accent);
            color: var(--btn-text);
            border: none;
            border-radius: 10px;
            padding: 0.75rem 1.5rem;
            font-size: 1rem;
            font-family: inherit;
            font-weight: 600;
            cursor: pointer;
            box-shadow: 0 2px 12px var(--accent-glow);
            transition: background 0.15s, transform 0.1s, box-shadow 0.15s;
        }

        .download-btn:hover,
        .download-btn:focus {
            background: var(--accent-hover);
            color: var(--btn-text);
            outline: none;
            box-shadow: 0 4px 20px var(--accent-glow);
        }

        .download-btn:active {
            transform: scale(0.98);
        }

        .download-btn svg {
            width: 18px;
            height: 18px;
            fill: currentColor;
        }

        .download-meta {
            flex: 1 1 14rem;
            min-width: 0;
            margin: 0;
            padding: 0;
            border-top: none;
        }

        .meta-row {
            display: flex;
            flex-wrap: wrap;
            gap: 0.35rem 0.5rem;
            margin-bottom: 0.35rem;
            font-size: 0.8125rem;
        }

        .meta-row:last-child {
            margin-bottom: 0;
        }

        .meta-label {
            color: var(--text-dim);
            min-width: 5.5rem;
            flex-shrink: 0;
        }

        .meta-value {
            color: var(--text-muted);
        }

        .meta-value.updated {
            color: var(--warning);
            font-weight: 500;
        }

        .meta-value.hash {
            font-family: var(--mono);
            font-size: 0.8125rem;
            word-break: break-all;
            color: var(--text-dim);
        }

        .download-note {
            margin-top: 1rem;
            font-size: 0.8125rem;
            color: var(--text-dim);
            line-height: 1.5;
        }

        .download-note a {
            color: var(--accent);
        }

        /* Features sidebar */
        .features-card h2 {
            font-size: 0.9375rem;
            text-transform: uppercase;
            letter-spacing: 0.04em;
            color: var(--text-dim);
            margin-bottom: 1rem;
        }

        .features-card ul {
            margin: 0;
            padding: 0 0 0 1.15rem;
            list-style: disc;
        }

        .features-card li {
            margin-bottom: 0.55rem;
            font-size: 0.9rem;
            color: var(--text-muted);
            line-height: 1.45;
        }

        .features-card li:last-child {
            margin-bottom: 0;
        }

        .features-card li.features-section-label {
            list-style: none;
            margin-left: -1.15rem;
            padding: 0.2rem 0 0.05rem;
            font-size: 0.625rem;
            font-weight: 600;
            letter-spacing: 0.03em;
            text-transform: uppercase;
            color: var(--text-dim);
            margin-top: 0.35rem;
            margin-bottom: 0.65rem;
        }

        .dev-build-notice {
            padding: 1rem 1.25rem;
            margin-bottom: 1rem;
            background: var(--banner-bg);
            border-color: var(--banner-border);
            display: none;
        }

        .dev-build-notice p {
            margin: 0;
            font-size: 0.8125rem;
            color: var(--banner-text);
            line-height: 1.45;
        }

        /* Screenshots */
        .screenshots {
            padding-bottom: 2.5rem;
        }

        .screenshots h2 {
            font-size: 1.125rem;
            font-weight: 600;
            margin: 0 0 0.35rem;
        }

        .screenshots .subtitle {
            color: var(--text-dim);
            font-size: 0.9rem;
            margin: 0 0 1.25rem;
        }

        .screenshot-grid {
            display: grid;
            gap: 1.5rem;
        }

        .screenshot-item {
            background: var(--bg-elevated);
            border: 1px solid var(--border);
            border-radius: var(--radius-lg);
            overflow: hidden;
            transition: border-color 0.15s;
        }

        .screenshot-item:hover {
            border-color: var(--border-hover);
        }

        .screenshot-item figcaption {
            padding: 0.75rem 1rem;
            font-size: 0.875rem;
            color: var(--text-dim);
            border-top: 1px solid var(--border);
        }

        .screenshot-item a {
            display: block;
            line-height: 0;
        }

        .screenshot-item img {
            width: 100%;
            height: auto;
            display: block;
        }

        /* Menu map */
        .menu-map {
            padding-bottom: 2.5rem;
        }

        .menu-map-details {
            background: var(--bg-card);
            border: 1px solid var(--border);
            border-radius: var(--radius-lg);
            overflow: hidden;
        }

        .menu-map-summary {
            display: flex;
            flex-wrap: wrap;
            align-items: center;
            gap: 0.35rem 0.75rem;
            padding: 1.25rem 1.5rem;
            cursor: pointer;
            list-style: none;
            user-select: none;
            transition: background 0.15s;
        }

        .menu-map-summary:hover {
            background: var(--bg-elevated);
        }

        .menu-map-summary:focus {
            outline: none;
        }

        .menu-map-summary:focus-visible {
            outline: 2px solid var(--accent);
            outline-offset: -2px;
        }

        .menu-map-summary::-webkit-details-marker {
            display: none;
        }

        .menu-map-summary::marker {
            content: "";
        }

        .menu-map-title {
            font-size: 1.125rem;
            font-weight: 600;
            letter-spacing: -0.01em;
            color: var(--text);
        }

        .menu-map-hint {
            flex: 1 1 100%;
            font-size: 0.9rem;
            color: var(--text-dim);
            padding-left: 1rem;
        }

        .menu-map-body {
            padding: 0 1.5rem 1.5rem;
        }

        .menu-map .subtitle {
            color: var(--text-dim);
            font-size: 0.9rem;
            margin: 0 0 1.25rem;
        }

        .menu-tree-wrap {
            background: var(--bg-elevated);
            border: 1px solid var(--border);
            border-radius: var(--radius-lg);
            padding: 1.25rem 1.5rem;
            overflow-x: auto;
        }

        .menu-tree {
            margin: 0;
            font-family: var(--mono);
            font-size: 0.8125rem;
            line-height: 1.55;
            color: var(--text-tree);
            white-space: pre;
        }

        .menu-tree b {
            border: 1px solid var(--border);
            border-radius: var(--radius-lg);
            padding: 1.25rem 1.5rem;
            overflow-x: auto;
        }

        /* Menu simulation */
        .menu-sim-section {
            padding-bottom: 2.5rem;
            overflow: visible;
        }

        .menu-sim-section h2 {
            font-size: 1.125rem;
            font-weight: 600;
            margin: 0 0 0.35rem;
        }

        .menu-sim-section .subtitle {
            color: var(--text-dim);
            font-size: 0.9rem;
            margin: 0 0 1.25rem;
        }

        .menu-sim-hint {
            margin-bottom: 0.75rem;
        }

        .menu-sim-window {
            width: 100%;
            max-width: 100%;
            margin: 0 auto;
            background: var(--bg-card);
            border: 1px solid var(--border);
            border-radius: var(--radius-lg);
            overflow: visible;
            box-shadow: var(--shadow);
            position: relative;
            box-sizing: border-box;
        }

        .menu-sim-chrome,
        .menu-sim-screenshot {
            width: 100%;
            max-width: 100%;
            box-sizing: border-box;
        }

        .menu-sim-chrome {
            background: var(--menu-sim-chrome-bg, #e8e8ed);
            position: relative;
            z-index: 10;
            overflow: visible;
            border-radius: var(--radius-lg) var(--radius-lg) 0 0;
        }

        .menu-sim-screenshot {
            display: block;
            width: 100%;
            height: auto;
            margin: 0;
            border-radius: 0 0 var(--radius-lg) var(--radius-lg);
            vertical-align: top;
        }

        @media (prefers-color-scheme: dark) {
            .menu-sim-chrome {
                --menu-sim-chrome-bg: #2b2b2f;
                --menu-sim-chrome-border: rgba(255, 255, 255, 0.1);
            }
        }

        .menu-sim-bar {
            display: flex;
            align-items: stretch;
            flex-wrap: wrap;
            gap: 0;
            margin: 0;
            padding: 0 0.35rem;
            list-style: none;
            min-height: 1.5rem;
            font-size: 0.75rem;
            font-weight: 500;
            color: var(--text);
            user-select: none;
        }

        .menu-sim-app-trigger {
            font-weight: 600;
            padding: 0.1rem 0.55rem;
        }

        .menu-sim-top {
            position: relative;
            display: flex;
            align-items: stretch;
        }

        .menu-sim-trigger {
            display: flex;
            align-items: center;
            margin: 0;
            padding: 0.1rem 0.45rem;
            border: none;
            background: transparent;
            font: inherit;
            color: inherit;
            cursor: default;
            border-radius: 4px;
            white-space: nowrap;
        }

        .menu-sim-top:hover>.menu-sim-trigger,
        .menu-sim-top:focus-within>.menu-sim-trigger,
        .menu-sim-top.menu-sim-open>.menu-sim-trigger {
            background: var(--accent);
            color: var(--btn-text);
        }

        .menu-sim-dropdown,
        .menu-sim-submenu {
            display: none;
            position: absolute;
            z-index: 20;
            min-width: 15.5rem;
            max-width: min(22rem, calc(100vw - 2rem));
            max-height: none;
            overflow: visible;
            margin: 0;
            padding: 0.15rem 0;
            list-style: none;
            background: var(--menu-sim-panel-bg, rgba(255, 255, 255, 0.96));
            border: 1px solid var(--menu-sim-panel-border, rgba(0, 0, 0, 0.14));
            border-radius: 6px;
            box-shadow: 0 8px 28px rgba(0, 0, 0, 0.18);
            backdrop-filter: blur(12px);
            -webkit-backdrop-filter: blur(12px);
        }

        .menu-sim-dropdown {
            z-index: 30;
        }

        .menu-sim-submenu {
            z-index: 40;
        }

        @media (prefers-color-scheme: dark) {

            .menu-sim-dropdown,
            .menu-sim-submenu {
                --menu-sim-panel-bg: rgba(40, 42, 48, 0.96);
                --menu-sim-panel-border: rgba(255, 255, 255, 0.12);
                box-shadow: 0 8px 28px rgba(0, 0, 0, 0.45);
            }
        }

        .menu-sim-top:hover>.menu-sim-dropdown,
        .menu-sim-top:focus-within>.menu-sim-dropdown,
        .menu-sim-top.menu-sim-open>.menu-sim-dropdown {
            display: block;
            top: 100%;
            left: 0;
        }

        .menu-sim-dropdown::before {
            content: "";
            position: absolute;
            top: -0.35rem;
            left: 0;
            right: 0;
            height: 0.35rem;
        }

        .menu-sim-has-sub {
            position: relative;
        }

        .menu-sim-has-sub:hover>.menu-sim-submenu,
        .menu-sim-has-sub:focus-within>.menu-sim-submenu {
            display: block;
            top: -0.3rem;
            left: 100%;
        }

        /* Invisible bridge so the pointer can reach the flyout submenu. */
        .menu-sim-has-sub>.menu-sim-submenu::before {
            content: "";
            position: absolute;
            top: 0;
            bottom: 0;
            left: -0.65rem;
            width: 0.65rem;
        }

        .menu-sim-item {
            display: flex;
            align-items: center;
            justify-content: space-between;
            gap: 1rem;
            width: 100%;
            margin: 0;
            padding: 0.1rem 0.7rem;
            border: none;
            background: transparent;
            font: inherit;
            font-size: 0.75rem;
            font-weight: 500;
            line-height: 1.2;
            color: var(--text);
            text-align: left;
            cursor: default;
            white-space: nowrap;
        }

        .menu-sim-has-sub:hover>.menu-sim-item,
        .menu-sim-has-sub:focus-within>.menu-sim-item {
            background: var(--accent);
            color: var(--btn-text);
        }

        .menu-sim-dropdown>li:not(.menu-sim-divider):not(.menu-sim-section-label):hover>.menu-sim-item,
        .menu-sim-submenu>li:not(.menu-sim-divider):not(.menu-sim-section-label):hover>.menu-sim-item {
            background: var(--accent);
            color: var(--btn-text);
        }

        .menu-sim-label {
            overflow: hidden;
            text-overflow: ellipsis;
        }

        .menu-sim-kbd {
            flex-shrink: 0;
            font-family: var(--font);
            font-size: 0.6875rem;
            font-weight: 400;
            opacity: 0.72;
            letter-spacing: 0.01em;
        }

        .menu-sim-has-sub:hover>.menu-sim-item .menu-sim-kbd,
        .menu-sim-has-sub:focus-within>.menu-sim-item .menu-sim-kbd,
        .menu-sim-dropdown>li:hover>.menu-sim-item .menu-sim-kbd,
        .menu-sim-submenu>li:hover>.menu-sim-item .menu-sim-kbd {
            opacity: 0.9;
        }

        .menu-sim-arrow {
            flex-shrink: 0;
            margin-left: 0.5rem;
            font-size: 0.75rem;
            line-height: 1;
            opacity: 0.85;
        }

        .menu-sim-divider {
            height: 1px;
            margin: 0.15rem 0.55rem;
            background: var(--border);
            list-style: none;
        }

        .menu-sim-section-label {
            padding: 0.2rem 0.7rem 0.05rem;
            font-size: 0.625rem;
            font-weight: 600;
            letter-spacing: 0.03em;
            text-transform: uppercase;
            color: var(--text-dim);
            list-style: none;
            pointer-events: none;
        }

        @media (max-width: 700px) {

            .menu-sim-has-sub:hover>.menu-sim-submenu,
            .menu-sim-has-sub:focus-within>.menu-sim-submenu {
                left: 0.5rem;
                top: 100%;
            }

            .menu-sim-dropdown,
            .menu-sim-submenu {
                position: fixed;
                left: 1rem !important;
                right: 1rem;
                max-width: none;
                max-height: min(70vh, 28rem);
                overflow-y: auto;
            }
        }

        /* Settings simulation */
        .settings-sim-section {
            padding-bottom: 2.5rem;
        }

        .settings-sim-section h2 {
            font-size: 1.125rem;
            font-weight: 600;
            margin: 0 0 0.35rem;
        }

        .settings-sim-section .subtitle {
            color: var(--text-dim);
            font-size: 0.9rem;
            margin: 0 0 1.25rem;
        }

        .settings-sim-hint {
            margin-bottom: 0.75rem;
        }

        .settings-sim-window {
            width: 100%;
            max-width: <?php echo (int) $settings_sim_display_width; ?>px;
            margin: 0 auto;
            background: var(--bg-card);
            border: 1px solid var(--border);
            border-radius: var(--radius-lg);
            overflow: hidden;
            box-shadow: var(--shadow);
        }

        .settings-sim-image {
            display: block;
            width: 100%;
            height: auto;
            margin: 0;
        }

        /* Footer */
        .site-footer {
            border-top: 1px solid var(--border);
            padding: 2rem 0 2.5rem;
            font-size: 0.875rem;
            color: var(--text-dim);
        }

        .site-footer p {
            margin: 0 0 0.75rem;
        }

        .site-footer p:last-child {
            margin-bottom: 0;
        }

        .site-footer .highlight {
            color: var(--warning);
        }

        .author-links {
            display: flex;
            flex-wrap: wrap;
            gap: 0.25rem 0.5rem;
        }

        .author-links a:not(:last-child)::after {
            content: "·";
            margin-left: 0.5rem;
            color: var(--text-dim);
            pointer-events: none;
        }

        /* Responsive */
        @media (max-width: 860px) {
            .page-grid {
                grid-template-columns: 1fr;
                gap: 1.5rem;
                padding: 1.5rem 0;
            }

            .sidebar {
                position: static;
                order: -1;
            }

            .site-header {
                padding: 1.5rem 0 1.25rem;
            }

            .brand h1 {
                font-size: 1.4rem;
            }

            .brand .tagline {
                font-size: 0.95rem;
            }

            .brand-icon {
                width: 56px;
                height: 56px;
            }

            .download-action-row {
                flex-direction: column;
            }

            .download-action-row form,
            .download-option .download-btn {
                width: 100%;
            }

            .download-option .download-btn {
                justify-content: center;
            }
        }

        @media (max-width: 480px) {
            .container {
                padding: 0 1rem;
            }

            .meta-label {
                min-width: 100%;
            }
        }
    </style>
</head>

<body>
    <!--
    <div class="site-notice">
        The waltzremote program is obsolete, so I am using this domain for something new.
    </div>
    -->
    <header class="site-header">
        <div class="container">
            <div class="brand">
                <a href="Application.png" target="_blank" rel="noopener">
                    <img src="Application.png" alt="Prowser app icon" class="brand-icon" width="72" height="72">
                </a>
                <div>
                    <h1>Prowser</h1>
                    <p class="tagline">A fast, feature-rich image browser for macOS</p>
                </div>
            </div>
        </div>
    </header>

    <div class="container">
        <div class="page-grid">
            <main class="main-col">
                <section class="card intro-card" aria-labelledby="about-prowser-heading">
                    <h2 id="about-prowser-heading">About Prowser</h2>
                    <p>
                        Prowser (<b><u>P</u></b>ersonal Image B<b><u>rowser</u></b>) is a native, <b>open source</b> image browser
                        built specifically for macOS and Apple silicon. </p>
                    <p>It reads directly from
                        your existing folders — no import step — and gives you keyboard-driven navigation, powerful
                        search, and practical organization tools in one app.
                    </p>
                    <p>There are two versions of Prowser:</p>
                    <ol style="list-style: decimal; padding-left: 3em; color: var(--text-muted); margin: 0 0 1rem;">
                        <li>
                            The Swift version (recommended for most users) is native, fast, and small.
                        </li>
                        <li>
                            The Python version is the reference version from which the Swift version is derived.
                        </li>
                    </ol>
                    <p>Both versions are under development, but the Python version is more mature. Both versions should be considered beta software.</p>
                </section>

                <section class="card download-card" aria-labelledby="download-heading">
                    <h2 id="download-heading">Download</h2>
                    <?php if ($dmg_available) { ?>
                        <div class="download-options">
                            <?php foreach ($download_variants as $variant_key => $variant) { ?>
                                <?php if (!$variant['available']) {
                                    continue;
                                } ?>
                                <details class="download-min-details">
                                    <summary class="download-min-summary">
                                        <span class="expand-arrow" aria-hidden="true"><span class="when-closed">▶</span><span class="when-open">▼</span></span>
                                        <span
                                            class="download-min-title"><?php echo htmlspecialchars($variant['filename']); ?></span>
                                        <span
                                            class="download-min-hint"><?php echo htmlspecialchars($variant['summary']); ?></span>
                                    </summary>
                                    <div class="download-option download-option-inner">
                                        <?php if (!empty($variant['intro'])) { ?>
                                            <p class="download-intro download-min-note">
                                                <?php echo htmlspecialchars($variant['intro']); ?>
                                            </p>
                                        <?php } ?>
                                        <div class="download-action-row">
                                            <form method="POST" action="">
                                                <input type="hidden" name="download_dmg"
                                                    value="<?php echo htmlspecialchars($variant_key); ?>">
                                                <button type="submit" class="download-btn"
                                                    aria-label="Download <?php echo htmlspecialchars($variant['filename']); ?>">
                                                    <svg viewBox="0 0 24 24" aria-hidden="true">
                                                        <path d="M12 3v12m0 0l-4-4m4 4l4-4M5 19h14" stroke="currentColor"
                                                            stroke-width="2" fill="none" stroke-linecap="round"
                                                            stroke-linejoin="round" />
                                                    </svg>
                                                    Download
                                                </button>
                                            </form>
                                            <div class="download-meta">
                                                <div class="meta-row">
                                                    <span class="meta-label">Last updated</span>
                                                    <span
                                                        class="meta-value updated"><?php echo htmlspecialchars($variant['date']); ?>
                                                        — <?php echo htmlspecialchars($variant['ago']); ?></span>
                                                </div>
                                                <div class="meta-row">
                                                    <span class="meta-label">File size</span>
                                                    <span
                                                        class="meta-value"><?php echo htmlspecialchars($variant['size_mb']); ?></span>
                                                </div>
                                                <div class="meta-row">
                                                    <span class="meta-label">MD5</span>
                                                    <span
                                                        class="meta-value hash"><?php echo htmlspecialchars($variant['md5sum']); ?></span>
                                                </div>
                                            </div>
                                        </div>
                                        <details class="install-details">
                                            <summary class="install-summary">
                                                <span class="expand-arrow" aria-hidden="true"><span
                                                        class="when-closed">▶</span><span
                                                        class="when-open">▼</span></span>
                                                <span class="install-summary-title">Installation</span>
                                            </summary>
                                            <div class="install-details-body">
                                                <?php
                                                $install_app_name = ($variant_key === 'swift') ? 'swift-prowser' : 'Prowser';
                                                ?>
                                                <p>Open the DMG and drag <?php echo htmlspecialchars($install_app_name); ?> to Applications.</p>
                                                <p>To run from source instead, save the included source folder and
                                                    run<br>
                                                    <code
                                                        style="margin-left:2em;font-family:var(--mono);font-size:0.875em;color:var(--text-muted);white-space: nowrap;">./setup.sh # First time only</code><br>
                                                    <code
                                                        style="margin-left:2em;font-family:var(--mono);font-size:0.875em;color:var(--text-muted);white-space: nowrap;">./run.sh</code>
                                                </p>
                                                <p><b>Source code is included in the disk image.</b></p>
                                            </div>
                                        </details>
                                    </div>
                                </details>
                            <?php } ?>
            </div>
        <?php } else { ?>
            <p class="meta-value">Installers not available at this time.</p>
        <?php } ?>
        <p class="download-note">
            <!--
                        The version number will remain at 0.9.4 at this website until this version is finalized, even if the code
                        changes before then. -->
            Source code for the Python version is also available on GitHub: <a href="https://github.com/Waltz49/Prowser" and in the installation dmg file.
                target="_blank" rel="noopener noreferrer">Prowser on GitHub</a>. <br>Source code for the Swift version is in the installation dmg file.
        </p>
        <p> Questions or bug reports:
            <a href="mailto:sillysotsoftware@yahoo.com">sillysotsoftware@yahoo.com</a>.
        </p>
        </section>
        </main>

        <aside class="sidebar">
            <section class="card dev-build-notice">
                <p>Current state is a development build that introduces better job control and AI edits sourced from
                    multiple images.</p>
            </section>

            <section class="card features-card">
                <h2>Features <span style="font-size:0.6em;color:var(--text-muted);">(Partial List)</span></h2>
           
                <ul>
                    <li class="features-section-label" role="presentation">——— Both Versions ———</li>
                    <li>Browse existing folders — no import</li>
                    <li>Full keyboard control</li>
                    <li>Sort, filter, and multi-select actions</li>
                    <li>Drag and drop with optional date updates for organization when sorted by date</li>
                    <li>EXIF user comments</li>
                    <li>Open in external editors and Maps</li>
                    <li>Viewing history and favorites</li>
                    <li>Rename, move, copy, delete, resize, wallpaper, and more</li>
                    <li>Customizable light, dark, &amp; user themes</li>
                    <li>Thumbnail locking (experimental)</li>
                    <li>Search for images by text, similarity and person(s)</li>
                    <li>Captions and prompts via LM Studio</li>
                    <li>Local AI generation and editing with robust job queue</li>
                    <li>AI source relationship map </li>
                </ul>
                <hr style="color:var(--text-muted);">
                <p class="download-note">Note: OptionalAI features need Hugging Face downloads (account may be required for FLUX menu-map-details).
                    Requires Apple silicon with &ge;16GB RAM. Optional captioning requires <a href="https://lmstudio.ai/download">LM Studio</a>.</p>

            </section>
        </aside>
    </div>

    <section class="menu-sim-section" aria-labelledby="menu-sim-heading">
        <h2 id="menu-sim-heading">Quick Look (Python Version)</h2>
        <p class="subtitle menu-sim-hint">Note that these screenshots are slightly out of date.</p>
        <p class="subtitle menu-sim-hint">Menus advance on their own. Hover the menu bar to take over.</p>
        <div class="menu-sim-window">
            <div class="menu-sim-chrome">
                <nav class="menu-sim" aria-label="Prowser menu bar simulation">
                    <ul class="menu-sim-bar">
                        <?php foreach ($menu_sim_menus as $menu) {
                            echo menu_sim_render_top($menu);
                        } ?>
                    </ul>
                </nav>
            </div>
            <img src="image-scr.webp" alt="Prowser main window beneath the simulated menu bar"
                class="menu-sim-screenshot" width="2880" height="1864" loading="lazy">
        </div>
        <p class="subtitle">Panes and status bar are all hideable and resizable.</p>
    </section>
    <section class="screenshots settings-sim-section">
        <h2>Settings Available</h2>
        <p class="subtitle settings-sim-hint">Hover over the tabs on the left to see what is available in settings.</p>
        <figure class="screenshot-item settings-sim-item" style="width:fit-content;max-width:100%;margin:0;">
            <div class="settings-sim-window">
                <img src="<?php echo htmlspecialchars($settings_sim_default_url); ?>"
                    alt="Prowser preferences — General settings"
                    class="settings-sim-image" id="settings-sim-image"
                    width="<?php echo (int) $settings_sim_native_width; ?>"
                    height="<?php echo (int) $settings_sim_native_height; ?>"
                    usemap="#settings-sim-map" loading="lazy"
                    onmouseleave="settingsSimOnExit()">
                <map name="settings-sim-map" id="settings-sim-map">
                    <?php foreach ($settings_sim_tabs as $tab_index => $tab) {
                        $top = $settings_sim_tab_top0 + ($tab_index * $settings_sim_tab_step);
                        $bottom = $top + $settings_sim_tab_height;
                        $coords = $settings_sim_tab_left . ',' . $top . ','
                            . $settings_sim_tab_right . ',' . $bottom;
                        ?>
                        <area shape="rect" coords="<?php echo $coords; ?>"
                            alt="<?php echo htmlspecialchars($tab['label']); ?>"
                            onmouseenter="settingsSimOnEntry('<?php echo htmlspecialchars($tab['url'], ENT_QUOTES); ?>')">
                    <?php } ?>
                </map>
            </div>
        </figure>
    </section>

    </div>

    <footer class="site-footer">
        <div class="container">
            <p><strong style="color:var(--text-muted)">Author:</strong> Doug Nadel</p>
            <p>
                If you are familiar with any of my previous projects —
                <span class="author-links">
                    <a href="https://download.cnet.com/iconoid-64-bit/3000-2072_4-75784328.html"
                        rel="noopener">Iconoid</a>
                    <a href="https://www.ibm.com/support/pages/tasid-v521-tool" rel="noopener">TASID</a>
                    <a href="https://www.ibm.com/docs/en/zos/3.2.0?topic=i-isrddn-diagnostic-utility"
                        rel="noopener">ISRDDN</a>
                    <span>WaltzRemote (obsolete)</span>
                </span>
                — you'll know my work is informal. I'd appreciate your feedback.
            </p>
        </div>
    </footer>
    <script>
        var settingsSimDefaultImage = <?php echo json_encode($settings_sim_default_url, JSON_UNESCAPED_SLASHES); ?>;
        var settingsSimPreloadImages = <?php echo json_encode($settings_sim_preload_images, JSON_UNESCAPED_SLASHES); ?>;

        function settingsSimOnEntry(imageSrc) {
            document.getElementById('settings-sim-image').src = imageSrc;
        }

        function settingsSimOnExit() {
            ; //document.getElementById('settings-sim-image').src = settingsSimDefaultImage;
        }

        window.addEventListener('load', function () {
            settingsSimPreloadImages.forEach(function (imageSrc) {
                var preload = new Image();
                preload.src = imageSrc;
            });
        });

        (function () {
            var bar = document.querySelector('.menu-sim-bar');
            if (!bar) {
                return;
            }
            var tops = bar.querySelectorAll('.menu-sim-top');
            if (!tops.length) {
                return;
            }
            var index = 0;
            var timer = null;

            function show(i) {
                for (var n = 0; n < tops.length; n++) {
                    tops[n].classList.toggle('menu-sim-open', n === i);
                }
            }

            function stopAuto() {
                if (timer === null) {
                    return;
                }
                clearInterval(timer);
                timer = null;
                for (var n = 0; n < tops.length; n++) {
                    tops[n].classList.remove('menu-sim-open');
                }
            }

            show(0);
            timer = setInterval(function () {
                index = (index + 1) % tops.length;
                show(index);
            }, 2000);

            bar.addEventListener('mouseenter', stopAuto);
            bar.addEventListener('focusin', stopAuto);
        })();
    </script>
</body>

</html>