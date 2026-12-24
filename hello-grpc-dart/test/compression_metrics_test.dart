import 'dart:convert';
import 'dart:io';

import 'package:grpc/grpc.dart' as grpc;
import 'package:hello_grpc_dart/common/landing.pbgrpc.dart';
import 'package:hello_grpc_dart/common/otel.dart';
import 'package:hello_grpc_dart/server.dart';
import 'package:logging/logging.dart';
import 'package:test/test.dart';

void main() {
  group('A10 gzip compression & B2 metrics endpoint', () {
    late grpc.Server server;
    late grpc.ClientChannel channel;
    late LandingServiceClient client;

    setUp(() async {
      await initMetrics('hello-grpc-dart-test', port: 0, forceEnable: true);
      server = grpc.Server.create(
        services: [LandingService(logger: Logger('test-gzip-metrics'))],
        codecRegistry: grpc.CodecRegistry(
          codecs: const [grpc.GzipCodec(), grpc.IdentityCodec()],
        ),
      );
      await server.serve(address: '127.0.0.1', port: 0);
      channel = grpc.ClientChannel(
        '127.0.0.1',
        port: server.port!,
        options: grpc.ChannelOptions(
          credentials: const grpc.ChannelCredentials.insecure(),
          codecRegistry: grpc.CodecRegistry(
            codecs: const [grpc.GzipCodec(), grpc.IdentityCodec()],
          ),
        ),
      );
      client = LandingServiceClient(
        channel,
        options: grpc.CallOptions(compression: const grpc.GzipCodec()),
      );
    });

    tearDown(() async {
      await channel.shutdown();
      await server.shutdown();
      await stopMetricsServer();
    });

    test('gzip-compressed RPC succeeds and increments /metrics rpc_calls_total',
        () async {
      final response = await client.talk(
        TalkRequest()
          ..data = '0'
          ..meta = 'DART',
      );
      expect(response.status, 200);
      expect(response.results, hasLength(1));

      final port = metricsServerPort;
      expect(port, isNotNull);

      final httpClient = HttpClient();
      try {
        final req = await httpClient.get('127.0.0.1', port!, '/metrics');
        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        final body = await res.transform(utf8.decoder).join();
        expect(body, contains('# TYPE rpc_calls_total counter'));
        expect(
          body,
          contains(
            'rpc_calls_total{rpc_system="grpc",rpc_service="LandingService",'
            'rpc_method="Talk"} 1',
          ),
        );
      } finally {
        httpClient.close(force: true);
      }
    });
  });
}
