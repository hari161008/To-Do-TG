import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AppPaths {
  late final String bridgeScript;
  late String dataDir;
  late final String pythonBin;
  late final String settingsFile;
  bool hasSavedDataDir = false;
  String geminiApiKey = '';
  int? customThemeColor;
  bool isDarkMode = true;
  bool highlightKeywords = true;

  AppPaths() {
    final env = Platform.environment;
    final appDirEnv = env['APPDIR'];
    final home = env['HOME'] ?? '/tmp';
    final xdgConfig = env['XDG_CONFIG_HOME'] ?? '$home/.config';
    settingsFile = '$xdgConfig/my_tg_todo_list/settings.json';

    if (appDirEnv != null && appDirEnv.isNotEmpty) {
      // Running inside a portable AppImage
      bridgeScript = '$appDirEnv/usr/bin/telethon_bridge.py';
      final xdgData = env['XDG_DATA_HOME'] ?? '$home/.local/share';
      dataDir = '$xdgData/my_tg_todo_list/data';
    } else {
      // Running from project folder or local release bundle
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final candidates = [
        Directory.current.path,
        exeDir,
        '$exeDir/../../../../..',
      ];
      String resolvedAppDir = Directory.current.path;
      for (final c in candidates) {
        final norm = Directory(c).absolute.path;
        if (File('$norm/telethon_bridge.py').existsSync()) {
          resolvedAppDir = norm;
          break;
        }
      }
      bridgeScript = '$resolvedAppDir/telethon_bridge.py';
      dataDir = '$resolvedAppDir/data';
    }

    // Pick Python with telethon installed: venv first, then system python3
    final venvPy = '$home/.local/share/my_tg_todo_list/venv/bin/python3';
    pythonBin = File(venvPy).existsSync() ? venvPy : 'python3';

    // Override with user-selected data folder if saved
    final sf = File(settingsFile);
    if (sf.existsSync()) {
      try {
        final cfg = jsonDecode(sf.readAsStringSync()) as Map<String, dynamic>;
        final saved = (cfg['data_dir'] ?? '').toString().trim();
        if (saved.isNotEmpty) {
          dataDir = saved;
          hasSavedDataDir = true;
        }
        final encKey = (cfg['gemini_api_key_enc'] ?? '').toString().trim();
        final plainKey = (cfg['gemini_api_key'] ?? '').toString().trim();
        if (encKey.isNotEmpty) {
          geminiApiKey = _decryptSecretSync(encKey, 'gemini_api_key');
        } else if (plainKey.isNotEmpty) {
          geminiApiKey = plainKey;
          // Auto-migrate legacy plaintext gemini_api_key to AES-256-GCM encrypted token
          unawaited(_writeSettings());
        }
        final rawColor = cfg['custom_theme_color'];
        if (rawColor is int) customThemeColor = rawColor;
        if (cfg['dark_mode'] is bool) isDarkMode = cfg['dark_mode'] as bool;
        if (cfg['highlight_keywords'] is bool) highlightKeywords = cfg['highlight_keywords'] as bool;
      } catch (_) {}
    }
  }

  String _decryptSecretSync(String token, String purpose) {
    if (token.isEmpty) return '';
    if (!token.startsWith('v1:')) return token;
    try {
      final res = Process.runSync(
        pythonBin,
        [bridgeScript, 'decrypt-secret', '--purpose', purpose],
        environment: {'MY_TG_SECRET_INPUT': token},
      );
      if (res.exitCode == 0) {
        final decoded = jsonDecode(res.stdout.toString()) as Map<String, dynamic>;
        if (decoded['ok'] == true) {
          return (decoded['secret'] ?? '').toString().trim();
        }
      }
    } catch (_) {}
    return '';
  }

  Future<String> _encryptSecret(String secret, String purpose) async {
    if (secret.isEmpty) return '';
    final res = await Process.run(
      pythonBin,
      [bridgeScript, 'encrypt-secret', '--purpose', purpose],
      environment: {'MY_TG_SECRET_INPUT': secret},
    );
    if (res.exitCode == 0) {
      final decoded = jsonDecode(res.stdout.toString()) as Map<String, dynamic>;
      if (decoded['ok'] == true) {
        return (decoded['token'] ?? '').toString().trim();
      }
    }
    throw Exception('Failed to encrypt secret ($purpose): ${res.stderr}');
  }

  Future<void> _writeSettings() async {
    final sf = File(settingsFile);
    await sf.parent.create(recursive: true);
    final encGemini = geminiApiKey.isNotEmpty
        ? await _encryptSecret(geminiApiKey, 'gemini_api_key')
        : '';
    final payload = <String, dynamic>{
      if (hasSavedDataDir) 'data_dir': dataDir,
      if (encGemini.isNotEmpty) 'gemini_api_key_enc': encGemini,
      if (customThemeColor != null) 'custom_theme_color': customThemeColor,
      'dark_mode': isDarkMode,
      'highlight_keywords': highlightKeywords,
    };
    await sf.writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
    await Process.run('chmod', ['600', settingsFile]);
  }

  Future<void> saveDataDir(String newDir) async {
    dataDir = newDir;
    hasSavedDataDir = true;
    await _writeSettings();
  }

  Future<void> saveGeminiApiKey(String key) async {
    geminiApiKey = key.trim();
    await _writeSettings();
  }

  Future<void> saveCustomThemeColor(int? argb) async {
    customThemeColor = argb;
    await _writeSettings();
  }

  Future<void> saveDarkMode(bool dark) async {
    isDarkMode = dark;
    await _writeSettings();
  }

  Future<void> saveHighlightKeywords(bool enabled) async {
    highlightKeywords = enabled;
    await _writeSettings();
  }
}

final AppPaths kPaths = AppPaths();

class MoveDataResult {
  final int filesCopied;
  final String? deleteError;
  const MoveDataResult({required this.filesCopied, this.deleteError});
}

String normalizeFolderPath(String path) {
  var p = Directory(path.trim()).absolute.path;
  while (p.length > 1 && p.endsWith('/')) {
    p = p.substring(0, p.length - 1);
  }
  return p;
}

bool isSameOrSubdirectory(String parent, String candidate) {
  final p = normalizeFolderPath(parent);
  final c = normalizeFolderPath(candidate);
  if (c == p) return true;
  final prefix = p == '/' ? '/' : '$p/';
  return c.startsWith(prefix);
}

String _entityBasename(String entityPath) {
  var p = entityPath;
  while (p.length > 1 && p.endsWith('/')) {
    p = p.substring(0, p.length - 1);
  }
  final idx = p.lastIndexOf('/');
  return idx >= 0 ? p.substring(idx + 1) : p;
}

Future<int> _copyAndVerifyDirectory(Directory src, Directory dst) async {
  await dst.create(recursive: true);
  int count = 0;
  final entities = await src.list(recursive: false, followLinks: false).toList();
  for (final entity in entities) {
    final name = _entityBasename(entity.path);
    if (name.isEmpty) continue;
    final targetPath = '${dst.path}/$name';
    if (entity is File) {
      final expectedLen = await entity.length();
      final copied = await entity.copy(targetPath);
      if (!await copied.exists() || await copied.length() != expectedLen) {
        throw Exception('File verification failed for $targetPath');
      }
      count++;
    } else if (entity is Directory) {
      count += await _copyAndVerifyDirectory(entity, Directory(targetPath));
    } else if (entity is Link) {
      final target = await entity.target();
      final dstLink = Link(targetPath);
      if (await dstLink.exists()) await dstLink.delete();
      await dstLink.create(target, recursive: true);
      count++;
    }
  }
  return count;
}

Future<void> rewriteMovedMediaPaths(String dirPath, String oldBase, String newBase) async {
  final oldNorm = normalizeFolderPath(oldBase);
  final newNorm = normalizeFolderPath(newBase);
  final oldPrefix = oldNorm == '/' ? '/' : '$oldNorm/';

  String rewrite(String raw) {
    if (raw == oldNorm) return newNorm;
    if (raw.startsWith(oldPrefix)) {
      return '$newNorm/${raw.substring(oldPrefix.length)}';
    }
    return raw;
  }

  bool rewriteMediaList(dynamic list) {
    if (list is! List) return false;
    bool changed = false;
    for (final item in list) {
      if (item is! Map) continue;
      for (final key in ['path', 'thumb']) {
        final val = item[key];
        if (val is String && val.isNotEmpty) {
          final updated = rewrite(val);
          if (updated != val) {
            item[key] = updated;
            changed = true;
          }
        }
      }
    }
    return changed;
  }

  bool rewriteMessages(List<dynamic> msgs) {
    bool changed = false;
    for (final m in msgs) {
      if (m is! Map) continue;
      if (rewriteMediaList(m['media'])) changed = true;
      final fwd = m['forwarded'];
      if (fwd is Map && rewriteMediaList(fwd['media'])) changed = true;
    }
    return changed;
  }

  final msgFile = File('$newNorm/messages.json');
  if (await msgFile.exists()) {
    try {
      final decoded = jsonDecode(await msgFile.readAsString());
      if (decoded is Map<String, dynamic> && decoded['messages'] is List) {
        if (rewriteMessages(decoded['messages'] as List)) {
          await msgFile.writeAsString(const JsonEncoder.withIndent('  ').convert(decoded));
        }
      }
    } catch (_) {}
  }

  final archFile = File('$newNorm/archived.json');
  if (await archFile.exists()) {
    try {
      final decoded = jsonDecode(await archFile.readAsString());
      if (decoded is List && rewriteMessages(decoded)) {
        await archFile.writeAsString(const JsonEncoder.withIndent('  ').convert(decoded));
      }
    } catch (_) {}
  }
}

Future<MoveDataResult> moveDataDirectory(
  String oldDirRaw,
  String newDirRaw, {
  Future<void> Function()? onBeforeDelete,
}) async {
  final oldDir = normalizeFolderPath(oldDirRaw);
  final newDir = normalizeFolderPath(newDirRaw);

  if (oldDir == newDir) {
    throw ArgumentError('Source and destination folders are the same.');
  }
  if (isSameOrSubdirectory(oldDir, newDir)) {
    throw ArgumentError('Destination cannot be inside the source folder.');
  }

  final srcDir = Directory(oldDir);
  final dstDir = Directory(newDir);
  await dstDir.create(recursive: true);

  int copied = 0;
  if (await srcDir.exists()) {
    copied = await _copyAndVerifyDirectory(srcDir, dstDir);
    await rewriteMovedMediaPaths(newDir, oldDir, newDir);
  }

  if (onBeforeDelete != null) {
    await onBeforeDelete();
  }

  String? deleteError;
  if (await srcDir.exists()) {
    try {
      await srcDir.delete(recursive: true);
    } catch (e) {
      deleteError = e.toString();
    }
  }
  return MoveDataResult(filesCopied: copied, deleteError: deleteError);
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache.maximumSize = 80;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 32 << 20;
  runApp(const MyTgTodoApp());
}

class MyTgTodoApp extends StatefulWidget {
  const MyTgTodoApp({super.key});

  @override
  State<MyTgTodoApp> createState() => _MyTgTodoAppState();
}

class _MyTgTodoAppState extends State<MyTgTodoApp> {
  ThemeMode _themeMode = kPaths.isDarkMode ? ThemeMode.dark : ThemeMode.light;
  Color? _pfpAccentColor;
  Color? _customColor = kPaths.customThemeColor != null ? Color(kPaths.customThemeColor!) : null;
  String? _lastTitleBarKey;

  String _toHex(Color c) =>
      '#${c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';

  void _syncTitleBarColor(Color bg, Color fg) {
    final key = '${_toHex(bg)}|${_toHex(fg)}';
    if (_lastTitleBarKey == key) return;
    _lastTitleBarKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      const MethodChannel('my_tg_todo_list/clipboard').invokeMethod('setTitleBarColor', {
        'bg': _toHex(bg),
        'fg': _toHex(fg),
      }).catchError((_) {});
    });
  }

  void _toggleTheme() {
    final nextDark = _themeMode != ThemeMode.dark;
    setState(() {
      _themeMode = nextDark ? ThemeMode.dark : ThemeMode.light;
    });
    kPaths.saveDarkMode(nextDark);
  }

  void _setPfpAccentColor(Color? c) {
    if (_pfpAccentColor == c) return;
    setState(() => _pfpAccentColor = c);
  }

  void _setCustomColor(Color? c, {bool persist = false}) {
    setState(() => _customColor = c);
    if (persist) {
      kPaths.saveCustomThemeColor(c?.toARGB32());
    }
  }

  @override
  Widget build(BuildContext context) {
    final seed = _customColor ?? _pfpAccentColor ?? const Color(0xFF62A0EA);
    final seedHsv = HSVColor.fromColor(seed);
    final primaryDark = seedHsv
        .withSaturation(seedHsv.saturation.clamp(0.35, 0.85))
        .withValue(seedHsv.value.clamp(0.68, 0.96))
        .toColor();
    final onPrimaryDark = ThemeData.estimateBrightnessForColor(primaryDark) == Brightness.dark
        ? Colors.white
        : const Color(0xFF111318);
    final primaryLight = seedHsv
        .withSaturation(seedHsv.saturation.clamp(0.45, 0.92))
        .withValue(seedHsv.value.clamp(0.42, 0.78))
        .toColor();
    final onPrimaryLight = ThemeData.estimateBrightnessForColor(primaryLight) == Brightness.dark
        ? Colors.white
        : const Color(0xFF111318);

    final darkLowest = Color.alphaBlend(primaryDark.withValues(alpha: 0.06), const Color(0xFF111113));
    final darkLow = Color.alphaBlend(primaryDark.withValues(alpha: 0.09), const Color(0xFF151518));
    final darkSurface = Color.alphaBlend(primaryDark.withValues(alpha: 0.12), const Color(0xFF1B1B1F));
    final darkHigh = Color.alphaBlend(primaryDark.withValues(alpha: 0.16), const Color(0xFF232328));

    final lightLowest = Color.alphaBlend(primaryLight.withValues(alpha: 0.07), const Color(0xFFF6F6F8));
    final lightLow = Color.alphaBlend(primaryLight.withValues(alpha: 0.11), const Color(0xFFEEEFF3));
    final lightSurface = Color.alphaBlend(primaryLight.withValues(alpha: 0.03), const Color(0xFFFFFFFF));
    final lightHigh = Color.alphaBlend(primaryLight.withValues(alpha: 0.15), const Color(0xFFE6E8EE));

    final isDark = _themeMode == ThemeMode.dark;
    _syncTitleBarColor(
      isDark ? darkLowest : lightLowest,
      isDark ? const Color(0xFFF3F3F5) : const Color(0xFF1F2328),
    );

    final darkTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: ColorScheme.dark(
        primary: primaryDark,
        onPrimary: onPrimaryDark,
        secondaryContainer: primaryDark.withValues(alpha: 0.20),
        onSecondaryContainer: primaryDark,
        surface: darkSurface,
        onSurface: const Color(0xFFF3F3F5),
        surfaceContainerLow: darkLow,
        surfaceContainerLowest: darkLowest,
        surfaceContainerHigh: darkHigh,
        outlineVariant: Colors.transparent,
        error: const Color(0xFFF66151),
      ),
      scaffoldBackgroundColor: darkLowest,
      cardTheme: CardThemeData(
        color: darkSurface,
        elevation: 0,
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: darkSurface,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      switchTheme: SwitchThemeData(
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
        thumbColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? onPrimaryDark : const Color(0xFF9E9EA8)),
        trackColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? primaryDark : darkHigh),
      ),
    );

    final lightTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: ColorScheme.light(
        primary: primaryLight,
        onPrimary: onPrimaryLight,
        secondaryContainer: primaryLight.withValues(alpha: 0.16),
        onSecondaryContainer: primaryLight,
        surface: lightSurface,
        onSurface: const Color(0xFF1F2328),
        surfaceContainerLow: lightLow,
        surfaceContainerLowest: lightLowest,
        surfaceContainerHigh: lightHigh,
        outlineVariant: Colors.transparent,
        error: const Color(0xFFE01B24),
      ),
      scaffoldBackgroundColor: lightLowest,
      cardTheme: CardThemeData(
        color: lightSurface,
        elevation: 0,
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: lightSurface,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      switchTheme: SwitchThemeData(
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
        thumbColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? onPrimaryLight : const Color(0xFF6B7280)),
        trackColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? primaryLight : lightHigh),
      ),
    );

    return MaterialApp(
      title: 'To Do TG',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: lightTheme,
      darkTheme: darkTheme,
      builder: (context, child) => ClipRRect(
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(12)),
        child: child ?? const SizedBox.shrink(),
      ),
      home: TodoHomePage(
        isDark: _themeMode == ThemeMode.dark,
        onToggleTheme: _toggleTheme,
        activeAccentColor: seed,
        isCustomColor: _customColor != null,
        onPfpColorExtracted: _setPfpAccentColor,
        onCustomColorChanged: _setCustomColor,
      ),
    );
  }
}

enum NavFilter { all, pinned, bugs, features, changes, aiSummary, photos, videos, links, archived }

class _AiSummaryItem {
  final String title;
  final String summary;
  final List<String> ids;

  const _AiSummaryItem({
    required this.title,
    required this.summary,
    required this.ids,
  });
}

class TodoHomePage extends StatefulWidget {
  final bool isDark;
  final VoidCallback onToggleTheme;
  final Color activeAccentColor;
  final bool isCustomColor;
  final ValueChanged<Color?> onPfpColorExtracted;
  final void Function(Color?, {bool persist}) onCustomColorChanged;

  const TodoHomePage({
    super.key,
    required this.isDark,
    required this.onToggleTheme,
    required this.activeAccentColor,
    required this.isCustomColor,
    required this.onPfpColorExtracted,
    required this.onCustomColorChanged,
  });

  @override
  State<TodoHomePage> createState() => _TodoHomePageState();
}

class _TodoHomePageState extends State<TodoHomePage> {
  List<Map<String, dynamic>> _messages = [];
  List<Map<String, dynamic>> _archived = [];
  Map<String, dynamic> _localMeta = {};
  String _title = 'To Do (For Dev)';
  String _lastSync = '';
  bool _authorized = false;
  String _meName = '';
  String _chatName = '';
  int _topicId = 0;
  String _sourceLink = '';
  bool _hasSource = false;
  bool _busy = false;
  String _syncProgress = '';
  DateTime? _refreshCooldownUntil;
  String _searchQuery = '';
  NavFilter _filter = NavFilter.all;
  String _aiSummaryTab = 'features';
  bool _batchMode = false;
  bool _highlightKeywords = kPaths.highlightKeywords;
  final Set<int> _selectedIds = {};
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _feedScrollCtrl = ScrollController();
  final ScrollController _sidebarScrollCtrl = ScrollController();
  final GlobalKey _highlightedCardKey = GlobalKey();
  int? _highlightedMessageId;
  Timer? _highlightTimer;
  int _builtMinIndex = 0;
  int _builtMaxIndex = 0;
  List<_AiSummaryItem> _dynamicAiFeatures = [];
  List<_AiSummaryItem> _dynamicAiBugs = [];
  bool _aiRefreshing = false;
  String? _aiLastError;
  DateTime? _aiLastUpdated;

  List<_AiSummaryItem> _filterActiveAiItems(List<_AiSummaryItem> source) {
    if (_messages.isEmpty) return source;
    final activeIds = <String>{
      for (final m in _messages)
        if (m['type'] == 'message' && m['id'] != null) '#${m['id']}',
    };
    final out = <_AiSummaryItem>[];
    for (final item in source) {
      final keptIds = item.ids.where(activeIds.contains).toList();
      if (keptIds.isNotEmpty) {
        out.add(
          keptIds.length == item.ids.length
              ? item
              : _AiSummaryItem(title: item.title, summary: item.summary, ids: keptIds),
        );
      }
    }
    return out;
  }

  List<_AiSummaryItem> get _currentAiFeatures =>
      _filterActiveAiItems(_dynamicAiFeatures.isNotEmpty ? _dynamicAiFeatures : _aiFeaturesSummary);
  List<_AiSummaryItem> get _currentAiBugs =>
      _filterActiveAiItems(_dynamicAiBugs.isNotEmpty ? _dynamicAiBugs : _aiBugsSummary);

  String get _sourceLabel {
    if (_chatName.isEmpty) return 'No source set';
    return _topicId > 0 ? '$_chatName • Topic #$_topicId' : _chatName;
  }

  Future<void> _startupFlow() async {
    final env = Platform.environment;
    final appImagePath = env['APPIMAGE'];
    final home = env['HOME'] ?? '/tmp';
    final installedAppImage = '$home/.local/opt/MyTgTodoList/My_TG_To_Do_List.AppImage';

    // If launched as an AppImage outside the installed location, offer to install
    if (appImagePath != null &&
        appImagePath.isNotEmpty &&
        File(appImagePath).absolute.path != File(installedAppImage).absolute.path) {
      await _promptInstall(appImagePath, installedAppImage, home);
    }

    if (!kPaths.hasSavedDataDir) {
      await _promptInitialFolder();
    }

    await _checkStatus();
    if (!_hasSource && mounted) {
      await _promptSourceLink();
    }
  }

  Future<bool> _setTelegramSource(String rawLink) async {
    final res = await _runBridge(['set-source', '--link', rawLink.trim()]);
    if (res['ok'] == true) {
      if (mounted) {
        setState(() {
          _chatName = (res['chat'] ?? '').toString();
          _topicId = int.tryParse((res['topic_id'] ?? 0).toString()) ?? 0;
          _sourceLink = (res['source_link'] ?? rawLink.trim()).toString();
          _hasSource = _chatName.isNotEmpty;
        });
      }
      _toast('Source set to $_sourceLabel');
      return true;
    } else {
      _toast((res['error'] ?? 'Invalid Telegram link').toString());
      return false;
    }
  }

