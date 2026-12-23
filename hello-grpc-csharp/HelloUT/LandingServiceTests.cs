using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using Grpc.Core;
using Hello;
using HelloServer;
using NUnit.Framework;

namespace HelloUT;

public class LandingServiceTests
{
    private static ServerCallContext CreateTestContext(CancellationToken token = default)
    {
        return new FakeServerCallContext(token);
    }

    private sealed class FakeServerCallContext : ServerCallContext
    {
        private readonly Metadata _requestHeaders = new();
        private readonly Metadata _responseTrailers = new();
        private readonly CancellationToken _cancellationToken;

        public FakeServerCallContext(CancellationToken cancellationToken)
        {
            _cancellationToken = cancellationToken;
        }

        protected override string MethodCore => "TestMethod";
        protected override string HostCore => "localhost";
        protected override string PeerCore => "127.0.0.1";
        protected override DateTime DeadlineCore => DateTime.UtcNow.AddMinutes(1);
        protected override Metadata RequestHeadersCore => _requestHeaders;
        protected override CancellationToken CancellationTokenCore => _cancellationToken;
        protected override Metadata ResponseTrailersCore => _responseTrailers;
        protected override Status StatusCore { get; set; }
        protected override WriteOptions? WriteOptionsCore { get; set; }
        protected override AuthContext AuthContextCore => new("anonymous", new Dictionary<string, List<AuthProperty>>());
        protected override ContextPropagationToken CreatePropagationTokenCore(ContextPropagationOptions? options) =>
            throw new NotSupportedException();
        protected override Task WriteResponseHeadersAsyncCore(Metadata responseHeaders) => Task.CompletedTask;
    }

    [Test]
    public async Task Talk_ValidData_ReturnsExpectedResult()
    {
        var service = new LandingServiceImpl();
        var request = new TalkRequest { Data = "0", Meta = "TEST" };

        var response = await service.Talk(request, CreateTestContext());

        Assert.That(response.Status, Is.EqualTo(200));
        Assert.That(response.Results.Count, Is.EqualTo(1));
        Assert.That(response.Results[0].Kv["idx"], Is.EqualTo("0"));
        Assert.That(response.Results[0].Kv["meta"], Is.EqualTo("C#"));
        Assert.That(response.Results[0].Kv["data"], Does.StartWith("Hello,"));
    }

    [TestCase("")]
    [TestCase("-1")]
    [TestCase("abc")]
    [TestCase("6")]
    public void Talk_InvalidData_ThrowsInvalidArgument(string invalidData)
    {
        var service = new LandingServiceImpl();
        var request = new TalkRequest { Data = invalidData, Meta = "TEST" };

        var ex = Assert.ThrowsAsync<RpcException>(async () =>
            await service.Talk(request, CreateTestContext()));

        Assert.That(ex!.StatusCode, Is.EqualTo(StatusCode.InvalidArgument));
    }

    [Test]
    public async Task TalkOneAnswerMore_StreamsAllResponses()
    {
        var service = new LandingServiceImpl();
        var request = new TalkRequest { Data = "0,1,2", Meta = "TEST" };
        var writer = new TestServerStreamWriter<TalkResponse>();

        await service.TalkOneAnswerMore(request, writer, CreateTestContext());

        Assert.That(writer.Responses.Count, Is.EqualTo(3));
        Assert.That(writer.Responses[0].Results[0].Kv["idx"], Is.EqualTo("0"));
        Assert.That(writer.Responses[1].Results[0].Kv["idx"], Is.EqualTo("1"));
        Assert.That(writer.Responses[2].Results[0].Kv["idx"], Is.EqualTo("2"));
    }

    [Test]
    public async Task TalkMoreAnswerOne_AggregatesAllRequests()
    {
        var service = new LandingServiceImpl();
        var reader = new TestAsyncStreamReader<TalkRequest>(new[]
        {
            new TalkRequest { Data = "0", Meta = "TEST" },
            new TalkRequest { Data = "3", Meta = "TEST" }
        });

        var response = await service.TalkMoreAnswerOne(reader, CreateTestContext());

        Assert.That(response.Status, Is.EqualTo(200));
        Assert.That(response.Results.Count, Is.EqualTo(2));
        Assert.That(response.Results[0].Kv["idx"], Is.EqualTo("0"));
        Assert.That(response.Results[1].Kv["idx"], Is.EqualTo("3"));
    }

    [Test]
    public async Task TalkBidirectional_StreamsResponsesForEachRequest()
    {
        var service = new LandingServiceImpl();
        var reader = new TestAsyncStreamReader<TalkRequest>(new[]
        {
            new TalkRequest { Data = "1", Meta = "TEST" },
            new TalkRequest { Data = "4", Meta = "TEST" }
        });
        var writer = new TestServerStreamWriter<TalkResponse>();

        await service.TalkBidirectional(reader, writer, CreateTestContext());

        Assert.That(writer.Responses.Count, Is.EqualTo(2));
        Assert.That(writer.Responses[0].Results[0].Kv["idx"], Is.EqualTo("1"));
        Assert.That(writer.Responses[1].Results[0].Kv["idx"], Is.EqualTo("4"));
    }

    private sealed class TestServerStreamWriter<T> : IServerStreamWriter<T>
    {
        public List<T> Responses { get; } = new();
        public WriteOptions? WriteOptions { get; set; }

        public Task WriteAsync(T message)
        {
            Responses.Add(message);
            return Task.CompletedTask;
        }
    }

    private sealed class TestAsyncStreamReader<T> : IAsyncStreamReader<T>
    {
        private readonly IEnumerator<T> _enumerator;

        public TestAsyncStreamReader(IEnumerable<T> items)
        {
            _enumerator = items.GetEnumerator();
        }

        public T Current => _enumerator.Current;

        public Task<bool> MoveNext(CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return Task.FromResult(_enumerator.MoveNext());
        }
    }
}
