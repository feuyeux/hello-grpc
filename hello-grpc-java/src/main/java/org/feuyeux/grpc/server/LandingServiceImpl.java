package org.feuyeux.grpc.server;

import static org.feuyeux.grpc.common.HelloUtils.getAnswerMap;
import static org.feuyeux.grpc.common.HelloUtils.getHelloList;

import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import io.grpc.stub.StreamObserver;
import io.opentelemetry.api.OpenTelemetry;
import io.opentelemetry.api.metrics.LongCounter;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import lombok.Setter;
import org.feuyeux.grpc.common.OtelSupport;
import org.feuyeux.grpc.proto.LandingServiceGrpc;
import org.feuyeux.grpc.proto.ResultType;
import org.feuyeux.grpc.proto.TalkRequest;
import org.feuyeux.grpc.proto.TalkResponse;
import org.feuyeux.grpc.proto.TalkResult;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Implementation of the LandingService gRPC service.
 *
 * <p>This class demonstrates four gRPC communication patterns:
 *
 * <ol>
 *   <li>Unary RPC - Simple request/response model
 *   <li>Server Streaming RPC - Server sends multiple responses to a single client request
 *   <li>Client Streaming RPC - Client sends multiple requests and server responds with a single
 *       response
 *   <li>Bidirectional Streaming RPC - Both client and server send a sequence of messages
 * </ol>
 */
public class LandingServiceImpl extends LandingServiceGrpc.LandingServiceImplBase {
  private static final Logger logger = LoggerFactory.getLogger(LandingServiceImpl.class);

  /**
   * -- SETTER -- Sets the blocking stub for connecting to a backend gRPC service. Used for proxying
   * requests to another gRPC server in a chain.
   */
  @Setter private LandingServiceGrpc.LandingServiceBlockingStub blockingStub;

  /**
   * -- SETTER -- Sets the async stub for connecting to a backend gRPC service. Used for proxying
   * streaming requests to another gRPC server in a chain.
   */
  @Setter private LandingServiceGrpc.LandingServiceStub asyncStub;

  private final LongCounter rpcCallsCounter;

  public LandingServiceImpl() {
    this(OpenTelemetry.noop());
  }

  public LandingServiceImpl(OpenTelemetry openTelemetry) {
    this.rpcCallsCounter = OtelSupport.rpcCallsCounter(openTelemetry);
  }

  /**
   * Unary RPC implementation.
   *
   * <p>Handles a single request and returns a single response. If a backend stub is configured,
   * proxies the request to the next service.
   *
   * @param request The client request containing data and metadata
   * @param responseObserver The observer to send the response back to the client
   */
  @Override
  public void talk(TalkRequest request, StreamObserver<TalkResponse> responseObserver) {
    logger.info("Unary call - data: {}, meta: {}", request.getData(), request.getMeta());
    rpcCallsCounter.add(1);

    TalkResponse response;
    if (blockingStub == null) {
      // Process request locally
      if (!isValidData(request.getData())) {
        responseObserver.onError(invalidData(request.getData()));
        return;
      }
      response =
          TalkResponse.newBuilder()
              .setStatus(200)
              .addResults(createResult(request.getData()))
              .build();
    } else {
      // Forward request to backend service
      try {
        response = blockingStub.talk(request);
      } catch (StatusRuntimeException e) {
        logger.error("Error forwarding unary call to backend", e);
        responseObserver.onError(e);
        return;
      }
    }

    responseObserver.onNext(response);
    responseObserver.onCompleted();
  }

  /**
   * Server streaming RPC implementation.
   *
   * <p>Handles a single request and returns multiple responses through the stream. If backend stub
   * is configured, proxies the request to the next service.
   *
   * @param request The client request containing comma-separated data values
   * @param responseObserver The observer to send multiple responses back to the client
   */
  @Override
  public void talkOneAnswerMore(
      TalkRequest request, StreamObserver<TalkResponse> responseObserver) {
    logger.info("Server streaming call - data: {}, meta: {}", request.getData(), request.getMeta());
    rpcCallsCounter.add(1);

    if (blockingStub == null) {
      // Process request locally
      String[] dataItems = request.getData().split(",");
      for (String dataItem : dataItems) {
        if (!isValidData(dataItem)) {
          responseObserver.onError(invalidData(dataItem));
          return;
        }
      }
      for (String dataItem : dataItems) {
        TalkResponse response =
            TalkResponse.newBuilder().setStatus(200).addResults(createResult(dataItem)).build();
        responseObserver.onNext(response);
      }
    } else {
      // Forward request to backend service
      try {
        Iterator<TalkResponse> responseIterator = blockingStub.talkOneAnswerMore(request);
        responseIterator.forEachRemaining(responseObserver::onNext);
      } catch (StatusRuntimeException e) {
        logger.error("Error forwarding server streaming call to backend", e);
        responseObserver.onError(e);
        return;
      }
    }

    responseObserver.onCompleted();
  }

