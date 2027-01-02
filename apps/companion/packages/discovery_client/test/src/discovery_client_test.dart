import 'dart:async';

import 'package:bonsoir/bonsoir.dart';
import 'package:discovery_client/discovery_client.dart';
import 'package:discovery_client/testing.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

const _segno = FoundConsole(name: 'segno', host: '10.0.0.5', port: 7346);

class _MockDiscovery extends Mock implements BonsoirDiscovery;

class _MockResolver extends Mock implements ServiceResolver;

void main() {
  group(BonsoirDiscoveryClient, () {
    late _MockDiscovery discovery;
    late _MockResolver resolver;
    late StreamController<BonsoirDiscoveryEvent> events;
    late List<List<FoundConsole>> heard;

    BonsoirService service({
      String name = 'segno',
      List<String> addresses = const [],
      String? hostname,
    }) => BonsoirService(
      name: name,
      type: '_segno._tcp',
      port: 7346,
      hostAddresses: addresses,
      hostname: hostname,
    );

    Future<StreamSubscription<List<FoundConsole>>> listen({
      bool byName = false,
    }) async {
      final search = BonsoirDiscoveryClient(
        discovery: () => discovery,
        byName: byName,
      ).find().listen(heard.add);
      await pumpEventQueue();
      return search;
    }

    setUpAll(() => registerFallbackValue(service()));

    setUp(() {
      discovery = _MockDiscovery();
      resolver = _MockResolver();
      events = StreamController();
      heard = [];
      when(discovery.initialize).thenAnswer((_) async {});
      when(discovery.start).thenAnswer((_) async {});
      when(discovery.stop).thenAnswer((_) async {});
      when(() => discovery.eventStream).thenAnswer((_) => events.stream);
      when(() => discovery.serviceResolver).thenReturn(resolver);
      when(() => resolver.resolveService(any())).thenAnswer((_) async {});
    });

    test('looks only while somebody listens', () async {
      final consoles = BonsoirDiscoveryClient(discovery: () => discovery)
          .find();
      await pumpEventQueue();
      verifyNever(discovery.initialize);

      final search = consoles.listen(heard.add);
      await pumpEventQueue();
      verifyInOrder([discovery.initialize, discovery.start]);
      verifyNever(discovery.stop);

      await search.cancel();
      verify(discovery.stop).called(1);
      expect(events.hasListener, isFalse);
      expect(heard, [<FoundConsole>[]]);
    });

    test('ends a search that is cancelled while it begins', () async {
      final ready = Completer<void>();
      when(discovery.initialize).thenAnswer((_) => ready.future);
      final search = await listen();

      final cancelled = search.cancel();
      ready.complete();
      await cancelled;

      verifyNever(discovery.start);
      verify(discovery.stop).called(1);
    });

    test('takes the address of version 4 before the others', () async {
      await listen();
      final found = service();
      events.add(BonsoirDiscoveryServiceFoundEvent(service: found));
      await pumpEventQueue();
      verify(() => resolver.resolveService(found)).called(1);
      expect(heard, [<FoundConsole>[]]);

      events.add(
        BonsoirDiscoveryServiceResolvedEvent(
          service: service(
            addresses: ['fe80::1', '2001:db8::5', '10.0.0.5', '10.0.0.6'],
            hostname: 'segno.local.',
          ),
        ),
      );
      await pumpEventQueue();

      expect(heard.last, [_segno]);
    });

    test('gives one name for a console, whichever address comes first, when '
        'it goes by name', () async {
      await listen(byName: true);
      for (final addresses in [
        ['fe80::1'],
        ['fe80::1', '10.0.0.5'],
      ]) {
        events.add(
          BonsoirDiscoveryServiceResolvedEvent(
            service: service(addresses: addresses, hostname: 'segno.local.'),
          ),
        );
      }
      await pumpEventQueue();

      expect(heard, [
        <FoundConsole>[],
        [const FoundConsole(name: 'segno', host: 'segno.local', port: 7346)],
      ]);
    });

    test('takes version 6 when there is nothing else, but not an address '
        'that needs a network card', () async {
      await listen();
      events
        ..add(
          BonsoirDiscoveryServiceResolvedEvent(
            service: service(addresses: ['fe80::1', 'no address']),
          ),
        )
        ..add(
          BonsoirDiscoveryServiceResolvedEvent(
            service: service(addresses: ['fe80::1', '2001:db8::5']),
          ),
        );
      await pumpEventQueue();

      expect(heard, [
        <FoundConsole>[],
        [const FoundConsole(name: 'segno', host: '2001:db8::5', port: 7346)],
      ]);
    });

    test('follows consoles that move and go, and says no more than '
        'changes', () async {
      await listen();
      final other = service(name: 'segno-2', addresses: ['10.0.0.9']);
      events
        ..add(
          BonsoirDiscoveryServiceResolvedEvent(
            service: service(addresses: ['10.0.0.4']),
          ),
        )
        ..add(BonsoirDiscoveryServiceResolvedEvent(service: other))
        ..add(BonsoirDiscoveryServiceUpdatedEvent(service: other))
        ..add(const BonsoirDiscoveryServiceResolveFailedEvent())
        ..add(
          BonsoirDiscoveryServiceUpdatedEvent(
            service: service(addresses: ['10.0.0.5']),
          ),
        )
        ..add(BonsoirDiscoveryServiceLostEvent(service: other))
        ..add(BonsoirDiscoveryServiceLostEvent(service: other));
      await pumpEventQueue();

      expect(
        [for (final consoles in heard) consoles.map((c) => c.host)],
        [
          <String>[],
          ['10.0.0.4'],
          ['10.0.0.4', '10.0.0.9'],
          ['10.0.0.5', '10.0.0.9'],
          ['10.0.0.5'],
        ],
      );
    });

    test('has no consoles on a network that cannot be searched', () async {
      final refused = PlatformException(code: 'refused');
      when(discovery.start).thenThrow(refused);
      when(discovery.stop).thenThrow(refused);
      when(() => resolver.resolveService(any())).thenThrow(refused);

      final search = await listen();
      events
        ..addError(refused)
        ..add(BonsoirDiscoveryServiceFoundEvent(service: service()));
      await pumpEventQueue();
      await search.cancel();

      expect(heard, [<FoundConsole>[]]);
    });

    test('asks the device for the consoles of Segno', () async {
      final calls = <MethodCall>[];
      final messenger =
          TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('fr.skyost.bonsoir'),
        (call) async {
          calls.add(call);
          final id = (call.arguments as Map<Object?, Object?>)['id'];
          messenger.setMockStreamHandler(
            EventChannel('fr.skyost.bonsoir.discovery.$id'),
            MockStreamHandler.inline(onListen: (_, _) {}),
          );
          return null;
        },
      );

      final search = BonsoirDiscoveryClient().find().listen(heard.add);
      await pumpEventQueue();
      await search.cancel();

      expect(
        [for (final call in calls) call.method],
        ['discovery.initialize', 'discovery.start', 'discovery.stop'],
      );
      expect(calls.first.arguments, containsPair('type', '_segno._tcp'));
    });
  });

  group(FakeDiscoveryClient, () {
    test(
      'says who is there, and each change, while somebody listens',
      () async {
        final network = FakeDiscoveryClient()..there = const [_segno];
        final heard = <List<FoundConsole>>[];

        final search = network.find().listen(heard.add);
        expect(network.searching, isTrue);
        await pumpEventQueue();
        network.there = const [];
        await pumpEventQueue();
        await search.cancel();
        network.there = const [_segno];
        await pumpEventQueue();

        expect(heard, [
          [_segno],
          <FoundConsole>[],
        ]);
        expect(network.searching, isFalse);
        expect(network.there, [
          FoundConsole(name: _segno.name, host: _segno.host, port: _segno.port),
        ]);
      },
    );
  });
}
