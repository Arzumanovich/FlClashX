import 'dart:async';
import 'dart:io';

import 'package:fl_clash/common/app_routing_tools.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

/// Readable names of the chosen apps: «Codex — песочница
/// (codex-windows-sandbox-service)» instead of the bare executable name. The
/// name comes from a short list of known helpers first, then from the
/// program's own description in its version resource.

/// A known helper: its executable name, a part of its path that tells it
/// apart, and its name in Russian and English.
class _Known {
  const _Known(this.exe, this.ru, this.en, {this.path = ''});

  final String exe;
  final String path;
  final String ru;
  final String en;
}

const _known = [
  _Known(
    'node',
    'Codex — среда выполнения',
    'Codex — runtime',
    path: 'openai.codex',
  ),
  _Known(
    'node',
    'Codex — управление компьютером',
    'Codex — computer use',
    path: 'cua_node',
  ),
  _Known(
    'codex-computer-use-swift',
    'Codex — управление компьютером',
    'Codex — computer use',
  ),
  _Known(
    'codex-windows-sandbox-service',
    'Codex — песочница',
    'Codex — sandbox',
  ),
  _Known('codex', 'Codex — агент', 'Codex — agent'),
  _Known('chatgpt', 'ChatGPT', 'ChatGPT'),
  _Known('claude', 'Claude', 'Claude'),
  _Known('cowork-svc', 'Claude — служба Cowork', 'Claude — Cowork service'),
  _Known('braveupdate', 'Brave — обновление', 'Brave — updater'),
  _Known('brave', 'Brave', 'Brave'),
  _Known('whatsapp.root', 'WhatsApp', 'WhatsApp'),
  _Known('whatsapp', 'WhatsApp', 'WhatsApp'),
  _Known('telegram', 'Telegram', 'Telegram'),
  _Known('msedgewebview2', 'Edge WebView2', 'Edge WebView2'),
  _Known('update', 'Обновление', 'Updater', path: r'\squirrel'),
];

bool get _russian => (Platform.localeName).toLowerCase().startsWith('ru');

/// The executable's name without .exe, as the list showed it before.
String appExeName(String path) =>
    p.windows.basenameWithoutExtension(path.replaceAll('/', r'\'));

/// The readable part of a name, or null when there is none better than the
/// executable's own name.
String? appFriendlyName(String path, ProgramInfo? info) {
  final exe = appExeName(path).toLowerCase();
  final lower = path.toLowerCase();
  for (final known in _known) {
    if (known.exe == exe &&
        (known.path.isEmpty || lower.contains(known.path))) {
      return _russian ? known.ru : known.en;
    }
  }
  for (final text in [info?.description ?? '', info?.product ?? '']) {
    final name = text.trim();
    if (name.isNotEmpty && name.length <= 60) {
      return name;
    }
  }
  return null;
}

/// «Name (exe)», or the executable's name alone when the name says nothing
/// more.
String appDisplayName(String path, ProgramInfo? info) {
  final exe = appExeName(path);
  final name = appFriendlyName(path, info);
  if (name == null || name.toLowerCase() == exe.toLowerCase()) {
    return exe;
  }
  return '$name ($exe)';
}

/// The version resources read so far, by path; the views ask for theirs
/// with [AppProgramInfoNotifier.request].
class AppProgramInfoNotifier extends Notifier<Map<String, ProgramInfo>> {
  final _asked = <String>{};
  final _pending = <String>{};
  Timer? _batch;

  @override
  Map<String, ProgramInfo> build() {
    ref.onDispose(() => _batch?.cancel());
    return const {};
  }

  /// Reads the ones not read yet, a moment later and in one call.
  void request(Iterable<String> paths) {
    if (!Platform.isWindows) {
      return;
    }
    for (final path in paths) {
      if (path.isNotEmpty && !path.startsWith('@') && _asked.add(path)) {
        _pending.add(path);
      }
    }
    if (_pending.isEmpty || _batch != null) {
      return;
    }
    _batch = Timer(const Duration(milliseconds: 100), () {
      _batch = null;
      unawaited(_load());
    });
  }

  /// The names of [paths] once read, for those who wait for them.
  Future<Map<String, ProgramInfo>> ensure(Iterable<String> paths) async {
    request(paths);
    _batch?.cancel();
    _batch = null;
    await _load();
    return state;
  }

  Future<void> _load() async {
    if (_pending.isEmpty) {
      return;
    }
    final paths = _pending.toList();
    _pending.clear();
    final infos = await describePrograms(paths);
    if (infos.isNotEmpty) {
      state = {...state, ...infos};
    }
  }
}

final appProgramInfoProvider =
    NotifierProvider<AppProgramInfoNotifier, Map<String, ProgramInfo>>(
      AppProgramInfoNotifier.new,
    );