  /**
   * Client streaming RPC implementation.
   *
   * <p>Handles multiple requests from the client and returns a single response. If backend stub is
   * configured, proxies all requests to the next service.
   *
   * @param responseObserver The observer to send the final response back to the client
   * @return A StreamObserver to receive the client's stream of requests
   */
  @Override
  public StreamObserver<TalkRequest> talkMoreAnswerOne(
      StreamObserver<TalkResponse> responseObserver) {
    rpcCallsCounter.add(1);
    if (asyncStub == null) {
      // Process requests locally
      return new StreamObserver<>() {
        private final List<TalkResult> results = new ArrayList<>();
        private boolean failed;

        @Override
        public void onNext(TalkRequest request) {
          if (failed) {
            return;
          }
          logger.info(
              "Client streaming request - data: {}, meta: {}",
              request.getData(),
              request.getMeta());
          if (!isValidData(request.getData())) {
            failed = true;
            responseObserver.onError(invalidData(request.getData()));
            return;
          }
          results.add(createResult(request.getData()));
        }

        @Override
        public void onError(Throwable t) {
          logger.error("Error in client streaming", t);
          responseObserver.onError(t);
        }

        @Override
        public void onCompleted() {
          if (failed) {
            return;
          }
          // Send combined response with all results
          TalkResponse response =
              TalkResponse.newBuilder().setStatus(200).addAllResults(results).build();
          responseObserver.onNext(response);
          responseObserver.onCompleted();
        }
      };
    } else {
      // Forward requests to backend service
      StreamObserver<TalkResponse> backendResponseHandler =
          createResponseForwarder(responseObserver);
      StreamObserver<TalkRequest> requestObserver =
          asyncStub.talkMoreAnswerOne(backendResponseHandler);

      return new StreamObserver<>() {
        @Override
        public void onNext(TalkRequest request) {
          logger.info(
              "Client streaming request (forwarding) - data: {}, meta: {}",
              request.getData(),
              request.getMeta());
          requestObserver.onNext(request);
        }

        @Override
        public void onError(Throwable t) {
          logger.error("Error in client streaming", t);
          requestObserver.onError(t);
        }

        @Override
        public void onCompleted() {
          requestObserver.onCompleted();
        }
      };
    }
  }

  /**
   * Creates a response observer that forwards responses from a backend service to the client.
   *
   * @param responseObserver The original response observer from the client
   * @return A new response observer that forwards responses to the client
   */
  private StreamObserver<TalkResponse> createResponseForwarder(
      StreamObserver<TalkResponse> responseObserver) {
    return new StreamObserver<>() {
      @Override
      public void onNext(TalkResponse response) {
        responseObserver.onNext(response);
      }

      @Override
      public void onError(Throwable t) {
        logger.error("Error from backend service", t);
        responseObserver.onError(t);
      }

      @Override
      public void onCompleted() {
        responseObserver.onCompleted();
      }
    };
  }

  /**
   * Bidirectional streaming RPC implementation.
   *
   * <p>Handles multiple requests from the client and returns multiple responses. Each request
   * receives a corresponding response. If backend stub is configured, proxies all requests to the
   * next service.
   *
   * @param responseObserver The observer to send responses back to the client
   * @return A StreamObserver to receive the client's stream of requests
   */
  @Override
  public StreamObserver<TalkRequest> talkBidirectional(
      StreamObserver<TalkResponse> responseObserver) {
    rpcCallsCounter.add(1);
    if (asyncStub == null) {
      // Process requests locally
      return new StreamObserver<>() {
        private boolean failed;

        @Override
        public void onNext(TalkRequest request) {
          if (failed) {
            return;
          }
          logger.info(
              "Bidirectional streaming request - data: {}, meta: {}",
              request.getData(),
              request.getMeta());

          // Send a response for each request
          if (!isValidData(request.getData())) {
            failed = true;
            responseObserver.onError(invalidData(request.getData()));
            return;
          }
          TalkResponse response =
              TalkResponse.newBuilder()
                  .setStatus(200)
                  .addResults(createResult(request.getData()))
                  .build();
          responseObserver.onNext(response);
        }

        @Override
        public void onError(Throwable t) {
          logger.error("Error in bidirectional streaming", t);
          responseObserver.onError(t);
        }

        @Override
        public void onCompleted() {
          if (failed) {
            return;
          }
          responseObserver.onCompleted();
        }
      };
    } else {
      // Forward requests to backend service
      StreamObserver<TalkResponse> backendResponseHandler =
          createResponseForwarder(responseObserver);
      StreamObserver<TalkRequest> requestObserver =
          asyncStub.talkBidirectional(backendResponseHandler);

      return new StreamObserver<>() {
        @Override
        public void onNext(TalkRequest request) {
          logger.info(
              "Bidirectional streaming request (forwarding) - data: {}, meta: {}",
              request.getData(),
              request.getMeta());
          requestObserver.onNext(request);
        }

        @Override
        public void onError(Throwable t) {
          logger.error("Error in bidirectional streaming", t);
          requestObserver.onError(t);
        }

        @Override
        public void onCompleted() {
          requestObserver.onCompleted();
        }
      };
    }
  }

  /**
   * Creates a TalkResult object with the given data ID.
   *
   * @param id The request ID (typically a language index)
   * @return A TalkResult with timestamp, type and key-value data
   */
  private TalkResult createResult(String id) {
    // Parse the ID to an integer index
    int index = Integer.parseInt(id);

    // Get the greeting based on index
    String greeting = getHelloList().get(index);
    String answer = getAnswerMap().get(greeting);

    // Create key-value data
    Map<String, String> kv = new HashMap<>();
    kv.put("id", UUID.randomUUID().toString());
    kv.put("idx", id);
    kv.put("data", greeting + "," + answer);
    kv.put("meta", "JAVA");

    // Build and return result
    return TalkResult.newBuilder()
        .setId(System.currentTimeMillis())
        .setType(ResultType.OK)
        .putAllKv(kv)
        .build();
  }

  private boolean isValidData(String id) {
    try {
      int index = Integer.parseInt(id);
      return index >= 0 && index < getHelloList().size();
    } catch (NumberFormatException e) {
      return false;
    }
  }

  private RuntimeException invalidData(String id) {
    return Status.INVALID_ARGUMENT
        .withDescription("data must be an integer between 0 and " + (getHelloList().size() - 1))
        .asRuntimeException();
  }
}
