/// gRPC Client implementation for the Landing service.
///
/// This client demonstrates all four gRPC communication patterns:
/// 1. Unary RPC
/// 2. Server streaming RPC
/// 3. Client streaming RPC
/// 4. Bidirectional streaming RPC
///
/// The implementation follows standardized patterns for error handling,
/// logging, and graceful shutdown.
library;

import 'dart:async';
import 'dart:io';

import 'package:grpc/grpc.dart';
import 'package:logging/logging.dart';

import 'common/common.dart';
import 'common/landing.pbgrpc.dart';
import 'common/otel.dart';
import 'conn/conn.dart';
import 'conn/retry.dart';

// Configuration constants
const int retryAttempts = 3;
const int retryDelaySeconds = 2;
const int iterationCount = 3;
const int requestDelayMs = 200;
const int sendDelayMs = 2;
const int requestTimeoutSeconds = 5;
const int defaultBatchSize = 5;

/// Main client class that manages gRPC communication
class Client {
  LandingServiceClient? _stub;
  late final Logger _logger;
  final File _outputFile = File('log/hello_client.log');
  bool _shutdownRequested = false;

  /// Main entry point for the client
  Future<void> main(List<String> args) async {
    // Initialize OpenTelemetry when GRPC_HELLO_OTEL=Y. Awaiting
    // here is cheap (in-memory provider setup) and the SDK is then
    // available for any handler-side span emission added later.
    await initOtel('hello-grpc-dart-client');

    _configureLogging();
    _logger = Logger('HelloClient');
    _setupSignalHandling();

    final version = Utils.getVersion();
    _logger.info('Starting gRPC client [version: $version]');

    var succeeded = false;

    // Retry logic for connection
    for (var attempt = 1; attempt <= retryAttempts; attempt++) {
      if (_shutdownRequested) {
        _logger.info('Client shutting down, aborting connection attempts');
        return;
      }

      _logger.info('Connection attempt $attempt/$retryAttempts');

      ClientChannel? channel;
      try {
        channel = await _createChannel();
        _stub = LandingServiceClient(
          channel,
          options: CallOptions(
            timeout: const Duration(seconds: requestTimeoutSeconds),
            // A10: enable call-level gzip message compression.
            compression: const GzipCodec(),
          ),
          interceptors: [clientInterceptor],
        );

        // Run all gRPC patterns
        succeeded = await _runGrpcCalls(
          const Duration(milliseconds: requestDelayMs),
          iterationCount,
        );

        if (succeeded || _shutdownRequested) {
          break;
        }

        if (attempt < retryAttempts) {
          _logger.info('Retrying in $retryDelaySeconds seconds...');
          await Future.delayed(const Duration(seconds: retryDelaySeconds));
        }
      } on Exception catch (e) {
        _logger.severe('Connection attempt $attempt failed: $e');
        if (attempt < retryAttempts && !_shutdownRequested) {
          _logger.info('Retrying in $retryDelaySeconds seconds...');
          await Future.delayed(const Duration(seconds: retryDelaySeconds));
        }
      } finally {
        await channel?.shutdown();
      }
    }

    if (_shutdownRequested) {
      _logger.info('Client execution was cancelled');
      exit(0);
    } else if (!succeeded) {
      _logger.severe('All connection attempts failed');
      exit(1);
    } else {
      _logger.info('Client execution completed successfully');
      exit(0);
    }
  }

  /// Configure logging for the application
  void _configureLogging() {
    // Create log directory if it doesn't exist
    final logDir = Directory('log');
    if (!logDir.existsSync()) {
      logDir.createSync();
    }

    Logger.root.level = Level.ALL;
    Logger.root.onRecord.listen((rec) {
      final message =
          '[${rec.time}] [${rec.level.name}] [${rec.loggerName}] ${rec.message}';
      // ignore: avoid_print
      print(message);
      _outputFile.writeAsStringSync('$message\n', mode: FileMode.append);
    });
  }

  /// Set up signal handling for graceful shutdown
  void _setupSignalHandling() {
    ProcessSignal.sigint.watch().listen((_) {
      _logger.info('Received shutdown signal, cancelling operations');
      _shutdownRequested = true;
    });

    if (!Platform.isWindows) {
      ProcessSignal.sigterm.watch().listen((_) {
        _logger.info('Received SIGTERM signal, cancelling operations');
        _shutdownRequested = true;
      });
    }
  }

