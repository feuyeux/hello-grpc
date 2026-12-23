using System;
using System.Collections.Generic;
using System.IO;
using Common;
using Grpc.Core;
using NUnit.Framework;

namespace HelloUT;

public class ErrorMapperTests
{
    [Test]
    public void MapGrpcError_HandlesNullAndPlainException()
    {
        Assert.That(ErrorMapper.MapGrpcError(null!), Is.EqualTo("Success"));
        Assert.That(ErrorMapper.MapGrpcError(new InvalidOperationException("boom")),
            Is.EqualTo("Unknown error: boom"));
    }

    [Test]
    public void MapGrpcError_FormatsStatusCodeAndDetail()
    {
        var withDetail = new RpcException(new Status(StatusCode.InvalidArgument, "bad field"));
        Assert.That(ErrorMapper.MapGrpcError(withDetail), Is.EqualTo("Invalid request parameters: bad field"));

        var withoutDetail = new RpcException(new Status(StatusCode.Unavailable, ""));
        Assert.That(ErrorMapper.MapGrpcError(withoutDetail), Is.EqualTo("Service unavailable"));
    }

    [Test]
    public void IsRetryableError_ClassifiesStatusCodesCorrectly()
    {
        Assert.That(ErrorMapper.IsRetryableError(null!), Is.False);
        Assert.That(ErrorMapper.IsRetryableError(new Exception("plain")), Is.False);

        Assert.That(ErrorMapper.IsRetryableError(new RpcException(new Status(StatusCode.Unavailable, ""))), Is.True);
        Assert.That(ErrorMapper.IsRetryableError(new RpcException(new Status(StatusCode.DeadlineExceeded, ""))), Is.True);
        Assert.That(ErrorMapper.IsRetryableError(new RpcException(new Status(StatusCode.ResourceExhausted, ""))), Is.True);
        Assert.That(ErrorMapper.IsRetryableError(new RpcException(new Status(StatusCode.Internal, ""))), Is.True);

        Assert.That(ErrorMapper.IsRetryableError(new RpcException(new Status(StatusCode.InvalidArgument, ""))), Is.False);
        Assert.That(ErrorMapper.IsRetryableError(new RpcException(new Status(StatusCode.NotFound, ""))), Is.False);
    }

    [Test]
    public void Connection_TlsMissingRootCert_FailsFast()
    {
        var prevSecure = Environment.GetEnvironmentVariable("GRPC_HELLO_SECURE");
        var prevCertBase = Environment.GetEnvironmentVariable("CERT_BASE_PATH");
        var prevFallback = Environment.GetEnvironmentVariable("GRPC_HELLO_INSECURE_FALLBACK");
        try
        {
            Environment.SetEnvironmentVariable("GRPC_HELLO_SECURE", "Y");
            Environment.SetEnvironmentVariable("CERT_BASE_PATH", Path.Combine(Path.GetTempPath(), "nonexistent-hello-grpc-certs"));
            Environment.SetEnvironmentVariable("GRPC_HELLO_INSECURE_FALLBACK", null);

            Assert.Throws<FileNotFoundException>(() => Connection.GetChannel());
        }
        finally
        {
            Environment.SetEnvironmentVariable("GRPC_HELLO_SECURE", prevSecure);
            Environment.SetEnvironmentVariable("CERT_BASE_PATH", prevCertBase);
            Environment.SetEnvironmentVariable("GRPC_HELLO_INSECURE_FALLBACK", prevFallback);
        }
    }
}
