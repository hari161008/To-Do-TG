import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AppPaths {
  late final String bridgeScript;
  late String dataDir;
  late final String pythonBin;
  late final String settingsFile;
  bool hasSavedDataDir = false;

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
      } catch (_) {}
    }

    // Pick Python with telethon installed: venv first, then system python3
    final venvPy = '$home/.local/share/my_tg_todo_list/venv/bin/python3';
    pythonBin = File(venvPy).existsSync() ? venvPy : 'python3';
  }

  Future<void> saveDataDir(String newDir) async {
    dataDir = newDir;
    hasSavedDataDir = true;
    final sf = File(settingsFile);
    await sf.parent.create(recursive: true);
    await sf.writeAsString(const JsonEncoder.withIndent('  ').convert({'data_dir': newDir}));
  }
}

final AppPaths kPaths = AppPaths();

void main() {
  runApp(const MyTgTodoApp());
}

class MyTgTodoApp extends StatefulWidget {
  const MyTgTodoApp({super.key});

  @override
  State<MyTgTodoApp> createState() => _MyTgTodoAppState();
}

class _MyTgTodoAppState extends State<MyTgTodoApp> {
  ThemeMode _themeMode = ThemeMode.dark;

  void _toggleTheme() {
    setState(() {
      _themeMode = _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    });
  }