  /// Create and configure the gRPC channel
  Future<ClientChannel> _createChannel() async {
    final envVars = Platform.environment;
    final grpcServer = envVars['GRPC_SERVER'] ?? '127.0.0.1';
    _logger.info('Connecting to server: $grpcServer');

    final ChannelCredentials credentials;
    if (Conn.isSecure) {
      _logger
        ..info('Using secure connection (TLS)')
        ..info('Root cert path: ${Conn.rootCertPath}');

      final List<int> rootCert;
      try {
        rootCert = await File(Conn.rootCertPath).readAsBytes();
      } on IOException catch (e) {
        _logger.severe(
          'GRPC_HELLO_SECURE=Y but failed to read root certificate at '
          '${Conn.rootCertPath}: $e. Set CERT_BASE_PATH to the certificate '
          'directory.',
        );
        rethrow;
      }

      credentials = ChannelCredentials.secure(
        certificates: rootCert,
        authority: 'hello.grpc.io',
      );
    } else {
      _logger.info('Using insecure connection');
      credentials = const ChannelCredentials.insecure();
    }

    return ClientChannel(
      grpcServer,
      port: Conn.getServerPort(),
      options: ChannelOptions(
        credentials: credentials,
        // Client-side HTTP/2 keepalive, mirroring the Go client settings.
        keepAlive: const ClientKeepAliveOptions(
          pingInterval: Duration(seconds: 10),
          timeout: Duration(seconds: 1),
          permitWithoutCalls: true,
        ),
        // Enable gzip + identity so the client can accept compressed
        // responses from servers that support them, matching other
        // language clients in this repo.
        codecRegistry: CodecRegistry(
          codecs: [const IdentityCodec(), const GzipCodec()],
        ),
      ),
    );
  }

  /// Run all gRPC call patterns multiple times
  Future<bool> _runGrpcCalls(Duration delay, int iterations) async {
    for (var iteration = 1; iteration <= iterations; iteration++) {
      if (_shutdownRequested) {
        return false;
      }

      _logger.info('====== Starting iteration $iteration/$iterations ======');

      try {
        // 1. Unary RPC
        _logger.info('----- Executing unary RPC -----');
        final unaryRequest = TalkRequest()
          ..data = '0'
          ..meta = 'DART';
        await executeUnaryCall(unaryRequest);

        // 2. Server streaming RPC
        _logger.info('----- Executing server streaming RPC -----');
        final serverStreamRequest = TalkRequest()
          ..data = '0,1,2'
          ..meta = 'DART';
        await executeServerStreamingCall(serverStreamRequest);

        // 3. Client streaming RPC
        _logger.info('----- Executing client streaming RPC -----');
        final response = await executeClientStreamingCall(_buildLinkRequests());
        _logResponse(response);

        // 4. Bidirectional streaming RPC
        _logger.info('----- Executing bidirectional streaming RPC -----');
        await executeBidirectionalStreamingCall(_buildLinkRequests());

        if (iteration < iterations && !_shutdownRequested) {
          _logger.info(
            'Waiting ${delay.inMilliseconds}ms before next iteration...',
          );
          await Future.delayed(delay);
        }
      } on Exception catch (e) {
        _logger.severe('Error in iteration $iteration: $e');
        return false;
      }
    }

    _logger.info('All gRPC calls completed successfully');
    return true;
  }

  /// Execute unary RPC call
  Future<void> executeUnaryCall(TalkRequest request) async {
    if (_stub == null) {
      throw StateError('Client stub not initialized');
    }

    final requestId = 'unary-${DateTime.now().millisecondsSinceEpoch}';
    final metadata = <String, String>{
      'request-id': requestId,
      'client': 'dart-client',
    };

    _logger.info(
      'Sending unary request: data=${request.data}, meta=${request.meta}',
    );
    final startTime = DateTime.now();

    try {
      // A6 client retry: retries only on UNAVAILABLE with exponential
      // backoff, matching the retryPolicy service config used by the
      // other language clients (the Dart grpc package has no built-in
      // service-config support).
      final response = await Retry.run('Talk', () {
        return _stub!.talk(request, options: CallOptions(metadata: metadata));
      });
      final duration = DateTime.now().difference(startTime);
      _logger.info('Unary call successful in ${duration.inMilliseconds}ms');
      _logResponse(response);
    } on GrpcError catch (e) {
      _logError(e, requestId, 'Talk');
      rethrow;
    }
  }

