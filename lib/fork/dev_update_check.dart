// Fork-only: update check for the "Absorb Dev" test builds of
// AnalogEnby/absorb. Not part of any upstream pull request.
//
// The fork's auto-build workflow publishes each combined build as a
// pre-release tagged `combined-N` and compiles N into the app with
// --dart-define=FORK_DEV_BUILD=N. On launch and when the app comes back to the
// foreground, this asks GitHub for the newest `combined-*` release and offers
// it when its N is higher. Builds without FORK_DEV_BUILD (every official build)
// never check.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../services/update_checker_service.dart';
import '../utils/app_platform.dart';

class ForkDevUpdateCheck {
  static const int currentBuild = int.fromEnvironment('FORK_DEV_BUILD');
  static const _repo = 'AnalogEnby/absorb';
  static const _minGap = Duration(minutes: 30);
  static final _tag = RegExp(r'^combined-(\d+)$');

  static DateTime? _lastCheck;
  static int? _offeredBuild;
  static bool _busy = false;

  static bool get enabled =>
      currentBuild > 0 && !kIsWeb && AppPlatform.isAndroid;

  /// Looks for a newer dev build and shows the prompt. Safe to call often:
  /// it checks at most every 30 minutes and offers each build once per run.
  static Future<void> run(BuildContext context) async {
    if (!enabled || _busy) return;
    final now = DateTime.now();
    if (_lastCheck != null && now.difference(_lastCheck!) < _minGap) return;
    _busy = true;
    _lastCheck = now;
    try {
      final release = await _newestRelease();
      if (release == null ||
          release.build <= currentBuild ||
          release.build == _offeredBuild ||
          !context.mounted) {
        return;
      }
      _offeredBuild = release.build;
      await _prompt(context, release);
    } catch (e) {
      debugPrint('[ForkDevUpdate] Check failed: $e');
    } finally {
      _busy = false;
    }
  }

  static Future<_DevRelease?> _newestRelease() async {
    final response = await http.get(
      Uri.parse('https://api.github.com/repos/$_repo/releases?per_page=30'),
      headers: {'Accept': 'application/vnd.github+json'},
    ).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) return null;
    _DevRelease? best;
    for (final raw in jsonDecode(response.body) as List<dynamic>) {
      if (raw is! Map<String, dynamic> || raw['draft'] == true) continue;
      final m = _tag.firstMatch(raw['tag_name'] as String? ?? '');
      if (m == null) continue;
      final build = int.parse(m.group(1)!);
      if (best != null && build <= best.build) continue;
      String? apk;
      for (final a in raw['assets'] as List<dynamic>? ?? const []) {
        if (a is! Map<String, dynamic>) continue;
        final name = a['name'] as String? ?? '';
        if (name.endsWith('.apk')) {
          apk = a['browser_download_url'] as String?;
          break;
        }
      }
      best = _DevRelease(
        build: build,
        title: raw['name'] as String? ?? 'combined-$build',
        pageUrl: raw['html_url'] as String? ?? '',
        apkUrl: apk,
      );
    }
    return best;
  }

  static Future<void> _prompt(BuildContext context, _DevRelease release) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Neue Absorb-Dev-Version'),
        content: Text(
          'Build ${release.build} ist da, installiert ist Build $currentBuild.\n\n'
          '${release.title}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Später'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Herunterladen'),
          ),
        ],
      ),
    );
    if (go != true || !context.mounted) return;
    final apk = release.apkUrl;
    if (apk == null) {
      await _openInBrowser(release.pageUrl);
      return;
    }
    await _install(context, release, apk);
  }

  static Future<void> _install(
    BuildContext context,
    _DevRelease release,
    String apkUrl,
  ) async {
    final progress = ValueNotifier<double?>(null);
    final navigator = Navigator.of(context);
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text('Lade Build ${release.build}'),
        content: ValueListenableBuilder<double?>(
          valueListenable: progress,
          builder: (_, p, __) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LinearProgressIndicator(value: p),
              const SizedBox(height: 12),
              Text(
                p == null ? '…' : '${(p * 100).toStringAsFixed(0)} %',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              UpdateInstaller.cancel();
              Navigator.pop(ctx);
            },
            child: const Text('Abbrechen'),
          ),
        ],
      ),
    ));

    final result = await UpdateInstaller.downloadAndInstall(
      UpdateInfo(
        latestVersion: 'combined-${release.build}',
        currentVersion: 'combined-$currentBuild',
        downloadUrl: apkUrl,
      ),
      onProgress: (received, total) {
        progress.value = total > 0 ? received / total : null;
      },
    );
    if (navigator.canPop()) navigator.pop();
    progress.dispose();

    switch (result.status) {
      case UpdateInstallStatus.ok:
      case UpdateInstallStatus.cancelled:
        return;
      case UpdateInstallStatus.permissionDenied:
      case UpdateInstallStatus.downloadFailed:
      case UpdateInstallStatus.launchFailed:
        await _openInBrowser(apkUrl);
    }
  }

  static Future<void> _openInBrowser(String url) async {
    if (url.isEmpty) return;
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }
}

class _DevRelease {
  final int build;
  final String title;
  final String pageUrl;
  final String? apkUrl;

  const _DevRelease({
    required this.build,
    required this.title,
    required this.pageUrl,
    required this.apkUrl,
  });
}