  @override
  Widget build(BuildContext context) {
    const adwaitaBlueDark = Color(0xFF62A0EA);
    const adwaitaBlueLight = Color(0xFF1C71D8);

    final darkTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: const ColorScheme.dark(
        primary: adwaitaBlueDark,
        onPrimary: Color(0xFF0E1B2B),
        surface: Color(0xFF222226),
        onSurface: Color(0xFFF3F3F5),
        surfaceContainerLow: Color(0xFF1B1B1F),
        surfaceContainerLowest: Color(0xFF161618),
        surfaceContainerHigh: Color(0xFF2C2C32),
        outlineVariant: Colors.transparent,
        error: Color(0xFFF66151),
      ),
      scaffoldBackgroundColor: const Color(0xFF161618),
      cardTheme: CardThemeData(
        color: const Color(0xFF222226),
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: const Color(0xFF222226),
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
    );

    final lightTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: const ColorScheme.light(
        primary: adwaitaBlueLight,
        onPrimary: Colors.white,
        surface: Color(0xFFFFFFFF),
        onSurface: Color(0xFF1F2328),
        surfaceContainerLow: Color(0xFFECEEF2),
        surfaceContainerLowest: Color(0xFFF4F5F7),
        surfaceContainerHigh: Color(0xFFE5E8EE),
        outlineVariant: Colors.transparent,
        error: Color(0xFFE01B24),
      ),
      scaffoldBackgroundColor: const Color(0xFFF4F5F7),
      cardTheme: CardThemeData(
        color: const Color(0xFFFFFFFF),
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: const Color(0xFFFFFFFF),
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
    );

    return MaterialApp(
      title: 'To Do TG',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: lightTheme,
      darkTheme: darkTheme,
      home: TodoHomePage(
        isDark: _themeMode == ThemeMode.dark,
        onToggleTheme: _toggleTheme,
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

  const TodoHomePage({
    super.key,
    required this.isDark,
    required this.onToggleTheme,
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
  bool _busy = false;
  String _syncProgress = '';
  DateTime? _refreshCooldownUntil;
  String _searchQuery = '';
  NavFilter _filter = NavFilter.all;
  String _aiSummaryTab = 'features';
  bool _batchMode = false;
  final Set<int> _selectedIds = {};
  final TextEditingController _searchCtrl = TextEditingController();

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
                        await File(currentAppImage).copy(installedAppImage);
                        await Process.run('chmod', ['+x', installedAppImage]);

                        final binDir = Directory('$home/.local/bin');
                        await binDir.create(recursive: true);
                        await Process.run('ln', ['-sf', installedAppImage, '$home/.local/bin/my-tg-todo-list']);

                        final iconDir = Directory('$home/.local/share/icons/hicolor/scalable/apps');
                        await iconDir.create(recursive: true);
                        await File('${iconDir.path}/my_tg_todo_list.svg').writeAsString('''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
  <defs>
    <linearGradient id="g" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="#62A0EA"/>
      <stop offset="100%" stop-color="#1C71D8"/>
    </linearGradient>
  </defs>
  <rect width="128" height="128" rx="30" fill="url(#g)"/>
  <path d="M35 46l7 7 14-14M66 46h28M35 68l7 7 14-14M66 68h28M35 90h59" fill="none" stroke="#fff" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/>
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
                          await Process.run('$home/.local/share/my_tg_todo_list/venv/bin/pip', ['install', '--quiet', 'telethon', 'beautifulsoup4']);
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
    WidgetsBinding.instance.addPostFrameCallback((_) => _startupFlow());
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
    final chosen = await _pickFolderNative('Choose To-Do Data Folder');
    if (chosen == null || chosen.isEmpty) return;
    await kPaths.saveDataDir(chosen);
    _messages = [];
    _archived = [];
    _localMeta = {};
    _lastSync = '';
    await _loadLocalData();
    await _checkStatus();
    _toast('Switched folder to $chosen');
  }

  Future<void> _openSettingsPage() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setPage) {
            final cs = Theme.of(ctx).colorScheme;
            return Scaffold(
              appBar: AppBar(
                title: const Text('Settings'),
                backgroundColor: cs.surfaceContainerLowest,
                surfaceTintColor: Colors.transparent,
              ),
              body: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: ListView(
                    padding: const EdgeInsets.all(24),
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
                      const SizedBox(height: 18),
                      const _SidebarSectionLabel('Storage'),
                      Card(
                        child: ListTile(
                          leading: const Icon(Icons.folder_outlined),
                          title: const Text('Data Folder'),
                          subtitle: Text(kPaths.dataDir, maxLines: 2, overflow: TextOverflow.ellipsis),
                          trailing: FilledButton.tonal(
                            onPressed: () async {
                              await _changeDataFolder();
                              if (ctx.mounted) setPage(() {});
                            },
                            child: const Text('Change'),
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      const _SidebarSectionLabel('Telegram'),
                      Card(
                        child: ListTile(
                          leading: Icon(_authorized ? Icons.account_circle_outlined : Icons.login_rounded),
                          title: Text(_authorized ? 'Connected as $_meName' : 'Not connected'),
                          subtitle: const Text('Telethon session for EverlastingAndroidTweak #2717'),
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
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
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
    final cfgFile = File('${kPaths.dataDir}/config.json');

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
    if (await cfgFile.exists()) {
      final cfg = jsonDecode(await cfgFile.readAsString()) as Map<String, dynamic>;
      _lastSync = (cfg['last_sync'] ?? '').toString();
    }
    if (mounted) setState(() {});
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
      if ((res['last_sync'] ?? '').toString().isNotEmpty) {
        _lastSync = res['last_sync'].toString();
      }
    });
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
        final added = res['added'] ?? 0;
        await _loadLocalData();
        _toast(added > 0 ? 'Synced $added new message(s)!' : 'Already up to date.');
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
        _selectedIds.removeAll(ids);
        await _loadLocalData();
        _toast('Deleted ${ids.length} message(s)${remote ? " from Telegram" : ""}.');
      } else {
        _toast((res['error'] ?? 'Delete failed').toString());
      }
    } finally {
      if (mounted) setState(() => _busy = false);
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

  List<Map<String, dynamic>> get _filteredMessages {
    final source = _filter == NavFilter.archived ? _archived : _messages;
    final q = _searchQuery.trim().toLowerCase();
    return source.where((m) {
      if (m['type'] != 'message') return false;
      final mid = m['id'].toString();
      final meta = Map<String, dynamic>.from(_localMeta[mid] ?? {});
      final fwd = m['forwarded'] as Map<String, dynamic>?;
      final media = [
        ...List<Map<String, dynamic>>.from(m['media'] ?? []),
        ...List<Map<String, dynamic>>.from(fwd?['media'] ?? []),
      ];
      final hasPhoto = media.any((x) => x['kind'] == 'photo');
      final hasVideo = media.any((x) => x['kind'] == 'video');
      final tags = _effectiveTags(m);
      final blob = '${m['from_name'] ?? ''} ${m['plain_text'] ?? ''} ${fwd?['from_name'] ?? ''} ${fwd?['plain_text'] ?? ''} ${tags.join(' ')}'.toLowerCase();
      final hasLink = blob.contains('http://') || blob.contains('https://');

      if (_filter == NavFilter.pinned && meta['pinned'] != true) return false;
      if (_filter == NavFilter.bugs && !tags.contains('Bug')) return false;
      if (_filter == NavFilter.features && !tags.contains('Feature')) return false;
      if (_filter == NavFilter.changes && !tags.contains('Change')) return false;
      if (_filter == NavFilter.photos && !hasPhoto) return false;
      if (_filter == NavFilter.videos && !hasVideo) return false;
      if (_filter == NavFilter.links && !hasLink) return false;
      if (q.isNotEmpty && !blob.contains(q)) return false;
      return true;
    }).toList()
      ..sort((a, b) => (b['id'] as int).compareTo(a['id'] as int));
  }

  void _openLightbox(String imagePath) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black87,
        insetPadding: const EdgeInsets.all(24),
        child: Stack(
          alignment: Alignment.topRight,
          children: [
            InteractiveViewer(
              child: Image.file(File(imagePath), fit: BoxFit.contain),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: IconButton.filled(
                onPressed: () => Navigator.pop(ctx),
                icon: const Icon(Icons.close),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openExternal(String path) async {
    await Process.start('xdg-open', [path], mode: ProcessStartMode.detached);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final items = _filteredMessages;

    int photoCount = 0;
    int videoCount = 0;
    for (final m in _messages) {
      final fwd = m['forwarded'] as Map<String, dynamic>?;
      final media = [
        ...List<Map<String, dynamic>>.from(m['media'] ?? []),
        ...List<Map<String, dynamic>>.from(fwd?['media'] ?? []),
      ];
      photoCount += media.where((x) => x['kind'] == 'photo').length;
      videoCount += media.where((x) => x['kind'] == 'video').length;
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 20, 18, 14),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [cs.primary, cs.primary.withValues(alpha: 0.72)],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(Icons.checklist_rounded, color: cs.onPrimary, size: 22),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(_title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15), overflow: TextOverflow.ellipsis),
                            Text('Topic #2717', style: TextStyle(fontSize: 11.5, color: cs.onSurface.withValues(alpha: 0.55))),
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
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Container(height: 1, color: cs.onSurface.withValues(alpha: 0.08)),
                ),
                const SizedBox(height: 10),

                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    children: [
                      const _SidebarSectionLabel('To-Dos'),
                      _NavTile(icon: Icons.forum_outlined, label: 'All Messages', count: _messages.length, selected: _filter == NavFilter.all, onTap: () => setState(() => _filter = NavFilter.all)),
                      _NavTile(icon: Icons.push_pin_outlined, label: 'Pinned', count: _messages.where((m) => _localMeta[m['id'].toString()]?['pinned'] == true).length, selected: _filter == NavFilter.pinned, onTap: () => setState(() => _filter = NavFilter.pinned)),
                      _NavTile(icon: Icons.archive_outlined, label: 'Done Archive', count: _archived.length, selected: _filter == NavFilter.archived, onTap: () => setState(() => _filter = NavFilter.archived)),

                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
                        child: Container(height: 1, color: cs.onSurface.withValues(alpha: 0.08)),
                      ),
                      const _SidebarSectionLabel('Categories'),
                      _NavTile(icon: Icons.bug_report_outlined, label: 'Bugs', count: _messages.where((m) => _effectiveTags(m).contains('Bug')).length, selected: _filter == NavFilter.bugs, onTap: () => setState(() => _filter = NavFilter.bugs)),
                      _NavTile(icon: Icons.lightbulb_outline_rounded, label: 'Features', count: _messages.where((m) => _effectiveTags(m).contains('Feature')).length, selected: _filter == NavFilter.features, onTap: () => setState(() => _filter = NavFilter.features)),
                      _NavTile(icon: Icons.design_services_outlined, label: 'Changes', count: _messages.where((m) => _effectiveTags(m).contains('Change')).length, selected: _filter == NavFilter.changes, onTap: () => setState(() => _filter = NavFilter.changes)),
                      _NavTile(icon: Icons.auto_awesome_outlined, label: 'AI Summary', count: _aiFeaturesSummary.length + _aiBugsSummary.length, selected: _filter == NavFilter.aiSummary, onTap: () => setState(() => _filter = NavFilter.aiSummary)),

                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
                        child: Container(height: 1, color: cs.onSurface.withValues(alpha: 0.08)),
                      ),
                      const _SidebarSectionLabel('Media & Links'),
                      _NavTile(icon: Icons.photo_outlined, label: 'Photos', count: photoCount, selected: _filter == NavFilter.photos, onTap: () => setState(() => _filter = NavFilter.photos)),
                      _NavTile(icon: Icons.videocam_outlined, label: 'Videos', count: videoCount, selected: _filter == NavFilter.videos, onTap: () => setState(() => _filter = NavFilter.videos)),
                      _NavTile(icon: Icons.link_rounded, label: 'Links', count: null, selected: _filter == NavFilter.links, onTap: () => setState(() => _filter = NavFilter.links)),
                    ],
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
                              _lastSync.isNotEmpty ? _lastSync : 'Not synced yet',
                              style: TextStyle(fontSize: 11.5, color: cs.onSurface.withValues(alpha: 0.80)),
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
                      if (_batchMode && _selectedIds.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: cs.error, foregroundColor: Colors.white),
                          onPressed: _busy ? null : () => _confirmDelete(_selectedIds.toList()),
                          icon: const Icon(Icons.delete_outline_rounded, size: 17),
                          label: Text('Delete (${_selectedIds.length})'),
                        ),
                      ],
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
                      : items.isEmpty
                          ? Center(child: Text('No messages match this filter.', style: TextStyle(color: cs.onSurface.withValues(alpha: 0.6))))
                          : ListView.builder(
                              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                              itemCount: items.length,
                              itemBuilder: (ctx, index) => _buildMessageCard(items[index]),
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

  Widget _buildMediaList(List<dynamic> mediaList) {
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
            return GestureDetector(
              onTap: () => _openLightbox(File(path).existsSync() ? path : thumb),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280, maxWidth: 420),
                  child: Image.file(File(thumb), fit: BoxFit.contain),
                ),
              ),
            );
          }
          if (kind == 'video') {
            final path = (item['path'] ?? '').toString();
            final thumb = (item['thumb'] ?? '').toString();
            final dur = (item['duration'] ?? '').toString();
            return InkWell(
              onTap: path.isNotEmpty ? () => _openExternal(path) : null,
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (thumb.isNotEmpty && File(thumb).existsSync())
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.file(File(thumb), width: 72, height: 72, fit: BoxFit.cover),
                      )
                    else
                      const Icon(Icons.play_circle_fill_rounded, size: 42),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Video Attachment', style: TextStyle(fontWeight: FontWeight.w600)),
                        if (dur.isNotEmpty) Text('Duration: $dur', style: const TextStyle(fontSize: 12)),
                        const SizedBox(height: 4),
                        Text('Click to play', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.primary)),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }
          return Chip(label: Text('${item['title'] ?? 'Media'}'));
        }).toList(),
      ),
    );
  }

  Widget _buildHighlightedText(String text, ColorScheme cs, {double fontSize = 14, double height = 1.5}) {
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

  Widget _buildMessageCard(Map<String, dynamic> m) {
    final cs = Theme.of(context).colorScheme;
    final id = m['id'] as int;
    final meta = Map<String, dynamic>.from(_localMeta[id.toString()] ?? {});
    final pinned = meta['pinned'] == true;
    final tags = _effectiveTags(m);
    final isDualMatch = tags.length >= 2;
    final fwd = m['forwarded'] as Map<String, dynamic>?;
    final text = (m['plain_text'] ?? '').toString();
    final reactions = List<Map<String, dynamic>>.from(m['reactions'] ?? []);

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_batchMode)
            Checkbox(
              value: _selectedIds.contains(id),
              onChanged: (v) => setState(() {
                if (v == true) {
                  _selectedIds.add(id);
                } else {
                  _selectedIds.remove(id);
                }
              }),
            ),
          Expanded(
            child: Card(
              color: (pinned || isDualMatch)
                  ? Color.alphaBlend(
                      (pinned ? cs.primary : cs.error).withValues(alpha: 0.08),
                      cs.surface,
                    )
                  : cs.surface,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          '${m['from_name'] ?? 'Unknown'}',
                          style: TextStyle(fontWeight: FontWeight.w700, color: cs.primary, fontSize: 13.5),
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
                            onPressed: () => _confirmDelete([id]),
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
                            _buildMediaList(List<dynamic>.from(fwd['media'] ?? [])),
                            if ((fwd['plain_text'] ?? '').toString().isNotEmpty)
                              _buildHighlightedText(fwd['plain_text'].toString(), cs, fontSize: 13.5, height: 1.45),
                          ],
                        ),
                      ),
                    _buildMediaList(List<dynamic>.from(m['media'] ?? [])),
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
                          (m['full_date'] ?? m['time'] ?? '').toString(),
                          style: TextStyle(fontSize: 11, color: cs.onSurface.withValues(alpha: 0.55)),
                        ),
                      ],
                    ),
                  ],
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
      title: 'Auto Redial & Call Screen Controls',
      summary: 'Show an Auto Redial popup when a call is unanswered or hung up (when enabled in settings), plus a dedicated Auto Redial button on the call screen.',
      ids: ['#4100', '#6581'],
    ),
    _AiSummaryItem(
      title: 'Call Recording Logs in Contact Info & Share Button',
      summary: 'Display call recording logs in Contact Info below Social (matching Recent Activity & recording log container design) that open the player on tap, plus a Share button above the info container in the player.',
      ids: ['#5151'],
    ),
    _AiSummaryItem(
      title: 'Multi-Account Contact Save & Copy',
      summary: 'Allow saving a contact to multiple Gmail/account sources at once via checkboxes, and copying a contact to other Gmail/sources in addition to moving.',
      ids: ['#5423'],
    ),
    _AiSummaryItem(
      title: 'SMS-Based Find My Device',
      summary: 'Trigger DND, callback, fake power-off/screen-off, SMS location sharing, or ring command via SMS (referencing de.nulide.findmydevice).',
      ids: ['#5463'],
    ),
    _AiSummaryItem(
      title: 'Flash Response',
      summary: 'Add Flash Response with blink and steady modes plus brightness adjustments on supported devices (using Flash Dim source code).',
      ids: ['#5782'],
    ),
    _AiSummaryItem(
      title: 'Fake Call ("Phone About to Explode" & Audio)',
      summary: 'Add a "Your phone is about to explode" fake call preset (Call 100, 911, power off, use Shizuku to fix) and add audio support to fake calls.',
      ids: ['#5928', '#11031'],
    ),
    _AiSummaryItem(
      title: 'Auto-Dismiss "Recording Saved" Notification',
      summary: 'Automatically dismiss the "Recording saved" notification after 30s or 1 min if the user does not interact with it.',
      ids: ['#6699'],
    ),
    _AiSummaryItem(
      title: 'Contact PFP Call Background & Wallpaper Opacity/Blur',
      summary: 'Use the contact profile picture (PFP) as the incoming/in-call background (with fallback), add customizable call backgrounds, wallpaper opacity control, and customizable blur.',
      ids: ['#7822', '#9687', '#14557', '#14733'],
    ),
    _AiSummaryItem(
      title: 'Rich Notes (Attachments, Markdown, Numbered Lists, Fullscreen)',
      summary: 'Attach files, photos, and videos in Notes; support Markdown and numbered lists; add a fullscreen expand button in ongoing call notes & floating popup; add call reminders integrated with Ringtone Manager.',
      ids: ['#8986', '#11604', '#11607'],
    ),
    _AiSummaryItem(
      title: 'Animated App Icons & Variants (Ever Dialer & Ever SMS)',
      summary: 'Add animated, useful app icons with multiple variants for both Ever Dialer and Ever SMS.',
      ids: ['#9701', '#13339'],
    ),
    _AiSummaryItem(
      title: 'Call Answer Bubble vs. Fullscreen Behavior',
      summary: 'Keep calls answered from a notification in fullscreen instead of shrinking to a bubble when entered via notification.',
      ids: ['#10144'],
    ),
    _AiSummaryItem(
      title: 'Docs, Updater, PC Call Screens & Silent Incoming Notification',
      summary: 'Update README & About HTML with mobile links; add a dismissible feature banner in mobile Settings; add a custom-install-script updater; add incoming/ongoing call screens to PC; support silent mode for incoming call notifications.',
      ids: ['#10192'],
    ),
    _AiSummaryItem(
      title: 'Whisper Mobile Offline Transcription & Transliteration',
      summary: 'Enhance whisper-mobile (Compose / M3 / Whisper.cpp): import MP3/M4A/WAV, multilingual transcription (Tamil, Hindi, English), AI Model Manager in app-private storage, and offline Roman transliteration for Tamil & Hindi.',
      ids: ['#10576'],
    ),
    _AiSummaryItem(
      title: 'Pill Nav Bar Height, Floating Cards & Material Expressive UI',
      summary: 'Option to increase pill nav bar height; place flat buttons inside a rounded semi-transparent floating card; add Material Expressive UI; add vertical pill bar scroll transition animations.',
      ids: ['#11042', '#13666', '#13942', '#15248'],
    ),
    _AiSummaryItem(
      title: 'Customizable In-Call Menu & Speaker Placement',
      summary: 'Make the in-call menu customizable so users can place Speaker in place of Notes or reorder actions.',
      ids: ['#11315', '#11316'],
    ),
    _AiSummaryItem(
      title: 'VIP / Favorite Contacts Bypass Silent & DND',
      summary: 'Allow calls from designated VIP or Favorite contacts to bypass Silent and Do Not Disturb (DND) modes.',
      ids: ['#11659'],
    ),
    _AiSummaryItem(
      title: 'SMS Filtering, SIM Labels, Collapsed Popups & Localization',
      summary: 'Generic keyword-based transactions & spam detection; regex SMS blocking; SIM label in messages; optional auto-delete for recordings <5s; collapsed SMS popups for OTP privacy; faster screen animations; second dialpad language; Russian localization.',
      ids: ['#11663', '#11672'],
    ),
    _AiSummaryItem(
      title: 'Rename/Export Recordings, SQLite Index & Contact Recorded Calls',
      summary: 'Rename call recordings; export/save in-app recordings to device storage; add local SQLite/Room indexing & caching for 21,000+ recordings; show a "Recorded calls" section on contact details pulled straight from the folder.',
      ids: ['#11792', '#15066', '#15113', '#15238'],
    ),
    _AiSummaryItem(
      title: 'SMS Notification Topics, Custom Backgrounds & Settings Styling',
      summary: 'Add SMS notification topics; more custom backgrounds across the app; pure white/black settings back-button & heading pills with shadows; larger contact name & phone number in SMS and call recorder logs.',
      ids: ['#12731', '#12757', '#12776', '#14840'],
    ),
    _AiSummaryItem(
      title: 'Answer Styles & Drawing-Based Answer/Decline',
      summary: 'Add new call answer styles including drawing-based answer and decline gestures.',
      ids: ['#13076', '#14127'],
    ),
    _AiSummaryItem(
      title: 'Ever Notif Shade (Forked from Spectra)',
      summary: 'Fork Spectra into "Ever Notif Shade" with System UI Tuner app list, lockscreen support, Android widgets, volume styles, and power menu.',
      ids: ['#13098'],
    ),
    _AiSummaryItem(
      title: 'SMS Emoji Reactions, Media, Bubble Styles & Floating Close',
      summary: 'Integrate emoji reactions and file/picture/audio sending (Quik SMS); voicemail integration (AukDialer); chat bubble style picker; quick close/drag-to-X for SMS floating bubble; resend button for failed SMS.',
      ids: ['#13336', '#13339', '#13403', '#13857'],
    ),
    _AiSummaryItem(
      title: 'Simplified Transaction, OTP & Notification Organizer',
      summary: 'Simplified transaction notifications (amount, bank, merchant) and easy-to-read OTP notifications with direct WhatsApp share (referencing SMS Organizer / ClearSMS).',
      ids: ['#14082', '#14083', '#14084', '#14851'],
    ),
    _AiSummaryItem(
      title: 'Automatic Audio Routing to Answered Device (Bluetooth / Car)',
      summary: 'Route call audio automatically to whichever device answered the call (Bluetooth headset or Android Auto car unit vs. phone).',
      ids: ['#14014', '#14015', '#14016', '#14021'],
    ),
    _AiSummaryItem(
      title: 'Letter-Based Contact Avatar Colors & Styles',
      summary: 'Assign distinct avatar colors based on the first letter of the contact name, with Vivid / Muted / Single / Tonal / Dynamic / Gradient style toggles.',
      ids: ['#14407'],
    ),
    _AiSummaryItem(
      title: 'Roundness & Icon Shape Adaptation for Popups & Floating Menu',
      summary: 'Adapt missed call and ongoing call popup UI to app roundness settings, and apply icon shape/size settings to the floating menu.',
      ids: ['#14390', '#14416'],
    ),
    _AiSummaryItem(
      title: 'Auto Backup UI & Play Store Haptics Test',
      summary: 'Update Auto Backup UI and prepare test version update for Ever Haptics Play Store public release.',
      ids: ['#14622', '#14776'],
    ),
    _AiSummaryItem(
      title: 'A–Z Linear Navigation & Golden Ratio Results',
      summary: 'Linear finger motion A–Z navigation that highlights matching numbers/names, blurs others, and displays results in golden-ratio style.',
      ids: ['#15302'],
    ),
    _AiSummaryItem(
      title: 'Global Alerts Text',
      summary: 'Implement consistent alerts text across all apps.',
      ids: ['#3366'],
    ),
  ];

  static const List<_AiSummaryItem> _aiBugsSummary = [
    _AiSummaryItem(
      title: 'Outgoing Call Silent / No Audio After First Call',
      summary: 'Outgoing calls connect with no two-way audio; incoming calls work fine. Swiping EverDialer from Recents fixes the first outgoing call, then subsequent outgoing calls have no audio again.',
      ids: ['#13791', '#14990', '#15032'],
    ),
    _AiSummaryItem(
      title: 'Wireless Headset Speaker Stays On',
      summary: 'When connected to a wireless headset, the phone speaker fails to turn off.',
      ids: ['#7784'],
    ),
    _AiSummaryItem(
      title: 'Android Auto Sound Routed to Phone Instead of Car',
      summary: 'Answering a call via Android Auto routes audio to the phone instead of the car, forcing manual switching while driving.',
      ids: ['#14015'],
    ),
    _AiSummaryItem(
      title: 'White / Blank Screen After Call Ends',
      summary: 'After every call ends, the screen turns completely white for a few seconds before returning to the previous screen.',
      ids: ['#9585'],
    ),
    _AiSummaryItem(
      title: 'Extra Beep/Buzz Before Ringtone on Incoming Call',
      summary: 'Ever Dialer plays 1–2 short beep/buzz sounds before the user selected default ringtone starts.',
      ids: ['#9586'],
    ),
    _AiSummaryItem(
      title: 'Lag Returning from ECR & 10s Post-Call Lag',
      summary: 'Slight lag when navigating back from ECR to Settings, and app becomes laggy for ~10 seconds after a call ends.',
      ids: ['#7565', '#14427'],
    ),
    _AiSummaryItem(
      title: 'Slow Initial Launch & Delayed Call Screen',
      summary: 'Slow startup on initial opening, delayed display of incoming/outgoing call screens, and missing settings options on Android 10.',
      ids: ['#15148'],
    ),
    _AiSummaryItem(
      title: 'Crash When Deleting a Conversation',
      summary: 'App crashes or returns to home screen when deleting an SMS conversation.',
      ids: ['#9429'],
    ),
    _AiSummaryItem(
      title: 'Crash on Ring Haptics Settings',
      summary: 'Any settings related to Ring Haptics cause the app to crash.',
      ids: ['#11413'],
    ),
    _AiSummaryItem(
      title: 'Speaker Action Button Freezes UI',
      summary: 'Tapping the speaker action button causes the button to freeze/get stuck and makes the UI unresponsive briefly.',
      ids: ['#11840'],
    ),
    _AiSummaryItem(
      title: 'SMS Notification Not Cleared After Opening',
      summary: 'SMS notifications remain in the shade even after the message is opened.',
      ids: ['#11079'],
    ),
    _AiSummaryItem(
      title: 'Missed Call Notifications Missing & Stuck Launcher Badge',
      summary: 'Missed call notifications not arriving (#11341), and launcher badge shows 2 stuck missed calls even when there are zero missed calls (#14761).',
      ids: ['#11341', '#14761'],
    ),
    _AiSummaryItem(
      title: 'Missed Call Popup Shows When Toggle Is Off & Wrong Colors',
      summary: 'Missed call popup still appears even when disabled in settings (#15331), and popup colors need fixing (#14390).',
      ids: ['#14390', '#15331'],
    ),
    _AiSummaryItem(
      title: 'SMS Privacy Leak on Lock Screen',
      summary: 'Full SMS content is visible on the lock screen with no setting to hide it.',
      ids: ['#13339'],
    ),
    _AiSummaryItem(
      title: 'Auto Redial & Fake Call Bugs',
      summary: 'Auto redial malfunctions (#10123, #14337) and fake call has bugs (#11031).',
      ids: ['#10123', '#11031', '#14337'],
    ),
    _AiSummaryItem(
      title: 'SMS Chat Appearance Wallpaper Broken',
      summary: 'Wallpaper option in SMS chat appearance settings does not work properly.',
      ids: ['#12731'],
    ),
    _AiSummaryItem(
      title: 'Random Icon Shapes Not Applying in Settings',
      summary: 'Random shapes for icons in settings are not applying properly.',
      ids: ['#14055'],
    ),
    _AiSummaryItem(
      title: 'Wasted Space Under Reduced Contact Avatar',
      summary: 'Reducing contact avatar size leaves empty wasted space instead of shifting content up.',
      ids: ['#11201'],
    ),
    _AiSummaryItem(
      title: 'Confusing Call / Back-to-Call Icon Colors',
      summary: 'Call icon appears red instead of blue (#9687), and the "back to call" icon during outgoing calls looks too similar to the hangup icon (#9688).',
      ids: ['#9687', '#9688'],
    ),
    _AiSummaryItem(
      title: 'Arabic RTL Dialpad & Reversed Pull Direction',
      summary: 'In-call dialpad not reversed for Arabic (#13176), reversed sentences (#13196, #13231), and pull buttons moving in the opposite direction (#13225, #13232).',
      ids: ['#13176', '#13196', '#13225', '#13231', '#13232'],
    ),
    _AiSummaryItem(
      title: 'T9 Search Limited to 3 Contacts',
      summary: 'T9 search only displays the first 3 matching contacts instead of all matches.',
      ids: ['#14010'],
    ),
    _AiSummaryItem(
      title: 'Voicemail Bug (Reference AukDialer 0.9.5-alpha)',
      summary: 'Voicemail handling bug needing fix per AukDialer 0.9.5-alpha.',
      ids: ['#13717'],
    ),
    _AiSummaryItem(
      title: '"Recording Saved" Notification Click Broken & Wrong Filename',
      summary: 'Clicking the "Recording saved" notification does nothing in latest beta, and incoming call recording filename issue persists.',
      ids: ['#14598'],
    ),
    _AiSummaryItem(
      title: '"Record Only When Call Answered" Toggle Broken',
      summary: 'The "Record only when call answered" toggle no longer works.',
      ids: ['#15071'],
    ),
    _AiSummaryItem(
      title: 'Fingerprint Prompt Asked on Exit of Call Recordings',
      summary: 'Fingerprint lock asks for authentication both on entry and on exit; should only prompt on entry.',
      ids: ['#14811'],
    ),
    _AiSummaryItem(
      title: 'Slow Loading & Incomplete Search for 21,000+ Recordings',
      summary: 'On-demand folder scanning slows down large recording archives and returns incomplete search results (e.g., 4–5 out of 27).',
      ids: ['#15066', '#15238'],
    ),
    _AiSummaryItem(
      title: 'Stranger Mode Enabled by Default',
      summary: 'Stranger mode is enabled by default even when the user never turned it on.',
      ids: ['#14701'],
    ),
  ];

  List<_AiSummaryItem> get _filteredAiSummaryItems {
    final source = _aiSummaryTab == 'features' ? _aiFeaturesSummary : _aiBugsSummary;
    final q = _searchQuery.trim().toLowerCase();
    if (q.isEmpty) return source;
    return source.where((item) {
      return item.title.toLowerCase().contains(q) ||
          item.summary.toLowerCase().contains(q) ||
          item.ids.any((id) => id.toLowerCase().contains(q));
    }).toList();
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

  Future<void> _openAiSummaryHtml() async {
    final candidates = [
      '${kPaths.dataDir}/ai_summary.html',
      '${Directory.current.path}/data/ai_summary.html',
    ];
    for (final path in candidates) {
      if (File(path).existsSync()) {
        await Process.start('xdg-open', [path], mode: ProcessStartMode.detached);
        return;
      }
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('ai_summary.html not found in data folder.')),
    );
  }

  Widget _buildAiSummaryView(ColorScheme cs) {
    final items = _filteredAiSummaryItems;
    final isFeatures = _aiSummaryTab == 'features';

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
                  border: Border.all(color: cs.onSurface.withValues(alpha: 0.08)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _AiPillButton(
                      label: 'Features',
                      count: _aiFeaturesSummary.length,
                      selected: isFeatures,
                      activeColor: cs.primary,
                      onTap: () => setState(() => _aiSummaryTab = 'features'),
                    ),
                    const SizedBox(width: 4),
                    _AiPillButton(
                      label: 'Bugs',
                      count: _aiBugsSummary.length,
                      selected: !isFeatures,
                      activeColor: cs.error,
                      onTap: () => setState(() => _aiSummaryTab = 'bugs'),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              FilledButton.tonalIcon(
                onPressed: _openAiSummaryHtml,
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('Open HTML'),
              ),
            ],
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
                              const SizedBox(height: 10),
                              Wrap(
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
                                      ],
                                    ),
                                  );
                                }).toList(),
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
      padding: const EdgeInsets.only(bottom: 3),
      child: Material(
        color: selected ? cs.primary.withValues(alpha: 0.16) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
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
