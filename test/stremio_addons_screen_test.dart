// The Stremio add-ons page and the ways to it from Plugins, plus the source
// list telling an add-on's torrents apart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:onfeed/src/models/stream_source.dart';
import 'package:onfeed/src/platform/device_capabilities.dart';
import 'package:onfeed/src/screens/plugins_screen.dart';
import 'package:onfeed/src/screens/stremio_addons_screen.dart';
import 'package:onfeed/src/services/network_target_policy.dart';
import 'package:onfeed/src/services/plugin_library_repository.dart';
import 'package:onfeed/src/services/provider_plugin_service.dart';
import 'package:onfeed/src/services/stremio_addon_service.dart';
import 'package:onfeed/src/services/stremio_addon_store.dart';
import 'package:onfeed/src/theme/glass_theme.dart';
import 'package:onfeed/src/theme/reelish_icons.dart';
import 'package:onfeed/src/widgets/player/stream_selector_sheet.dart';
import 'package:onfeed/src/widgets/tv/tv_focus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _link = 'https://addon.example.com/SECRET/manifest.json';

StremioAddonService _service([
  Future<http.Response> Function(http.Request)? answer,
]) => StremioAddonService(
  resolveImdbId: (_) async => '',
  store: MemoryStremioAddonStore(),
  network: NetworkDestinationValidator(
    lookup: (_) async => [InternetAddress('93.184.216.34')],
  ),
  testClient: MockClient(
    answer ??
        (_) async => http.Response(
          jsonEncode({
            'id': 'org.example',
            'name': 'Example',
            'version': '1.2.0',
            'types': ['movie'],
            'resources': ['stream'],
          }),
          200,
        ),
  ),
);

Future<void> _pump(
  WidgetTester tester,
  Widget page, {
  Size size = const Size(420, 2000),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: GlassTheme.dark, home: page));
  await tester.pumpAndSettle();
}

/// Lets the add-on request finish: its stream completes outside the test's
/// fake clock.
Future<void> _answered(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => DeviceCapabilities.debugOverride = const DeviceCapabilities());

  testWidgets('adds, switches off and removes an add-on', (tester) async {
    final service = _service();
    await _pump(tester, StremioAddonsScreen(service: service));
    expect(find.text('No Stremio add-ons'), findsOneWidget);

    await tester.enterText(find.byType(TextField), _link);
    await tester.tap(find.text('Add add-on'));
    await _answered(tester);
    expect(find.text('Example'), findsOneWidget);
    // The host and version; never the rest of the link.
    expect(find.text('addon.example.com · v1.2.0'), findsOneWidget);
    expect(find.textContaining('SECRET'), findsNothing);

    await tester.tap(find.text('Check for updates'));
    await _answered(tester);
    expect(find.text('Your add-ons are up to date.'), findsOneWidget);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(service.addons.single.enabled, isFalse);

    await tester.tap(find.byTooltip('Remove Example'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pumpAndSettle();
    expect(find.text('No Stremio add-ons'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says why a link was refused, and shows progress', (
    tester,
  ) async {
    final answer = Completer<http.Response>();
    await _pump(
      tester,
      StremioAddonsScreen(service: _service((_) => answer.future)),
    );
    Future<void> add(String link) async {
      await tester.enterText(find.byType(TextField), link);
      await tester.tap(find.text('Add add-on'));
      await tester.pump();
    }

    await add('');
    expect(find.text('Enter the add-on’s manifest link.'), findsOneWidget);
    await add('ipfs://x/manifest.json');
    await tester.pumpAndSettle();
    expect(find.textContaining('IPFS add-ons are not'), findsOneWidget);

    await add(_link);
    final button = find.ancestor(
      of: find.text('Add add-on'),
      matching: find.byWidgetPredicate((widget) => widget is FilledButton),
    );
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    answer.complete(http.Response('', 503));
    await _answered(tester);
    expect(find.textContaining('HTTP 503'), findsOneWidget);
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
  });

  testWidgets('a failed add-on is marked here and in Plugins', (tester) async {
    final service = _service();
    await tester.runAsync(() => service.install(_link));
    service.errors['stremio:org.example'] =
        'Last search failed: it took too long.';
    await _pump(tester, StremioAddonsScreen(service: service));
    expect(find.textContaining('it took too long'), findsOneWidget);

    await _pump(
      tester,
      PluginsScreen(
        pluginService: ProviderPluginService(),
        pluginLibrary: PluginLibraryRepository(),
        stremioAddons: service,
      ),
    );
    expect(find.text('1 add-on failed in its last search'), findsOneWidget);
    await tester.tap(find.text('Stremio add-ons'));
    await tester.pumpAndSettle();
    expect(find.byType(StremioAddonsScreen), findsOneWidget);
  });

  testWidgets('on TV the link is typed in a dialog', (tester) async {
    DeviceCapabilities.debugOverride = const DeviceCapabilities(
      isTelevision: true,
    );
    await _pump(
      tester,
      StremioAddonsScreen(service: _service()),
      size: const Size(960, 1400),
    );
    expect(find.byType(TvTextField), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('Add add-on'));
    await tester.pumpAndSettle();
    expect(find.text('Enter the add-on’s manifest link.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('on TV the remote stops at every add-on', (tester) async {
    DeviceCapabilities.debugOverride = const DeviceCapabilities(
      isTelevision: true,
      hasTouchscreen: false,
    );
    final service = _service();
    await tester.runAsync(() => service.install(_link));
    await tester.runAsync(() => service.install('$_link?setup=2'));
    await _pump(
      tester,
      StremioAddonsScreen(service: service),
      size: const Size(960, 1400),
    );
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    bool focusHas(Finder finder) => find
        .descendant(
          of: find.byElementPredicate(
            (element) => element == FocusManager.instance.primaryFocus?.context,
          ),
          matching: finder,
        )
        .evaluate()
        .isNotEmpty;

    Focus.of(tester.element(find.byIcon(ReelishIcons.back))).requestFocus();
    await tester.pumpAndSettle();
    await press(LogicalKeyboardKey.arrowDown);
    expect(focusHas(find.text('Example')), isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(focusHas(find.text('Example (2)')), isTrue);
    await press(LogicalKeyboardKey.select);
    await _answered(tester);
    expect([for (final addon in service.addons) addon.enabled], [true, false]);

    await press(LogicalKeyboardKey.arrowRight);
    expect(focusHas(find.byIcon(ReelishIcons.trash)), isTrue);
    await press(LogicalKeyboardKey.arrowLeft);
    expect(focusHas(find.text('Example (2)')), isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(focusHas(find.text('Check for updates')), isTrue);
    await press(LogicalKeyboardKey.arrowUp);
    expect(focusHas(find.text('Example (2)')), isTrue);

    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select);
    expect(find.text('Remove Example (2)?'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Torrents given by info hash have no URL, so comparing URLs marked every
  // one from an add-on as playing and dropped late ones with the same name.
  testWidgets('the source list tells one add-on’s torrents apart', (
    tester,
  ) async {
    StreamSource torrent(String digit) => StreamSource(
      name: 'A 1080p',
      url: '',
      infoHash: digit * 40,
      providerName: 'A',
      providerId: 'stremio:a',
    );
    final updates = StreamController<StreamSource>();
    addTearDown(updates.close);
    await _pump(
      tester,
      Scaffold(
        body: StreamSelectorSheet(
          streams: [torrent('a'), torrent('b')],
          selected: torrent('a'),
          updates: updates.stream,
        ),
      ),
    );
    expect(find.text('Playing'), findsOneWidget);
    updates.add(torrent('c'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('1080p · Torrent'), findsNWidgets(3));
  });
}
