const assert = require('assert');
const grpc = require('@grpc/grpc-js');
const services = require('../src/proto/landing_grpc_pb');
const { TalkRequest } = require('../src/proto/landing_pb');
const serverHandlers = require('../src/server/index');
const { getClient } = require('../src/common/connection');

describe('LandingService RPC handlers', () => {
    let server;
    let client;

    before((done) => {
        server = new grpc.Server();
        server.addService(services.LandingServiceService, {
            talk: serverHandlers.talk,
            talkOneAnswerMore: serverHandlers.talkOneAnswerMore,
            talkMoreAnswerOne: serverHandlers.talkMoreAnswerOne,
            talkBidirectional: serverHandlers.talkBidirectional
        });

        server.bindAsync('127.0.0.1:0', grpc.ServerCredentials.createInsecure(), (err, port) => {
            if (err) return done(err);
            client = new services.LandingServiceClient(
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
            assert.strictEqual(results[0].getKvMap().get('meta'), 'NODEJS');
            done();
        });
    });

    it('rejects unary Talk RPC with invalid data', (done) => {
        const req = new TalkRequest();
        req.setData('invalid');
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

        const responses = [];
        const call = client.talkOneAnswerMore(req);
        call.on('data', (res) => responses.push(res));
        call.on('error', (err) => done(err));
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
            assert.strictEqual(res.getResultsList().length, 3);
            done();
        });

        for (const d of ['0', '1', '2']) {
            const req = new TalkRequest();
            req.setData(d);
            req.setMeta('TEST');
            call.write(req);
        }
        call.end();
    });

    it('handles bidirectional streaming TalkBidirectional RPC', (done) => {
        const responses = [];
        const call = client.talkBidirectional();
        call.on('data', (res) => responses.push(res));
        call.on('error', (err) => done(err));
        call.on('end', () => {
            assert.strictEqual(responses.length, 2);
            assert.deepStrictEqual(
                responses.map(r => r.getResultsList()[0].getKvMap().get('idx')),
                ['0', '3']
            );
            done();
        });

        for (const d of ['0', '3']) {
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
            assert.strictEqual(serverHandlers.hasBackend(), false);
            process.env.GRPC_HELLO_BACKEND = '   ';
            assert.strictEqual(serverHandlers.hasBackend(), false);
            process.env.GRPC_HELLO_BACKEND = 'localhost';
            assert.strictEqual(serverHandlers.hasBackend(), true);
        } finally {
            if (prev === undefined) {
                delete process.env.GRPC_HELLO_BACKEND;
            } else {
                process.env.GRPC_HELLO_BACKEND = prev;
            }
        }
    });

    it('fails fast on TLS when root certificate is missing', async () => {
        const prevSecure = process.env.GRPC_HELLO_SECURE;
        const prevCertBase = process.env.CERT_BASE_PATH;
        const prevFallback = process.env.GRPC_HELLO_INSECURE_FALLBACK;
        try {
            process.env.GRPC_HELLO_SECURE = 'Y';
            process.env.CERT_BASE_PATH = '/nonexistent-cert-dir-for-test';
            delete process.env.GRPC_HELLO_INSECURE_FALLBACK;
            await assert.rejects(() => getClient(), /Root certificate file not found/);
        } finally {
            if (prevSecure === undefined) delete process.env.GRPC_HELLO_SECURE;
            else process.env.GRPC_HELLO_SECURE = prevSecure;
            if (prevCertBase === undefined) delete process.env.CERT_BASE_PATH;
            else process.env.CERT_BASE_PATH = prevCertBase;
            if (prevFallback === undefined) delete process.env.GRPC_HELLO_INSECURE_FALLBACK;
            else process.env.GRPC_HELLO_INSECURE_FALLBACK = prevFallback;
        }
    });
});