  Future<void> _promptSourceLink() async {
    if (!mounted) return;
    final ctrl = TextEditingController();
    bool saving = false;
    String errorText = '';
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Choose Telegram Source'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Paste the link of the Telegram Group, Channel, or Group Topic you want to track:',
                ),
                const SizedBox(height: 10),
                const Text(
                  '• Group / Channel: https://t.me/mygroup\n'
                  '• Group Topic: https://t.me/mygroup/2717\n'
                  '• Private Group / Topic: https://t.me/c/1234567890/2717',
                  style: TextStyle(fontSize: 12, height: 1.45),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: 'Telegram Link',
                    hintText: 'https://t.me/...',
                    errorText: errorText.isEmpty ? null : errorText,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx),
              child: const Text('Skip for Now'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      final link = ctrl.text.trim();
                      if (link.isEmpty) {
                        setDlg(() => errorText = 'Please paste a Telegram link.');
                        return;
                      }
                      setDlg(() {
                        saving = true;
                        errorText = '';
                      });
                      final res = await _runBridge(['set-source', '--link', link]);
                      if (res['ok'] == true) {
                        if (mounted) {
                          setState(() {
                            _chatName = (res['chat'] ?? '').toString();
                            _topicId = int.tryParse((res['topic_id'] ?? 0).toString()) ?? 0;
                            _sourceLink = (res['source_link'] ?? link).toString();
                            _hasSource = _chatName.isNotEmpty;
                          });
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                        _toast('Source set to $_sourceLabel');
                      } else {
                        setDlg(() {
                          saving = false;
                          errorText = (res['error'] ?? 'Invalid link').toString();
                        });
                      }
                    },
              child: Text(saving ? 'Saving…' : 'Save'),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
  }

  Future<void> _promptInstall(String currentAppImage, String installedAppImage, String home) async {
    if (!mounted) return;
    final bool alreadyInstalled = File(installedAppImage).existsSync();
    bool installing = false;
    String statusText = '';
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(alreadyInstalled ? 'Update To Do TG' : 'Install To Do TG'),
          content: SizedBox(
            width: 430,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  alreadyInstalled
                      ? 'An installed version already exists. Would you like to update it with this AppImage or run in portable mode?'
                      : 'Install this app to your Linux application menu and set up Python Telethon automatically?',
                ),
                const SizedBox(height: 10),
                Text('App location: $installedAppImage', style: const TextStyle(fontSize: 11.5)),
                Text('Data folder: ${kPaths.dataDir}', style: const TextStyle(fontSize: 11.5)),
                if (statusText.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      if (installing) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                      if (installing) const SizedBox(width: 10),
                      Expanded(child: Text(statusText, style: const TextStyle(fontSize: 12))),
                    ],
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: installing ? null : () => Navigator.pop(ctx),
              child: const Text('Run Portable'),
            ),
            FilledButton.icon(
              onPressed: installing
                  ? null
                  : () async {
                      setDlg(() {
                        installing = true;
                        statusText = alreadyInstalled ? 'Updating AppImage…' : 'Installing AppImage & desktop entry…';
                      });
                      try {
                        final installDir = Directory('$home/.local/opt/MyTgTodoList');
                        await installDir.create(recursive: true);
                        final tmpAppImage = '$installedAppImage.tmp';
                        await File(currentAppImage).copy(tmpAppImage);
                        await Process.run('chmod', ['+x', tmpAppImage]);
                        await File(tmpAppImage).rename(installedAppImage);

                        final binDir = Directory('$home/.local/bin');
                        await binDir.create(recursive: true);
                        await Process.run('ln', ['-sf', installedAppImage, '$home/.local/bin/my-tg-todo-list']);

                        final iconDir = Directory('$home/.local/share/icons/hicolor/scalable/apps');
                        await iconDir.create(recursive: true);
                        await File('${iconDir.path}/my_tg_todo_list.svg').writeAsString('''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
  <rect width="128" height="128" rx="30" fill="#1C71D8"/>
  <path d="M32 44h64M32 64h64M32 84h42" fill="none" stroke="#fff" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/>
</svg>
''');

                        final appsDir = Directory('$home/.local/share/applications');
                        await appsDir.create(recursive: true);
                        final desktopFile = File('$home/.local/share/applications/my-tg-todo-list.desktop');
                        await desktopFile.writeAsString('''[Desktop Entry]
Name=To Do TG
Comment=Manage your Telegram To-Do topic with bugs, features, and media
Exec="$installedAppImage"
Icon=my_tg_todo_list
Terminal=false
Type=Application
Categories=Utility;
StartupWMClass=com.example.my_tg_todo_list
Keywords=telegram;todo;tasks;
''');
                        await Process.run('update-desktop-database', ['$home/.local/share/applications']);

                        final venvPy = '$home/.local/share/my_tg_todo_list/venv/bin/python3';
                        if (!File(venvPy).existsSync()) {
                          setDlg(() => statusText = 'Setting up Python Telethon environment…');
                          await Process.run('python3', ['-m', 'venv', '$home/.local/share/my_tg_todo_list/venv']);
                          await Process.run('$home/.local/share/my_tg_todo_list/venv/bin/pip', ['install', '--quiet', 'telethon', 'beautifulsoup4', 'cryptography']);
                        }

                        if (ctx.mounted) Navigator.pop(ctx);
                        _toast('Installed! You can now launch from your App Menu.');
                      } catch (e) {
                        setDlg(() {
                          installing = false;
                          statusText = 'Install error: $e';
                        });
                      }
                    },
              icon: Icon(alreadyInstalled ? Icons.system_update_alt_rounded : Icons.install_desktop_rounded, size: 17),
              label: Text(alreadyInstalled ? 'Update' : 'Install'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _loadLocalData();
    _checkStatus();
    _refreshPfpThemeColor();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startupFlow());
  }

  Future<void> _refreshPfpThemeColor() async {
    final avatarFile = File('${kPaths.dataDir}/chat_avatar.jpg');
    if (!await avatarFile.exists()) {
      widget.onPfpColorExtracted(null);
      return;
    }
    try {
      final bytes = await avatarFile.readAsBytes();
      final codec = await instantiateImageCodec(bytes, targetWidth: 64, targetHeight: 64);
      final frame = await codec.getNextFrame();
      final bd = await frame.image.toByteData(format: ImageByteFormat.rawRgba);
      frame.image.dispose();
      codec.dispose();
      if (bd == null) return;

      final data = bd.buffer.asUint8List();
      final buckets = List<double>.filled(30, 0);
      final hueSum = List<double>.filled(30, 0);
      final satSum = List<double>.filled(30, 0);
      final valSum = List<double>.filled(30, 0);
      final weightSum = List<double>.filled(30, 0);

      for (int i = 0; i + 3 < data.length; i += 4) {
        final a = data[i + 3];
        if (a < 128) continue;
        final c = Color.fromARGB(255, data[i], data[i + 1], data[i + 2]);
        final hsv = HSVColor.fromColor(c);
        if (hsv.saturation < 0.18 || hsv.value < 0.15) continue;
        final b = (hsv.hue / 12.0).floor().clamp(0, 29);
        final w = hsv.saturation * hsv.value;
        buckets[b] += w;
        hueSum[b] += hsv.hue * w;
        satSum[b] += hsv.saturation * w;
        valSum[b] += hsv.value * w;
        weightSum[b] += w;
      }

      int best = -1;
      double bestScore = 0;
      for (int b = 0; b < 30; b++) {
        if (buckets[b] > bestScore) {
          bestScore = buckets[b];
          best = b;
        }
      }
      if (best != -1 && weightSum[best] > 0) {
        final w = weightSum[best];
        final extracted = HSVColor.fromAHSV(
          1.0,
          (hueSum[best] / w) % 360.0,
          (satSum[best] / w).clamp(0.45, 0.88),
          (valSum[best] / w).clamp(0.55, 0.92),
        ).toColor();
        if (mounted) widget.onPfpColorExtracted(extracted);
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    _searchCtrl.dispose();
    _feedScrollCtrl.dispose();
    _sidebarScrollCtrl.dispose();
    super.dispose();
  }

  Future<String?> _pickFolderNative(String title) async {
    // Try kdialog (KDE), then zenity (GNOME/GTK)
    for (final attempt in [
      ['kdialog', '--getexistingdirectory', kPaths.dataDir, '--title', title],
      ['zenity', '--file-selection', '--directory', '--title=$title', '--filename=${kPaths.dataDir}/'],
    ]) {
      try {
        final res = await Process.run(attempt.first, attempt.sublist(1));
        if (res.exitCode == 0) {
          final chosen = res.stdout.toString().trim();
          if (chosen.isNotEmpty) return chosen;
        }
        if (res.exitCode == 1) return null; // User cancelled
      } catch (_) {}
    }

    // Fallback text dialog if neither kdialog nor zenity is installed
    if (!mounted) return null;
    final ctrl = TextEditingController(text: kPaths.dataDir);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(labelText: 'Folder path', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Select')),
        ],
      ),
    );
  }