  /// Execute server streaming RPC call
  Future<void> executeServerStreamingCall(TalkRequest request) async {
    final requestId = 'server-stream-${DateTime.now().millisecondsSinceEpoch}';
    final metadata = <String, String>{
      'request-id': requestId,
      'client': 'dart-client',
    };

    _logger.info(
      'Starting server streaming with request: data=${request.data}, meta=${request.meta}',
    );
    final startTime = DateTime.now();

    try {
      var responseCount = 0;
      await for (final response in _stub!.talkOneAnswerMore(
        request,
        options: CallOptions(metadata: metadata),
      )) {
        if (_shutdownRequested) {
          _logger.info('Server streaming cancelled');
          return;
        }
        responseCount++;
        _logger.info('Received server streaming response #$responseCount:');
        _logResponse(response);
      }

      final duration = DateTime.now().difference(startTime);
      _logger.info(
        'Server streaming completed: received $responseCount responses in ${duration.inMilliseconds}ms',
      );
    } on GrpcError catch (e) {
      _logError(e, requestId, 'TalkOneAnswerMore');
      rethrow;
    }
  }

  /// Execute client streaming RPC call
  Future<TalkResponse> executeClientStreamingCall(
    List<TalkRequest> requests,
  ) async {
    final requestId = 'client-stream-${DateTime.now().millisecondsSinceEpoch}';
    final metadata = <String, String>{
      'request-id': requestId,
      'client': 'dart-client',
    };

    _logger.info('Starting client streaming with ${requests.length} requests');
    final startTime = DateTime.now();

    try {
      Stream<TalkRequest> generateRequests() async* {
        var requestCount = 0;
        for (final request in requests) {
          if (_shutdownRequested) {
            _logger.info('Client streaming cancelled');
            return;
          }
          requestCount++;
          _logger.info(
            'Sending client streaming request #$requestCount: data=${request.data}, meta=${request.meta}',
          );
          yield request;
          await Future.delayed(const Duration(milliseconds: sendDelayMs));
        }
      }

      final response = await _stub!.talkMoreAnswerOne(
        generateRequests(),
        options: CallOptions(metadata: metadata),
      );

      final duration = DateTime.now().difference(startTime);
      _logger.info(
        'Client streaming completed: sent ${requests.length} requests in ${duration.inMilliseconds}ms',
      );
      return response;
    } on GrpcError catch (e) {
      _logError(e, requestId, 'TalkMoreAnswerOne');
      rethrow;
    }
  }

  /// Execute bidirectional streaming RPC call
  Future<void> executeBidirectionalStreamingCall(
    List<TalkRequest> requests,
  ) async {
    final requestId = 'bidirectional-${DateTime.now().millisecondsSinceEpoch}';
    final metadata = <String, String>{
      'request-id': requestId,
      'client': 'dart-client',
    };

    _logger.info(
      'Starting bidirectional streaming with ${requests.length} requests',
    );
    final startTime = DateTime.now();

    try {
      Stream<TalkRequest> generateRequests() async* {
        var requestCount = 0;
        for (final request in requests) {
          if (_shutdownRequested) {
            _logger.info('Bidirectional streaming cancelled');
            return;
          }
          requestCount++;
          _logger.info(
            'Sending bidirectional streaming request #$requestCount: data=${request.data}, meta=${request.meta}',
          );
          yield request;
          await Future.delayed(const Duration(milliseconds: sendDelayMs));
        }
      }

      var responseCount = 0;
      await for (final response in _stub!.talkBidirectional(
        generateRequests(),
        options: CallOptions(metadata: metadata),
      )) {
        if (_shutdownRequested) {
          _logger.info('Bidirectional streaming cancelled');
          return;
        }
        responseCount++;
        _logger.info(
          'Received bidirectional streaming response #$responseCount:',
        );
        _logResponse(response);
      }

      final duration = DateTime.now().difference(startTime);
      _logger.info(
        'Bidirectional streaming completed in ${duration.inMilliseconds}ms',
      );
    } on GrpcError catch (e) {
      _logError(e, requestId, 'TalkBidirectional');
      rethrow;
    }
  }

  /// Build a list of link requests for testing streaming RPCs
  List<TalkRequest> _buildLinkRequests() {
    return List.generate(
      defaultBatchSize,
      (index) => TalkRequest()
        ..data = Utils.randomId(6)
        ..meta = 'DART',
    );
  }

  /// Log response details
  void _logResponse(TalkResponse response) {
    _logger.info(
      'Response status: ${response.status}, results: ${response.results.length}',
    );
    for (var i = 0; i < response.results.length; i++) {
      final result = response.results[i];
      final kv = result.kv;
      _logger.info(
        '  Result #${i + 1}: id=${result.id}, type=${result.type}, '
        'meta=${kv['meta']}, id=${kv['id']}, idx=${kv['idx']}, data=${kv['data']}',
      );
    }
  }

  /// Log error with context
  void _logError(GrpcError error, String requestId, String method) {
    _logger.severe(
      'Request failed - request_id: $requestId, method: $method, '
      'error_code: ${error.code}, message: ${error.message}',
    );
  }
}
