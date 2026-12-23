package org.feuyeux.grpc

import io.grpc.Status
import io.grpc.StatusRuntimeException
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import org.feuyeux.grpc.proto.ResultType
import org.feuyeux.grpc.proto.TalkRequest
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class LandingServiceTest {
    private val service = LandingService()

    @Test
    fun testTalkReturnsValidResult() = runBlocking {
        val request = TalkRequest.newBuilder().setData("0").setMeta("KOTLIN").build()
        val response = service.talk(request)

        assertEquals(200, response.status)
        assertEquals(1, response.resultsCount)
        val result = response.getResults(0)
        assertEquals(ResultType.OK, result.type)
        assertEquals("0", result.kvMap["idx"])
        assertEquals("KOTLIN", result.kvMap["meta"])
        assertTrue(result.kvMap["data"]?.contains(",") == true)
    }

    @Test
    fun testTalkOneAnswerMoreReturnsStreamOfResults() = runBlocking {
        val request = TalkRequest.newBuilder().setData("0,1,2").setMeta("KOTLIN").build()
        val responses = service.talkOneAnswerMore(request).toList()

        assertEquals(3, responses.size)
        responses.forEachIndexed { index, response ->
            assertEquals(200, response.status)
            assertEquals(1, response.resultsCount)
            assertEquals(index.toString(), response.getResults(0).kvMap["idx"])
        }
    }

    @Test
    fun testTalkMoreAnswerOneAggregatesClientStream() = runBlocking {
        val requests = flowOf(
            TalkRequest.newBuilder().setData("0").setMeta("KOTLIN").build(),
            TalkRequest.newBuilder().setData("1").setMeta("KOTLIN").build(),
            TalkRequest.newBuilder().setData("2").setMeta("KOTLIN").build()
        )
        val response = service.talkMoreAnswerOne(requests)

        assertEquals(200, response.status)
        assertEquals(3, response.resultsCount)
        assertEquals(listOf("0", "1", "2"), response.resultsList.map { it.kvMap["idx"] })
    }

    @Test
    fun testTalkBidirectionalRespondsPerRequest() = runBlocking {
        val requests = flowOf(
            TalkRequest.newBuilder().setData("0").setMeta("KOTLIN").build(),
            TalkRequest.newBuilder().setData("2").setMeta("KOTLIN").build()
        )
        val responses = service.talkBidirectional(requests).toList()

        assertEquals(2, responses.size)
        assertEquals("0", responses[0].getResults(0).kvMap["idx"])
        assertEquals("2", responses[1].getResults(0).kvMap["idx"])
    }

    @Test
    fun testTalkInvalidInputMapsToInvalidArgument() = runBlocking {
        val nonNumeric = assertFailsWith<StatusRuntimeException> {
            service.talk(TalkRequest.newBuilder().setData("abc").setMeta("KOTLIN").build())
        }
        assertEquals(Status.Code.INVALID_ARGUMENT, nonNumeric.status.code)

        val outOfRange = assertFailsWith<StatusRuntimeException> {
            service.talk(TalkRequest.newBuilder().setData("999").setMeta("KOTLIN").build())
        }
        assertEquals(Status.Code.INVALID_ARGUMENT, outOfRange.status.code)
    }

    @Test
    fun testStreamingInvalidInputMapsToInvalidArgument() = runBlocking {
        val serverStreamErr = assertFailsWith<StatusRuntimeException> {
            service.talkOneAnswerMore(
                TalkRequest.newBuilder().setData("0,bad").setMeta("KOTLIN").build()
            ).toList()
        }
        assertEquals(Status.Code.INVALID_ARGUMENT, serverStreamErr.status.code)

        val clientStreamErr = assertFailsWith<StatusRuntimeException> {
            service.talkMoreAnswerOne(
                flowOf(TalkRequest.newBuilder().setData("-1").setMeta("KOTLIN").build())
            )
        }
        assertEquals(Status.Code.INVALID_ARGUMENT, clientStreamErr.status.code)

        val bidiErr = assertFailsWith<StatusRuntimeException> {
            service.talkBidirectional(
                flowOf(TalkRequest.newBuilder().setData("99").setMeta("KOTLIN").build())
            ).toList()
        }
        assertEquals(Status.Code.INVALID_ARGUMENT, bidiErr.status.code)
    }
}
