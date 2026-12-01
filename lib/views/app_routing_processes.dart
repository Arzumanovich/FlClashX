import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/app_routing.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' show dirname;

/// One executable and every running process started from it.
class RunningExecutable {
  const RunningExecutable({
    required this.path,
    required this.name,
    this.description = '',
    this.company = '',
    this.product = '',
    this.version = '',
    this.signer = '',
    this.started = '',
    this.pids = const [],
    this.parents = const [],
    this.remotes = const [],
  });

  final String path;
  final String name;
  final String description;
  final String company;
  final String product;
  final String version;

  /// The Authenticode signer and the signature's status; read only for the
  /// report, since checking every file takes seconds.
  final String signer;
  final String started;
  final List<int> pids;

  /// The executables of the processes that started this one.
  final List<String> parents;

  /// The addresses its processes hold open connections to, as Windows sees
  /// them (outside the proxy too).
  final List<String> remotes;

  /// The name a person knows the program by.
  String get title => description.isNotEmpty ? description : name;

  static RunningExecutable fromJson(Map<String, Object?> json) {
    String text(String key) => json[key]?.toString().trim() ?? '';
    List<T> list<T>(String key, T? Function(Object?) item) {
      final value = json[key];
      final values = value is List ? value : [?value];
      return [for (final entry in values) ?item(entry)];
    }

    return RunningExecutable(
      path: text('path'),
      name: text('name'),
      description: text('description'),
      company: text('company'),
      product: text('product'),
      version: text('version'),
      signer: text('signer'),
      started: text('started'),
      pids: list('pids', (value) => int.tryParse('$value')),
      parents: list('parents', (value) => value?.toString()),
      remotes: list('remotes', (value) => value?.toString()),
    );
  }
}

