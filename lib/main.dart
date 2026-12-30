import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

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
    // GNOME / Fedora Libadwaita inspired color schemes
    const adwaitaBlueDark = Color(0xFF3584E4);
    const adwaitaBlueLight = Color(0xFF1C71D8);

    final darkTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: const ColorScheme.dark(
        primary: adwaitaBlueDark,
        onPrimary: Colors.white,
        surface: Color(0xFF303030),
        onSurface: Color(0xFFFFFFFF),
        surfaceContainerLow: Color(0xFF242424),
        surfaceContainerLowest: Color(0xFF1E1E1E),
        outlineVariant: Color(0xFF424242),
        error: Color(0xFFF66151),
      ),
      scaffoldBackgroundColor: const Color(0xFF1E1E1E),
      cardTheme: CardThemeData(
        color: const Color(0xFF303030),
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Color(0xFF3F3F3F), width: 1),
        ),
      ),
    );

    final lightTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: const ColorScheme.light(
        primary: adwaitaBlueLight,
        onPrimary: Colors.white,
        surface: Color(0xFFFFFFFF),
        onSurface: Color(0xFF2E3436),
        surfaceContainerLow: Color(0xFFEBEBEB),
        surfaceContainerLowest: Color(0xFFFAFAFA),
        outlineVariant: Color(0xFFDCDCDC),
        error: Color(0xFFE01B24),
      ),
      scaffoldBackgroundColor: const Color(0xFFFAFAFA),
      cardTheme: CardThemeData(
        color: const Color(0xFFFFFFFF),
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Color(0xFFE0E0E0), width: 1),
        ),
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