  Future<void> _promptInitialFolder() async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Choose Data Folder'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Select where your To-Do messages, media, and Telegram session should be stored:'),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(ctx).colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(kPaths.dataDir, style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await kPaths.saveDataDir(kPaths.dataDir);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Use Default'),
          ),
          FilledButton.icon(
            onPressed: () async {
              final chosen = await _pickFolderNative('Choose To-Do Data Folder');
              if (chosen != null && chosen.isNotEmpty) {
                await kPaths.saveDataDir(chosen);
                if (ctx.mounted) Navigator.pop(ctx);
                _messages = [];
                _archived = [];
                _localMeta = {};
                await _loadLocalData();
                await _checkStatus();
                _toast('Folder set to $chosen');
              }
            },
            icon: const Icon(Icons.folder_open_rounded, size: 17),
            label: const Text('Choose Folder…'),
          ),
        ],
      ),
    );
  }

  Future<void> _changeDataFolder() async {
    if (_busy) return;
    final chosen = await _pickFolderNative('Choose To-Do Data Folder');
    if (chosen == null || chosen.isEmpty) return;
    await kPaths.saveDataDir(chosen);
    _messages = [];
    _archived = [];
    _localMeta = {};
    _dynamicAiFeatures = [];
    _dynamicAiBugs = [];
    _lastSync = '';
    await _loadLocalData();
    await _checkStatus();
    _toast('Switched folder to $chosen');
  }

  Future<void> _moveDataFolder() async {
    if (_busy) return;
    final chosen = await _pickFolderNative('Move Data Folder To');
    if (chosen == null || chosen.isEmpty) return;

    final oldDir = normalizeFolderPath(kPaths.dataDir);
    final newDir = normalizeFolderPath(chosen);

    if (oldDir == newDir) {
      _toast('Selected folder is already the current data folder.');
      return;
    }
    if (isSameOrSubdirectory(oldDir, newDir)) {
      _toast('Cannot move data into a subfolder of the current data folder.');
      return;
    }
    final oldBaseName = oldDir.split('/').last;
    if (isSameOrSubdirectory(newDir, oldDir) &&
        oldBaseName.isNotEmpty &&
        await Directory('$oldDir/$oldBaseName').exists()) {
      _toast('Cannot move into a parent folder that conflicts with "$oldBaseName".');
      return;
    }

    final dstDir = Directory(newDir);
    final dstExists = await dstDir.exists();
    final dstNotEmpty = dstExists && (await dstDir.list(followLinks: false).take(1).toList()).isNotEmpty;

    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Move Data Folder'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('All chat contents, media, and session files will be safely copied to the new folder, verified, and then the old folder will be deleted.'),
              const SizedBox(height: 12),
              Text('From: $oldDir', style: const TextStyle(fontSize: 12)),
              const SizedBox(height: 4),
              Text('To: $newDir', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              if (dstNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  'Warning: The destination folder is not empty. Existing files with the same names may be overwritten.',
                  style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Move')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    bool progressOpen = false;
    if (mounted) {
      progressOpen = true;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => const AlertDialog(
          content: Row(
            children: [
              SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
              SizedBox(width: 16),
              Expanded(child: Text('Moving chat contents and verifying files…')),
            ],
          ),
        ),
      );
    }

    try {
      FileImage(File('$oldDir/chat_avatar.jpg')).evict();
      final result = await moveDataDirectory(
        oldDir,
        newDir,
        onBeforeDelete: () => kPaths.saveDataDir(newDir),
      );

      if (progressOpen && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        progressOpen = false;
      }

      _messages = [];
      _archived = [];
      _localMeta = {};
      _dynamicAiFeatures = [];
      _dynamicAiBugs = [];
      _lastSync = '';
      await _loadLocalData();
      await _checkStatus();

      if (result.deleteError != null) {
        _toast('Moved to $newDir, but could not fully delete old folder: ${result.deleteError}');
      } else {
        _toast('Moved ${result.filesCopied} files to $newDir and deleted old folder.');
      }
    } catch (e) {
      if (progressOpen && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        progressOpen = false;
      }
      _toast('Move failed (old folder kept intact): $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openSettingsPage() async {
    final apiKeyCtrl = TextEditingController(text: kPaths.geminiApiKey);
    final initialSource = _sourceLink.isNotEmpty
        ? _sourceLink
        : (_chatName.isNotEmpty
            ? (_topicId > 0 ? 'https://t.me/$_chatName/$_topicId' : 'https://t.me/$_chatName')
            : '');
    final sourceLinkCtrl = TextEditingController(text: initialSource);
    final settingsScrollCtrl = ScrollController();
    bool obscureKey = true;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setPage) {
            final cs = Theme.of(ctx).colorScheme;
            final leftPane = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _SidebarSectionLabel('Appearance'),
                Card(
                  child: SwitchListTile(
                    secondary: Icon(widget.isDark ? Icons.dark_mode_outlined : Icons.light_mode_outlined),
                    title: const Text('Dark Mode'),
                    subtitle: const Text('Use minimal dark theme'),
                    value: widget.isDark,
                    onChanged: (_) {
                      widget.onToggleTheme();
                      setPage(() {});
                    },
                  ),
                ),
                const SizedBox(height: 10),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: _HsvColorPicker(
                      color: widget.activeAccentColor,
                      isCustom: widget.isCustomColor,
                      onChanged: (c) {
                        widget.onCustomColorChanged(c, persist: false);
                        setPage(() {});
                      },
                      onChangeEnd: (c) {
                        widget.onCustomColorChanged(c, persist: true);
                        setPage(() {});
                      },
                      onAutoFromPfp: () {
                        widget.onCustomColorChanged(null, persist: true);
                        _refreshPfpThemeColor();
                        setPage(() {});
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                const _SidebarSectionLabel('Storage'),
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.folder_outlined),
                        title: const Text('Data Folder'),
                        subtitle: Text(kPaths.dataDir, maxLines: 2, overflow: TextOverflow.ellipsis),
                        trailing: FilledButton.tonal(
                          onPressed: _busy
                              ? null
                              : () async {
                                  await _changeDataFolder();
                                  if (ctx.mounted) setPage(() {});
                                },
                          child: const Text('Change'),
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.drive_file_move_outlined),
                        title: const Text('Move'),
                        subtitle: const Text('Move all chat contents to a new folder and delete the old one'),
                        trailing: FilledButton.tonal(
                          onPressed: _busy
                              ? null
                              : () async {
                                  await _moveDataFolder();
                                  if (ctx.mounted) setPage(() {});
                                },
                          child: const Text('Move'),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                const _SidebarSectionLabel('Danger Zone'),
                Card(
                  child: ListTile(
                    leading: Icon(Icons.delete_sweep_outlined, color: cs.error),
                    title: Text('Clear Data', style: TextStyle(color: cs.error, fontWeight: FontWeight.w600)),
                    subtitle: const Text('Clear local chat, unlink Telegram, or uninstall'),
                    trailing: FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        backgroundColor: cs.error.withValues(alpha: 0.14),
                        foregroundColor: cs.error,
                      ),
                      onPressed: _busy
                          ? null
                          : () async {
                              await _showClearDataDialog();
                              if (ctx.mounted) setPage(() {});
                            },
                      child: const Text('Clear'),
                    ),
                  ),
                ),
              ],
            );

            final rightPane = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _SidebarSectionLabel('Telegram'),
                Card(
                  child: ListTile(
                    leading: Icon(_authorized ? Icons.account_circle_outlined : Icons.login_rounded),
                    title: Text(_authorized ? 'Connected as $_meName' : 'Not connected'),
                    subtitle: Text(_hasSource ? 'Target: $_sourceLabel' : 'No group, channel, or topic link set'),
                    trailing: _authorized
                        ? FilledButton.tonal(
                            onPressed: () async {
                              await _confirmUnlink();
                              if (ctx.mounted) setPage(() {});
                            },
                            child: const Text('Unlink'),
                          )
                        : FilledButton(
                            onPressed: () {
                              Navigator.pop(ctx);
                              _showLoginDialog();
                            },
                            child: const Text('Connect'),
                          ),
                  ),
                ),
                const SizedBox(height: 10),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Group / Channel / Topic Link',
                          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Paste any t.me link (e.g. https://t.me/group, https://t.me/group/2717, or https://t.me/c/...).',
                          style: TextStyle(fontSize: 12, color: cs.onSurface.withValues(alpha: 0.65)),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: sourceLinkCtrl,
                                decoration: InputDecoration(
                                  hintText: 'https://t.me/...',
                                  isDense: true,
                                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            FilledButton(
                              onPressed: () async {
                                final ok = await _setTelegramSource(sourceLinkCtrl.text);
                                if (ok && ctx.mounted) setPage(() {});
                              },
                              child: const Text('Save'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                const _SidebarSectionLabel('AI Summary'),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Gemini API Key',
                          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Used when you click Refresh on the AI Summary page (latest Gemini chat model).',
                          style: TextStyle(fontSize: 12, color: cs.onSurface.withValues(alpha: 0.65)),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: apiKeyCtrl,
                                obscureText: obscureKey,
                                decoration: InputDecoration(
                                  hintText: 'Enter Gemini API key',
                                  isDense: true,
                                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                                  suffixIcon: IconButton(
                                    icon: Icon(obscureKey ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18),
                                    onPressed: () => setPage(() => obscureKey = !obscureKey),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            FilledButton(
                              onPressed: () async {
                                await kPaths.saveGeminiApiKey(apiKeyCtrl.text);
                                if (ctx.mounted) setPage(() {});
                                _toast(kPaths.geminiApiKey.isEmpty ? 'Gemini API key cleared.' : 'Gemini API key saved.');
                              },
                              child: const Text('Save'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );

            return Scaffold(
              appBar: AppBar(
                title: const Text('Settings'),
                backgroundColor: cs.surfaceContainerLowest,
                surfaceTintColor: Colors.transparent,
              ),
              body: Scrollbar(
                controller: settingsScrollCtrl,
                interactive: true,
                child: LayoutBuilder(
                  builder: (ctx, constraints) {
                    final isWide = constraints.maxWidth >= 820;
                    return SingleChildScrollView(
                      controller: settingsScrollCtrl,
                      padding: const EdgeInsets.all(24),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: isWide ? 1100 : 620),
                          child: isWide
                              ? Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(child: leftPane),
                                    const SizedBox(width: 20),
                                    Expanded(child: rightPane),
                                  ],
                                )
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    leftPane,
                                    const SizedBox(height: 18),
                                    rightPane,
                                  ],
                                ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            );
          },
        ),
      ),
    );
    apiKeyCtrl.dispose();
    sourceLinkCtrl.dispose();
    settingsScrollCtrl.dispose();
  }

  Future<Map<String, dynamic>> _runBridge(List<String> args) async {
    final result = await Process.run(
      kPaths.pythonBin,
      [kPaths.bridgeScript, ...args],
      environment: {'MY_TG_DATA_DIR': kPaths.dataDir},
    );
    final stdoutStr = result.stdout.toString().trim();
    if (stdoutStr.isEmpty) {
      return {'ok': false, 'error': result.stderr.toString().trim()};
    }
    try {
      return jsonDecode(stdoutStr) as Map<String, dynamic>;
    } catch (_) {
      return {'ok': false, 'error': stdoutStr};
    }
  }

  Future<void> _loadLocalData() async {
    final msgFile = File('${kPaths.dataDir}/messages.json');
    final exportHtml = File('${kPaths.dataDir}/messages.html');

    // If user picked an existing 64Gram ChatExport folder, auto-seed messages.json from messages.html
    if (!await msgFile.exists() && await exportHtml.exists()) {
      await _runBridge(['seed', '--export-dir', kPaths.dataDir]);
    }

    final archFile = File('${kPaths.dataDir}/archived.json');
    final metaFile = File('${kPaths.dataDir}/local_meta.json');

    if (await msgFile.exists()) {
      final data = jsonDecode(await msgFile.readAsString()) as Map<String, dynamic>;
      _title = (data['title'] ?? 'To Do (For Dev)').toString();
      _messages = List<Map<String, dynamic>>.from(data['messages'] ?? []);
    }
    if (await archFile.exists()) {
      _archived = List<Map<String, dynamic>>.from(jsonDecode(await archFile.readAsString()));
    }
    if (await metaFile.exists()) {
      _localMeta = Map<String, dynamic>.from(jsonDecode(await metaFile.readAsString()));
    }
    final aiCacheFile = File('${kPaths.dataDir}/ai_summary_cache.json');
    if (await aiCacheFile.exists()) {
      try {
        final cache = jsonDecode(await aiCacheFile.readAsString()) as Map<String, dynamic>;
        _dynamicAiFeatures = _parseAiSummaryList(cache['features']);
        _dynamicAiBugs = _parseAiSummaryList(cache['bugs']);
      } catch (_) {}
    }
    final aiHtmlFile = File('${kPaths.dataDir}/ai_summary.html');
    if (!await aiHtmlFile.exists() && (_currentAiFeatures.isNotEmpty || _currentAiBugs.isNotEmpty)) {
      await _writeAiSummaryHtml(_currentAiFeatures, _currentAiBugs);
    }
    if (mounted) setState(() {});
  }

  List<_AiSummaryItem> _parseAiSummaryList(dynamic raw) {
    if (raw is! List) return [];
    final out = <_AiSummaryItem>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final title = (entry['title'] ?? '').toString().trim();
      final points = entry['points'];
      final summaryText = points is List
          ? points.map((p) => '• ${p.toString().trim()}').where((s) => s.length > 2).join('\n')
          : (entry['summary'] ?? '').toString().trim();
      final idsRaw = entry['ids'];
      final ids = idsRaw is List
          ? idsRaw.map((e) {
              final s = e.toString().trim();
              return s.startsWith('#') ? s : '#$s';
            }).toList()
          : <String>[];
      if (title.isNotEmpty && summaryText.isNotEmpty) {
        out.add(_AiSummaryItem(title: title, summary: summaryText, ids: ids));
      }
    }
    return out;
  }

  Future<void> _saveMeta() async {
    final metaFile = File('${kPaths.dataDir}/local_meta.json');
    await metaFile.parent.create(recursive: true);
    await metaFile.writeAsString(const JsonEncoder.withIndent('  ').convert(_localMeta));
    await _runBridge(['export-md']);
  }

  Future<void> _checkStatus() async {
    final res = await _runBridge(['status']);
    if (!mounted) return;
    setState(() {
      _authorized = res['authorized'] == true;
      _meName = (res['me'] ?? '').toString();
      _chatName = (res['chat'] ?? '').toString();
      _topicId = int.tryParse((res['topic_id'] ?? 0).toString()) ?? 0;
      _sourceLink = (res['source_link'] ?? '').toString();
      _hasSource = res['has_source'] == true;
      if ((res['last_sync'] ?? '').toString().isNotEmpty) {
        _lastSync = res['last_sync'].toString();
      }
    });
    _refreshPfpThemeColor();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        width: 380,
      ),
    );
  }

  Future<void> _refreshFromTelegram() async {
    if (_busy) return;
    final now = DateTime.now();
    if (_refreshCooldownUntil != null && now.isBefore(_refreshCooldownUntil!)) {
      final secs = _refreshCooldownUntil!.difference(now).inSeconds + 1;
      _toast('Please wait ${secs}s before refreshing again.');
      return;
    }
    setState(() {
      _busy = true;
      _syncProgress = 'Connecting to Telegram…';
    });
    try {
      final proc = await Process.start(
        kPaths.pythonBin,
        [kPaths.bridgeScript, 'refresh'],
        environment: {'MY_TG_DATA_DIR': kPaths.dataDir},
      );
      final stdoutBuf = StringBuffer();
      final stderrBuf = StringBuffer();
      proc.stdout.transform(utf8.decoder).listen(stdoutBuf.write);
      proc.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        if (line.startsWith('PROGRESS:')) {
          if (mounted) {
            setState(() => _syncProgress = line.substring('PROGRESS:'.length));
          }
        } else {
          stderrBuf.writeln(line);
        }
      });
      await proc.exitCode;
      _refreshCooldownUntil = DateTime.now().add(const Duration(seconds: 5));

      final outStr = stdoutBuf.toString().trim();
      Map<String, dynamic> res;
      if (outStr.isEmpty) {
        res = {'ok': false, 'error': stderrBuf.toString().trim()};
      } else {
        try {
          res = jsonDecode(outStr) as Map<String, dynamic>;
        } catch (_) {
          res = {'ok': false, 'error': outStr};
        }
      }

      if (res['ok'] == true) {
        final added = (res['added'] ?? 0) as int;
        final updated = (res['updated'] ?? 0) as int;
        final deleted = (res['deleted'] ?? 0) as int;
        FileImage(File('${kPaths.dataDir}/chat_avatar.jpg')).evict();
        await _loadLocalData();
        await _refreshPfpThemeColor();
        final parts = <String>[
          if (added > 0) '$added new',
          if (updated > 0) '$updated edited',
          if (deleted > 0) '$deleted deleted',
        ];
        if (parts.isNotEmpty) {
          _toast('Synced: ${parts.join(', ')} message(s)!');
        } else {
          _toast('Already up to date.');
        }
      } else {
        final err = (res['error'] ?? 'Refresh failed').toString();
        _toast(err);
        if (err.toLowerCase().contains('signed in') || err.toLowerCase().contains('configured')) {
          if (mounted) _showLoginDialog();
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _syncProgress = '';
        });
      }
    }
  }

  Future<void> _deleteMessages(List<int> ids, {bool remote = true, bool archive = true}) async {
    if (ids.isEmpty) return;
    setState(() => _busy = true);
    try {
      final args = ['delete', '--ids', ids.join(',')];
      if (archive) args.add('--archive');
      if (remote) args.add('--remote');
      final res = await _runBridge(args);
      if (res['ok'] == true) {
        if (_batchMode) {
          _batchMode = false;
          _selectedIds.clear();
        } else {
          _selectedIds.removeAll(ids);
        }
        await _loadLocalData();
        await _pruneDeletedFromAiCache(ids);
        _toast('Deleted ${ids.length} message(s)${remote ? " from Telegram" : ""}.');
      } else {
        _toast((res['error'] ?? 'Delete failed').toString());
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pruneDeletedFromAiCache(List<int> deletedIds) async {
    final delSet = deletedIds.map((id) => '#$id').toSet();
    List<_AiSummaryItem> pruneList(List<_AiSummaryItem> src) {
      final out = <_AiSummaryItem>[];
      for (final item in src) {
        final kept = item.ids.where((id) => !delSet.contains(id)).toList();
        if (kept.isNotEmpty) {
          out.add(_AiSummaryItem(title: item.title, summary: item.summary, ids: kept));
        }
      }
      return out;
    }

    if (_dynamicAiFeatures.isNotEmpty || _dynamicAiBugs.isNotEmpty) {
      _dynamicAiFeatures = pruneList(_dynamicAiFeatures);
      _dynamicAiBugs = pruneList(_dynamicAiBugs);
      final cacheFile = File('${kPaths.dataDir}/ai_summary_cache.json');
      if (await cacheFile.exists()) {
        await cacheFile.writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'features': _dynamicAiFeatures
                .map((e) => {
                      'title': e.title,
                      'points': e.summary.split('\n').map((l) => l.replaceFirst(RegExp(r'^•\s*'), '')).toList(),
                      'ids': e.ids,
                    })
                .toList(),
            'bugs': _dynamicAiBugs
                .map((e) => {
                      'title': e.title,
                      'points': e.summary.split('\n').map((l) => l.replaceFirst(RegExp(r'^•\s*'), '')).toList(),
                      'ids': e.ids,
                    })
                .toList(),
          }),
        );
      }
      await _writeAiSummaryHtml(_currentAiFeatures, _currentAiBugs);
      if (mounted) setState(() {});
    }
  }

  Future<void> _confirmUnlink() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unlink Telegram?'),
        content: Text('Disconnect $_meName and remove the local Telethon session from this folder?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Unlink'),
          ),
        ],
      ),
    );
    if (ok == true) {
      setState(() => _busy = true);
      try {
        await _runBridge(['unlink']);
        await _checkStatus();
        _toast('Telegram account unlinked.');
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  Future<void> _clearLocalChatFiles() async {
    for (final name in ['messages.json', 'archived.json', 'local_meta.json', 'todos.md', '.refresh.lock']) {
      final f = File('${kPaths.dataDir}/$name');
      if (await f.exists()) await f.delete();
    }
    final mediaDir = Directory('${kPaths.dataDir}/media');
    if (await mediaDir.exists()) await mediaDir.delete(recursive: true);
    _messages = [];
    _archived = [];
    _localMeta = {};
    _batchMode = false;
    _selectedIds.clear();
  }

  Future<void> _showClearDataDialog() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear Data'),
        content: const Text('Choose what to clear from this PC:'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, 'local'),
            child: const Text('Clear Chat Locally'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, 'unlink'),
            child: const Text('Clear Chat & Unlink'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, 'uninstall'),
            child: const Text('Clear, Unlink & Uninstall'),
          ),
        ],
      ),
    );
    if (choice == null) return;

    setState(() => _busy = true);
    try {
      await _clearLocalChatFiles();
      if (choice == 'unlink' || choice == 'uninstall') {
        await _runBridge(['unlink']);
        _lastSync = '';
      }
      if (choice == 'uninstall') {
        final home = Platform.environment['HOME'] ?? '/tmp';
        for (final dirPath in [
          '$home/.local/opt/MyTgTodoList',
          '$home/.config/my_tg_todo_list',
          '$home/.local/share/my_tg_todo_list',
        ]) {
          final d = Directory(dirPath);
          if (await d.exists()) await d.delete(recursive: true);
        }
        for (final filePath in [
          '$home/.local/bin/my-tg-todo-list',
          '$home/.local/share/applications/my-tg-todo-list.desktop',
        ]) {
          final f = File(filePath);
          if (await f.exists()) await f.delete();
        }
        await Process.run('update-desktop-database', ['$home/.local/share/applications']);
        exit(0);
      }
      await _loadLocalData();
      await _checkStatus();
      _toast(choice == 'local' ? 'Cleared local chat data.' : 'Cleared local chat & unlinked Telegram.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _togglePin(int id) async {
    final key = id.toString();
    final cur = Map<String, dynamic>.from(_localMeta[key] ?? {});
    cur['pinned'] = !(cur['pinned'] == true);
    _localMeta[key] = cur;
    setState(() {});
    await _saveMeta();
  }

  static const List<String> _bugKeywords = [
    'bug', 'bugs', 'fix', 'crash', 'crashing', 'lag', 'lagging', 'problem',
    'issue', 'error', 'not working', 'does not', "doesn't", 'is not', "isn't",
    'not getting', 'broken', 'glitch', 'freeze', 'stuck', 'ups!',
    'becomes completely white', 'wasted space',
  ];

  static const List<String> _featureKeywords = [
    'add ', 'feature', 'features', 'option', 'implement', 'customiz',
    'customis', 'ability to', 'is it possible', 'can we', 'i want',
    'develop', 'update', 'modify', 'support', 'give a popup', 'make it',
  ];

  static const List<String> _changeKeywords = [
    'redesign', 'design', ' ui ', 'ui ', 'layout', 'roundness', 'shadow',
    'shadows', 'icon color', 'icon shape', 'avatar size', 'nav bar', 'pill',
    'floating card', 'floating menu', 'container', 'material expressive',
    'instead of', 'in place of', 'transition', 'animation', 'animations',
    'transparent', 'move up', 'adjust', 'thick', 'colors', 'background',
  ];

  List<String> _effectiveTags(Map<String, dynamic> m) {
    final key = m['id'].toString();
    final meta = _localMeta[key];
    if (meta != null && meta.containsKey('tags')) {
      return List<String>.from(meta['tags'] ?? []);
    }
    final fwd = m['forwarded'] as Map<String, dynamic>?;
    final text = '${m['plain_text'] ?? ''} ${fwd?['plain_text'] ?? ''}'.toLowerCase();
    final tags = <String>[];
    if (_bugKeywords.any((k) => text.contains(k))) tags.add('Bug');
    if (_featureKeywords.any((k) => text.contains(k))) tags.add('Feature');
    if (_changeKeywords.any((k) => text.contains(k))) tags.add('Change');
    return tags;
  }

  Future<void> _showTagDialog(Map<String, dynamic> m) async {
    final id = m['id'] as int;
    final key = id.toString();
    final current = _effectiveTags(m);
    bool isBug = current.contains('Bug');
    bool isFeature = current.contains('Feature');
    bool isChange = current.contains('Change');

    final saved = await showDialog<List<String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text('Tag Message #$id'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CheckboxListTile(
                value: isBug,
                onChanged: (v) => setDlg(() => isBug = v == true),
                secondary: const Icon(Icons.bug_report_outlined),
                title: const Text('Bugs'),
              ),
              CheckboxListTile(
                value: isFeature,
                onChanged: (v) => setDlg(() => isFeature = v == true),
                secondary: const Icon(Icons.lightbulb_outline_rounded),
                title: const Text('Features'),
              ),
              CheckboxListTile(
                value: isChange,
                onChanged: (v) => setDlg(() => isChange = v == true),
                secondary: const Icon(Icons.design_services_outlined),
                title: const Text('Changes'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, <String>[]),
              child: const Text('Clear Tag'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final next = <String>[];
                if (isBug) next.add('Bug');
                if (isFeature) next.add('Feature');
                if (isChange) next.add('Change');
                Navigator.pop(ctx, next);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (saved == null) return;
    final cur = Map<String, dynamic>.from(_localMeta[key] ?? {});
    cur['tags'] = saved;
    _localMeta[key] = cur;
    setState(() {});
    await _saveMeta();
  }

  void _showLoginDialog() {
    final apiIdCtrl = TextEditingController();
    final apiHashCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final otpCtrl = TextEditingController();
    final twoFaCtrl = TextEditingController();
    bool awaitingOtp = false;
    bool loading = false;
    String? errorMsg;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('Connect Telethon'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Enter your API ID & Hash from my.telegram.org. Stored locally only.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: apiIdCtrl,
                  decoration: const InputDecoration(labelText: 'API ID', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: apiHashCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'API Hash', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: phoneCtrl,
                  decoration: const InputDecoration(labelText: 'Phone (+91...)', border: OutlineInputBorder()),
                ),
                if (awaitingOtp) ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: otpCtrl,
                    decoration: const InputDecoration(labelText: 'Telegram OTP Code', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: twoFaCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: '2FA Password (if enabled)', border: OutlineInputBorder()),
                  ),
                ],
                if (errorMsg != null) ...[
                  const SizedBox(height: 10),
                  Text(errorMsg!, style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontSize: 12)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: loading
                  ? null
                  : () async {
                      setDlgState(() {
                        loading = true;
                        errorMsg = null;
                      });
                      if (!awaitingOtp) {
                        final res = await _runBridge([
                          'send-code',
                          '--api-id',
                          apiIdCtrl.text.trim(),
                          '--api-hash',
                          apiHashCtrl.text.trim(),
                          '--phone',
                          phoneCtrl.text.trim(),
                        ]);
                        if (res['ok'] == true) {
                          if (res['already_authorized'] == true) {
                            if (ctx.mounted) Navigator.pop(ctx);
                            await _checkStatus();
                            _toast('Already signed in! Refreshing…');
                            _refreshCooldownUntil = null;
                            await _refreshFromTelegram();
                          } else {
                            setDlgState(() {
                              awaitingOtp = true;
                              loading = false;
                            });
                          }
                        } else {
                          setDlgState(() {
                            errorMsg = (res['error'] ?? 'Failed to send code').toString();
                            loading = false;
                          });
                        }
                      } else {
                        final res = await _runBridge([
                          'verify',
                          '--code',
                          otpCtrl.text.trim(),
                          '--password',
                          twoFaCtrl.text.trim(),
                        ]);
                        if (res['ok'] == true) {
                          if (ctx.mounted) Navigator.pop(ctx);
                          await _checkStatus();
                          _toast('Signed in! Refreshing To-Do list…');
                          _refreshCooldownUntil = null;
                          await _refreshFromTelegram();
                        } else {
                          setDlgState(() {
                            errorMsg = (res['error'] ?? 'Verification failed').toString();
                            loading = false;
                          });
                        }
                      }
                    },
              child: Text(loading ? 'Working…' : (awaitingOtp ? 'Verify & Sign In' : 'Send Code')),
            ),
          ],
        ),
      ),
    );
  }

  List<int> _messageGroupIds(Map<String, dynamic> m) {
    final raw = m['_group_ids'];
    if (raw is List) {
      final ids = raw.whereType<int>().toList();
      if (ids.isNotEmpty) return ids;
    }
    final id = m['id'];
    return id is int ? [id] : const [];
  }

  bool _hasAnyMedia(Map<String, dynamic> m) {
    final mMedia = (m['media'] as List?) ?? const [];
    final fwd = m['forwarded'] as Map<String, dynamic>?;
    final fwdMedia = (fwd?['media'] as List?) ?? const [];
    return mMedia.isNotEmpty || fwdMedia.isNotEmpty;
  }

  String _effectivePlainText(Map<String, dynamic> m) {
    final direct = (m['plain_text'] ?? '').toString().trim();
    if (direct.isNotEmpty) return direct;
    final fwd = m['forwarded'] as Map<String, dynamic>?;
    return (fwd?['plain_text'] ?? '').toString().trim();
  }

  bool _isSameMediaAlbum(Map<String, dynamic> anchor, Map<String, dynamic> candidate) {
    final g1 = (anchor['grouped_id'] ?? '').toString().trim();
    final g2 = (candidate['grouped_id'] ?? '').toString().trim();
    if (g1.isNotEmpty && g2.isNotEmpty) {
      return g1 == g2;
    }

    if (!_hasAnyMedia(anchor) || !_hasAnyMedia(candidate)) return false;
    if ((anchor['from_name'] ?? '') != (candidate['from_name'] ?? '')) return false;
    if (_replyParentId(anchor) != _replyParentId(candidate)) return false;

    final fwdA = anchor['forwarded'] as Map<String, dynamic>?;
    final fwdB = candidate['forwarded'] as Map<String, dynamic>?;
    if ((fwdA != null) != (fwdB != null)) return false;
    if (fwdA != null && fwdB != null) {
      if ((fwdA['from_name'] ?? '') != (fwdB['from_name'] ?? '')) return false;
      final fdStrA = (fwdA['fwd_date'] ?? '').toString().trim();
      final fdStrB = (fwdB['fwd_date'] ?? '').toString().trim();
      final fdtA = _parseDateTimeString(fdStrA);
      final fdtB = _parseDateTimeString(fdStrB);
      if (fdtA != null && fdtB != null) {
        if (fdtB.difference(fdtA).inSeconds.abs() > 2) return false;
      } else if (fdStrA.isNotEmpty && fdStrB.isNotEmpty && fdStrA != fdStrB) {
        return false;
      }
    }

    final dtA = _parseMessageDateTime(anchor);
    final dtB = _parseMessageDateTime(candidate);
    if (dtA != null && dtB != null) {
      if (dtB.difference(dtA).inSeconds.abs() > 2) return false;
    } else {
      final fdA = (anchor['full_date'] ?? anchor['time'] ?? '').toString().trim();
      final fdB = (candidate['full_date'] ?? candidate['time'] ?? '').toString().trim();
      if (fdA.isEmpty || fdA != fdB) return false;
    }

    final textA = _effectivePlainText(anchor);
    final textB = _effectivePlainText(candidate);
    if (textA.isNotEmpty && textB.isNotEmpty) return false;

    return true;
  }

  Map<String, dynamic> _mergeAlbumGroup(List<Map<String, dynamic>> group) {
    if (group.length == 1) return group.first;

    Map<String, dynamic> primary = group.first;
    for (final m in group) {
      if (_effectivePlainText(m).isNotEmpty) {
        primary = m;
        break;
      }
    }

    final merged = Map<String, dynamic>.from(primary);
    merged['_group_ids'] = [
      for (final m in group)
        if (m['id'] is int) m['id'] as int,
    ];

    final combinedMedia = <dynamic>[];
    final combinedFwdMedia = <dynamic>[];
    List<dynamic> bestReactions = List<dynamic>.from(primary['reactions'] ?? const []);

    for (final m in group) {
      final mMedia = m['media'] as List?;
      if (mMedia != null && mMedia.isNotEmpty) combinedMedia.addAll(mMedia);
      final fwd = m['forwarded'] as Map<String, dynamic>?;
      final fwdMedia = fwd?['media'] as List?;
      if (fwdMedia != null && fwdMedia.isNotEmpty) combinedFwdMedia.addAll(fwdMedia);
      if (bestReactions.isEmpty) {
        final r = m['reactions'] as List?;
        if (r != null && r.isNotEmpty) bestReactions = List<dynamic>.from(r);
      }
    }

    merged['media'] = combinedMedia;
    if (merged['forwarded'] is Map<String, dynamic>) {
      final fwdCopy = Map<String, dynamic>.from(merged['forwarded'] as Map<String, dynamic>);
      fwdCopy['media'] = combinedFwdMedia;
      merged['forwarded'] = fwdCopy;
    }
    merged['reactions'] = bestReactions;
    return merged;
  }

  List<Map<String, dynamic>> _mergeMediaAlbums(List<Map<String, dynamic>> source) {
    final ordered = source.where((m) => m['type'] == 'message' && m['id'] is int).toList()
      ..sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));
    if (ordered.isEmpty) return const [];

    final mergedOut = <Map<String, dynamic>>[];
    var currentGroup = <Map<String, dynamic>>[ordered.first];

    for (var i = 1; i < ordered.length; i++) {
      final msg = ordered[i];
      if (_isSameMediaAlbum(currentGroup.first, msg)) {
        currentGroup.add(msg);
      } else {
        mergedOut.add(_mergeAlbumGroup(currentGroup));
        currentGroup = [msg];
      }
    }
    mergedOut.add(_mergeAlbumGroup(currentGroup));
    return mergedOut;
  }

  List<Map<String, dynamic>> get _filteredMessages {
    final source = _mergeMediaAlbums(_filter == NavFilter.archived ? _archived : _messages);
    final q = _searchQuery.trim().toLowerCase();
    return source.where((m) {
      if (m['type'] != 'message') return false;
      final mid = m['id'].toString();
      final groupIds = _messageGroupIds(m);
      final meta = _localMeta[mid] as Map<String, dynamic>?;
      final fwd = m['forwarded'] as Map<String, dynamic>?;
      final mMedia = (m['media'] as List?) ?? const [];
      final fwdMedia = (fwd?['media'] as List?) ?? const [];
      final hasPhoto = mMedia.any((x) => x['kind'] == 'photo') || fwdMedia.any((x) => x['kind'] == 'photo');
      final hasVideo = mMedia.any((x) => x['kind'] == 'video') || fwdMedia.any((x) => x['kind'] == 'video');
      final tags = _effectiveTags(m);

      if (_filter == NavFilter.pinned && meta?['pinned'] != true) return false;
      if (_filter == NavFilter.bugs && !tags.contains('Bug')) return false;
      if (_filter == NavFilter.features && !tags.contains('Feature')) return false;
      if (_filter == NavFilter.changes && !tags.contains('Change')) return false;
      if (_filter == NavFilter.photos && !hasPhoto) return false;
      if (_filter == NavFilter.videos && !hasVideo) return false;

      if (_filter == NavFilter.links || q.isNotEmpty) {
        final idBlob = groupIds.map((gid) => '#$gid').join(' ');
        final blob = '$idBlob ${m['from_name'] ?? ''} ${m['plain_text'] ?? ''} ${fwd?['from_name'] ?? ''} ${fwd?['plain_text'] ?? ''} ${tags.join(' ')}'.toLowerCase();
        if (_filter == NavFilter.links && !blob.contains('http://') && !blob.contains('https://')) return false;
        if (q.isNotEmpty && !blob.contains(q)) return false;
      }
      return true;
    }).toList()
      ..sort((a, b) => (b['id'] as int).compareTo(a['id'] as int));
  }

  static const _mediaClipboard = MethodChannel('my_tg_todo_list/clipboard');

  Future<void> _copyImageToClipboard(String imagePath) async {
    try {
      await _mediaClipboard.invokeMethod('copyImage', {'path': imagePath});
      _toast('Image copied to clipboard');
    } catch (e) {
      _toast('Could not copy image: $e');
    }
  }

  Future<void> _copyFileToClipboard(String filePath, {String label = 'Video'}) async {
    try {
      await _mediaClipboard.invokeMethod('copyFile', {'path': filePath});
      _toast('$label copied to clipboard');
    } catch (e) {
      _toast('Could not copy $label: $e');
    }
  }

  String _formatMsgCopy(int id, String? body) {
    final trimmed = (body ?? '').trim();
    return trimmed.isEmpty ? '#$id' : '#$id\n$trimmed';
  }

  void _openLightbox(String imagePath, {String? copyText, String? copyLabel}) {
    final file = File(imagePath);
    final fileName = imagePath.split('/').last;
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.88),
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF141418),
        insetPadding: const EdgeInsets.all(24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1120, maxHeight: 820),
          child: Column(
            children: [
              Container(
                color: const Color(0xFF1C1C22),
                padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
                child: Row(
                  children: [
                    const Icon(Icons.image_outlined, size: 18, color: Colors.white70),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        copyLabel != null && copyLabel.isNotEmpty ? '$copyLabel • $fileName' : fileName,
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13.5),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: () => _copyImageToClipboard(imagePath),
                      icon: const Icon(Icons.copy_rounded, size: 15),
                      label: const Text('Copy Image'),
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: 'Open externally',
                      onPressed: () => _openExternal(imagePath),
                      icon: const Icon(Icons.open_in_new_rounded, size: 18, color: Colors.white70),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.pop(ctx),
                      icon: const Icon(Icons.close_rounded, color: Colors.white),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Container(
                  color: Colors.black,
                  width: double.infinity,
                  child: InteractiveViewer(
                    minScale: 0.5,
                    maxScale: 5.0,
                    child: Center(
                      child: Image.file(file, fit: BoxFit.contain),
                    ),
                  ),
                ),
              ),
              Container(
                width: double.infinity,
                color: const Color(0xFF1C1C22),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: const Text(
                  'Scroll or pinch to zoom • Drag to pan',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11.5, color: Colors.white54),
                ),
              ),
            ],
          ),
        ),
      ),
    ).then((_) {
      FileImage(file).evict();
    });
  }

  void _openVideoPreview(String videoPath, {String? copyText, String? copyLabel}) {
    if (!File(videoPath).existsSync()) {
      _toast('Video file not found.');
      return;
    }
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.88),
      builder: (ctx) => _VideoPreviewDialog(
        videoPath: videoPath,
        copyText: copyText,
        copyLabel: copyLabel,
        onCopy: () => _copyFileToClipboard(videoPath, label: 'Video'),
        onOpenExternal: () => _openExternal(videoPath),
      ),
    );
  }

  Future<void> _openExternal(String path) async {
    if (path.isEmpty || !File(path).existsSync()) {
      _toast('File not found.');
      return;
    }
    try {
      await Process.start('xdg-open', [path], mode: ProcessStartMode.detached);
    } catch (e) {
      _toast('Could not open file: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final items = _filteredMessages;
    final grouped = _groupMessagesWithReplies(items);
    final topLevelItems = grouped.topLevel;
    final repliesByParent = grouped.repliesByParent;

    int pinnedCount = 0;
    int bugCount = 0;
    int featureCount = 0;
    int changeCount = 0;
    int photoCount = 0;
    int videoCount = 0;
    for (final m in _messages) {
      if (_localMeta[m['id'].toString()]?['pinned'] == true) pinnedCount++;
      final tags = _effectiveTags(m);
      if (tags.contains('Bug')) bugCount++;
      if (tags.contains('Feature')) featureCount++;
      if (tags.contains('Change')) changeCount++;

      final fwd = m['forwarded'] as Map<String, dynamic>?;
      final mMedia = (m['media'] as List?) ?? const [];
      final fwdMedia = (fwd?['media'] as List?) ?? const [];
      for (final x in mMedia) {
        if (x['kind'] == 'photo') photoCount++;
        if (x['kind'] == 'video') videoCount++;
      }
      for (final x in fwdMedia) {
        if (x['kind'] == 'photo') photoCount++;
        if (x['kind'] == 'video') videoCount++;
      }
    }

    return Scaffold(
      body: Row(
        children: [
          // ── Minimal Borderless Sidebar ──
          Container(
            width: 256,
            color: cs.surfaceContainerLow,
            child: Column(
              children: [
                Builder(
                  builder: (context) {
                    final avatarFile = File('${kPaths.dataDir}/chat_avatar.jpg');
                    final hasAvatar = avatarFile.existsSync();
                    return ClipRect(
                      child: Stack(
                        children: [
                          if (hasAvatar)
                            Positioned.fill(
                              child: ImageFiltered(
                                imageFilter: ImageFilter.blur(sigmaX: 3.5, sigmaY: 3.5),
                                child: Image.file(
                                  avatarFile,
                                  fit: BoxFit.cover,
                                  cacheWidth: 320,
                                ),
                              ),
                            ),
                          if (hasAvatar)
                            Positioned.fill(
                              child: Container(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: widget.isDark
                                        ? [
                                            Colors.black.withValues(alpha: 0.30),
                                            cs.surfaceContainerLow.withValues(alpha: 0.65),
                                          ]
                                        : [
                                            Colors.white.withValues(alpha: 0.38),
                                            cs.surfaceContainerLow.withValues(alpha: 0.72),
                                          ],
                                  ),
                                ),
                              ),
                            ),
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(18, 20, 18, 14),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 40,
                                      height: 40,
                                      child: CustomPaint(
                                        painter: _AppIconPainter(primaryColor: cs.primary),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(_title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15), overflow: TextOverflow.ellipsis),
                                          Text(_sourceLabel, style: TextStyle(fontSize: 11.5, color: cs.onSurface.withValues(alpha: 0.68)), overflow: TextOverflow.ellipsis),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 14),
                                child: SizedBox(
                                  width: double.infinity,
                                  child: FilledButton.icon(
                                    onPressed: _busy ? null : _refreshFromTelegram,
                                    icon: _busy
                                        ? SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2, color: cs.onPrimary))
                                        : const Icon(Icons.refresh_rounded, size: 18),
                                    label: Text(_busy && _syncProgress.isNotEmpty ? _syncProgress : 'Refresh', overflow: TextOverflow.ellipsis),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 14),
                                child: SizedBox(
                                  width: double.infinity,
                                  child: FilledButton.tonalIcon(
                                    onPressed: _authorized ? _confirmUnlink : _showLoginDialog,
                                    icon: Icon(_authorized ? Icons.account_circle_outlined : Icons.login_rounded, size: 17),
                                    label: Text(_authorized ? 'Connected ($_meName)' : 'Connect Telegram', overflow: TextOverflow.ellipsis),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 14),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Container(height: 1, color: cs.onSurface.withValues(alpha: 0.08)),
                ),
                const SizedBox(height: 10),

                Expanded(
                  child: ScrollbarTheme(
                    data: ScrollbarThemeData(
                      thickness: const WidgetStatePropertyAll(3.0),
                      thumbColor: WidgetStatePropertyAll(cs.onSurface.withValues(alpha: 0.25)),
                      trackColor: const WidgetStatePropertyAll(Colors.transparent),
                      trackBorderColor: const WidgetStatePropertyAll(Colors.transparent),
                      radius: const Radius.circular(999),
                      crossAxisMargin: 2,
                    ),
                    child: Scrollbar(
                      controller: _sidebarScrollCtrl,
                      interactive: true,
                      child: ListView(
                        controller: _sidebarScrollCtrl,
                        padding: const EdgeInsets.fromLTRB(10, 4, 14, 8),
                        children: [
                        const _SidebarSectionLabel('To-Dos'),
                        _NavTile(icon: Icons.forum_outlined, label: 'All Messages', count: _messages.length, selected: _filter == NavFilter.all, onTap: () => setState(() => _filter = NavFilter.all)),
                        _NavTile(icon: Icons.push_pin_outlined, label: 'Pinned', count: pinnedCount, selected: _filter == NavFilter.pinned, onTap: () => setState(() => _filter = NavFilter.pinned)),
                        _NavTile(icon: Icons.archive_outlined, label: 'Done Archive', count: _archived.length, selected: _filter == NavFilter.archived, onTap: () => setState(() => _filter = NavFilter.archived)),

                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
                          child: Container(height: 1, color: cs.onSurface.withValues(alpha: 0.08)),
                        ),
                        const _SidebarSectionLabel('Categories'),
                        _NavTile(icon: Icons.bug_report_outlined, label: 'Bugs', count: bugCount, selected: _filter == NavFilter.bugs, onTap: () => setState(() => _filter = NavFilter.bugs)),
                        _NavTile(icon: Icons.lightbulb_outline_rounded, label: 'Features', count: featureCount, selected: _filter == NavFilter.features, onTap: () => setState(() => _filter = NavFilter.features)),
                        _NavTile(icon: Icons.design_services_outlined, label: 'Changes', count: changeCount, selected: _filter == NavFilter.changes, onTap: () => setState(() => _filter = NavFilter.changes)),
                        _NavTile(icon: Icons.auto_awesome_outlined, label: 'AI Summary', count: _currentAiFeatures.length + _currentAiBugs.length, selected: _filter == NavFilter.aiSummary, onTap: () => setState(() => _filter = NavFilter.aiSummary)),

                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
                          child: Container(height: 1, color: cs.onSurface.withValues(alpha: 0.08)),
                        ),
                        const _SidebarSectionLabel('Media & Links'),
                        _NavTile(icon: Icons.photo_outlined, label: 'Photos', count: photoCount, selected: _filter == NavFilter.photos, onTap: () => setState(() => _filter = NavFilter.photos)),
                        _NavTile(icon: Icons.videocam_outlined, label: 'Videos', count: videoCount, selected: _filter == NavFilter.videos, onTap: () => setState(() => _filter = NavFilter.videos)),
                        _NavTile(icon: Icons.link_rounded, label: 'Links', count: null, selected: _filter == NavFilter.links, onTap: () => setState(() => _filter = NavFilter.links)),
                        ],
                      ),
                    ),
                  ),
                ),

                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Container(height: 1, color: cs.onSurface.withValues(alpha: 0.08)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(Icons.update_rounded, size: 15, color: cs.onSurface.withValues(alpha: 0.48)),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Last synced',
                              style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: cs.onSurface.withValues(alpha: 0.48)),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _lastSync.isNotEmpty ? _formatLastSync(_lastSync) : 'Not synced yet',
                              style: TextStyle(fontSize: 11.5, height: 1.35, color: cs.onSurface.withValues(alpha: 0.80)),
                              softWrap: true,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // ── Main Content Area ──
          Expanded(
            child: Column(
              children: [
                // Minimal Borderless HeaderBar
                Container(
                  height: 64,
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  color: cs.surfaceContainerLowest,
                  child: Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 40,
                          child: TextField(
                            controller: _searchCtrl,
                            onChanged: (v) => setState(() => _searchQuery = v),
                            decoration: InputDecoration(
                              hintText: 'Search to-dos, senders, tags…',
                              prefixIcon: Icon(Icons.search_rounded, size: 19, color: cs.onSurface.withValues(alpha: 0.55)),
                              contentPadding: EdgeInsets.zero,
                              filled: true,
                              fillColor: cs.surface,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
                              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
                              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: cs.surface,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          _filter == NavFilter.aiSummary
                              ? '${_filteredAiSummaryItems.length} items'
                              : '${items.length} items',
                          style: TextStyle(fontSize: 12, color: cs.onSurface.withValues(alpha: 0.65)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: _highlightKeywords ? 'Highlights: On' : 'Highlights: Off',
                        style: IconButton.styleFrom(
                          backgroundColor: _highlightKeywords ? cs.primary.withValues(alpha: 0.2) : cs.surface,
                          foregroundColor: _highlightKeywords ? cs.primary : cs.onSurface.withValues(alpha: 0.65),
                        ),
                        onPressed: () {
                          final next = !_highlightKeywords;
                          setState(() => _highlightKeywords = next);
                          kPaths.saveHighlightKeywords(next);
                        },
                        icon: Icon(
                          _highlightKeywords ? Icons.border_color_rounded : Icons.border_color_outlined,
                          size: 18,
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          backgroundColor: _batchMode ? cs.primary.withValues(alpha: 0.2) : cs.surface,
                          foregroundColor: _batchMode ? cs.primary : cs.onSurface,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        ),
                        onPressed: () => setState(() {
                          _batchMode = !_batchMode;
                          if (!_batchMode) _selectedIds.clear();
                        }),
                        icon: const Icon(Icons.check_box_outlined, size: 17),
                        label: const Text('Select'),
                      ),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOutCubic,
                        child: (_batchMode && _selectedIds.isNotEmpty)
                            ? Padding(
                                padding: const EdgeInsets.only(left: 8),
                                child: FilledButton.icon(
                                  style: FilledButton.styleFrom(backgroundColor: cs.error, foregroundColor: Colors.white),
                                  onPressed: _busy ? null : () => _confirmDelete(_selectedIds.toList()),
                                  icon: const Icon(Icons.delete_outline_rounded, size: 17),
                                  label: Text('Delete (${_selectedIds.length})'),
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                      const SizedBox(width: 6),
                      IconButton(
                        onPressed: _openSettingsPage,
                        tooltip: 'Settings',
                        style: IconButton.styleFrom(backgroundColor: cs.surface),
                        icon: const Icon(Icons.settings_outlined, size: 20),
                      ),
                    ],
                  ),
                ),

                // Message Cards Feed or AI Summary View
                Expanded(
                  child: _filter == NavFilter.aiSummary
                      ? _buildAiSummaryView(cs)
                      : topLevelItems.isEmpty
                          ? Center(child: Text('No messages match this filter.', style: TextStyle(color: cs.onSurface.withValues(alpha: 0.6))))
                          : Scrollbar(
                              controller: _feedScrollCtrl,
                              interactive: true,
                              child: ListView.builder(
                                controller: _feedScrollCtrl,
                                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                                itemCount: topLevelItems.length,
                                itemBuilder: (ctx, index) {
                                  if (index < _builtMinIndex) _builtMinIndex = index;
                                  if (index > _builtMaxIndex) _builtMaxIndex = index;
                                  return _buildMessageCard(topLevelItems[index], repliesByParent);
                                },
                              ),
                            ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(List<int> ids) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete from Telegram?'),
        content: Text('Delete ${ids.length} message(s) from your Telegram topic?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, 'archive'),
            child: const Text('Delete & Archive Locally'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, 'delete'),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (choice == 'archive') {
      await _deleteMessages(ids, remote: true, archive: true);
    } else if (choice == 'delete') {
      await _deleteMessages(ids, remote: true, archive: false);
    }
  }

  final Map<String, Future<String?>> _videoThumbFutures = {};

  Future<String?> _resolveVideoThumb(String videoPath, String existingThumb) {
    if (existingThumb.isNotEmpty && File(existingThumb).existsSync()) {
      return Future.value(existingThumb);
    }
    if (videoPath.isEmpty || !File(videoPath).existsSync()) {
      return Future.value(null);
    }
    return _videoThumbFutures.putIfAbsent(videoPath, () async {
      final thumbDir = Directory('${kPaths.dataDir}/media/video_thumbs');
      await thumbDir.create(recursive: true);
      final safeName = videoPath.split('/').last.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
      final thumbFile = File('${thumbDir.path}/$safeName.jpg');
      if (await thumbFile.exists() && await thumbFile.length() > 0) {
        return thumbFile.path;
      }
      try {
        var res = await Process.run('ffmpeg', [
          '-y',
          '-ss',
          '00:00:00.5',
          '-i',
          videoPath,
          '-frames:v',
          '1',
          '-vf',
          'scale=640:-2',
          thumbFile.path,
        ]);
        if (res.exitCode != 0 || !await thumbFile.exists() || await thumbFile.length() == 0) {
          res = await Process.run('ffmpeg', [
            '-y',
            '-i',
            videoPath,
            '-frames:v',
            '1',
            '-vf',
            'scale=640:-2',
            thumbFile.path,
          ]);
        }
        if (await thumbFile.exists() && await thumbFile.length() > 0) {
          return thumbFile.path;
        }
      } catch (_) {}
      return null;
    });
  }

  Widget _buildMediaList(List<dynamic> mediaList, {String? copyText, String? copyLabel}) {
    if (mediaList.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        children: mediaList.map((raw) {
          final item = Map<String, dynamic>.from(raw);
          final kind = item['kind'];
          if (kind == 'photo') {
            final path = (item['path'] ?? '').toString();
            final thumb = (item['thumb'] ?? path).toString();
            if (thumb.isEmpty || !File(thumb).existsSync()) return const SizedBox.shrink();
            final fullPath = File(path).existsSync() ? path : thumb;
            return Stack(
              children: [
                GestureDetector(
                  onTap: () => _openLightbox(fullPath, copyText: copyText, copyLabel: copyLabel),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 280, maxWidth: 420),
                      child: Image.file(File(thumb), fit: BoxFit.contain, cacheWidth: 640),
                    ),
                  ),
                ),
                Positioned(
                  top: 6,
                  right: 6,
                  child: Tooltip(
                    message: 'Copy image',
                    child: Material(
                      color: Colors.black.withValues(alpha: 0.62),
                      borderRadius: BorderRadius.circular(8),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => _copyImageToClipboard(fullPath),
                        child: const Padding(
                          padding: EdgeInsets.all(6),
                          child: Icon(Icons.copy_rounded, size: 15, color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          }
          if (kind == 'video') {
            final path = (item['path'] ?? '').toString();
            final thumb = (item['thumb'] ?? '').toString();
            final dur = (item['duration'] ?? '').toString();
            final hasExistingThumb = thumb.isNotEmpty && File(thumb).existsSync();

            Widget buildVideoThumbCard(String? resolvedThumb) {
              return Stack(
                children: [
                  GestureDetector(
                    onTap: path.isNotEmpty
                        ? () => _openVideoPreview(path, copyText: copyText, copyLabel: copyLabel)
                        : null,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          if (resolvedThumb != null && File(resolvedThumb).existsSync())
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 280, maxWidth: 420),
                              child: Image.file(
                                File(resolvedThumb),
                                fit: BoxFit.contain,
                                cacheWidth: 640,
                              ),
                            )
                          else
                            Container(
                              width: 240,
                              height: 150,
                              color: Colors.black.withValues(alpha: 0.78),
                              alignment: Alignment.center,
                              child: const Icon(Icons.videocam_rounded, size: 40, color: Colors.white38),
                            ),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.58),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.play_arrow_rounded, size: 28, color: Colors.white),
                          ),
                          if (dur.isNotEmpty)
                            Positioned(
                              left: 8,
                              bottom: 8,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.72),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  dur,
                                  style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (path.isNotEmpty)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Tooltip(
                        message: 'Copy video',
                        child: Material(
                          color: Colors.black.withValues(alpha: 0.62),
                          borderRadius: BorderRadius.circular(8),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () => _copyFileToClipboard(path, label: 'Video'),
                            child: const Padding(
                              padding: EdgeInsets.all(6),
                              child: Icon(Icons.copy_rounded, size: 15, color: Colors.white),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            }

            if (hasExistingThumb) {
              return buildVideoThumbCard(thumb);
            }
            return FutureBuilder<String?>(
              future: _resolveVideoThumb(path, thumb),
              builder: (context, snapshot) => buildVideoThumbCard(snapshot.data),
            );
          }
          return _buildFileAttachmentChip(item);
        }).toList(),
      ),
    );
  }

  IconData _fileAttachmentIcon(String fileName) {
    final lower = fileName.toLowerCase();
    final dot = lower.lastIndexOf('.');
    final ext = dot != -1 ? lower.substring(dot + 1) : '';
    switch (ext) {
      case 'pdf':
        return Icons.picture_as_pdf_outlined;
      case 'zip':
      case 'tar':
      case 'gz':
      case '7z':
      case 'rar':
      case 'bz2':
      case 'xz':
        return Icons.folder_zip_outlined;
      case 'mp3':
      case 'wav':
      case 'ogg':
      case 'opus':
      case 'flac':
      case 'm4a':
      case 'aac':
        return Icons.audio_file_outlined;
      case 'png':
      case 'jpg':
      case 'jpeg':
      case 'gif':
      case 'webp':
      case 'bmp':
      case 'svg':
        return Icons.image_outlined;
      case 'xls':
      case 'xlsx':
      case 'ods':
      case 'csv':
        return Icons.table_chart_outlined;
      case 'apk':
      case 'deb':
      case 'rpm':
      case 'appimage':
      case 'exe':
      case 'sh':
        return Icons.install_desktop_outlined;
      case 'txt':
      case 'md':
      case 'log':
      case 'json':
      case 'xml':
      case 'yaml':
      case 'yml':
      case 'doc':
      case 'docx':
      case 'odt':
      case 'rtf':
        return Icons.description_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }

  Widget _buildFileAttachmentChip(Map<String, dynamic> item) {
    final cs = Theme.of(context).colorScheme;
    final path = (item['path'] ?? '').toString();
    final rawTitle = (item['title'] ?? '').toString();
    final strippedTitle = rawTitle.replaceFirst(RegExp(r'^tg_\d+_'), '');
    final displayName = strippedTitle.isNotEmpty
        ? strippedTitle
        : (rawTitle.isNotEmpty
            ? rawTitle
            : (path.isNotEmpty ? path.split('/').last : 'Attachment'));
    final size = (item['size'] ?? '').toString();
    final status = (item['status'] ?? '').toString();
    final subtitle = size.isNotEmpty ? size : status;
    final hasFile = path.isNotEmpty && File(path).existsSync();

    return Tooltip(
      message: path.isNotEmpty
          ? (hasFile ? 'Open $displayName' : 'File not found: $displayName')
          : displayName,
      child: Material(
        color: cs.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: path.isNotEmpty ? () => _openExternal(path) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(_fileAttachmentIcon(displayName), size: 18, color: cs.primary),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: cs.onSurface,
                        ),
                      ),
                      if (subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (path.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Icon(Icons.open_in_new_rounded, size: 15, color: cs.onSurfaceVariant),
                  const SizedBox(width: 4),
                  Tooltip(
                    message: 'Copy file',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: () => _copyFileToClipboard(path, label: 'File'),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(Icons.copy_rounded, size: 15, color: cs.onSurfaceVariant),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHighlightedText(String text, ColorScheme cs, {double fontSize = 14, double height = 1.5}) {
    if (!_highlightKeywords) {
      return SelectableText(
        text,
        style: TextStyle(fontSize: fontSize, height: height, color: cs.onSurface),
      );
    }
    final lower = text.toLowerCase();
    final spans = <TextSpan>[];
    int i = 0;

    // Sort longest keywords first to match cleanly
    final allMatches = <({int start, int end, String kind})>[];
    for (final kw in _bugKeywords) {
      int idx = lower.indexOf(kw);
      while (idx != -1) {
        allMatches.add((start: idx, end: idx + kw.length, kind: 'bug'));
        idx = lower.indexOf(kw, idx + kw.length);
      }
    }
    for (final kw in _featureKeywords) {
      int idx = lower.indexOf(kw);
      while (idx != -1) {
        allMatches.add((start: idx, end: idx + kw.length, kind: 'feature'));
        idx = lower.indexOf(kw, idx + kw.length);
      }
    }
    for (final kw in _changeKeywords) {
      int idx = lower.indexOf(kw);
      while (idx != -1) {
        allMatches.add((start: idx, end: idx + kw.length, kind: 'change'));
        idx = lower.indexOf(kw, idx + kw.length);
      }
    }

    allMatches.sort((a, b) => a.start != b.start ? a.start.compareTo(b.start) : b.end.compareTo(a.end));
    final merged = <({int start, int end, String kind})>[];
    for (final m in allMatches) {
      if (merged.isEmpty || m.start >= merged.last.end) {
        merged.add(m);
      }
    }

    for (final m in merged) {
      if (m.start > i) {
        spans.add(TextSpan(text: text.substring(i, m.start)));
      }
      final color = m.kind == 'bug'
          ? cs.error
          : (m.kind == 'change' ? const Color(0xFFE5A50A) : cs.primary);
      spans.add(
        TextSpan(
          text: text.substring(m.start, m.end),
          style: TextStyle(
            backgroundColor: color.withValues(alpha: 0.22),
            color: color,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      i = m.end;
    }
    if (i < text.length) {
      spans.add(TextSpan(text: text.substring(i)));
    }

    return SelectableText.rich(
      TextSpan(children: spans),
      style: TextStyle(fontSize: fontSize, height: height, color: cs.onSurface),
    );
  }

  int? _replyParentId(Map<String, dynamic> m) {
    final raw = m['reply_to'];
    if (raw == null) return null;
    if (raw is int) return raw;
    return int.tryParse(raw.toString().trim());
  }

  ({
    List<Map<String, dynamic>> topLevel,
    Map<int, List<Map<String, dynamic>>> repliesByParent,
    int Function(int id) rootParentOf,
  }) _groupMessagesWithReplies(List<Map<String, dynamic>> items) {
    final visibleIds = <int>{};
    final aliasToPrimary = <int, int>{};
    for (final m in items) {
      final primaryId = m['id'];
      if (primaryId is! int) continue;
      visibleIds.add(primaryId);
      for (final gid in _messageGroupIds(m)) {
        aliasToPrimary[gid] = primaryId;
      }
    }
    final parentOf = <int, int>{};
    final repliesByParent = <int, List<Map<String, dynamic>>>{};

    for (final m in items) {
      final id = m['id'];
      if (id is! int) continue;
      final rawPid = _replyParentId(m);
      final pid = rawPid != null ? (aliasToPrimary[rawPid] ?? rawPid) : null;
      if (pid == null || pid == id || !visibleIds.contains(pid)) continue;

      // Guard against cyclic reply_to chains.
      var cur = pid;
      var cyclic = false;
      for (var steps = 0; steps < visibleIds.length; steps++) {
        final next = parentOf[cur];
        if (next == null) break;
        if (next == id) {
          cyclic = true;
          break;
        }
        cur = next;
      }
      if (cyclic) continue;

      parentOf[id] = pid;
      repliesByParent.putIfAbsent(pid, () => []).add(m);
    }

    for (final list in repliesByParent.values) {
      list.sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));
    }

    final topLevel = items.where((m) => !parentOf.containsKey(m['id'])).toList();

    int rootParentOf(int id) {
      var cur = aliasToPrimary[id] ?? id;
      for (var steps = 0; steps < visibleIds.length; steps++) {
        final next = parentOf[cur];
        if (next == null) break;
        cur = next;
      }
      return cur;
    }

    return (
      topLevel: topLevel,
      repliesByParent: repliesByParent,
      rootParentOf: rootParentOf,
    );
  }

  void _toggleMessageSelection(int id) {
    setState(() {
      if (!_selectedIds.add(id)) {
        _selectedIds.remove(id);
      }
    });
  }

  Widget _buildAnimatedSelectCheckbox(int id, {bool compact = false}) {
    final checkbox = Checkbox(
      value: _selectedIds.contains(id),
      onChanged: (_) => _toggleMessageSelection(id),
    );
    final content = compact
        ? Padding(
            padding: const EdgeInsets.only(right: 6),
            child: SizedBox(width: 24, height: 24, child: checkbox),
          )
        : Padding(
            padding: const EdgeInsets.only(right: 4, top: 6),
            child: checkbox,
          );

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: _batchMode ? 1.0 : 0.0),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: content,
      builder: (context, value, child) {
        if (value == 0) return const SizedBox.shrink();
        return IgnorePointer(
          ignoring: !_batchMode,
          child: ClipRect(
            child: Align(
              alignment: Alignment.centerLeft,
              widthFactor: value,
              child: Opacity(
                opacity: value.clamp(0.0, 1.0),
                child: Transform.scale(
                  scale: 0.8 + 0.2 * value,
                  child: child,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildMessageContent(Map<String, dynamic> m, {required bool isReply}) {
    final cs = Theme.of(context).colorScheme;
    final id = m['id'] as int;
    final meta = Map<String, dynamic>.from(_localMeta[id.toString()] ?? {});
    final pinned = meta['pinned'] == true;
    final tags = _effectiveTags(m);
    final fwd = m['forwarded'] as Map<String, dynamic>?;
    final text = (m['plain_text'] ?? '').toString();
    final reactions = List<Map<String, dynamic>>.from(m['reactions'] ?? []);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (isReply) _buildAnimatedSelectCheckbox(id, compact: true),
            if (isReply)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Icon(Icons.reply_rounded, size: 15, color: cs.primary),
              ),
            Text(
              '${m['from_name'] ?? 'Unknown'}',
              style: TextStyle(fontWeight: FontWeight.w700, color: cs.primary, fontSize: isReply ? 13 : 13.5),
            ),
            const SizedBox(width: 8),
            SelectableText('#$id', style: TextStyle(fontSize: 11.5, color: cs.onSurface.withValues(alpha: 0.55))),
            const SizedBox(width: 2),
            IconButton(
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              icon: Icon(Icons.copy_rounded, size: 13, color: cs.onSurface.withValues(alpha: 0.45)),
              onPressed: () => _copyToClipboard('#$id'),
              tooltip: 'Copy #$id',
            ),
            const Spacer(),
            ...tags.map((t) => Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(color: cs.primary.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(20)),
                    child: Text(t, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: cs.primary)),
                  ),
                )),
            if (_filter != NavFilter.archived) ...[
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined, size: 17, color: pinned ? cs.primary : cs.onSurface.withValues(alpha: 0.50)),
                onPressed: () => _togglePin(id),
                tooltip: 'Pin',
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.label_outline_rounded, size: 17, color: cs.onSurface.withValues(alpha: 0.50)),
                onPressed: () => _showTagDialog(m),
                tooltip: 'Tag (Bugs / Features / Changes)',
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.delete_outline_rounded, size: 17, color: cs.error.withValues(alpha: 0.85)),
                onPressed: () => _confirmDelete(_messageGroupIds(m)),
                tooltip: 'Delete from Telegram',
              ),
            ],
          ],
        ),
        if (fwd != null)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.only(left: 10),
            decoration: BoxDecoration(border: Border(left: BorderSide(color: cs.primary, width: 3))),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Forwarded from ${fwd['from_name']}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: cs.primary)),
                _buildMediaList(
                  List<dynamic>.from(fwd['media'] ?? []),
                  copyText: _formatMsgCopy(id, fwd['plain_text']?.toString()),
                  copyLabel: '#$id',
                ),
                if ((fwd['plain_text'] ?? '').toString().isNotEmpty)
                  _buildHighlightedText(fwd['plain_text'].toString(), cs, fontSize: 13.5, height: 1.45),
              ],
            ),
          ),
        _buildMediaList(
          List<dynamic>.from(m['media'] ?? []),
          copyText: _formatMsgCopy(id, text),
          copyLabel: '#$id',
        ),
        if (text.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: _buildHighlightedText(text, cs),
          ),
        const SizedBox(height: 8),
        Row(
          children: [
            ...reactions.map((r) => Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(20)),
                    child: Text('${r['emoji']} ${r['count']}', style: const TextStyle(fontSize: 12)),
                  ),
                )),
            const Spacer(),
            Text(
              _formatMessageDateTime(m),
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 11, height: 1.35, color: cs.onSurface.withValues(alpha: 0.55)),
            ),
          ],
        ),
      ],
    );
  }

  List<Widget> _buildNestedReplies(
    int parentId,
    Map<int, List<Map<String, dynamic>>> repliesByParent, {
    int depth = 0,
  }) {
    if (depth >= 4) return const [];
    final replies = repliesByParent[parentId];
    if (replies == null || replies.isEmpty) return const [];
    final cs = Theme.of(context).colorScheme;

    return [
      for (var i = 0; i < replies.length; i++)
        Builder(builder: (context) {
          final reply = replies[i];
          final replyId = reply['id'] as int;
          final isHighlighted = _messageGroupIds(reply).contains(_highlightedMessageId);
          final isSelected = _batchMode && _selectedIds.contains(replyId);
          final hasNextSibling = i < replies.length - 1;
          final childReplies = _buildNestedReplies(replyId, repliesByParent, depth: depth + 1);

          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 26,
                  child: CustomPaint(
                    painter: _ReplyConnectorPainter(
                      color: cs.primary.withValues(alpha: 0.75),
                      hasNextSibling: hasNextSibling,
                    ),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: MouseRegion(
                      cursor: _batchMode ? SystemMouseCursors.click : MouseCursor.defer,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _batchMode ? () => _toggleMessageSelection(replyId) : null,
                        child: Container(
                          key: isHighlighted ? _highlightedCardKey : null,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: isHighlighted
                                ? Color.alphaBlend(cs.primary.withValues(alpha: 0.24), cs.surface)
                                : isSelected
                                    ? Color.alphaBlend(cs.primary.withValues(alpha: 0.18), cs.surface)
                                    : cs.primary.withValues(alpha: 0.11),
                            borderRadius: BorderRadius.circular(14),
                            border: isHighlighted
                                ? Border.all(color: cs.primary, width: 2)
                                : isSelected
                                    ? Border.all(color: cs.primary, width: 1.5)
                                    : null,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              AbsorbPointer(
                                absorbing: _batchMode,
                                child: _buildMessageContent(reply, isReply: true),
                              ),
                              ...childReplies,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }),
    ];
  }

  Widget _buildMessageCard(Map<String, dynamic> m, Map<int, List<Map<String, dynamic>>> repliesByParent) {
    final cs = Theme.of(context).colorScheme;
    final id = m['id'] as int;
    final isHighlighted = _messageGroupIds(m).contains(_highlightedMessageId);
    final isSelected = _batchMode && _selectedIds.contains(id);
    final nestedReplies = _buildNestedReplies(id, repliesByParent);

    return Padding(
      key: isHighlighted ? _highlightedCardKey : null,
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildAnimatedSelectCheckbox(id),
          Expanded(
            child: MouseRegion(
              cursor: _batchMode ? SystemMouseCursors.click : MouseCursor.defer,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _batchMode ? () => _toggleMessageSelection(id) : null,
                child: Card(
                  shape: isHighlighted
                      ? RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                          side: BorderSide(color: cs.primary, width: 2),
                        )
                      : isSelected
                          ? RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                              side: BorderSide(color: cs.primary, width: 1.5),
                            )
                          : null,
                  color: isHighlighted
                      ? Color.alphaBlend(cs.primary.withValues(alpha: 0.16), cs.surface)
                      : isSelected
                          ? Color.alphaBlend(cs.primary.withValues(alpha: 0.10), cs.surface)
                          : cs.surface,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AbsorbPointer(
                          absorbing: _batchMode,
                          child: _buildMessageContent(m, isReply: false),
                        ),
                        ...nestedReplies,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static const List<_AiSummaryItem> _aiFeaturesSummary = [
    _AiSummaryItem(
      title: 'Global Alerts Text Across All Apps',
      summary: '• Implement consistent alerts text across all the apps.',
      ids: ['#3366'],
    ),
    _AiSummaryItem(
      title: 'Auto Redial Popup & Call Screen Button',
      summary: '• When a call is not answered or is hung up by the other person, show a popup to Auto Redial (if the Auto Redial option is enabled in settings).\n• Add a dedicated Auto Redial button directly on the call screen.',
      ids: ['#4100', '#6581', '#9032'],
    ),
    _AiSummaryItem(
      title: 'Call Recording Logs in Contact Info & Player Share Button',
      summary: '• Add call recording logs inside Contact Info below the Social section, implemented similarly to Recent Activity.\n• Match the container design exactly to how the call recording logs container looks.\n• Tapping a log item should open the call recording player.\n• In the call recording player, add a Share button above the call recording info container.',
      ids: ['#5151'],
    ),
    _AiSummaryItem(
      title: 'Multi-Account Contact Save & Copy',
      summary: '• Add the ability to save a contact to multiple Gmail/account sources at once using checkboxes when saving (e.g., saving to your own Gmail along with parents\' Gmail).\n• Add the ability to copy a contact to other Gmail/account sources (currently only moving exists).',
      ids: ['#5423'],
    ),
    _AiSummaryItem(
      title: 'SMS-Based Find My Device',
      summary: '• Add a Find My Device feature triggered by incoming SMS (similar to MacroDroid).\n• When the trigger SMS is received: switch the device to DND, call the person back, turn the screen off (using fake power-off app source code), and share the location via SMS.\n• Support ringing the phone using a ring command sent through SMS.\n• Reference implementation: https://f-droid.org/en/packages/de.nulide.findmydevice/',
      ids: ['#5463'],
    ),
    _AiSummaryItem(
      title: 'Flash Response',
      summary: '• Add a Flash Response feature with both blink and steady modes.\n• Include brightness adjustments for supported devices.\n• Use Flash Dim source code as reference.',
      ids: ['#5782'],
    ),
    _AiSummaryItem(
      title: 'Fake Call ("Your Phone Is About to Explode" & Audio)',
      summary: '• Add a "Your phone is about to explode" fake call preset with options: Call 100, 911, Power off, and Use Shizuku to fix this problem.\n• Add audio playback support to fake calls.',
      ids: ['#5928', '#11031'],
    ),
    _AiSummaryItem(
      title: 'Auto-Dismiss "Recording Saved" Notification',
      summary: '• Keep showing the "Recording saved" notification after a call ends so unwanted recordings (e.g., customer care calls) can still be deleted directly from the notification.\n• Automatically dismiss the notification after 30 seconds or 1 minute if the user does not interact with it.',
      ids: ['#6699'],
    ),
    _AiSummaryItem(
      title: 'Contact PFP Call Background, Custom Backgrounds, Opacity & Blur',
      summary: '• Add an option in Call Background settings to show the contact\'s profile picture (PFP) as the incoming/in-call background (if PFP is unavailable, fall back/repeat showing the existing background feature).\n• Allow customizing the call background further (beyond just image or wallpaper).\n• Add an option to control wallpaper opacity.\n• Add a "Wallpaper + blur" option with customizable blur amount.',
      ids: ['#7822', '#9687', '#14557', '#14733'],
    ),
    _AiSummaryItem(
      title: 'Rich Notes (Attachments, Markdown, Numbered Lists, Fullscreen, Call Reminders)',
      summary: '• Add an option to attach files, photos, and videos in the Notes section.\n• Support Markdown formatting in Notes.\n• Support automatic numbered lists (1, 2, 3, ...) on every line like text editors.\n• Add an expand-to-fullscreen button in the ongoing call notes window and in the floating popup.\n• Add a fullscreen and notification reminder to call a person, integrated with Notes and Ringtone Manager.',
      ids: ['#8986', '#11604', '#11607'],
    ),
    _AiSummaryItem(
      title: 'Referenced Missing Features in Ever Dialer',
      summary: '• Referenced Telegram posts for missing features in Ever Dialer:\n  - https://t.me/EverlastingAndroidTweak/4/5410\n  - https://t.me/EverlastingAndroidTweak/4/5156\n  - https://t.me/EverlastingAndroidTweak/2717/4100 (Auto Redial)',
      ids: ['#9031', '#9032'],
    ),
    _AiSummaryItem(
      title: 'Animated & Useful App Icons (Ever Dialer & Ever SMS)',
      summary: '• Add animated and useful app icons for both Ever Dialer and Ever SMS.\n• Include many variants for each and every icon.',
      ids: ['#9701', '#13339'],
    ),
    _AiSummaryItem(
      title: 'Keep Notification-Answered Calls in Fullscreen',
      summary: '• Keep the bubble-answer feature for normal calls so they stay in bubble form instead of fullscreen.\n• When a call arrives via a notification and the user taps the notification to enter fullscreen, answering the call must keep it in fullscreen instead of shrinking back to a bubble.',
      ids: ['#10144'],
    ),
    _AiSummaryItem(
      title: 'Docs, Feature Banner, Custom Updater, PC Call Screens & Silent Incoming Notification',
      summary: '• Update the README and About HTML of Ever Dialer, and add the mobile version link in both the README and Settings > About.\n• In the mobile app\'s Settings screen, add a top banner about this new feature with a cross (×) button to close it.\n• Add an updater with a custom install script.\n• Add incoming call and ongoing call screens in the PC version.\n• Make the incoming call notification work in silent mode.',
      ids: ['#10192'],
    ),
    _AiSummaryItem(
      title: 'Whisper Mobile Offline Transcription & Transliteration',
      summary: '• Modify existing project https://github.com/hrushik98/whisper-mobile while preserving the Android app, Jetpack Compose UI, Material 3 design, and Whisper.cpp integration (do not rebuild from scratch).\n• Add audio-file import supporting MP3, M4A, and WAV, decoded into Whisper\'s format (16 kHz mono PCM).\n• Support multilingual transcription for Tamil, Hindi, and English.\n• Add an AI Model Manager screen to download the main Whisper multilingual model inside the app, showing model name, language support, download size, download progress, and status.\n• Provide pause/resume (if supported), cancellation, retry, deletion, and switching between downloaded models.\n• Download models only from verified official sources, validate downloaded files, handle network failures safely, check storage space, and store models in app-private storage (never bundle large models inside the APK).\n• Build the model downloader as a reusable component with proper lifecycle handling.\n• Convert Tamil and Hindi transcriptions into English (Roman) letters without translating meaning using an offline transliteration engine; keep English text unchanged.\n• Perform transcription and transliteration entirely on-device without internet once the model is downloaded.\n• Keep the existing modern UI and add progress indicators, error handling, copy, and share options.\n• Inspect the repository and existing native APIs first, make minimal compatible changes without inventing APIs/dependencies/URLs, build/test the debug APK, and report changed files, model URLs, storage paths, build commands, and any unimplemented/untested features.',
      ids: ['#10576'],
    ),
    _AiSummaryItem(
      title: 'Pill Nav Bar Height, Floating Card UI, Material Expressive & Scroll Animations',
      summary: '• Add an option to increase the height/thickness of the pill-style navigation bar.\n• Place flat bottom buttons inside a rounded, semi-transparent floating card for a cleaner, futuristic look.\n• Use the attached reference (#13942) as a base to add a new UI style called Material Expressive.\n• Add vertical pill bar scroll transition animations with a few different animation types.',
      ids: ['#11042', '#13666', '#13942', '#15248'],
    ),
    _AiSummaryItem(
      title: 'Customizable In-Call Menu & Speaker Placement',
      summary: '• Make the in-call action menu customizable so users can edit it and place the Speaker option in place of Notes or reorder actions.',
      ids: ['#11315', '#11316'],
    ),
    _AiSummaryItem(
      title: 'VIP / Favorite Contacts Bypass Silent & DND',
      summary: '• Implement an option to allow calls from designated VIP or Favorite contacts to bypass Silent and Do Not Disturb (DND) modes so important calls are not missed.',
      ids: ['#11659'],
    ),
    _AiSummaryItem(
      title: 'SMS Filtering, SIM Labels, Privacy Popups, Short-Recording Auto-Delete & Localization',
      summary: '• Add transactions and spam detection using generic keywords first, then manual implementation if needed.\n• Add an SMS blocking filter based on message content (regex).\n• Show SIM labels in messages (regional notifications from the same source sometimes arrive on different SIMs).\n• Optional auto-deletion of call recordings shorter than 5 seconds.\n• Always display SMS pop-up notifications in a collapsed state to protect against sudden leakage of authorization/OTP codes.\n• Increase the speed of screen switching animations.\n• Add a second language to the dialpad.\n• Add Russian localization.',
      ids: ['#11663', '#11672'],
    ),
    _AiSummaryItem(
      title: 'Rename/Export Recordings, SQLite Index & Contact "Recorded Calls" Section',
      summary: '• Allow renaming call recordings so they are easier to find and remember instead of only showing contact name or number.\n• Add the ability to select and export/save in-app recordings to device storage.\n• Add a local SQLite/Room index (with background/manual scan) and caching so huge archives (21,000+ recordings / 9 GB+) load instantly without lagging call-log play icons.\n• Add a "Recorded calls" section on the contact/number details page that pulls all recordings matching that number/contact straight from the selected folder regardless of the system call log (inspired by MIUI\'s native dialer).',
      ids: ['#11792', '#15066', '#15113', '#15238'],
    ),
    _AiSummaryItem(
      title: 'SMS Notification Topics, Custom Backgrounds & Settings Styling',
      summary: '• Add SMS notification topics.\n• Add more custom backgrounds across the app.\n• In Settings, make the back button and heading pills use pure white or pure black in their container and add shadows.\n• Make contact names and phone numbers larger in both the SMS section and call recorder logs.',
      ids: ['#12731', '#12757', '#12776', '#14840'],
    ),
    _AiSummaryItem(
      title: 'Call Answer Styles & Drawing-Based Answer/Decline',
      summary: '• Add new call answer styles.\n• Add a drawing-based answer and decline style.',
      ids: ['#13076', '#14127'],
    ),
    _AiSummaryItem(
      title: 'Ever Notif Shade (Forked from Spectra)',
      summary: '• Fork Spectra and create a new app called Ever Notif Shade.\n• Use System UI Tuner code to show the full app list in the notification panel.\n• Add lockscreen support.\n• Add widgets, including original Android widgets.\n• Include volume styles and a power menu.',
      ids: ['#13098'],
    ),
    _AiSummaryItem(
      title: 'SMS Emoji Reactions, Media Sending, Voicemail, Bubble Styles & Floating Close',
      summary: '• Integrate emoji reactions directly on messages (fork/reference Quik SMS: https://github.com/quik-sms/quik).\n• Add the ability to send files, pictures, and audio/sounds in SMS (available in Quik SMS).\n• Integrate voicemail from AukDialer 0.9.4-alpha: https://github.com/Victor-root/AukDialer/releases/tag/0.9.4-alpha\n• Allow choosing chat bubble styles in SMS/message discussions.\n• Add a quick way to remove the SMS floating bubble (either a close button on the bubble or a drag-to-× target when dragging, instead of opening and closing the fullscreen app).\n• Add a resend button when an SMS fails to send so users don\'t have to copy, paste, and resend manually.',
      ids: ['#13336', '#13339', '#13403', '#13857'],
    ),
    _AiSummaryItem(
      title: 'Automatic Audio Routing to Answered Device (Bluetooth / Car)',
      summary: '• Automatically route call audio to whichever device answered the call: if answered with Bluetooth/car, audio plays on Bluetooth/car; if answered on the phone, audio plays on the phone (referencing AukDialer).\n• Support selective Bluetooth speaker routing.',
      ids: ['#14014', '#14015', '#14016', '#14021'],
    ),
    _AiSummaryItem(
      title: 'Simplified Transaction, OTP & Notification Organizer',
      summary: '• Make transaction notifications simplified like SMS Organizer, clearly showing the amount, bank account, and merchant name.\n• Make OTP notifications simplified, easy to read, and include a direct Share to WhatsApp action.\n• Reference implementation: https://github.com/itsluminous/ClearSMS',
      ids: ['#14082', '#14083', '#14084', '#14851'],
    ),
    _AiSummaryItem(
      title: 'Letter-Based Contact Avatar Colors & Styles',
      summary: '• Give each contact avatar a distinct color based on the first letter of their name instead of sharing the same pink or green.\n• Include style options:\n  - Tonal avatars: dark tinted circle with a lighter letter in the same hue (e.g., deep teal with soft mint)\n  - Muted palette: desaturated tones (dusty blue, sage, mauve, slate) assigned by letter\n  - Dynamic color: colors derived from the user\'s Material You wallpaper accent\n  - Soft gradients: subtle two-tone gradient instead of a flat fill\n  - Settings toggle: Vivid / Muted / Single color.',
      ids: ['#14407'],
    ),
    _AiSummaryItem(
      title: 'Roundness & Icon Shape Adaptation for Popups & Floating Menu',
      summary: '• Adapt the missed call popup and ongoing call popup UI to follow the app\'s roundness settings.\n• Make the icon shape and size feature work with the floating menu as well.',
      ids: ['#14390', '#14416'],
    ),
    _AiSummaryItem(
      title: 'Auto Backup UI & Play Store Haptics Test',
      summary: '• Update the Auto Backup UI.\n• Prepare a test version update for Ever Haptics Play Store public release.',
      ids: ['#14622', '#14776'],
    ),
    _AiSummaryItem(
      title: 'A–Z Linear Navigation & Golden Ratio Results',
      summary: '• When navigating by tapping A–Z, finger motion should be linear without needing to change direction.\n• Highlight only the numbers/names matching the tapped letters and blur out others.\n• Display the matching numbers following the golden ratio style.',
      ids: ['#15302'],
    ),
    _AiSummaryItem(
      title: 'Visual & App UI References (Logos, Rivo Dialer & Screenshots)',
      summary: '• Visual/UI reference attachments from chat:\n  - #5039, #5150 ("Is it possible to add this"), #11274, #11857 ("Like this"), #12730, #14575, #14661, #14961, #15272\n  - #11448: Reference from another app called Rivo Dialer\n  - #14076, #14081: "Add logos like these"',
      ids: ['#5039', '#5150', '#11274', '#11448', '#11857', '#12730', '#14076', '#14081', '#14575', '#14661', '#14961', '#15272'],
    ),
  ];

  static const List<_AiSummaryItem> _aiBugsSummary = [
    _AiSummaryItem(
      title: 'Outgoing Call Silent / No Audio After First Call',
      summary: '• Outgoing calls connect and the other person can answer, but there is no audio either way (neither side can hear or talk).\n• Incoming calls work fine.\n• Swiping EverDialer away from Recents and reopening it makes the very first outgoing call work, then every subsequent outgoing call has no audio again until EverDialer is closed from Recents and reopened.',
      ids: ['#13791', '#14990', '#15032'],
    ),
    _AiSummaryItem(
      title: 'Wireless Headset Speaker Stays On',
      summary: '• When a device is connected to a wireless headset, the phone speaker does not turn off.',
      ids: ['#7784'],
    ),
    _AiSummaryItem(
      title: 'Android Auto Sound Routed to Phone Instead of Car',
      summary: '• When driving with Android Auto and answering a call via the car, audio routes to the phone instead of the car, forcing the driver to manually tap Bluetooth audio while driving.',
      ids: ['#14015'],
    ),
    _AiSummaryItem(
      title: 'White / Blank Screen After Call Ends',
      summary: '• After every call ends, the screen turns completely white for a few seconds before returning to the previous screen.\n• Fix the transition so Ever Dialer returns smoothly and immediately with no white/blank screen.',
      ids: ['#9585'],
    ),
    _AiSummaryItem(
      title: 'Extra Beep/Buzz Before Ringtone on Incoming Call',
      summary: '• When an incoming call arrives, Ever Dialer plays 1–2 short beep/buzz sounds before the user\'s selected default ringtone starts.\n• Remove this extra app-generated beep/sound so only the user\'s selected ringtone plays.',
      ids: ['#9586'],
    ),
    _AiSummaryItem(
      title: 'Lag Returning from ECR & 10s Post-Call Lag',
      summary: '• Slight lag when navigating back from ECR to the Settings page.\n• After a call ends, the app becomes laggy for ~10 seconds before becoming smooth again.',
      ids: ['#7565', '#14427'],
    ),
    _AiSummaryItem(
      title: 'Slow Initial Launch, Delayed Call Screen & Missing Android 10/11 Options',
      summary: '• Ever Dialer takes a long time on initial opening every time.\n• Delays displaying incoming and outgoing call screens.\n• Some settings options are missing on Android 10 (#15148) and Android 11 (#14173, #14174).',
      ids: ['#14173', '#14174', '#15148'],
    ),
    _AiSummaryItem(
      title: 'Crash When Deleting an SMS Conversation',
      summary: '• App crashes or returns to the home screen when deleting a conversation.',
      ids: ['#9429'],
    ),
    _AiSummaryItem(
      title: 'Crash on Ring Haptics Settings',
      summary: '• Any settings related to Ring Haptics cause the app to crash.',
      ids: ['#11413'],
    ),
    _AiSummaryItem(
      title: 'Speaker Action Button Freezes UI',
      summary: '• Tapping the speaker action button to turn it on causes the button to freeze/get stuck and makes the UI unresponsive for a moment.',
      ids: ['#11839', '#11840'],
    ),
    _AiSummaryItem(
      title: 'SMS Notification Not Cleared After Opening',
      summary: '• SMS notifications remain in the notification shade even after the SMS message is opened.',
      ids: ['#11079'],
    ),
    _AiSummaryItem(
      title: 'Missed Call Notifications Missing & Stuck Launcher Badge',
      summary: '• Missed call notifications are not arriving (#11341, #11342).\n• Launcher badge shows 2 missed calls and 2 messages even when there are zero missed calls; after reading the 2 unread messages, the unread message badge clears, but the missed call badge (2) stays stuck (#14761, #14762).',
      ids: ['#11341', '#11342', '#14761', '#14762'],
    ),
    _AiSummaryItem(
      title: 'Missed Call Popup Shows When Toggle Is Off & Wrong Colors',
      summary: '• Missed call popup still appears even when the toggle is turned off in settings (#15331).\n• Fix the missed call popup colors (#14390).',
      ids: ['#14390', '#15331'],
    ),
    _AiSummaryItem(
      title: 'SMS Privacy Leak on Lock Screen',
      summary: '• Full SMS content is visible on the lock screen with no setting to hide it; everyone can read incoming messages on the lock screen.',
      ids: ['#13339'],
    ),
    _AiSummaryItem(
      title: 'Auto Redial & Fake Call Bugs',
      summary: '• Fix auto redial issues (#10123 referencing 1/10075, and #14337 referencing 2717/6581).\n• Fix fake call bugs (#11031).',
      ids: ['#10123', '#11031', '#14337'],
    ),
    _AiSummaryItem(
      title: 'SMS Chat Appearance Wallpaper & Screen Fixes',
      summary: '• Fix the wallpaper option in SMS chat appearance settings (#12731).\n• Fix the UI/screen bugs shown in the attached screenshots (#12755, #12756).',
      ids: ['#12731', '#12755', '#12756'],
    ),
    _AiSummaryItem(
      title: 'Random Icon Shapes Not Applying in Settings',
      summary: '• Random shapes for icons in settings are not applying (while incoming/outgoing background settings are applying).',
      ids: ['#14055'],
    ),
    _AiSummaryItem(
      title: 'Wasted Space Under Reduced Contact Avatar',
      summary: '• Reducing contact avatar size leaves too much empty wasted space at the top instead of adjusting and shifting the content underneath upward.',
      ids: ['#11201'],
    ),
    _AiSummaryItem(
      title: 'Confusing Call & Back-to-Call Icon Colors',
      summary: '• Call icon appears red instead of blue (check if due to dynamic effect, otherwise make it blue so it isn\'t confusing, #9687).\n• During an outgoing call, the "back to call" icon looks exactly like the hangup icon and needs a slight color and design change (#9688).',
      ids: ['#9687', '#9688'],
    ),
    _AiSummaryItem(
      title: 'RTL Dialpad, Reversed Sentences & Pull Direction',
      summary: '• In-call dialpad in the middle of a call is not reversed for Arabic (#13176).\n• Sentences appear reversed/opposite (#13196, #13197, #13231), and the same issue also happens in English (#9798).\n• Pull buttons move in the opposite direction (#13225, #13232).',
      ids: ['#9798', '#13176', '#13196', '#13197', '#13225', '#13231', '#13232'],
    ),
    _AiSummaryItem(
      title: 'T9 Search Limited to 3 Contacts',
      summary: '• T9 search only displays the first 3 matching contacts instead of all matches (e.g., if 8 contacts are named Santosh, only the first 3 appear).',
      ids: ['#14010'],
    ),
    _AiSummaryItem(
      title: 'Voicemail Bug (Reference AukDialer 0.9.5-alpha)',
      summary: '• Fix the voicemail handling bug using AukDialer 0.9.5-alpha as reference: https://github.com/Victor-root/AukDialer/releases/tag/0.9.5-alpha',
      ids: ['#13717'],
    ),
    _AiSummaryItem(
      title: '"Recording Saved" Notification Click Broken & Filename Issue',
      summary: '• Clicking on the "Recording saved" notification does nothing in the latest beta.\n• Incoming call recording actual filename issue remains unresolved.',
      ids: ['#14598'],
    ),
    _AiSummaryItem(
      title: '"Record Only When Call Answered" Toggle Broken',
      summary: '• The "Record only when call answered" toggle no longer works.',
      ids: ['#15071'],
    ),
    _AiSummaryItem(
      title: 'Fingerprint Prompt Asked on Exit of Call Recordings',
      summary: '• When locking call recordings with fingerprint authentication, it asks for fingerprint upon entry and again upon exit; it should only ask upon entry, not on exit.',
      ids: ['#14811'],
    ),
    _AiSummaryItem(
      title: 'Slow Loading & Incomplete Search for 21,000+ Recordings',
      summary: '• On-demand folder scanning slows down large recording archives (21,000+ files / 9 GB+) and causes play icons in call logs to lag or fail to load.\n• Searching by number returns incomplete results (e.g., showing only 4–5 out of 27 recordings for a contact) even when all files follow the exact filename template.',
      ids: ['#15066', '#15238'],
    ),
    _AiSummaryItem(
      title: 'Stranger Mode Enabled by Default',
      summary: '• Stranger mode is enabled by default even when the user never turned it on in settings; it should be turned off by default.',
      ids: ['#14701'],
    ),
    _AiSummaryItem(
      title: 'Bug Explanation Video',
      summary: '• Attached small video explaining the bug.',
      ids: ['#14231'],
    ),
  ];

  Map<int, Map<String, dynamic>> _buildMsgById() => <int, Map<String, dynamic>>{
        for (final m in _archived)
          if (m['id'] is int) m['id'] as int: m,
        for (final m in _messages)
          if (m['id'] is int) m['id'] as int: m,
      };

  DateTime? _parseDateTimeString(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final match = RegExp(r'(\d{2})\.(\d{2})\.(\d{4})\s+(\d{2}):(\d{2})(?::(\d{2}))?').firstMatch(trimmed);
    if (match == null) return null;
    return DateTime(
      int.parse(match.group(3)!),
      int.parse(match.group(2)!),
      int.parse(match.group(1)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
      int.tryParse(match.group(6) ?? '') ?? 0,
    );
  }

  static const List<String> _monthNames = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  String _formatDateTime(DateTime dt) {
    final day = dt.day.toString().padLeft(2, '0');
    final month = _monthNames[dt.month - 1];
    final period = dt.hour >= 12 ? 'PM' : 'AM';
    final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final minute = dt.minute.toString().padLeft(2, '0');
    return '$day $month ${dt.year}\n$hour12:$minute $period';
  }

  String _formatMessageDateTime(Map<String, dynamic> m) {
    final dt = _parseMessageDateTime(m);
    if (dt == null) {
      return (m['full_date'] ?? m['time'] ?? '').toString();
    }
    return _formatDateTime(dt);
  }

  String _formatLastSync(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';

    final numericDt = _parseDateTimeString(trimmed);
    if (numericDt != null) return _formatDateTime(numericDt);

    // Parse "31 Dec 2026, 13:42:33" or "31 December 2026\n1:42 PM"
    final textMatch = RegExp(
      r'^(\d{1,2})\s+([A-Za-z]+)\s+(\d{4})[,\s]+(\d{1,2}):(\d{2})(?::(\d{2}))?(?:\s*(AM|PM))?$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (textMatch != null) {
      final day = int.parse(textMatch.group(1)!);
      final monthToken = textMatch.group(2)!.toLowerCase();
      final monthIdx = _monthNames.indexWhere((m) => m.toLowerCase().startsWith(monthToken.substring(0, math.min(3, monthToken.length))));
      if (monthIdx != -1) {
        final year = int.parse(textMatch.group(3)!);
        var hour = int.parse(textMatch.group(4)!);
        final minute = int.parse(textMatch.group(5)!);
        final second = int.tryParse(textMatch.group(6) ?? '') ?? 0;
        final ampm = textMatch.group(7)?.toUpperCase();
        if (ampm == 'PM' && hour < 12) hour += 12;
        if (ampm == 'AM' && hour == 12) hour = 0;
        return _formatDateTime(DateTime(year, monthIdx + 1, day, hour, minute, second));
      }
    }
    return trimmed;
  }

  DateTime? _parseMessageDateTime(Map<String, dynamic> m) =>
      _parseDateTimeString((m['full_date'] ?? '').toString());

  int _maxAiItemMessageId(_AiSummaryItem item) {
    var maxId = 0;
    for (final rawId in item.ids) {
      final parsed = int.tryParse(rawId.replaceFirst('#', '').trim()) ?? 0;
      if (parsed > maxId) maxId = parsed;
    }
    return maxId;
  }

  Map<String, dynamic>? _latestMessageForAiItem(_AiSummaryItem item, Map<int, Map<String, dynamic>> msgById) {
    Map<String, dynamic>? latest;
    DateTime? latestDate;
    var latestId = -1;

    for (final rawId in item.ids) {
      final id = int.tryParse(rawId.replaceFirst('#', '').trim());
      if (id == null) continue;
      final m = msgById[id];
      if (m == null) continue;

      final dt = _parseMessageDateTime(m);
      if (latest == null) {
        latest = m;
        latestDate = dt;
        latestId = id;
        continue;
      }

      if (dt != null && latestDate != null) {
        final cmp = dt.compareTo(latestDate);
        if (cmp > 0 || (cmp == 0 && id > latestId)) {
          latest = m;
          latestDate = dt;
          latestId = id;
        }
      } else if (dt != null && latestDate == null) {
        latest = m;
        latestDate = dt;
        latestId = id;
      } else if (dt == null && latestDate == null && id > latestId) {
        latest = m;
        latestId = id;
      }
    }
    return latest;
  }

  int _compareAiSummaryItems(_AiSummaryItem a, _AiSummaryItem b, Map<int, Map<String, dynamic>> msgById) {
    final latestA = _latestMessageForAiItem(a, msgById);
    final latestB = _latestMessageForAiItem(b, msgById);
    final dateA = latestA != null ? _parseMessageDateTime(latestA) : null;
    final dateB = latestB != null ? _parseMessageDateTime(latestB) : null;
    if (dateA != null && dateB != null) {
      final cmp = dateB.compareTo(dateA);
      if (cmp != 0) return cmp;
    } else if (dateB != null && dateA == null) {
      return 1;
    } else if (dateA != null && dateB == null) {
      return -1;
    }
    return _maxAiItemMessageId(b).compareTo(_maxAiItemMessageId(a));
  }

  List<_AiSummaryItem> get _filteredAiSummaryItems {
    final source = _aiSummaryTab == 'features' ? _currentAiFeatures : _currentAiBugs;
    final q = _searchQuery.trim().toLowerCase();
    final filtered = q.isEmpty
        ? source.toList()
        : source.where((item) {
            return item.title.toLowerCase().contains(q) ||
                item.summary.toLowerCase().contains(q) ||
                item.ids.any((id) => id.toLowerCase().contains(q));
          }).toList();
    final msgById = _buildMsgById();
    filtered.sort((a, b) => _compareAiSummaryItems(a, b, msgById));
    return filtered;
  }

  Future<void> _copyToClipboard(String text, {String? label}) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Copied ${label ?? text}'),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  void _jumpToOriginalMessage(String msgIdStr) {
    final targetId = int.tryParse(msgIdStr.replaceFirst('#', '').trim());
    if (targetId == null) return;

    final inMessages = _messages.any((m) => m['type'] == 'message' && m['id'] == targetId);
    final inArchived = !inMessages && _archived.any((m) => m['type'] == 'message' && m['id'] == targetId);
    if (!inMessages && !inArchived) {
      _toast('Message $msgIdStr not found.');
      return;
    }

    _highlightTimer?.cancel();
    setState(() {
      _filter = inMessages ? NavFilter.all : NavFilter.archived;
      _searchQuery = '';
      _searchCtrl.clear();
      _highlightedMessageId = targetId;
      _builtMinIndex = 999999;
      _builtMaxIndex = -1;
    });

    _highlightTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _highlightedMessageId == targetId) {
        setState(() => _highlightedMessageId = null);
      }
    });

    final items = _filteredMessages;
    final grouped = _groupMessagesWithReplies(items);
    final topLevelItems = grouped.topLevel;
    final rootId = grouped.rootParentOf(targetId);
    final targetIndex = topLevelItems.indexWhere((m) => m['id'] == rootId);
    if (targetIndex == -1) return;

    void convergeScroll(int attempt) {
      if (!mounted) return;
      final ctx = _highlightedCardKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
          alignment: 0.2,
        );
        return;
      }
      if (!_feedScrollCtrl.hasClients || attempt > 15) return;
      final pos = _feedScrollCtrl.position;
      if (attempt == 0) {
        final est = (targetIndex / topLevelItems.length) * pos.maxScrollExtent;
        _builtMinIndex = 999999;
        _builtMaxIndex = -1;
        _feedScrollCtrl.jumpTo(est.clamp(0.0, pos.maxScrollExtent));
      } else {
        final step = pos.viewportDimension * 0.7;
        final next = targetIndex < _builtMinIndex ? pos.pixels - step : pos.pixels + step;
        _builtMinIndex = 999999;
        _builtMaxIndex = -1;
        _feedScrollCtrl.jumpTo(next.clamp(0.0, pos.maxScrollExtent));
      }
      WidgetsBinding.instance.addPostFrameCallback((_) => convergeScroll(attempt + 1));
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => convergeScroll(0));
  }

  Future<void> _refreshAiSummaryWithGemini() async {
    final apiKey = kPaths.geminiApiKey.trim();
    if (apiKey.isEmpty) {
      _toast('Please enter your Gemini API key in Settings first.');
      return;
    }
    if (_messages.isEmpty && _archived.isEmpty) {
      _toast('No chat messages loaded to analyze.');
      return;
    }

    setState(() {
      _aiRefreshing = true;
      _aiLastError = null;
    });
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final allMsgs = [..._messages, ..._archived]
          .where((m) => m['type'] == 'message')
          .toList()
        ..sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));

      final chatBuf = StringBuffer();
      for (final m in allMsgs) {
        final id = m['id'];
        final from = (m['from_name'] ?? 'Unknown').toString();
        final date = (m['full_date'] ?? m['time'] ?? '').toString();
        final text = (m['plain_text'] ?? '').toString().trim();
        final fwd = m['forwarded'] as Map<String, dynamic>?;
        final fFrom = (fwd?['from_name'] ?? '').toString();
        final fText = (fwd?['plain_text'] ?? '').toString().trim();
        final media = [
          ...((m['media'] as List?) ?? const []),
          ...((fwd?['media'] as List?) ?? const []),
        ];
        final mediaDesc = media.map((x) => x['kind']?.toString() ?? 'media').join(', ');

        chatBuf.writeln('--- Message #$id | From: $from | Date: $date${mediaDesc.isNotEmpty ? ' | Media: [$mediaDesc]' : ''} ---');
        if (text.isNotEmpty) chatBuf.writeln('Text: $text');
        if (fwd != null) {
          chatBuf.writeln('Forwarded from $fFrom: $fText');
        }
      }

      String htmlContext = '';
      for (final candidate in [
        '${kPaths.dataDir}/ai_summary.html',
        '${Directory.current.path}/data/ai_summary.html',
      ]) {
        final f = File(candidate);
        if (await f.exists()) {
          htmlContext = await f.readAsString();
          break;
        }
      }

      final prompt = '''
You are an expert Android & desktop software product analyst reviewing a Telegram To-Do topic chat for Ever Dialer, Ever SMS, Ever Haptics, Ever Notif Shade, and related apps.

CRITICAL INSTRUCTIONS — READ CAREFULLY:
1. DO NOT summarize, shorten, or omit ANY information.
2. Read EVERY SINGLE message from the complete chat log below AND review the existing ai_summary.html context.
3. Explain everything neatly in clear, easy-to-understand, comprehensive bullet points ("points" array) so the developer can understand every requirement, bug, edge case, and UI/UX detail completely without having to re-read raw chat messages.
4. Preserve EVERY detail:
   - Every message ID (e.g. "#15066") in the "ids" array.
   - Every URL / GitHub repo / F-Droid link / Telegram link verbatim.
   - Every referenced app name (e.g. AukDialer, Quik SMS, ClearSMS, Flash Dim, Rivo Dialer, Spectra, Whisper.cpp, Shizuku, etc.).
   - Every requested setting, toggle, style option, color palette, threshold (e.g. 30s/1min, <5s, 21,000+ recordings), Android version (Android 10/11), and reproduction step (e.g. swiping from Recents fixes first outgoing call).
   - Every media-only or screenshot/video-attached message so its attachment is never lost.
5. Classify items cleanly into two arrays:
   - "features": New feature requests, UI/UX improvements, integrations, visual/logo references, and enhancements.
   - "bugs": Crashes, audio/Bluetooth/Android Auto routing issues, lag, broken toggles, UI glitches, RTL/layout issues, missing settings, and notification/badge bugs.
   - If a single message contains both a feature request and a bug report, put the feature points under "features" and the bug points under "bugs", referencing that message ID in both.
6. Return ONLY valid JSON with this exact schema:
{
  "features": [
    {
      "title": "Descriptive Feature Title",
      "points": [
        "Detailed explanation point 1...",
        "Detailed explanation point 2..."
      ],
      "ids": ["#1234", "#5678"]
    }
  ],
  "bugs": [
    {
      "title": "Descriptive Bug Title",
      "points": [
        "Detailed explanation point 1..."
      ],
      "ids": ["#9999"]
    }
  ]
}

=== COMPLETE CHAT MESSAGES (${allMsgs.length} messages) ===
${chatBuf.toString()}

=== EXISTING ai_summary.html CONTEXT ===
${htmlContext.isEmpty ? '(No ai_summary.html found)' : htmlContext}
''';

      const model = 'gemini-4-hydrogen';
      final uri = Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent');
      final req = await client.postUrl(uri).timeout(const Duration(seconds: 15));
      req.headers.set('Content-Type', 'application/json; charset=utf-8');
      req.headers.set('x-goog-api-key', apiKey);
      req.write(jsonEncode({
        'contents': [
          {
            'parts': [
              {'text': prompt}
            ]
          }
        ],
        'generationConfig': {
          'responseMimeType': 'application/json',
          'temperature': 0.2,
          'maxOutputTokens': 65536,
        },
      }));

      final res = await req.close().timeout(const Duration(seconds: 300));
      final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 60));
      if (res.statusCode != 200) {
        throw Exception('HTTP ${res.statusCode} ($model): $body');
      }
      final responseJson = jsonDecode(body) as Map<String, dynamic>;

      final candidates = responseJson['candidates'] as List?;
      final parts = candidates?.firstOrNull?['content']?['parts'] as List?;
      final rawText = (parts?.firstOrNull?['text'] ?? '').toString().trim();
      if (rawText.isEmpty) {
        throw Exception('Gemini returned an empty response.');
      }

      final cleaned = rawText
          .replaceAll(RegExp(r'^```json\s*'), '')
          .replaceAll(RegExp(r'\s*```$'), '')
          .trim();
      final parsed = jsonDecode(cleaned) as Map<String, dynamic>;
      final nextFeatures = _parseAiSummaryList(parsed['features']);
      final nextBugs = _parseAiSummaryList(parsed['bugs']);

      if (nextFeatures.isEmpty && nextBugs.isEmpty) {
        throw Exception('Parsed 0 features and 0 bugs from Gemini response.');
      }

      final cacheFile = File('${kPaths.dataDir}/ai_summary_cache.json');
      await cacheFile.parent.create(recursive: true);
      await cacheFile.writeAsString(const JsonEncoder.withIndent('  ').convert(parsed));
      await _writeAiSummaryHtml(
        _filterActiveAiItems(nextFeatures),
        _filterActiveAiItems(nextBugs),
      );

      if (!mounted) return;
      setState(() {
        _dynamicAiFeatures = nextFeatures;
        _dynamicAiBugs = nextBugs;
        _aiLastUpdated = DateTime.now();
        _aiLastError = null;
      });
      _toast('AI Summary refreshed (${nextFeatures.length} features, ${nextBugs.length} bugs).');
    } catch (e) {
      if (mounted) {
        setState(() => _aiLastError = e.toString());
        _toast('Gemini refresh failed: $e');
      }
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _aiRefreshing = false);
    }
  }

  Future<void> _writeAiSummaryHtml(List<_AiSummaryItem> features, List<_AiSummaryItem> bugs) async {
    try {
      final msgById = _buildMsgById();
      final sortedFeatures = features.toList()..sort((a, b) => _compareAiSummaryItems(a, b, msgById));
      final sortedBugs = bugs.toList()..sort((a, b) => _compareAiSummaryItems(a, b, msgById));

      String toHtmlMediaUrl(String rawPath) {
        if (rawPath.isEmpty) return '';
        final prefix = kPaths.dataDir.endsWith('/') ? kPaths.dataDir : '${kPaths.dataDir}/';
        if (rawPath.startsWith(prefix)) {
          return Uri.encodeFull(rawPath.substring(prefix.length));
        }
        return Uri.file(rawPath).toString();
      }

      List<Map<String, dynamic>> serialize(List<_AiSummaryItem> list) => list.map((item) {
            final latest = _latestMessageForAiItem(item, msgById);
            final date = latest != null ? _formatMessageDateTime(latest) : '';
            final mediaList = <Map<String, String>>[];
            for (final msgIdStr in item.ids) {
              final parsedId = int.tryParse(msgIdStr.replaceFirst('#', '').trim());
              final m = parsedId != null ? msgById[parsedId] : null;
              if (m == null) continue;
              final fwd = m['forwarded'] as Map<String, dynamic>?;
              final rawMedia = <dynamic>[
                if (fwd?['media'] is List) ...(fwd!['media'] as List),
                if (m['media'] is List) ...(m['media'] as List),
              ];
              for (final raw in rawMedia) {
                if (raw is! Map) continue;
                final kind = (raw['kind'] ?? '').toString();
                final path = (raw['path'] ?? '').toString();
                var thumb = (raw['thumb'] ?? '').toString();
                if (kind == 'video' && (thumb.isEmpty || !File(thumb).existsSync()) && path.isNotEmpty) {
                  final safeName = path.split('/').last.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
                  final cachedThumb = '${kPaths.dataDir}/media/video_thumbs/$safeName.jpg';
                  if (File(cachedThumb).existsSync()) thumb = cachedThumb;
                }
                final src = toHtmlMediaUrl(kind == 'photo' ? (path.isNotEmpty ? path : thumb) : path);
                final thumbSrc = toHtmlMediaUrl(thumb);
                if (src.isEmpty && thumbSrc.isEmpty) continue;
                mediaList.add({
                  'kind': kind,
                  'src': src.isNotEmpty ? src : thumbSrc,
                  'thumb': thumbSrc.isNotEmpty ? thumbSrc : src,
                  'title': (raw['title'] ?? path.split('/').last).toString(),
                  'duration': (raw['duration'] ?? '').toString(),
                });
              }
            }
            return {
              'title': item.title,
              'summary': item.summary,
              'ids': item.ids,
              'date': date,
              'media': mediaList,
            };
          }).toList();

      final payloadJson = jsonEncode({
        'features': serialize(sortedFeatures),
        'bugs': serialize(sortedBugs),
      }).replaceAll('</', r'<\/');

      final html = '''<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>AI Summary — Features &amp; Bugs</title>
  <style>
    :root {
      --bg: #1e1e1e;
      --surface: #28282c;
      --surface-hover: #303036;
      --border: rgba(255, 255, 255, 0.08);
      --text: #f3f4f6;
      --muted: #9ca3af;
      --accent: #62a0ea;
      --accent-soft: rgba(98, 160, 234, 0.16);
      --bug: #f66151;
      --bug-soft: rgba(246, 97, 81, 0.16);
      --success: #57e389;
      --pill-bg: #232327;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: Inter, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      background: var(--bg);
      color: var(--text);
      line-height: 1.55;
      padding: 28px 20px 60px;
    }
    .container { max-width: 960px; margin: 0 auto; }
    .header {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 16px;
      margin-bottom: 22px;
    }
    .title-wrap h1 { margin: 0; font-size: 1.55rem; font-weight: 700; letter-spacing: -0.02em; }
    .title-wrap p { margin: 4px 0 0; color: var(--muted); font-size: 0.9rem; }
    .pills {
      display: inline-flex;
      background: var(--pill-bg);
      border: 1px solid var(--border);
      padding: 4px;
      border-radius: 999px;
      gap: 4px;
    }
    .pill-btn {
      appearance: none;
      border: none;
      background: transparent;
      color: var(--muted);
      font-weight: 600;
      font-size: 0.92rem;
      padding: 9px 18px;
      border-radius: 999px;
      cursor: pointer;
      display: inline-flex;
      align-items: center;
      gap: 8px;
    }
    .pill-btn.active[data-tab="features"] { background: var(--accent-soft); color: var(--accent); }
    .pill-btn.active[data-tab="bugs"] { background: var(--bug-soft); color: var(--bug); }
    .badge { font-size: 0.78rem; padding: 2px 8px; border-radius: 999px; background: rgba(255,255,255,0.08); }
    .search-row { margin-bottom: 18px; }
    .search-input {
      width: 100%;
      padding: 11px 14px;
      border-radius: 12px;
      border: 1px solid var(--border);
      background: var(--surface);
      color: var(--text);
      font-size: 0.95rem;
      outline: none;
    }
    .list { display: flex; flex-direction: column; gap: 12px; }
    .card {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 14px;
      padding: 16px 18px;
    }
    .card-top { display: flex; align-items: flex-start; justify-content: space-between; gap: 12px; margin-bottom: 8px; }
    .card-title { margin: 0; font-size: 1rem; font-weight: 700; }
    .copy-card-btn {
      appearance: none;
      border: 1px solid var(--border);
      background: rgba(255,255,255,0.04);
      color: var(--muted);
      border-radius: 8px;
      padding: 4px 10px;
      font-size: 0.78rem;
      cursor: pointer;
    }
    .card-body { margin: 0 0 12px; white-space: pre-line; font-size: 0.92rem; color: rgba(243,244,246,0.9); }
    .media-grid { display: flex; flex-wrap: wrap; gap: 10px; margin: 0 0 12px; }
    .media-grid img, .media-grid video {
      max-width: 360px;
      max-height: 240px;
      border-radius: 10px;
      border: 1px solid var(--border);
      background: #000;
      display: block;
    }
    .file-chip {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      padding: 6px 12px;
      border-radius: 10px;
      background: rgba(255,255,255,0.06);
      border: 1px solid var(--border);
      color: var(--accent);
      text-decoration: none;
      font-size: 0.82rem;
      font-weight: 600;
    }
    .card-footer { display: flex; align-items: flex-end; justify-content: space-between; gap: 12px; flex-wrap: wrap; }
    .msg-ids { display: flex; flex-wrap: wrap; gap: 8px; }
    .msg-chip {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      padding: 4px 10px;
      border-radius: 999px;
      font-size: 0.8rem;
      font-weight: 600;
      background: rgba(255,255,255,0.06);
      border: 1px solid var(--border);
    }
    .msg-chip button {
      appearance: none;
      border: none;
      background: transparent;
      color: var(--muted);
      cursor: pointer;
      padding: 0 2px;
      font-size: 0.78rem;
    }
    .date-label { font-size: 0.78rem; color: var(--muted); white-space: pre-line; text-align: right; }
    .copied { color: var(--success) !important; }
    .empty { text-align: center; color: var(--muted); padding: 40px 16px; }
  </style>
</head>
<body>
  <div class="container">
    <div class="header">
      <div class="title-wrap">
        <h1>AI Summary</h1>
        <p>Summarized features and bugs from your Telegram To-Do chat</p>
      </div>
      <div class="pills" role="tablist">
        <button class="pill-btn active" data-tab="features">Features <span class="badge" id="features-count">0</span></button>
        <button class="pill-btn" data-tab="bugs">Bugs <span class="badge" id="bugs-count">0</span></button>
      </div>
    </div>
    <div class="search-row">
      <input id="search" class="search-input" type="search" placeholder="Filter summary by keyword or #message id..." />
    </div>
    <div id="list" class="list"></div>
  </div>
  <script>
    const data = $payloadJson;
    let activeTab = "features";
    const listEl = document.getElementById("list");
    const searchEl = document.getElementById("search");
    document.getElementById("features-count").textContent = data.features.length;
    document.getElementById("bugs-count").textContent = data.bugs.length;

    async function copyText(text, btn) {
      try {
        await navigator.clipboard.writeText(text);
        const orig = btn.textContent;
        btn.textContent = "Copied";
        btn.classList.add("copied");
        setTimeout(() => { btn.textContent = orig; btn.classList.remove("copied"); }, 1100);
      } catch (_) {}
    }

    function render() {
      const q = searchEl.value.trim().toLowerCase();
      const items = (data[activeTab] || []).filter(item =>
        !q ||
        item.title.toLowerCase().includes(q) ||
        item.summary.toLowerCase().includes(q) ||
        item.ids.some(id => id.toLowerCase().includes(q))
      );
      listEl.innerHTML = "";
      if (!items.length) {
        const empty = document.createElement("div");
        empty.className = "empty";
        empty.textContent = "No matching items found.";
        listEl.appendChild(empty);
        return;
      }
      for (const item of items) {
        const card = document.createElement("article");
        card.className = "card";
        const top = document.createElement("div");
        top.className = "card-top";
        const h = document.createElement("h3");
        h.className = "card-title";
        h.textContent = item.title;
        const copyBtn = document.createElement("button");
        copyBtn.className = "copy-card-btn";
        copyBtn.textContent = "Copy";
        copyBtn.onclick = () => copyText(`\${item.title} (\${item.ids.join(", ")})\\n\${item.summary}`, copyBtn);
        top.appendChild(h);
        top.appendChild(copyBtn);
        const body = document.createElement("p");
        body.className = "card-body";
        body.textContent = item.summary;
        card.appendChild(top);
        card.appendChild(body);
        if (item.media && item.media.length) {
          const mediaWrap = document.createElement("div");
          mediaWrap.className = "media-grid";
          for (const m of item.media) {
            if (m.kind === "photo") {
              const a = document.createElement("a");
              a.href = m.src;
              a.target = "_blank";
              const img = document.createElement("img");
              img.src = m.thumb || m.src;
              img.loading = "lazy";
              a.appendChild(img);
              mediaWrap.appendChild(a);
            } else if (m.kind === "video") {
              const video = document.createElement("video");
              video.controls = true;
              video.preload = "metadata";
              video.src = m.src;
              if (m.thumb) video.poster = m.thumb;
              mediaWrap.appendChild(video);
            } else {
              const a = document.createElement("a");
              a.className = "file-chip";
              a.href = m.src;
              a.target = "_blank";
              a.textContent = m.title || "Attachment";
              mediaWrap.appendChild(a);
            }
          }
          card.appendChild(mediaWrap);
        }
        const footer = document.createElement("div");
        footer.className = "card-footer";
        const idsWrap = document.createElement("div");
        idsWrap.className = "msg-ids";
        for (const id of item.ids) {
          const chip = document.createElement("div");
          chip.className = "msg-chip";
          const span = document.createElement("span");
          span.textContent = id;
          const btn = document.createElement("button");
          btn.textContent = "Copy";
          btn.onclick = () => copyText(id, btn);
          chip.appendChild(span);
          chip.appendChild(btn);
          idsWrap.appendChild(chip);
        }
        footer.appendChild(idsWrap);
        if (item.date) {
          const dateEl = document.createElement("span");
          dateEl.className = "date-label";
          dateEl.textContent = item.date;
          footer.appendChild(dateEl);
        }
        card.appendChild(footer);
        listEl.appendChild(card);
      }
    }

    document.querySelectorAll(".pill-btn").forEach(btn => {
      btn.addEventListener("click", () => {
        activeTab = btn.dataset.tab;
        document.querySelectorAll(".pill-btn").forEach(b => b.classList.toggle("active", b === btn));
        render();
      });
    });
    searchEl.addEventListener("input", render);
    render();
  </script>
</body>
</html>''';

      final htmlFile = File('${kPaths.dataDir}/ai_summary.html');
      await htmlFile.parent.create(recursive: true);
      await htmlFile.writeAsString(html);
    } catch (_) {}
  }

  Widget _buildAiSummaryView(ColorScheme cs) {
    final items = _filteredAiSummaryItems;
    final isFeatures = _aiSummaryTab == 'features';
    final msgById = _buildMsgById();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: cs.surface,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _AiPillButton(
                      label: 'Features',
                      count: _currentAiFeatures.length,
                      selected: isFeatures,
                      activeColor: cs.primary,
                      onTap: () => setState(() => _aiSummaryTab = 'features'),
                    ),
                    const SizedBox(width: 4),
                    _AiPillButton(
                      label: 'Bugs',
                      count: _currentAiBugs.length,
                      selected: !isFeatures,
                      activeColor: cs.error,
                      onTap: () => setState(() => _aiSummaryTab = 'bugs'),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              if (_aiLastUpdated != null && !_aiRefreshing)
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Text(
                    'Updated ${_aiLastUpdated!.hour.toString().padLeft(2, '0')}:${_aiLastUpdated!.minute.toString().padLeft(2, '0')}',
                    style: TextStyle(fontSize: 12, color: cs.onSurface.withValues(alpha: 0.55)),
                  ),
                ),
              FilledButton.tonalIcon(
                onPressed: _aiRefreshing ? null : _refreshAiSummaryWithGemini,
                icon: _aiRefreshing
                    ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh_rounded, size: 17),
                label: Text(_aiRefreshing ? 'Refreshing...' : 'Refresh'),
              ),
            ],
          ),
        ),
        if (_aiRefreshing)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LinearProgressIndicator(minHeight: 3),
                const SizedBox(height: 6),
                Text(
                  'Reading all ${_messages.length + _archived.length} chat messages & ai_summary.html with gemini-4-hydrogen...',
                  style: TextStyle(fontSize: 12, color: cs.onSurface.withValues(alpha: 0.65)),
                ),
              ],
            ),
          ),
        if (_aiLastError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: cs.error.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(Icons.error_outline_rounded, size: 18, color: cs.error),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SelectableText(
                      _aiLastError!,
                      style: TextStyle(fontSize: 12.5, color: cs.error),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close, size: 16, color: cs.error),
                    onPressed: () => setState(() => _aiLastError = null),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: Text(
                    'No matching summary items.',
                    style: TextStyle(color: cs.onSurface.withValues(alpha: 0.6)),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                  itemCount: items.length,
                  itemBuilder: (ctx, index) {
                    final item = items[index];
                    final latestMsg = _latestMessageForAiItem(item, msgById);
                    final dateLabel = latestMsg != null ? _formatMessageDateTime(latestMsg) : '';
                    final mediaItems = <dynamic>[];
                    for (final msgIdStr in item.ids) {
                      final parsedId = int.tryParse(msgIdStr.replaceFirst('#', '').trim());
                      final m = parsedId != null ? msgById[parsedId] : null;
                      if (m != null) {
                        final fwd = m['forwarded'] as Map<String, dynamic>?;
                        if (fwd?['media'] is List) {
                          mediaItems.addAll(fwd!['media'] as List);
                        }
                        if (m['media'] is List) {
                          mediaItems.addAll(m['media'] as List);
                        }
                      }
                    }
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Card(
                        color: cs.surface,
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: SelectableText(
                                      item.title,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 14.5,
                                        color: isFeatures ? cs.primary : cs.error,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    icon: Icon(Icons.copy_rounded, size: 16, color: cs.onSurface.withValues(alpha: 0.6)),
                                    tooltip: 'Copy summary',
                                    onPressed: () => _copyToClipboard(
                                      '${item.title} (${item.ids.join(', ')})\n${item.summary}',
                                      label: item.title,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              SelectableText(
                                item.summary,
                                style: TextStyle(fontSize: 13.5, height: 1.5, color: cs.onSurface.withValues(alpha: 0.9)),
                              ),
                              if (mediaItems.isNotEmpty)
                                _buildMediaList(
                                  mediaItems,
                                  copyText: '${item.title} (${item.ids.join(', ')})\n${item.summary}',
                                  copyLabel: item.title,
                                ),
                              const SizedBox(height: 10),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Expanded(
                                    child: Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      children: item.ids.map((msgId) {
                                        return Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                          decoration: BoxDecoration(
                                            color: (isFeatures ? cs.primary : cs.error).withValues(alpha: 0.12),
                                            borderRadius: BorderRadius.circular(20),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              SelectableText(
                                                msgId,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                  color: isFeatures ? cs.primary : cs.error,
                                                ),
                                              ),
                                              const SizedBox(width: 4),
                                              InkWell(
                                                borderRadius: BorderRadius.circular(12),
                                                onTap: () => _copyToClipboard(msgId),
                                                child: Padding(
                                                  padding: const EdgeInsets.all(2),
                                                  child: Icon(
                                                    Icons.copy_rounded,
                                                    size: 13,
                                                    color: (isFeatures ? cs.primary : cs.error).withValues(alpha: 0.85),
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 2),
                                              Tooltip(
                                                message: 'Open in All Messages',
                                                child: InkWell(
                                                  borderRadius: BorderRadius.circular(12),
                                                  onTap: () => _jumpToOriginalMessage(msgId),
                                                  child: Padding(
                                                    padding: const EdgeInsets.all(2),
                                                    child: Icon(
                                                      Icons.arrow_forward_rounded,
                                                      size: 14,
                                                      color: (isFeatures ? cs.primary : cs.error).withValues(alpha: 0.85),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        );
                                      }).toList(),
                                    ),
                                  ),
                                  if (dateLabel.isNotEmpty) ...[
                                    const SizedBox(width: 12),
                                    Text(
                                      dateLabel,
                                      textAlign: TextAlign.right,
                                      style: TextStyle(fontSize: 11, height: 1.35, color: cs.onSurface.withValues(alpha: 0.55)),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _ReplyConnectorPainter extends CustomPainter {
  final Color color;
  final bool hasNextSibling;

  const _ReplyConnectorPainter({
    required this.color,
    required this.hasNextSibling,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    const x = 10.0;
    final joinY = math.min(34.0, size.height * 0.5 + 6.0);
    const radius = 10.0;

    final path = Path()
      ..moveTo(x, 0)
      ..lineTo(x, joinY - radius)
      ..quadraticBezierTo(x, joinY, x + radius, joinY)
      ..lineTo(size.width, joinY);
    canvas.drawPath(path, paint);

    if (hasNextSibling) {
      canvas.drawLine(Offset(x, joinY - radius), Offset(x, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _ReplyConnectorPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.hasNextSibling != hasNextSibling;
}

class _AppIconPainter extends CustomPainter {
  final Color primaryColor;
  _AppIconPainter({required this.primaryColor});

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 128.0;
    final rect = Offset.zero & size;
    final bgPaint = Paint()..color = primaryColor;
    canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(30 * s)), bgPaint);

    final stroke = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8 * s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final p = Path()
      ..moveTo(32 * s, 44 * s)
      ..lineTo(96 * s, 44 * s)
      ..moveTo(32 * s, 64 * s)
      ..lineTo(96 * s, 64 * s)
      ..moveTo(32 * s, 84 * s)
      ..lineTo(74 * s, 84 * s);
    canvas.drawPath(p, stroke);
  }

  @override
  bool shouldRepaint(covariant _AppIconPainter oldDelegate) => oldDelegate.primaryColor != primaryColor;
}

class _HsvColorPicker extends StatefulWidget {
  final Color color;
  final bool isCustom;
  final ValueChanged<Color> onChanged;
  final ValueChanged<Color> onChangeEnd;
  final VoidCallback onAutoFromPfp;

  const _HsvColorPicker({
    required this.color,
    required this.isCustom,
    required this.onChanged,
    required this.onChangeEnd,
    required this.onAutoFromPfp,
  });

  @override
  State<_HsvColorPicker> createState() => _HsvColorPickerState();
}

class _HsvColorPickerState extends State<_HsvColorPicker> {
  late HSVColor _hsv;

  @override
  void initState() {
    super.initState();
    _hsv = HSVColor.fromColor(widget.color);
  }

  @override
  void didUpdateWidget(covariant _HsvColorPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.color != widget.color && !widget.isCustom) {
      _hsv = HSVColor.fromColor(widget.color);
    }
  }

  void _updateSv(Offset pos, Size size, {bool end = false}) {
    final s = (pos.dx / size.width).clamp(0.0, 1.0);
    final v = (1.0 - pos.dy / size.height).clamp(0.0, 1.0);
    setState(() => _hsv = _hsv.withSaturation(s).withValue(v));
    final c = _hsv.toColor();
    widget.onChanged(c);
    if (end) widget.onChangeEnd(c);
  }

  void _updateHue(Offset pos, Size size, {bool end = false}) {
    final h = ((pos.dx / size.width).clamp(0.0, 1.0)) * 360.0;
    setState(() => _hsv = _hsv.withHue(h));
    final c = _hsv.toColor();
    widget.onChanged(c);
    if (end) widget.onChangeEnd(c);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final curColor = _hsv.toColor();
    final hex = '#${curColor.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: curColor,
                shape: BoxShape.circle,
                border: Border.all(color: cs.onSurface.withValues(alpha: 0.25)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Theme Color', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                  Text(
                    widget.isCustom ? 'Custom ($hex)' : 'Auto from Group/Channel PFP ($hex)',
                    style: TextStyle(fontSize: 11.5, color: cs.onSurface.withValues(alpha: 0.65)),
                  ),
                ],
              ),
            ),
            if (widget.isCustom)
              FilledButton.tonal(
                onPressed: widget.onAutoFromPfp,
                child: const Text('Auto from PFP'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            const svHeight = 140.0;
            final width = constraints.maxWidth;
            final svSize = Size(width, svHeight);
            final px = _hsv.saturation * width;
            final py = (1.0 - _hsv.value) * svHeight;
            return GestureDetector(
              onPanDown: (d) => _updateSv(d.localPosition, svSize),
              onPanUpdate: (d) => _updateSv(d.localPosition, svSize),
              onPanEnd: (_) => widget.onChangeEnd(_hsv.toColor()),
              onTapUp: (d) => _updateSv(d.localPosition, svSize, end: true),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: width,
                  height: svHeight,
                  child: Stack(
                    children: [
                      CustomPaint(
                        size: svSize,
                        painter: _SvBoxPainter(hue: _hsv.hue),
                      ),
                      Positioned(
                        left: (px - 9).clamp(0.0, width - 18),
                        top: (py - 9).clamp(0.0, svHeight - 18),
                        child: Container(
                          width: 18,
                          height: 18,
                          decoration: BoxDecoration(
                            color: curColor,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2.5),
                            boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 4)],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            const hueHeight = 20.0;
            final width = constraints.maxWidth;
            final hueSize = Size(width, hueHeight);
            final hx = (_hsv.hue / 360.0) * width;
            return GestureDetector(
              onPanDown: (d) => _updateHue(d.localPosition, hueSize),
              onPanUpdate: (d) => _updateHue(d.localPosition, hueSize),
              onPanEnd: (_) => widget.onChangeEnd(_hsv.toColor()),
              onTapUp: (d) => _updateHue(d.localPosition, hueSize, end: true),
              child: SizedBox(
                width: width,
                height: hueHeight,
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: Container(
                        width: width,
                        height: 12,
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              Color(0xFFFF0000),
                              Color(0xFFFFFF00),
                              Color(0xFF00FF00),
                              Color(0xFF00FFFF),
                              Color(0xFF0000FF),
                              Color(0xFFFF00FF),
                              Color(0xFFFF0000),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: (hx - 9).clamp(0.0, width - 18),
                      child: Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          color: HSVColor.fromAHSV(1.0, _hsv.hue, 1.0, 1.0).toColor(),
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2.5),
                          boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 4)],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _SvBoxPainter extends CustomPainter {
  final double hue;
  _SvBoxPainter({required this.hue});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final hueColor = HSVColor.fromAHSV(1.0, hue, 1.0, 1.0).toColor();
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: [Colors.white, hueColor],
        ).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.black],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(covariant _SvBoxPainter oldDelegate) => oldDelegate.hue != hue;
}

class _VideoPreviewDialog extends StatefulWidget {
  final String videoPath;
  final String? copyText;
  final String? copyLabel;
  final VoidCallback? onCopy;
  final VoidCallback onOpenExternal;

  const _VideoPreviewDialog({
    required this.videoPath,
    this.copyText,
    this.copyLabel,
    this.onCopy,
    required this.onOpenExternal,
  });

  @override
  State<_VideoPreviewDialog> createState() => _VideoPreviewDialogState();
}

class _VideoPreviewDialogState extends State<_VideoPreviewDialog> {
  Process? _ffmpegProc;
  Process? _audioProc;
  Timer? _posTimer;
  Uint8List? _frameBytes;
  Duration _duration = Duration.zero;
  Duration _position = Duration.zero;
  bool _playing = false;
  bool _muted = false;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _initAndPlay();
  }

  Future<void> _initAndPlay() async {
    try {
      final probe = await Process.run('ffprobe', [
        '-v', 'error',
        '-show_entries', 'format=duration',
        '-of', 'default=noprint_wrappers=1:nokey=1',
        widget.videoPath,
      ]);
      final secs = double.tryParse(probe.stdout.toString().trim()) ?? 0;
      if (mounted && secs > 0) {
        _duration = Duration(milliseconds: (secs * 1000).round());
      }
      if (mounted) await _startAt(Duration.zero);
    } catch (e) {
      if (mounted) setState(() { _error = e.toString(); _loading = false; });
    }
  }

  Future<void> _stopProcesses() async {
    _posTimer?.cancel();
    _posTimer = null;
    _ffmpegProc?.kill();
    _ffmpegProc = null;
    _audioProc?.kill();
    _audioProc = null;
  }

  Future<void> _startAt(Duration start) async {
    await _stopProcesses();
    if (!mounted) return;
    final startSec = (start.inMilliseconds / 1000.0).toStringAsFixed(2);
    setState(() {
      _position = start;
      _playing = true;
      _loading = _frameBytes == null;
      _error = null;
    });

    final ff = await Process.start('ffmpeg', [
      '-v', 'error',
      '-re',
      '-ss', startSec,
      '-i', widget.videoPath,
      '-vf', "fps=24,scale='min(960,iw)':-2",
      '-q:v', '4',
      '-f', 'image2pipe',
      '-vcodec', 'mjpeg',
      '-',
    ]);
    _ffmpegProc = ff;

    if (!_muted) {
      _audioProc = await Process.start('mpv', [
        '--no-video',
        '--no-terminal',
        '--really-quiet',
        '--start=$startSec',
        widget.videoPath,
      ]);
    }

    final buf = <int>[];
    ff.stdout.listen((chunk) {
      if (!mounted || _ffmpegProc != ff) return;
      buf.addAll(chunk);
      while (true) {
        final soi = _findMarker(buf, 0xFF, 0xD8, 0);
        if (soi == -1) {
          if (buf.length > 1) buf.removeRange(0, buf.length - 1);
          break;
        }
        if (soi > 0) buf.removeRange(0, soi);
        final eoi = _findMarker(buf, 0xFF, 0xD9, 2);
        if (eoi == -1) break;
        final frame = Uint8List.fromList(buf.sublist(0, eoi + 2));
        buf.removeRange(0, eoi + 2);
        if (mounted) {
          setState(() {
            _frameBytes = frame;
            _loading = false;
          });
        }
      }
    });

    ff.exitCode.then((_) {
      if (mounted && _ffmpegProc == ff) {
        _posTimer?.cancel();
        _audioProc?.kill();
        _audioProc = null;
        setState(() => _playing = false);
      }
    });

    _posTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted || !_playing) return;
      setState(() {
        _position += const Duration(milliseconds: 250);
        if (_duration > Duration.zero && _position >= _duration) {
          _position = _duration;
        }
      });
    });
  }

  int _findMarker(List<int> data, int b1, int b2, int start) {
    for (int i = start; i < data.length - 1; i++) {
      if (data[i] == b1 && data[i + 1] == b2) return i;
    }
    return -1;
  }

  Future<void> _togglePlay() async {
    if (_playing) {
      await _stopProcesses();
      if (mounted) setState(() => _playing = false);
    } else {
      final resumeAt = (_duration > Duration.zero && _position >= _duration) ? Duration.zero : _position;
      await _startAt(resumeAt);
    }
  }

  Future<void> _toggleMute() async {
    setState(() => _muted = !_muted);
    if (_muted) {
      _audioProc?.kill();
      _audioProc = null;
    } else if (_playing) {
      await _startAt(_position);
    }
  }

  @override
  void dispose() {
    _posTimer?.cancel();
    _ffmpegProc?.kill();
    _audioProc?.kill();
    super.dispose();
  }

  String _fmtDur(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final fileName = widget.videoPath.split('/').last;
    final maxMs = _duration.inMilliseconds > 0 ? _duration.inMilliseconds.toDouble() : 1.0;
    final curMs = _position.inMilliseconds.clamp(0, maxMs.toInt()).toDouble();

    return Dialog(
      backgroundColor: const Color(0xFF141418),
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1080, maxHeight: 760),
        child: Column(
          children: [
            Container(
              color: const Color(0xFF1C1C22),
              padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
              child: Row(
                children: [
                  const Icon(Icons.videocam_outlined, size: 18, color: Colors.white70),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.copyLabel != null && widget.copyLabel!.isNotEmpty
                          ? '${widget.copyLabel} • $fileName'
                          : fileName,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13.5),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (widget.onCopy != null) ...[
                    FilledButton.tonalIcon(
                      onPressed: widget.onCopy,
                      icon: const Icon(Icons.copy_rounded, size: 15),
                      label: const Text('Copy Video'),
                    ),
                    const SizedBox(width: 6),
                  ],
                  IconButton(
                    tooltip: 'Open externally',
                    onPressed: widget.onOpenExternal,
                    icon: const Icon(Icons.open_in_new_rounded, size: 18, color: Colors.white70),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Container(
                color: Colors.black,
                width: double.infinity,
                child: _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text('Could not play video: $_error', style: const TextStyle(color: Colors.white70)),
                        ),
                      )
                    : _loading && _frameBytes == null
                        ? const Center(child: CircularProgressIndicator())
                        : GestureDetector(
                            onTap: _togglePlay,
                            child: Center(
                              child: _frameBytes != null
                                  ? Image.memory(_frameBytes!, gaplessPlayback: true, fit: BoxFit.contain)
                                  : const SizedBox.shrink(),
                            ),
                          ),
              ),
            ),
            Container(
              color: const Color(0xFF1C1C22),
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_duration > Duration.zero)
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                      ),
                      child: Slider(
                        value: curMs,
                        max: maxMs,
                        onChanged: (v) => setState(() => _position = Duration(milliseconds: v.round())),
                        onChangeEnd: (v) => _startAt(Duration(milliseconds: v.round())),
                      ),
                    ),
                  Row(
                    children: [
                      IconButton(
                        tooltip: _playing ? 'Pause' : 'Play',
                        onPressed: _togglePlay,
                        icon: Icon(_playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white),
                      ),
                      Text(
                        _duration > Duration.zero
                            ? '${_fmtDur(_position)} / ${_fmtDur(_duration)}'
                            : _fmtDur(_position),
                        style: const TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: _muted ? 'Unmute' : 'Mute',
                        onPressed: _toggleMute,
                        icon: Icon(_muted ? Icons.volume_off_rounded : Icons.volume_up_rounded, color: Colors.white70, size: 20),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AiPillButton extends StatelessWidget {
  final String label;
  final int count;
  final bool selected;
  final Color activeColor;
  final VoidCallback onTap;

  const _AiPillButton({
    required this.label,
    required this.count,
    required this.selected,
    required this.activeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: selected ? activeColor.withValues(alpha: 0.18) : Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: selected ? activeColor : cs.onSurface.withValues(alpha: 0.65),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                decoration: BoxDecoration(
                  color: (selected ? activeColor : cs.onSurface).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: selected ? activeColor : cs.onSurface.withValues(alpha: 0.7),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarSectionLabel extends StatelessWidget {
  final String text;
  const _SidebarSectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.9,
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5),
        ),
      ),
    );
  }
}

class _NavTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final int? count;
  final bool selected;
  final VoidCallback onTap;

  const _NavTile({
    required this.icon,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: selected ? cs.primary.withValues(alpha: 0.16) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              children: [
                Icon(icon, size: 18, color: selected ? cs.primary : cs.onSurface.withValues(alpha: 0.75)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? cs.primary : cs.onSurface,
                    ),
                  ),
                ),
                if (count != null)
                  Text(
                    '$count',
                    style: TextStyle(fontSize: 12, color: selected ? cs.primary : cs.onSurface.withValues(alpha: 0.55)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
