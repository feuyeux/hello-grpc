import 'dart:async';
import 'dart:convert';

import 'package:grpc/grpc.dart' as grpc;
import 'package:hello_grpc_dart/common/landing.pbgrpc.dart';
import 'package:hello_grpc_dart/conn/retry.dart';
import 'package:hello_grpc_dart/server.dart';
import 'package:logging/logging.dart';
import 'package:test/test.dart' hide Retry;

void main() {
  group('LandingService RPCs', () {
    late grpc.Server server;
    late grpc.ClientChannel channel;
    late LandingServiceClient client;

    setUp(() async {
      server = grpc.Server.create(
        services: [
          LandingService(logger: Logger('test-landing')),
          HealthCheckService(),
          ReflectionService(),
        ],
      );
      await server.serve(address: '127.0.0.1', port: 0);
      channel = grpc.ClientChannel(
        '127.0.0.1',
        port: server.port!,
        options: const grpc.ChannelOptions(
          credentials: grpc.ChannelCredentials.insecure(),
        ),
      );
      client = LandingServiceClient(channel);
    });

    tearDown(() async {
      await channel.shutdown();
      await server.shutdown();
    });

    test('talk returns status 200 with greeting and answer', () async {
      final response = await client.talk(
        TalkRequest()
          ..data = '0'
          ..meta = 'DART',
      );

      expect(response.status, 200);
      expect(response.results, hasLength(1));
      final kv = response.results.first.kv;
      expect(kv['idx'], '0');
      expect(kv['data'], 'Hello,Thank you very much');
      expect(kv['meta'], 'DART');
      expect(kv['id'], isNotEmpty);
    });

    test('talkOneAnswerMore streams one response per valid item', () async {
      final responses = await client
          .talkOneAnswerMore(
            TalkRequest()
              ..data = '0,1,2'
              ..meta = 'DART',
          )
          .toList();

      expect(responses, hasLength(3));
      expect(responses[0].results.first.kv['idx'], '0');
      expect(responses[1].results.first.kv['idx'], '1');
      expect(responses[2].results.first.kv['idx'], '2');
    });

    test('talkOneAnswerMore validates all items upfront before yielding',
        () async {
      final received = <TalkResponse>[];
      await expectLater(
        () async {
          await for (final resp in client.talkOneAnswerMore(
            TalkRequest()
              ..data = '0,invalid'
              ..meta = 'DART',
          )) {
            received.add(resp);
          }
        },
        throwsA(
          isA<grpc.GrpcError>().having(
            (e) => e.code,
            'code',
            grpc.StatusCode.invalidArgument,
          ),
        ),
      );
      expect(received, isEmpty);
    });

    test('talkMoreAnswerOne aggregates client stream into one response',
        () async {
      final requests = Stream<TalkRequest>.fromIterable([
        TalkRequest()
          ..data = '0'
          ..meta = 'DART',
        TalkRequest()
          ..data = '1'
          ..meta = 'DART',
      ]);

      final response = await client.talkMoreAnswerOne(requests);
      expect(response.status, 200);
      expect(response.results, hasLength(2));
      expect(response.results[0].kv['idx'], '0');
      expect(response.results[1].kv['idx'], '1');
    });

    test('talkBidirectional echoes one response per request', () async {
      final requests = Stream<TalkRequest>.fromIterable([
        TalkRequest()
          ..data = '2'
          ..meta = 'DART',
        TalkRequest()
          ..data = '3'
          ..meta = 'DART',
      ]);

      final responses = await client.talkBidirectional(requests).toList();
      expect(responses, hasLength(2));
      expect(responses[0].status, 200);
      expect(responses[0].results.first.kv['idx'], '2');
      expect(responses[1].status, 200);
      expect(responses[1].results.first.kv['idx'], '3');
    });

    test('ReflectionService lists services and serves landing.proto descriptor',
        () async {
      final reflectionMethod = grpc.ClientMethod<List<int>, List<int>>(
        '/grpc.reflection.v1alpha.ServerReflection/ServerReflectionInfo',
        (List<int> value) => value,
        (List<int> value) => value,
      );

      // Field 7 (list_services) empty string: tag (7<<3)|2 = 0x3a, len 0x00
      final listServicesReq = <int>[0x3a, 0x00];
      // Field 3 (file_by_filename) = "landing.proto": tag (3<<3)|2 = 0x1a
      final fileNameBytes = utf8.encode('landing.proto');
      final fileByNameReq = <int>[0x1a, fileNameBytes.length, ...fileNameBytes];

      final call = channel.createCall(
        reflectionMethod,
        Stream<List<int>>.fromIterable([listServicesReq, fileByNameReq]),
        grpc.CallOptions(),
      );
      final responses = await grpc.ResponseStream<List<int>>(call).toList();

      expect(responses, hasLength(2));
      final listRespStr = utf8.decode(responses[0], allowMalformed: true);
      expect(listRespStr, contains('hello.LandingService'));
      expect(listRespStr, contains('grpc.health.v1.Health'));
      expect(listRespStr, contains('grpc.reflection.v1alpha.ServerReflection'));

      final fileRespStr = utf8.decode(responses[1], allowMalformed: true);
      expect(fileRespStr, contains('landing.proto'));
      expect(fileRespStr, contains('LandingService'));
    });
  });

  group('Retry.run', () {
    test('retries on UNAVAILABLE and succeeds on a subsequent attempt',
        () async {
      var attempts = 0;
      final result = await Retry.run<String>('Talk', () async {
        attempts++;
        if (attempts < 3) {
          throw const grpc.GrpcError.unavailable('transient');
        }
        return 'ok';
      });

      expect(result, 'ok');
      expect(attempts, 3);
    });

    test('does not retry on non-retryable GrpcError', () async {
      var attempts = 0;
      await expectLater(
        () => Retry.run<String>('Talk', () async {
          attempts++;
          throw const grpc.GrpcError.invalidArgument('bad');
        }),
        throwsA(
          isA<grpc.GrpcError>().having(
            (e) => e.code,
            'code',
            grpc.StatusCode.invalidArgument,
          ),
        ),
      );
      expect(attempts, 1);
    });

    test('rethrows UNAVAILABLE after exhausting maxAttempts', () async {
      var attempts = 0;
      await expectLater(
        () => Retry.run<String>('Talk', () async {
          attempts++;
          throw const grpc.GrpcError.unavailable('still down');
        }),
        throwsA(
          isA<grpc.GrpcError>().having(
            (e) => e.code,
            'code',
            grpc.StatusCode.unavailable,
          ),
        ),
      );
      expect(attempts, Retry.maxAttempts);
    });
  });
}
