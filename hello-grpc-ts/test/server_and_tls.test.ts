import * as assert from 'assert';
import * as grpc from '@grpc/grpc-js';
import { LandingServiceClient, LandingServiceService } from '../src/proto/landing_grpc_pb';
import { TalkRequest, TalkResponse } from '../src/proto/landing_pb';
import { HelloServer } from '../src/hello_server';
import { createClientCredentials, createServerCredentials } from '../src/lib/tls';
import { createClient } from '../src/lib/conn';

describe('HelloServer RPC handlers & TLS fail-fast', () => {
    let server: grpc.Server;
    let client: LandingServiceClient;

    before((done) => {
        server = new grpc.Server();
        server.addService(
            LandingServiceService as unknown as grpc.ServiceDefinition<grpc.UntypedServiceImplementation>,
            new HelloServer() as unknown as grpc.UntypedServiceImplementation
        );

        server.bindAsync('127.0.0.1:0', grpc.ServerCredentials.createInsecure(), (err, port) => {
            if (err) return done(err);
            client = new LandingServiceClient(
                `127.0.0.1:${port}`,
                grpc.credentials.createInsecure()
            );
            done();
        });
    });

    after((done) => {
        if (client) {
            client.close();
        }
        if (server) {
            server.tryShutdown(() => done());
        } else {
            done();
        }
    });

    it('handles unary Talk RPC with valid input', (done) => {
        const req = new TalkRequest();
        req.setData('0');
        req.setMeta('TEST');

        client.talk(req, (err, res) => {
            assert.ifError(err);
            assert.strictEqual(res.getStatus(), 200);
            const results = res.getResultsList();
            assert.strictEqual(results.length, 1);
            assert.strictEqual(results[0].getKvMap().get('idx'), '0');
            assert.strictEqual(results[0].getKvMap().get('meta'), 'TypeScript');
            done();
        });
    });

    it('rejects unary Talk RPC with invalid data', (done) => {
        const req = new TalkRequest();
        req.setData('not-a-number');
        req.setMeta('TEST');

        client.talk(req, (err) => {
            assert.ok(err);
            assert.strictEqual(err.code, grpc.status.INVALID_ARGUMENT);
            done();
        });
    });

    it('handles server streaming TalkOneAnswerMore RPC', (done) => {
        const req = new TalkRequest();
        req.setData('0,1,2');
        req.setMeta('TEST');

        const responses: TalkResponse[] = [];
        const call = client.talkOneAnswerMore(req);
        call.on('data', (res: TalkResponse) => responses.push(res));
        call.on('error', (err: Error) => done(err));
        call.on('end', () => {
            assert.strictEqual(responses.length, 3);
            assert.deepStrictEqual(
                responses.map(r => r.getResultsList()[0].getKvMap().get('idx')),
                ['0', '1', '2']
            );
            done();
        });
    });

    it('handles client streaming TalkMoreAnswerOne RPC', (done) => {
        const call = client.talkMoreAnswerOne((err, res) => {
            assert.ifError(err);
            assert.strictEqual(res.getStatus(), 200);
            assert.strictEqual(res.getResultsList().length, 2);
            done();
        });

        for (const d of ['0', '2']) {
            const req = new TalkRequest();
            req.setData(d);
            req.setMeta('TEST');
            call.write(req);
        }
        call.end();
    });

    it('handles bidirectional streaming TalkBidirectional RPC', (done) => {
        const responses: TalkResponse[] = [];
        const call = client.talkBidirectional();
        call.on('data', (res: TalkResponse) => responses.push(res));
        call.on('error', (err: Error) => done(err));
        call.on('end', () => {
            assert.strictEqual(responses.length, 2);
            assert.deepStrictEqual(
                responses.map(r => r.getResultsList()[0].getKvMap().get('idx')),
                ['1', '4']
            );
            done();
        });

        for (const d of ['1', '4']) {
            const req = new TalkRequest();
            req.setData(d);
            req.setMeta('TEST');
            call.write(req);
        }
        call.end();
    });

    it('treats empty GRPC_HELLO_BACKEND as falsy', () => {
        const prev = process.env.GRPC_HELLO_BACKEND;
        try {
            process.env.GRPC_HELLO_BACKEND = '';
            assert.strictEqual(HelloServer.hasBackend(), false);
            process.env.GRPC_HELLO_BACKEND = '   ';
            assert.strictEqual(HelloServer.hasBackend(), false);
            process.env.GRPC_HELLO_BACKEND = 'localhost';
            assert.strictEqual(HelloServer.hasBackend(), true);
        } finally {
            if (prev === undefined) delete process.env.GRPC_HELLO_BACKEND;
            else process.env.GRPC_HELLO_BACKEND = prev;
        }
    });

    it('fails fast on missing TLS certificates', async () => {
        const prevCertBase = process.env.CERT_BASE_PATH;
        const prevSecure = process.env.GRPC_HELLO_SECURE;
        const prevFallback = process.env.GRPC_HELLO_INSECURE_FALLBACK;
        try {
            process.env.CERT_BASE_PATH = '/nonexistent-cert-dir-for-test';
            process.env.GRPC_HELLO_SECURE = 'Y';
            delete process.env.GRPC_HELLO_INSECURE_FALLBACK;

            assert.throws(() => createServerCredentials(), /Root certificate file not found/);
            assert.throws(() => createClientCredentials(), /Root certificate file not found/);
            await assert.rejects(() => createClient(), /Root certificate file not found/);
        } finally {
            if (prevCertBase === undefined) delete process.env.CERT_BASE_PATH;
            else process.env.CERT_BASE_PATH = prevCertBase;
            if (prevSecure === undefined) delete process.env.GRPC_HELLO_SECURE;
            else process.env.GRPC_HELLO_SECURE = prevSecure;
            if (prevFallback === undefined) delete process.env.GRPC_HELLO_INSECURE_FALLBACK;
            else process.env.GRPC_HELLO_INSECURE_FALLBACK = prevFallback;
        }
    });
});
