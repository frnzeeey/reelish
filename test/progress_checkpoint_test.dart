// The small file that keeps a playing title's position between full saves,
// and its recovery at the launch after the app was killed.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:onfeed/src/models/media_item.dart';
import 'package:onfeed/src/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _movie = MediaItem(id: '7', type: 'movie', name: 'Film');
const _series = MediaItem(id: '9', type: 'series', name: 'Show');

void main() {
  late Directory files;
  late StorageService storage;
  late List<(String, String, int)> told;
  final realClock = StorageService.clock;
  var now = 0;

  File checkpoint() => File('${files.path}/progress_checkpoint.v1.json');

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    StorageService.debugResetWrites();
    StorageService.debugResetAccount();
    files = Directory.systemTemp.createTempSync('progress_checkpoint_test');
    storage = StorageService(filesDirectory: () async => files);
    told = [];
    now = 1000;
    StorageService.clock = () => now;
    StorageService.onProgressChanged = (account, key, at) =>
        told.add((account, key, at));
  });

  tearDown(() {
    StorageService.clock = realClock;
    StorageService.onProgressChanged = null;
    StorageService.debugResetAccount();
    files.deleteSync(recursive: true);
  });

  /// Signs [account] in as a new launch does: nothing kept in memory.
  void launch(String account) {
    StorageService.debugResetAccount();
    StorageService.useAccount(
      account,
      ownsDeviceHistory: Future.value(false),
      files: storage,
    );
  }

  test('a killed film resumes from the checkpoint', () async {
    launch('a');
    await storage.saveProgress(_movie, 15000, durationMs: 90000);
    now = 2000;
    await storage.checkpointProgress(_movie, 25000, durationMs: 90000);
    // It is not a change to the history yet.
    expect((await storage.history()).single.resumeMs, 15000);
    expect(told, [('a', 'movie:7', 1000)]);

    now = 50000;
    launch('a');
    final recovered = (await storage.history()).single;
    expect(recovered.resumeMs, 25000);
    expect(recovered.durationMs, 90000);
    // Dated when it was watched, so later progress elsewhere still wins.
    expect(recovered.progressAt, 2000);
    expect(told.last, ('a', 'movie:7', 2000));
    expect(checkpoint().existsSync(), isFalse);
  });

  test('a killed episode resumes, with the one after it', () async {
    launch('a');
    await storage.checkpointProgress(
      _series,
      58000,
      durationMs: 60000,
      episode: (season: 1, episode: 2),
      next: (season: 1, episode: 3),
    );
    launch('a');
    final progress = await storage.seriesProgress(_series);
    expect(progress.of(1, 2)?.positionMs, 58000);
    expect(progress.of(1, 2)?.at, 1000);
    expect(progress.last, (season: 1, episode: 2));
    expect(progress.next, (season: 1, episode: 3));
    expect((await storage.history()).single.id, '9');
    expect(told.map((change) => change.$2), ['series:9', 'episode:9:1:2']);
  });

  test('a full save replaces the checkpoint', () async {
    launch('a');
    await storage.checkpointProgress(_movie, 25000);
    await storage.saveProgress(_movie, 30000);
    expect(checkpoint().existsSync(), isFalse);
    launch('a');
    expect((await storage.history()).single.resumeMs, 30000);

    // A series' is replaced only once the episode is saved too.
    await storage.checkpointProgress(
      _series,
      5000,
      episode: (season: 1, episode: 1),
    );
    await storage.saveProgress(_series, 6000);
    expect(checkpoint().existsSync(), isTrue);
    await storage.saveEpisodeProgress(
      _series,
      season: 1,
      episode: 1,
      positionMs: 6000,
      durationMs: 60000,
    );
    expect(checkpoint().existsSync(), isFalse);
  });

  test('progress saved later is not overwritten', () async {
    launch('a');
    await storage.checkpointProgress(_movie, 25000);
    final left = checkpoint().readAsStringSync();
    now = 3000;
    await storage.saveProgress(_movie, 40000);
    checkpoint().writeAsStringSync(left);
    told.clear();
    launch('a');
    expect((await storage.history()).single.resumeMs, 40000);
    expect(told, isEmpty);
    expect(checkpoint().existsSync(), isFalse);
  });

  test('a title removed from the history stays removed', () async {
    launch('a');
    await storage.checkpointProgress(_movie, 25000);
    await storage.removeHistory(_movie);
    launch('a');
    expect(await storage.history(), isEmpty);
  });

  test('another account neither gets it nor loses it', () async {
    launch('a');
    await storage.checkpointProgress(_movie, 25000);
    launch('b');
    expect(await storage.history(), isEmpty);
    launch('a');
    expect((await storage.history()).single.resumeMs, 25000);
  });

  test('an unreadable or foreign file is dropped, not fatal', () async {
    for (final content in [
      '',
      '{"account":"a"',
      '[]',
      jsonEncode({'account': 'a', 'positionMs': 'x'}),
    ]) {
      checkpoint().writeAsStringSync(content);
      launch('a');
      expect(await storage.history(), isEmpty, reason: content);
      expect(checkpoint().existsSync(), isFalse, reason: content);
    }
  });

  test('nothing is kept while no one is signed in', () async {
    await storage.checkpointProgress(_movie, 25000);
    expect(checkpoint().existsSync(), isFalse);
  });
}