/// Every running executable with its file details, parents and open
/// connections, from one PowerShell run: Win32_Process carries the parent and
/// path that Get-Process lacks.
Future<List<RunningExecutable>> loadRunningExecutables({
  bool signatures = false,
}) async {
  final script = _processScript.replaceAll(
    '__SIGNATURES__',
    signatures ? r'$true' : r'$false',
  );
  final result = await Process.run(
    'powershell.exe',
    ['-NoProfile', '-NonInteractive', '-Command', script],
    stdoutEncoding: utf8,
  );
  final output = (result.stdout as String).trim();
  if (result.exitCode != 0 || output.isEmpty) {
    return const [];
  }
  final decoded = jsonDecode(output);
  final items = decoded is List ? decoded : [decoded];
  final executables = [
    for (final item in items.whereType<Map>())
      RunningExecutable.fromJson(item.cast<String, Object?>()),
  ]..removeWhere((item) => item.path.isEmpty);
  executables.sort(
    (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
  );
  return executables;
}

const _processScript = r'''
$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$withSignatures = __SIGNATURES__
$processes = @(Get-CimInstance Win32_Process | Select-Object ProcessId, ParentProcessId, Name, ExecutablePath, CreationDate)
$byId = @{}
foreach ($p in $processes) { $byId[[int]$p.ProcessId] = $p }
$net = @{}
foreach ($c in @(Get-NetTCPConnection -State Established)) {
  if ($c.RemoteAddress -in @('127.0.0.1', '::1', '0.0.0.0', '::')) { continue }
  $key = [int]$c.OwningProcess
  if (-not $net.ContainsKey($key)) { $net[$key] = New-Object 'System.Collections.Generic.HashSet[string]' }
  [void]$net[$key].Add("$($c.RemoteAddress):$($c.RemotePort)")
}
$result = foreach ($group in @($processes | Where-Object { $_.ExecutablePath } | Group-Object ExecutablePath)) {
  $path = $group.Name
  $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($path)
  $pids = @($group.Group | ForEach-Object { [int]$_.ProcessId })
  $parents = @($group.Group | ForEach-Object { $byId[[int]$_.ParentProcessId] } | Where-Object { $_ } | ForEach-Object { $_.Name } | Sort-Object -Unique)
  $remotes = @($pids | ForEach-Object { if ($net.ContainsKey($_)) { $net[$_] } } | Sort-Object -Unique)
  $first = $group.Group | Where-Object { $_.CreationDate } | Sort-Object CreationDate | Select-Object -First 1
  $started = ''
  if ($first) { $started = $first.CreationDate.ToString('yyyy-MM-dd HH:mm:ss') }
  $signer = ''
  if ($withSignatures) {
    $signature = Get-AuthenticodeSignature -FilePath $path
    if ($signature.SignerCertificate) {
      $signer = $signature.SignerCertificate.GetNameInfo('SimpleName', $false) + ' (' + $signature.Status + ')'
    } elseif ($signature) {
      $signer = [string]$signature.Status
    }
  }
  [pscustomobject]@{
    path = $path
    name = [IO.Path]::GetFileName($path)
    description = $info.FileDescription
    company = $info.CompanyName
    product = $info.ProductName
    version = $info.FileVersion
    signer = $signer
    started = $started
    pids = $pids
    parents = $parents
    remotes = $remotes
  }
}
ConvertTo-Json -InputObject @($result) -Depth 3 -Compress
''';

/// Where each executable's connections through the core go, by lower-case
/// path: host (or IP) and port, and the node that carries it.
Future<Map<String, Set<String>>> _coreDestinations() async {
  final destinations = <String, Set<String>>{};
  try {
    for (final connection in await coreController.getConnections()) {
      final metadata = connection.metadata;
      if (metadata.processPath.isEmpty) {
        continue;
      }
      final host = metadata.host.isNotEmpty
          ? metadata.host
          : metadata.destinationIP;
      final via = connection.chains.isEmpty ? '' : connection.chains.first;
      destinations
          .putIfAbsent(metadata.processPath.toLowerCase(), () => {})
          .add(
            '$host:${metadata.destinationPort}'
            '${via.isEmpty ? '' : ' → $via'}',
          );
    }
  } catch (_) {
    // The core is stopped: only Windows' own view of connections is left.
  }
  return destinations;
}

String _csvField(String value) => '"${value.replaceAll('"', '""')}"';

/// A spreadsheet of every running program: what it is, who signed it, what
/// started it and where it connects. Semicolon separated with a BOM, the way
/// Excel opens it in a Russian locale.
Future<String> buildProcessReport(
  BuildContext context, {
  required Set<String> routed,
}) async {
  String t(String ru, String en) => appRoutingText(context, ru, en);
  final headers = [
    t('Программа', 'Program'),
    t('Файл', 'File'),
    t('Компания', 'Company'),
    t('Продукт', 'Product'),
    t('Версия', 'Version'),
    t('Подпись', 'Signature'),
    t('Путь', 'Path'),
    'PID',
    t('Запущен из', 'Started by'),
    t('Запущен', 'Started at'),
    t('Через VPN', 'Through VPN'),
    t('Куда обращается (FlClashX)', 'Connects to (FlClashX)'),
    t('Открытые соединения (Windows)', 'Open connections (Windows)'),
  ];
  final yes = t('да', 'yes');
  final executables = await loadRunningExecutables(signatures: true);
  final destinations = await _coreDestinations();
  final rows = [
    headers.map(_csvField).join(';'),
    for (final item in executables)
      [
        item.title,
        item.name,
        item.company,
        item.product,
        item.version,
        item.signer,
        item.path,
        item.pids.join(' '),
        item.parents.join(', '),
        item.started,
        routed.contains(item.path.toLowerCase()) ? yes : '',
        (destinations[item.path.toLowerCase()]?.toList() ?? const [])
            .join('\n'),
        item.remotes.join('\n'),
      ].map(_csvField).join(';'),
  ];
  return '\uFEFF${rows.join('\r\n')}\r\n';
}

Future<void> saveProcessReport(
  BuildContext context, {
  required Set<String> routed,
}) async {
  final report = await buildProcessReport(context, routed: routed);
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  final name =
      'flclashx-processes-${now.year}${two(now.month)}${two(now.day)}-'
      '${two(now.hour)}${two(now.minute)}.csv';
  final saved = await picker.saveFile(
    name,
    Uint8List.fromList(utf8.encode(report)),
  );
  if (saved != null && context.mounted) {
    context.showNotifier(
      appRoutingText(context, 'Отчёт сохранён', 'Report saved'),
    );
  }
}

/// The running programs to choose from: Windows' own and this app's left out,
/// each shown by the name its file gives it.
class RunningAppsDialog extends StatefulWidget {
  const RunningAppsDialog({super.key, required this.selected});

  /// Lower-case paths already chosen.
  final Set<String> selected;

  @override
  State<RunningAppsDialog> createState() => _RunningAppsDialogState();
}

class _RunningAppsDialogState extends State<RunningAppsDialog> {
  late final Future<List<RunningExecutable>> _running = _load();
  final Set<String> _picked = {};
  String _query = '';
  bool _reporting = false;

  Future<List<RunningExecutable>> _load() async {
    final systemRoot = (Platform.environment['SystemRoot'] ?? r'C:\Windows')
        .toLowerCase();
    final ownFolder = dirname(Platform.resolvedExecutable).toLowerCase();
    return [
      for (final item in await loadRunningExecutables())
        if (!item.path.toLowerCase().startsWith(systemRoot) &&
            !item.path.toLowerCase().startsWith(ownFolder))
          item,
    ];
  }

  bool _matches(RunningExecutable item) {
    if (_query.isEmpty) {
      return true;
    }
    final query = _query.toLowerCase();
    return [
      item.title,
      item.name,
      item.company,
      item.path,
    ].any((value) => value.toLowerCase().contains(query));
  }

  Future<void> _report() async {
    setState(() => _reporting = true);
    try {
      await saveProcessReport(context, routed: widget.selected);
    } finally {
      if (mounted) {
        setState(() => _reporting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String ru, String en) => appRoutingText(context, ru, en);
    return AlertDialog(
      title: Text(t('Запущенные приложения', 'Running apps')),
      content: SizedBox(
        width: 560,
        height: 480,
        child: Column(
          children: [
            SearchField(
              hintText: t('Поиск', 'Search'),
              onChanged: (value) => setState(() => _query = value.trim()),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: FutureBuilder<List<RunningExecutable>>(
                future: _running,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final items = (snapshot.data ?? const <RunningExecutable>[])
                      .where(_matches)
                      .toList();
                  if (items.isEmpty) {
                    return Center(
                      child: Text(t('Ничего не найдено', 'Nothing found')),
                    );
                  }
                  return ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final chosen = widget.selected.contains(
                        item.path.toLowerCase(),
                      );
                      final details = [
                        item.name,
                        if (item.company.isNotEmpty) item.company,
                        if (item.remotes.isNotEmpty)
                          t(
                            'соединений: ${item.remotes.length}',
                            'connections: ${item.remotes.length}',
                          ),
                      ].join(' · ');
                      return Tooltip(
                        message: item.path,
                        waitDuration: const Duration(milliseconds: 600),
                        child: ListItem.checkbox(
                          title: Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            chosen
                                ? '$details · ${t('уже в списке', 'already chosen')}'
                                : details,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          value: chosen || _picked.contains(item.path),
                          onChanged: chosen
                              ? null
                              : (value) => setState(() {
                                  if (value == true) {
                                    _picked.add(item.path);
                                  } else {
                                    _picked.remove(item.path);
                                  }
                                }),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton.icon(
          onPressed: _reporting ? null : _report,
          icon: _reporting
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const GlyphIcon(AppGlyphs.export, size: 18),
          label: Text(t('Скачать отчёт', 'Download report')),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t('Отмена', 'Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_picked.toList()),
          child: Text(t('Добавить', 'Add')),
        ),
      ],
    );
  }
}