enum NavFilter { all, pinned, bugs, features, changes, photos, videos, links, archived }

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
  <rect width="128" height="128" rx="28" fill="#3584E4"/>
  <path d="M36 44h56M36 64h56M36 84h36" stroke="#fff" stroke-width="10" stroke-linecap="round"/>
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
                bottom: PreferredSize(
                  preferredSize: const Size.fromHeight(1),
                  child: Divider(height: 1, color: cs.outlineVariant),
                ),
              ),
              body: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: ListView(
                    padding: const EdgeInsets.all(24),
                    children: [
                      const _SidebarSectionLabel('Appearance'),
                      Card(
                        child: SwitchListTile(
                          secondary: Icon(widget.isDark ? Icons.dark_mode_rounded : Icons.light_mode_rounded),
                          title: const Text('Dark Mode'),
                          subtitle: const Text('Use GNOME Adwaita dark theme'),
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
                          leading: const Icon(Icons.folder_open_rounded),
                          title: const Text('Data Folder'),
                          subtitle: Text(kPaths.dataDir, maxLines: 2, overflow: TextOverflow.ellipsis),
                          trailing: OutlinedButton(
                            onPressed: () async {
                              await _changeDataFolder();
                              if (ctx.mounted) setPage(() {});
                            },
                            child: const Text('Change…'),
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      const _SidebarSectionLabel('Telegram'),
                      Card(
                        child: ListTile(
                          leading: Icon(_authorized ? Icons.verified_user_rounded : Icons.vpn_key_rounded),
                          title: Text(_authorized ? 'Connected as $_meName' : 'Not connected'),
                          subtitle: const Text('Telethon session for EverlastingAndroidTweak #2717'),
                          trailing: _authorized
                              ? OutlinedButton(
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
                          leading: Icon(Icons.cleaning_services_rounded, color: cs.error),
                          title: Text('Clear Data', style: TextStyle(color: cs.error, fontWeight: FontWeight.w600)),
                          subtitle: const Text('Clear local chat, unlink Telegram, or uninstall'),
                          trailing: OutlinedButton(
                            style: OutlinedButton.styleFrom(foregroundColor: cs.error),
                            onPressed: _busy
                                ? null
                                : () async {
                                    await _showClearDataDialog();
                                    if (ctx.mounted) setPage(() {});
                                  },
                            child: const Text('Clear…'),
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
                secondary: const Icon(Icons.bug_report_rounded),
                title: const Text('Bugs'),
              ),
              CheckboxListTile(
                value: isFeature,
                onChanged: (v) => setDlg(() => isFeature = v == true),
                secondary: const Icon(Icons.auto_awesome_rounded),
                title: const Text('Features'),
              ),
              CheckboxListTile(
                value: isChange,
                onChanged: (v) => setDlg(() => isChange = v == true),
                secondary: const Icon(Icons.palette_rounded),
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
          // ── GNOME Libadwaita Left Sidebar ──
          Container(
            width: 268,
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              border: Border(right: BorderSide(color: cs.outlineVariant, width: 1)),
            ),
            child: Column(
              children: [
                // Sidebar Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: cs.primary,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Icons.checklist_rounded, color: Colors.white),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(_title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15), overflow: TextOverflow.ellipsis),
                            Text('Topic #2717', style: TextStyle(fontSize: 12, color: cs.onSurface.withValues(alpha: 0.65))),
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
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(_busy && _syncProgress.isNotEmpty ? _syncProgress : 'Refresh from Telegram', overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _authorized ? _confirmUnlink : _showLoginDialog,
                      icon: Icon(_authorized ? Icons.verified_user_rounded : Icons.vpn_key_rounded, size: 17),
                      label: Text(_authorized ? 'Connected ($_meName)' : 'Connect Telegram', overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ),

                const SizedBox(height: 12),
                Divider(height: 1, color: cs.outlineVariant),
                const SizedBox(height: 8),

                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    children: [
                      const _SidebarSectionLabel('To-Dos'),
                      _NavTile(icon: Icons.inbox_rounded, label: 'All Messages', count: _messages.length, selected: _filter == NavFilter.all, onTap: () => setState(() => _filter = NavFilter.all)),
                      _NavTile(icon: Icons.push_pin_rounded, label: 'Pinned', count: _messages.where((m) => _localMeta[m['id'].toString()]?['pinned'] == true).length, selected: _filter == NavFilter.pinned, onTap: () => setState(() => _filter = NavFilter.pinned)),
                      _NavTile(icon: Icons.done_all_rounded, label: 'Done Archive', count: _archived.length, selected: _filter == NavFilter.archived, onTap: () => setState(() => _filter = NavFilter.archived)),

                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
                        child: Divider(height: 1, color: cs.outlineVariant),
                      ),
                      const _SidebarSectionLabel('Categories'),
                      _NavTile(icon: Icons.bug_report_rounded, label: 'Bugs', count: _messages.where((m) => _effectiveTags(m).contains('Bug')).length, selected: _filter == NavFilter.bugs, onTap: () => setState(() => _filter = NavFilter.bugs)),
                      _NavTile(icon: Icons.auto_awesome_rounded, label: 'Features', count: _messages.where((m) => _effectiveTags(m).contains('Feature')).length, selected: _filter == NavFilter.features, onTap: () => setState(() => _filter = NavFilter.features)),
                      _NavTile(icon: Icons.palette_rounded, label: 'Changes', count: _messages.where((m) => _effectiveTags(m).contains('Change')).length, selected: _filter == NavFilter.changes, onTap: () => setState(() => _filter = NavFilter.changes)),

                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
                        child: Divider(height: 1, color: cs.outlineVariant),
                      ),
                      const _SidebarSectionLabel('Media & Links'),
                      _NavTile(icon: Icons.photo_library_rounded, label: 'Photos', count: photoCount, selected: _filter == NavFilter.photos, onTap: () => setState(() => _filter = NavFilter.photos)),
                      _NavTile(icon: Icons.videocam_rounded, label: 'Videos', count: videoCount, selected: _filter == NavFilter.videos, onTap: () => setState(() => _filter = NavFilter.videos)),
                      _NavTile(icon: Icons.link_rounded, label: 'Links', count: null, selected: _filter == NavFilter.links, onTap: () => setState(() => _filter = NavFilter.links)),
                    ],
                  ),
                ),

                Divider(height: 1, color: cs.outlineVariant),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(Icons.sync_rounded, size: 15, color: cs.onSurface.withValues(alpha: 0.55)),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Last synced',
                              style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: cs.onSurface.withValues(alpha: 0.55)),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _lastSync.isNotEmpty ? _lastSync : 'Not synced yet',
                              style: TextStyle(fontSize: 11.5, color: cs.onSurface.withValues(alpha: 0.85)),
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
                // GNOME HeaderBar
                Container(
                  height: 60,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLowest,
                    border: Border(bottom: BorderSide(color: cs.outlineVariant, width: 1)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 38,
                          child: TextField(
                            controller: _searchCtrl,
                            onChanged: (v) => setState(() => _searchQuery = v),
                            decoration: InputDecoration(
                              hintText: 'Search to-dos, senders, tags…',
                              prefixIcon: const Icon(Icons.search_rounded, size: 19),
                              contentPadding: EdgeInsets.zero,
                              filled: true,
                              fillColor: cs.surface,
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide(color: cs.outlineVariant)),
                              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide(color: cs.outlineVariant)),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text('${items.length} items', style: TextStyle(fontSize: 12, color: cs.onSurface.withValues(alpha: 0.65))),
                      const SizedBox(width: 12),
                      FilterChip(
                        selected: _batchMode,
                        label: const Text('Select'),
                        avatar: const Icon(Icons.checklist_rtl_rounded, size: 16),
                        onSelected: (v) => setState(() {
                          _batchMode = v;
                          if (!v) _selectedIds.clear();
                        }),
                      ),
                      if (_batchMode && _selectedIds.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: cs.error),
                          onPressed: _busy ? null : () => _confirmDelete(_selectedIds.toList()),
                          icon: const Icon(Icons.delete_rounded, size: 17),
                          label: Text('Delete (${_selectedIds.length})'),
                        ),
                      ],
                      const SizedBox(width: 6),
                      IconButton(
                        onPressed: _openSettingsPage,
                        tooltip: 'Settings',
                        icon: const Icon(Icons.settings_rounded),
                      ),
                    ],
                  ),
                ),

                // Message Cards Feed
                Expanded(
                  child: items.isEmpty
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
              shape: (pinned || isDualMatch)
                  ? RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: pinned ? cs.primary : cs.error.withValues(alpha: 0.7), width: 1.5),
                    )
                  : null,
              child: Padding(
                padding: const EdgeInsets.all(14),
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
                        Text('#$id', style: TextStyle(fontSize: 11.5, color: cs.onSurface.withValues(alpha: 0.55))),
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
                            icon: Icon(Icons.push_pin_rounded, size: 17, color: pinned ? cs.primary : cs.onSurface.withValues(alpha: 0.55)),
                            onPressed: () => _togglePin(id),
                            tooltip: 'Pin',
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: Icon(Icons.label_outline_rounded, size: 17, color: cs.onSurface.withValues(alpha: 0.55)),
                            onPressed: () => _showTagDialog(m),
                            tooltip: 'Tag (Bugs / Features / Changes)',
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: Icon(Icons.delete_outline_rounded, size: 17, color: cs.error),
                            onPressed: () => _confirmDelete([id]),
                            tooltip: 'Mark Done & Delete from Telegram',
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
