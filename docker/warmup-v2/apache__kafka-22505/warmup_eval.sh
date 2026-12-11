#!/bin/bash
set -uo pipefail
cd /testbed

# Preserve runtime paths captured when the image was built, and add common
# tool locations that docker commit may not expose through shell startup files.
for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    if [ -d "$extra" ]; then
        export PATH="$extra:$PATH"
    fi
done

resolve_python() {
    if [ -n "${PROMAX_ENV_PYTHON:-}" ] && [ -x "${PROMAX_ENV_PYTHON}" ]; then
        echo "${PROMAX_ENV_PYTHON}"
        return
    fi
    for candidate in /testbed/.venv/bin/python /opt/venv/bin/python /opt/conda/bin/python python3 python /usr/local/bin/python /usr/bin/python3; do
        if command -v "$candidate" >/dev/null 2>&1 || [ -x "$candidate" ]; then
            if "$candidate" -c "import pytest" >/dev/null 2>&1; then
                echo "$candidate"
                return
            fi
        fi
    done
    for candidate in /testbed/.venv/bin/python /opt/venv/bin/python /opt/conda/bin/python python3 python /usr/local/bin/python /usr/bin/python3; do
        if command -v "$candidate" >/dev/null 2>&1 || [ -x "$candidate" ]; then
            echo "$candidate"
            return
        fi
    done
    echo python3
}

PYTHON="$(resolve_python)"
PIP="${PROMAX_ENV_PIP:-$PYTHON -m pip}"
POETRY="${PROMAX_ENV_POETRY:-poetry}"
echo "PROMAX_ENV_RESOLVED_PYTHON=${PYTHON}"

# Apply test patch
# The graded tests travel with this script: a consumer runs the script inside the task
# image, so it cannot depend on anything having placed /tmp/test.patch there first.
cat > /tmp/test.patch <<'OMNIGRIL_EMBEDDED_TEST_PATCH_EOF'
diff --git a/raft/src/test/java/org/apache/kafka/raft/KafkaNetworkChannelTest.java b/raft/src/test/java/org/apache/kafka/raft/KafkaNetworkChannelTest.java
--- a/raft/src/test/java/org/apache/kafka/raft/KafkaNetworkChannelTest.java
+++ b/raft/src/test/java/org/apache/kafka/raft/KafkaNetworkChannelTest.java
@@ -62,6 +62,7 @@
 import org.junit.jupiter.params.provider.ValueSource;
 
 import java.util.List;
+import java.util.concurrent.CompletionStage;
 import java.util.concurrent.ExecutionException;
 import java.util.stream.Collectors;
 
@@ -151,10 +152,10 @@ public void testWakeupClientOnSend() throws InterruptedException, ExecutionExcep
         client.prepareResponseFrom(response, destinationNode, false);
 
         ioThread.start();
-        RaftRequest.Outbound request = sendTestRequest(ApiKeys.FETCH, destinationNode);
-
+        var result = sendTestRequest(ApiKeys.FETCH, destinationNode);
         ioThread.join();
-        assertResponseCompleted(request, Errors.INVALID_REQUEST);
+
+        assertResponseCompleted(result.request(), result.stage(), Errors.INVALID_REQUEST);
     }
 
     @Test
@@ -234,27 +235,32 @@ public void testFetchRequestDowngrade(short version) {
         }
     }
 
-    private RaftRequest.Outbound sendTestRequest(ApiKeys apiKey, Node destination) {
+    record SendRequestResult(RaftRequest.Outbound request, CompletionStage<RaftResponse.Inbound> stage) { }
+
+    private SendRequestResult sendTestRequest(ApiKeys apiKey, Node destination) {
         int correlationId = channel.newCorrelationId();
         long createdTimeMs = time.milliseconds();
         ApiMessage apiRequest = buildTestRequest(apiKey);
-        RaftRequest.Outbound request = new RaftRequest.Outbound(
+        var request = new RaftRequest.Outbound(
             correlationId,
             apiRequest,
             destination,
             createdTimeMs
         );
-        channel.send(request);
-        return request;
+        var stage = channel.send(request);
+        return new SendRequestResult(request, stage);
     }
 
     private void assertResponseCompleted(
         RaftRequest.Outbound request,
+        CompletionStage<RaftResponse.Inbound> stage,
         Errors expectedError
     ) throws ExecutionException, InterruptedException {
-        assertTrue(request.completion.isDone());
+        var future = stage.toCompletableFuture();
+
+        assertTrue(future.isDone());
 
-        RaftResponse.Inbound response = request.completion.get();
+        var response = future.get();
         assertEquals(request.destination(), response.source());
         assertEquals(request.correlationId(), response.correlationId());
         assertEquals(request.data().apiKey(), response.data().apiKey());
@@ -266,9 +272,9 @@ private void sendAndAssertErrorResponse(
         Node destination,
         Errors error
     ) throws ExecutionException, InterruptedException {
-        RaftRequest.Outbound request = sendTestRequest(apiKey, destination);
+        var result = sendTestRequest(apiKey, destination);
         channel.pollOnce();
-        assertResponseCompleted(request, error);
+        assertResponseCompleted(result.request(), result.stage(), error);
     }
 
     private ApiMessage buildTestRequest(ApiKeys key) {
diff --git a/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientAutoJoinTest.java b/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientAutoJoinTest.java
--- a/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientAutoJoinTest.java
+++ b/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientAutoJoinTest.java
@@ -314,7 +314,7 @@ private void pollAndDeliverFetchToUpdateVoterSet(
             )
         );
         // poll kraft to update the replica's voter set
-        context.client.poll();
+        context.poll();
     }
 
     private int randomReplicaId() {
diff --git a/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientFetchTest.java b/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientFetchTest.java
--- a/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientFetchTest.java
+++ b/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientFetchTest.java
@@ -91,7 +91,7 @@ private static void testFetchResponseWithInvalidRecord(MemoryRecords records, in
             context.fetchResponse(epoch, electedLeader.id(), records, 0L, Errors.NONE)
         );
 
-        context.client.poll();
+        context.poll();
 
         assertEquals(oldLogEndOffset, context.log.endOffset().offset());
     }
@@ -437,7 +437,7 @@ void testReplicationOfHigherPartitionLeaderEpoch() throws Exception {
             context.fetchResponse(epoch, electedLeader.id(), records, 0L, Errors.NONE)
         );
 
-        context.client.poll();
+        context.poll();
 
         // Check that only the first batch was appended because the second batch has a greater epoch
         assertEquals(oldLogEndOffset + numberOfRecords, context.log.endOffset().offset());
@@ -541,7 +541,7 @@ void testDefaultHwmDeferred() throws Exception {
 
         // Check that the fetch response was deferred
         for (var i = 0; i < 10; ++i) {
-            context.client.poll();
+            context.poll();
             assertEquals(List.of(), context.drainSentResponses(ApiKeys.FETCH));
         }
     }
@@ -587,7 +587,7 @@ void testUnknownHwmDeferredWhenLeaderDoesNotKnowHwm() throws Exception {
 
         // Check that the fetch response was deferred
         for (var i = 0; i < 10; ++i) {
-            context.client.poll();
+            context.poll();
             assertEquals(List.of(), context.drainSentResponses(ApiKeys.FETCH));
         }
     }
@@ -695,7 +695,7 @@ void testUnchangedHighWatermarkDeferred() throws Exception {
 
         // Check that the fetch response was deferred
         for (var i = 0; i < 10; ++i) {
-            context.client.poll();
+            context.poll();
             assertEquals(List.of(), context.drainSentResponses(ApiKeys.FETCH));
         }
     }
@@ -746,7 +746,7 @@ void testUpdatedHighWatermarkCompleted() throws Exception {
 
         // Check that the fetch response was deferred
         for (var i = 0; i < 10; ++i) {
-            context.client.poll();
+            context.poll();
             assertEquals(List.of(), context.drainSentResponses(ApiKeys.FETCH));
         }
 
diff --git a/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientPreVoteTest.java b/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientPreVoteTest.java
--- a/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientPreVoteTest.java
+++ b/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientPreVoteTest.java
@@ -116,7 +116,7 @@ public void testHandlePreVoteRequestAsFollowerWithVotedCandidate(KRaftVersion kr
             .withRaftProtocol(KIP_996_PROTOCOL)
             .build();
         // unattached will send fetch request before transitioning to follower, proactively clear the mock sent queue
-        context.client.poll();
+        context.poll();
         context.assertSentFetchRequest();
 
         context.deliverRequest(context.beginEpochRequest(epoch, votedCandidateKey.id(), voters.listeners(votedCandidateKey.id())));
@@ -138,7 +138,7 @@ public void testHandlePreVoteRequestAsFollowerWithVotedCandidate(KRaftVersion kr
             context.fetchResponse(epoch, votedCandidateKey.id(), MemoryRecords.EMPTY, 0L, Errors.NONE)
         );
 
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isFollower());
         context.deliverRequest(context.preVoteRequest(epoch, otherNodeKey, epoch, 1));
         context.pollUntilResponse();
@@ -412,7 +412,7 @@ public void testLeaderRejectPreVoteRequestOnSameEpoch(KRaftVersion kraftVersion)
 
         context.deliverRequest(context.preVoteRequest(leaderEpoch, otherNodeKey, leaderEpoch, 1));
 
-        context.client.poll();
+        context.poll();
 
         context.assertSentVoteResponse(Errors.NONE, leaderEpoch, OptionalInt.of(localId), false);
         context.assertElectedLeader(leaderEpoch, localId);
@@ -527,11 +527,11 @@ public void testLeaderAcceptPreVoteFromObserver(KRaftVersion kraftVersion) throw
 
         ReplicaKey observerKey = replicaKey(localId + 2, true);
         context.deliverRequest(context.preVoteRequest(epoch - 1, observerKey, 0, 0));
-        context.client.poll();
+        context.poll();
         context.assertSentVoteResponse(Errors.FENCED_LEADER_EPOCH, epoch, OptionalInt.of(localId), false);
 
         context.deliverRequest(context.preVoteRequest(epoch, observerKey, 0, 0));
-        context.client.poll();
+        context.poll();
         context.assertSentVoteResponse(Errors.NONE, epoch, OptionalInt.of(localId), false);
     }
 
@@ -737,7 +737,7 @@ public void testPreVoteResponseIgnoredAfterBecomingFollower(KRaftVersion kraftVe
 
         // While the vote requests are still inflight, replica receives a BeginEpoch for the same epoch
         context.deliverRequest(context.beginEpochRequest(epoch, voter3.id()));
-        context.client.poll();
+        context.poll();
         context.assertElectedLeader(epoch, voter3.id());
 
         // If PreVote responses are received now they should be ignored
@@ -755,7 +755,7 @@ public void testPreVoteResponseIgnoredAfterBecomingFollower(KRaftVersion kraftVe
             voteResponse2
         );
 
-        context.client.poll();
+        context.poll();
         context.assertElectedLeader(epoch, voter3.id());
     }
 
@@ -797,7 +797,7 @@ public void testPreVoteNotSupportedByRemote(KRaftVersion kraftVersion) throws Ex
         );
 
         // Local should transition to Candidate since it realizes remote node does not support PreVote.
-        context.client.poll();
+        context.poll();
         assertEquals(epoch + 1, context.currentEpoch());
         context.client.quorum().isCandidate();
 
@@ -807,14 +807,14 @@ public void testPreVoteNotSupportedByRemote(KRaftVersion kraftVersion) throws Ex
             voteRequests.get(1).destination(),
             context.voteResponse(true, OptionalInt.empty(), epoch)
         );
-        context.client.poll();
+        context.poll();
         assertEquals(epoch + 1, context.currentEpoch());
         context.client.quorum().isCandidate();
         context.collectVoteRequests(epoch + 1, 0, 0);
 
         // Sleep to transition back to Prospective
         context.time.sleep(context.electionTimeoutMs() * 2L);
-        context.client.poll();
+        context.poll();
         assertEquals(epoch + 1, context.currentEpoch());
         assertTrue(context.client.quorum().isProspective());
 
@@ -827,7 +827,7 @@ public void testPreVoteNotSupportedByRemote(KRaftVersion kraftVersion) throws Ex
             voteRequests.get(0).destination(),
             context.voteResponse(true, OptionalInt.empty(), epoch + 1)
         );
-        context.client.poll();
+        context.poll();
         assertEquals(epoch + 2, context.currentEpoch());
         context.client.quorum().isCandidate();
 
@@ -837,7 +837,7 @@ public void testPreVoteNotSupportedByRemote(KRaftVersion kraftVersion) throws Ex
             voteRequests.get(1).destination(),
             RaftUtil.errorResponse(ApiKeys.VOTE, Errors.UNSUPPORTED_VERSION)
         );
-        context.client.poll();
+        context.poll();
         assertEquals(epoch + 2, context.currentEpoch());
         context.client.quorum().isCandidate();
     }
@@ -871,7 +871,7 @@ public void testProspectiveReceivesBeginQuorumRequest(
         assertTrue(context.client.quorum().isProspective());
 
         context.deliverRequest(context.beginEpochRequest(epoch, leader.id()));
-        context.client.poll();
+        context.poll();
 
         assertTrue(context.client.quorum().isFollower());
         context.assertElectedLeader(epoch, leader.id());
@@ -906,7 +906,7 @@ public void testProspectiveTransitionsToUnattachedOnElectionFailure(
 
         // If election timeout expires, replica should transition to unattached to attempt re-discovering leader
         context.time.sleep(context.electionTimeoutMs() * 2L);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isUnattached());
 
         // After election times out again, replica will transition back to prospective and send PreVote requests
@@ -920,7 +920,7 @@ public void testProspectiveTransitionsToUnattachedOnElectionFailure(
             voteRequest.destination(),
             context.voteResponse(false, OptionalInt.empty(), epoch)
         );
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isUnattached());
 
         // After election times out again, replica will transition back to prospective and send PreVote requests
@@ -979,17 +979,17 @@ public void testProspectiveWithLeaderTransitionsToFollower(
             voteRequests.get(0).destination(),
             context.voteResponse(false, OptionalInt.empty(), epoch)
         );
-        context.client.poll();
+        context.poll();
 
         context.deliverResponse(
             voteRequests.get(1).correlationId(),
             voteRequests.get(1).destination(),
             context.voteResponse(false, OptionalInt.empty(), epoch)
         );
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isFollower());
 
-        context.client.poll();
+        context.poll();
         context.assertSentFetchRequest();
 
         // After election times out again, transition back to prospective and send PreVote requests
@@ -1005,7 +1005,7 @@ public void testProspectiveWithLeaderTransitionsToFollower(
             voteRequests.get(0).correlationId(),
             voteRequests.get(0).destination(),
             context.voteResponse(Errors.FENCED_LEADER_EPOCH, OptionalInt.of(replica2.id()), epoch + 1));
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isFollower());
         context.assertElectedLeader(epoch + 1, replica2.id());
     }
@@ -1031,20 +1031,20 @@ public void testProspectiveLosesElectionHasLeaderButMissingEndpoint(KRaftVersion
         assertTrue(context.client.quorum().isUnattached());
         // Sleep a little to ensure that we become a prospective
         context.time.sleep(context.electionTimeoutMs() * 2L);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
 
         // Sleep past election timeout
         context.time.sleep(context.electionTimeoutMs() * 2L);
-        context.client.poll();
+        context.poll();
 
         // Prospective should transition to unattached
         assertTrue(context.client.quorum().isUnattached());
         assertTrue(context.client.quorum().hasLeader());
 
         // If election timeout expires again, it should transition back to prospective
         context.time.sleep(context.electionTimeoutMs() * 2L);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
         assertTrue(context.client.quorum().hasLeader());
     }
@@ -1086,7 +1086,7 @@ public void testProspectiveWithoutLeaderTransitionsToFollower(
         );
 
         // Prospective should transition to Follower
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isFollower());
         assertEquals(OptionalInt.of(leader.id()), context.client.quorum().leaderId());
     }
@@ -1112,7 +1112,7 @@ public void testPreVoteRequestTimeout(
             .build();
         context.assertUnknownLeaderAndNoVotedCandidate(epoch);
         context.time.sleep(context.electionTimeoutMs() * 2L);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
 
         // Simulate a request timeout
@@ -1121,7 +1121,7 @@ public void testPreVoteRequestTimeout(
         context.time.sleep(context.requestTimeoutMs());
 
         // Prospective should retry the request
-        context.client.poll();
+        context.poll();
         RaftRequest.Outbound retryRequest = context.assertSentPreVoteRequest(epoch, 0, 0L, 1);
 
         // Ignore the timed out response if it arrives late
@@ -1130,7 +1130,7 @@ public void testPreVoteRequestTimeout(
             request.destination(),
             context.voteResponse(true, OptionalInt.empty(), epoch)
         );
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
 
         // Become candidate after receiving the retry response
@@ -1139,7 +1139,7 @@ public void testPreVoteRequestTimeout(
             retryRequest.destination(),
             context.voteResponse(true, OptionalInt.empty(), epoch)
         );
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isCandidate());
         context.assertVotedCandidate(epoch + 1, local);
     }
diff --git a/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientReconfigTest.java b/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientReconfigTest.java
--- a/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientReconfigTest.java
+++ b/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientReconfigTest.java
@@ -314,7 +314,7 @@ public void testFollowerReadsKRaftBootstrapRecords() throws Exception {
         }
 
         // follower applies the bootstrap records, registering follower2 as a new voter
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isVoter(follower));
     }
 
@@ -353,9 +353,9 @@ public void testAddVoter() throws Exception {
         completeApiVersionsForAddVoter(context, newVoter, newAddress);
 
         // Handle the API_VERSIONS response
-        context.client.poll();
+        context.poll();
         // Append new VotersRecord to log
-        context.client.poll();
+        context.poll();
 
         commitNewVoterSetForAddVoter(context, local, follower, newVoter, epoch);
 
@@ -405,7 +405,7 @@ void testAddVoterCompletesEarlyWithAckWhenCommittedFalse() throws Exception {
         completeApiVersionsForAddVoter(context, newVoter, newAddress);
 
         // Handle the API_VERSIONS response
-        context.client.poll();
+        context.poll();
         // Append new VotersRecord to log
         // Expect a response for AddVoter request before committing the new voter
         context.pollUntilResponse();
@@ -826,7 +826,7 @@ void testAddVoterTimeout() throws Exception {
         );
 
         // Handle the API_VERSIONS response
-        context.client.poll();
+        context.poll();
 
         // Wait for request timeout without sending a FETCH request to timeout the add voter RPC
         context.time.sleep(context.requestTimeoutMs());
@@ -1138,9 +1138,9 @@ public void testRemoveVoter() throws Exception {
         context.deliverRequest(context.removeVoterRequest(follower2));
 
         // Handle the remove voter request
-        context.client.poll();
+        context.poll();
         // Append the VotersRecord to the log
-        context.client.poll();
+        context.poll();
 
         // follower2 should not be a voter in the latest voter set
         assertFalse(context.client.quorum().isVoter(follower2));
@@ -1189,9 +1189,9 @@ public void testRemoveVoterIsLeader() throws Exception {
         context.deliverRequest(context.removeVoterRequest(local));
 
         // Handle the remove voter request
-        context.client.poll();
+        context.poll();
         // Append the VotersRecord to the log
-        context.client.poll();
+        context.poll();
 
         // local should not be a voter in the latest voter set
         assertFalse(context.client.quorum().isVoter(local));
@@ -1231,7 +1231,7 @@ public void testRemoveVoterIsLeader() throws Exception {
 
         // Election timeout is random number in [electionTimeoutMs, 2 * electionTimeoutMs)
         context.time.sleep(2L * context.electionTimeoutMs());
-        context.client.poll();
+        context.poll();
 
         assertTrue(context.client.quorum().isObserver());
         assertTrue(context.client.quorum().isUnattached());
@@ -1314,9 +1314,9 @@ void testRemoveVoterWithPendingRemoveVoter() throws Exception {
         context.deliverRequest(context.removeVoterRequest(follower2));
 
         // Handle the remove voter request
-        context.client.poll();
+        context.poll();
         // Append the VotersRecord to the log
-        context.client.poll();
+        context.poll();
 
         // Attempt to remove follower1
         context.deliverRequest(context.removeVoterRequest(follower1));
@@ -1486,9 +1486,9 @@ void testRemoveVoterTimedOut() throws Exception {
         context.deliverRequest(context.removeVoterRequest(follower2));
 
         // Handle the remove voter request
-        context.client.poll();
+        context.poll();
         // Append the VotersRecord to the log
-        context.client.poll();
+        context.poll();
 
         // Wait for request timeout without sending a FETCH request to timeout the remove voter RPC
         context.time.sleep(context.requestTimeoutMs());
@@ -1530,9 +1530,9 @@ void testRemoveVoterFailsWhenLosingLeadership() throws Exception {
         context.deliverRequest(context.removeVoterRequest(follower2));
 
         // Handle the remove voter request
-        context.client.poll();
+        context.poll();
         // Append the VotersRecord to the log
-        context.client.poll();
+        context.poll();
 
         // Leader completes the RemoveVoter RPC when resigning
         context.client.resign(epoch);
@@ -1572,9 +1572,9 @@ void testAddVoterWithPendingRemoveVoter() throws Exception {
         context.deliverRequest(context.removeVoterRequest(follower2));
 
         // Handle the remove voter request
-        context.client.poll();
+        context.poll();
         // Append the VotersRecord to the log
-        context.client.poll();
+        context.poll();
 
         // Attempt to add a new voter while the RemoveVoter RPC is pending
         ReplicaKey newVoter = replicaKey(local.id() + 2, true);
@@ -2301,7 +2301,7 @@ void testFollowerSendsUpdateVoterWithKraftVersion0(Errors updateVoterError) thro
                 new LeaderAndEpoch(OptionalInt.of(voter1.id()), epoch)
             )
         );
-        context.client.poll();
+        context.poll();
 
         // after sending an update voter the next requests should be fetch and no update voter
         for (int i = 0; i < 10; i++) {
@@ -2322,7 +2322,7 @@ void testFollowerSendsUpdateVoterWithKraftVersion0(Errors updateVoterError) thro
                 )
             );
             // poll kraft to handle the fetch response
-            context.client.poll();
+            context.poll();
         }
     }
 
@@ -2454,7 +2454,7 @@ void testKRaftUpgradeVersion() throws Exception {
         assertEquals(KRaftVersion.KRAFT_VERSION_1, context.client.kraftVersion());
 
         var localLogEndOffset = context.log.endOffset().offset();
-        context.client.poll();
+        context.poll();
 
         // check if leader writes 2 control records to the log;
         // one for the kraft version and one for the voter set
@@ -2525,7 +2525,7 @@ void testUpdateVoterAfterKRaftVersionUpgrade() throws Exception {
         assertEquals(KRaftVersion.KRAFT_VERSION_1, context.client.kraftVersion());
 
         // Push the control records to the log
-        context.client.poll();
+        context.poll();
         // Advance the HWM to the LEO
         for (var voter : List.of(voter1, voter2)) {
             context.deliverRequest(
@@ -2568,7 +2568,7 @@ void testUpdateVoterAfterKRaftVersionUpgrade() throws Exception {
 
         // Push the control records to the log
         var localLogEndOffset = context.log.endOffset().offset();
-        context.client.poll();
+        context.poll();
 
         // check that the leader wrote voters control record to the log;
         var records = context.log.read(
@@ -2707,7 +2707,7 @@ void testFollowerSendsUpdateVoterIfPendingFetchDuringTimeout() throws Exception
 
         // don't send a response but increase the time
         context.time.sleep(context.requestTimeoutMs() - 1);
-        context.client.poll();
+        context.poll();
         assertFalse(context.channel.hasSentRequests());
 
         // expect an update voter request after the FETCH rpc completes
@@ -2817,7 +2817,7 @@ public void testHandleBeginQuorumRequestMoreEndpoints() throws Exception {
             .withKip853Rpc(true)
             .build();
 
-        context.client.poll();
+        context.poll();
 
         HashMap<ListenerName, InetSocketAddress> leaderListenersMap = new HashMap<>(2);
         leaderListenersMap.put(
@@ -2913,11 +2913,11 @@ public void testLeaderMetricsAreReset() throws Exception {
         );
 
         context.deliverResponse(request.correlationId(), request.destination(), response);
-        context.client.poll();
+        context.poll();
 
         // Bump the context epoch after resignation completes
         context.time.sleep(context.electionTimeoutMs() * 2L);
-        context.client.poll();
+        context.poll();
         assertEquals(epoch + 1, context.currentEpoch());
 
         // Become leader again and verify metrics values have been reset
diff --git a/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientSnapshotTest.java b/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientSnapshotTest.java
--- a/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientSnapshotTest.java
+++ b/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientSnapshotTest.java
@@ -234,7 +234,7 @@ public void testSecondListenerNotified(boolean entireLog) throws Exception {
 
         RaftClientTestContext.MockListener secondListener = new RaftClientTestContext.MockListener(OptionalInt.of(localId));
         context.client.register(secondListener);
-        context.client.poll();
+        context.poll();
 
         // Check that the second listener was notified of the new snapshot
         try (SnapshotReader<String> snapshot = secondListener.drainHandledSnapshot().get()) {
@@ -286,12 +286,12 @@ public void testListenerRenotified(boolean withKip853Rpc) throws Exception {
             snapshot.freeze();
         }
         context.log.deleteBeforeSnapshot(secondSnapshotId);
-        context.client.poll();
+        context.poll();
 
         // Resume the listener from reading commit batches
         context.listener.updateReadCommit(true);
 
-        context.client.poll();
+        context.poll();
         // Check that listener was notified of the second snapshot
         try (SnapshotReader<String> snapshot = context.listener.drainHandledSnapshot().get()) {
             assertEquals(secondSnapshotId, snapshot.snapshotId());
@@ -322,7 +322,7 @@ public void testLeaderImmediatelySendsSnapshotId(boolean withKip853Rpc) throws E
 
         // Send a fetch request for an end offset and epoch which has been snapshotted
         context.deliverRequest(context.fetchRequest(epoch, otherNodeKey, 6, 2, 500));
-        context.client.poll();
+        context.poll();
 
         // Expect that the leader replies immediately with a snapshot id
         FetchResponseData.PartitionData partitionResponse = context.assertSentFetchPartitionResponse();
@@ -352,7 +352,7 @@ public void testFetchRequestOffsetLessThanLogStart(boolean withKip853Rpc) throws
         context.client.prepareAppend(epoch, appendRecords);
         context.client.schedulePreparedAppend();
         context.time.sleep(context.appendLingerMs());
-        context.client.poll();
+        context.poll();
 
         long localLogEndOffset = context.log.endOffset().offset();
         assertTrue(
@@ -369,7 +369,7 @@ public void testFetchRequestOffsetLessThanLogStart(boolean withKip853Rpc) throws
             snapshot.freeze();
         }
         context.log.deleteBeforeSnapshot(snapshotId);
-        context.client.poll();
+        context.poll();
 
         // Send Fetch request less than start offset
         context.deliverRequest(context.fetchRequest(epoch, otherNodeKey, snapshotId.offset() - 2, snapshotId.epoch(), 0));
@@ -402,7 +402,7 @@ public void testFetchRequestOffsetAtZero(boolean withKip853Rpc) throws Exception
         context.client.prepareAppend(epoch, appendRecords);
         context.client.schedulePreparedAppend();
         context.time.sleep(context.appendLingerMs());
-        context.client.poll();
+        context.poll();
 
         long localLogEndOffset = context.log.endOffset().offset();
         assertTrue(
@@ -459,12 +459,12 @@ public void testFetchRequestWithLargerLastFetchedEpoch(boolean withKip853Rpc) th
             assertEquals(oldestSnapshotId, snapshot.snapshotId());
             snapshot.freeze();
         }
-        context.client.poll();
+        context.poll();
 
         context.client.prepareAppend(epoch, List.of("g", "h", "i"));
         context.client.schedulePreparedAppend();
         context.time.sleep(context.appendLingerMs());
-        context.client.poll();
+        context.poll();
 
         // It is an invalid request to send an last fetched epoch greater than the current epoch
         context.deliverRequest(context.fetchRequest(epoch, otherNodeKey, oldestSnapshotId.offset() + 1, epoch + 1, 0));
@@ -501,7 +501,7 @@ public void testFetchRequestTruncateToLogStart(boolean withKip853Rpc) throws Exc
             assertEquals(oldestSnapshotId, snapshot.snapshotId());
             snapshot.freeze();
         }
-        context.client.poll();
+        context.poll();
 
         // This should truncate to the old snapshot
         context.deliverRequest(
@@ -552,7 +552,7 @@ public void testFetchRequestAtLogStartOffsetWithValidEpoch(boolean withKip853Rpc
             assertEquals(oldestSnapshotId, snapshot.snapshotId());
             snapshot.freeze();
         }
-        context.client.poll();
+        context.poll();
 
         // Send fetch request at log start offset with valid last fetched epoch
         context.deliverRequest(
@@ -599,7 +599,7 @@ public void testFetchRequestAtLogStartOffsetWithInvalidEpoch(boolean withKip853R
             snapshot.freeze();
         }
         context.log.deleteBeforeSnapshot(oldestSnapshotId);
-        context.client.poll();
+        context.poll();
 
         // Send fetch with log start offset and invalid last fetched epoch
         context.deliverRequest(
@@ -652,7 +652,7 @@ public void testFetchRequestWithLastFetchedEpochLessThanOldestSnapshot(
             assertEquals(oldestSnapshotId, snapshot.snapshotId());
             snapshot.freeze();
         }
-        context.client.poll();
+        context.poll();
 
         // Send a epoch less than the oldest snapshot
         context.deliverRequest(
@@ -697,7 +697,7 @@ public void testFetchSnapshotRequestMissingSnapshot(boolean withKip853Rpc) throw
             )
         );
 
-        context.client.poll();
+        context.poll();
 
         FetchSnapshotResponseData.PartitionSnapshot response = context.assertSentFetchSnapshotResponse(context.metadataPartition).get();
         assertEquals(Errors.SNAPSHOT_NOT_FOUND, Errors.forCode(response.errorCode()));
@@ -730,7 +730,7 @@ public void testFetchSnapshotRequestBootstrapSnapshot() throws Exception {
             )
         );
 
-        context.client.poll();
+        context.poll();
 
         FetchSnapshotResponseData.PartitionSnapshot response = context.assertSentFetchSnapshotResponse(context.metadataPartition).get();
         assertEquals(Errors.SNAPSHOT_NOT_FOUND, Errors.forCode(response.errorCode()));
@@ -761,7 +761,7 @@ public void testFetchSnapshotRequestUnknownPartition(boolean withKip853Rpc) thro
             )
         );
 
-        context.client.poll();
+        context.poll();
 
         FetchSnapshotResponseData.PartitionSnapshot response = context.assertSentFetchSnapshotResponse(topicPartition).get();
         assertEquals(Errors.UNKNOWN_TOPIC_OR_PARTITION, Errors.forCode(response.errorCode()));
@@ -802,7 +802,7 @@ public void testFetchSnapshotRequestAsLeader(boolean withKip853Rpc) throws Excep
             )
         );
 
-        context.client.poll();
+        context.poll();
 
         FetchSnapshotResponseData.PartitionSnapshot response = context
             .assertSentFetchSnapshotResponse(context.metadataPartition)
@@ -879,37 +879,37 @@ public void testLeaderShouldResignLeadershipIfNotGetFetchSnapshotRequestFromMajo
 
         // fetch timeout is not expired, the leader should not get resigned
         context.time.sleep(resignLeadershipTimeout / 2);
-        context.client.poll();
+        context.poll();
         assertFalse(context.client.quorum().isResigned());
 
         // voter1 sends fetchSnapshotRequest, the fetch timer should be reset
         context.deliverRequest(voter1FetchSnapshotRequest);
-        context.client.poll();
+        context.poll();
         context.assertSentFetchSnapshotResponse(context.metadataPartition);
 
         // Since the fetch timer is reset, the leader should not get resigned
         context.time.sleep(resignLeadershipTimeout / 2);
-        context.client.poll();
+        context.poll();
         assertFalse(context.client.quorum().isResigned());
 
         // voter2 sends fetchSnapshotRequest, the fetch timer should be reset
         context.deliverRequest(voter2FetchSnapshotRequest);
-        context.client.poll();
+        context.poll();
         context.assertSentFetchSnapshotResponse(context.metadataPartition);
 
         // Since the fetch timer is reset, the leader should not get resigned
         context.time.sleep(resignLeadershipTimeout / 2);
-        context.client.poll();
+        context.poll();
         assertFalse(context.client.quorum().isResigned());
 
         // An observer sends fetchSnapshotRequest, but the fetch timer should not be reset.
         context.deliverRequest(observerFetchSnapshotRequest);
-        context.client.poll();
+        context.poll();
         context.assertSentFetchSnapshotResponse(context.metadataPartition);
 
         // After this sleep, the fetch timeout should expire since we don't receive fetch request from the majority voters within fetchTimeoutMs
         context.time.sleep(resignLeadershipTimeout / 2);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isResigned());
     }
 
@@ -949,7 +949,7 @@ public void testPartialFetchSnapshotRequestAsLeader(boolean withKip853Rpc) throw
             )
         );
 
-        context.client.poll();
+        context.poll();
 
         FetchSnapshotResponseData.PartitionSnapshot response = context
             .assertSentFetchSnapshotResponse(context.metadataPartition)
@@ -982,7 +982,7 @@ public void testPartialFetchSnapshotRequestAsLeader(boolean withKip853Rpc) throw
             )
         );
 
-        context.client.poll();
+        context.poll();
 
         response = context.assertSentFetchSnapshotResponse(context.metadataPartition).get();
         assertEquals(Errors.NONE, Errors.forCode(response.errorCode()));
@@ -1018,7 +1018,7 @@ public void testFetchSnapshotRequestAsFollower(boolean withKip853Rpc) throws IOE
             )
         );
 
-        context.client.poll();
+        context.poll();
 
         FetchSnapshotResponseData.PartitionSnapshot response = context.assertSentFetchSnapshotResponse(context.metadataPartition).get();
         assertEquals(Errors.NOT_LEADER_OR_FOLLOWER, Errors.forCode(response.errorCode()));
@@ -1071,7 +1071,7 @@ public void testFetchSnapshotRequestWithPartialData() throws Exception {
                     position
                 )
             );
-            context.client.poll();
+            context.poll();
 
             FetchSnapshotResponseData.PartitionSnapshot response =
                 context.assertSentFetchSnapshotResponse(context.metadataPartition).get();
@@ -1099,7 +1099,7 @@ public void testFetchSnapshotRequestWithPartialData() throws Exception {
                 position
             )
         );
-        context.client.poll();
+        context.poll();
         FetchSnapshotResponseData.PartitionSnapshot response =
             context.assertSentFetchSnapshotResponse(context.metadataPartition).get();
         assertEquals(epoch, response.currentLeader().leaderEpoch());
@@ -1141,7 +1141,7 @@ public void testFetchSnapshotRequestWithInvalidPosition(boolean withKip853Rpc) t
             )
         );
 
-        context.client.poll();
+        context.poll();
 
         FetchSnapshotResponseData.PartitionSnapshot response = context.assertSentFetchSnapshotResponse(context.metadataPartition).get();
         assertEquals(Errors.POSITION_OUT_OF_RANGE, Errors.forCode(response.errorCode()));
@@ -1159,7 +1159,7 @@ public void testFetchSnapshotRequestWithInvalidPosition(boolean withKip853Rpc) t
             )
         );
 
-        context.client.poll();
+        context.poll();
 
         response = context.assertSentFetchSnapshotResponse(context.metadataPartition).get();
         assertEquals(Errors.POSITION_OUT_OF_RANGE, Errors.forCode(response.errorCode()));
@@ -1192,7 +1192,7 @@ public void testFetchSnapshotRequestWithOlderEpoch(boolean withKip853Rpc) throws
             )
         );
 
-        context.client.poll();
+        context.poll();
 
         FetchSnapshotResponseData.PartitionSnapshot response = context.assertSentFetchSnapshotResponse(context.metadataPartition).get();
         assertEquals(Errors.FENCED_LEADER_EPOCH, Errors.forCode(response.errorCode()));
@@ -1225,7 +1225,7 @@ public void testFetchSnapshotRequestWithNewerEpoch(boolean withKip853Rpc) throws
             )
         );
 
-        context.client.poll();
+        context.poll();
 
         FetchSnapshotResponseData.PartitionSnapshot response = context.assertSentFetchSnapshotResponse(context.metadataPartition).get();
         assertEquals(Errors.UNKNOWN_LEADER_EPOCH, Errors.forCode(response.errorCode()));
@@ -1260,7 +1260,7 @@ public void testFetchResponseWithInvalidSnapshotId(boolean withKip853Rpc) throws
         );
 
         // Handle the invalid response
-        context.client.poll();
+        context.poll();
 
         // Expect another fetch request after backoff has expired
         context.time.sleep(context.retryBackoffMs);
@@ -1277,7 +1277,7 @@ public void testFetchResponseWithInvalidSnapshotId(boolean withKip853Rpc) throws
         );
 
         // Handle the invalid response
-        context.client.poll();
+        context.poll();
 
         // Expect another fetch request after backoff has expired
         context.time.sleep(context.retryBackoffMs);
@@ -1931,7 +1931,7 @@ public void testFetchSnapshotResponseToNotFollower(boolean withKip853Rpc) throws
         );
 
         // Assert that the response is ignored and the replicas stays as a prospective
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
     }
 
@@ -2052,7 +2052,7 @@ public void testCreateSnapshotAsLeaderWithInvalidSnapshotId(boolean withKip853Rp
         context.client.prepareAppend(currentEpoch, newRecords);
         context.client.schedulePreparedAppend();
         context.time.sleep(context.appendLingerMs());
-        context.client.poll();
+        context.poll();
         assertEquals(context.log.endOffset().offset(), context.client.highWatermark().getAsLong() + newRecords.size());
 
         OffsetAndEpoch invalidSnapshotId2 = new OffsetAndEpoch(context.client.highWatermark().getAsLong() + newRecords.size(), currentEpoch);
@@ -2146,7 +2146,7 @@ public void testCreateSnapshotAsFollowerWithInvalidSnapshotId(boolean withKip853
             fetchRequest.destination(),
             context.fetchResponse(epoch, leaderId, batch1, 0L, Errors.NONE)
         );
-        context.client.poll();
+        context.poll();
 
         // 2) The high watermark must be larger than or equal to the snapshotId's endOffset
         int currentEpoch = context.currentEpoch();
@@ -2174,7 +2174,7 @@ public void testCreateSnapshotAsFollowerWithInvalidSnapshotId(boolean withKip853
             fetchRequest.destination(),
             context.fetchResponse(epoch, leaderId, batch2, 6L, Errors.NONE)
         );
-        context.client.poll();
+        context.poll();
         assertEquals(6L, context.client.highWatermark().getAsLong());
 
         // 3) The quorum epoch must be larger than or equal to the snapshotId's epoch
diff --git a/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientTest.java b/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientTest.java
--- a/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientTest.java
+++ b/raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientTest.java
@@ -59,7 +59,6 @@
 import java.util.OptionalInt;
 import java.util.OptionalLong;
 import java.util.Set;
-import java.util.concurrent.CompletableFuture;
 import java.util.concurrent.ThreadLocalRandom;
 import java.util.concurrent.TimeoutException;
 import java.util.stream.Stream;
@@ -210,7 +209,7 @@ public void testGrantVotesFromHigherEpochAfterResigningLeadership(boolean withKi
                 context.log.endOffset().offset()
             )
         );
-        context.client.poll();
+        context.poll();
 
         // Replica will first transition to unattached, then grant vote, then transition to unattached voted
         assertTrue(context.client.quorum().isUnattachedAndVoted());
@@ -247,7 +246,7 @@ public void testGrantVotesFromHigherEpochAfterResigningCandidacy(boolean withKip
                 context.log.endOffset().offset()
             )
         );
-        context.client.poll();
+        context.poll();
 
         // Replica will first transition to unattached, then grant vote, then transition to unattached voted
         assertTrue(context.client.quorum().isUnattachedAndVoted());
@@ -283,7 +282,7 @@ public void testGrantVotesWhenShuttingDown(boolean withKip853Rpc) throws Excepti
                 context.log.endOffset().offset()
             )
         );
-        context.client.poll();
+        context.poll();
 
         // Replica will first transition to unattached, then grant vote, then transition to unattached voted
         assertTrue(
@@ -318,19 +317,19 @@ public void testInitializeAsResignedAndUnableToContactQuorum(boolean withKip853R
 
         // Election timeout
         context.time.sleep(context.electionTimeoutMs());
-        context.client.poll();
+        context.poll();
 
         // Become unattached with expired election timeout
         assertTrue(context.client.quorum().isUnattached());
         assertEquals(epoch + 1, context.currentEpoch());
 
         // Become prospective immediately
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
 
         // Become unattached again after election timeout
         context.time.sleep(context.electionTimeoutMs() * 2L);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isUnattached());
         assertEquals(epoch + 1, context.currentEpoch());
     }
@@ -353,7 +352,7 @@ public void testInitializeAsResignedLeaderFromStateStore(boolean withKip853Rpc)
         // in which no additional writes are accepted.
         assertEquals(0L, context.log.endOffset().offset());
         context.assertElectedLeader(epoch, localId);
-        context.client.poll();
+        context.poll();
         assertThrows(NotLeaderException.class, () -> context.client.prepareAppend(epoch, List.of("a", "b")));
 
         context.pollUntilRequest();
@@ -363,11 +362,11 @@ public void testInitializeAsResignedLeaderFromStateStore(boolean withKip853Rpc)
             request.destination(),
             context.endEpochResponse(epoch, OptionalInt.of(localId))
         );
-        context.client.poll();
+        context.poll();
 
         // The node will transition to unattached with epoch + 1 after election timeout passes
         context.time.sleep(context.electionTimeoutMs());
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isUnattached());
         assertEquals(epoch + 1, context.currentEpoch());
         UnattachedState unattached = context.client.quorum().unattachedStateOrThrow();
@@ -497,7 +496,7 @@ public void testEndQuorumEpochRetriesWhileResigned(boolean withKip853Rpc) throws
             endEpochOutbound.destination(),
             context.endEpochResponse(epoch, OptionalInt.of(localId))
         );
-        context.client.poll();
+        context.poll();
         assertEquals(List.of(), context.channel.drainSendQueue());
 
         // Now sleep for the request timeout and verify that we get only one
@@ -528,7 +527,7 @@ public void testResignWillCompleteFetchPurgatory(boolean withKip853Rpc) throws E
         // send fetch request when become leader
         int epoch = context.currentEpoch();
         context.deliverRequest(context.fetchRequest(epoch, otherNodeKey, context.log.endOffset().offset(), epoch, 1000));
-        context.client.poll();
+        context.poll();
 
         // append some record, but the fetch in purgatory will still fail
         context.log.appendAsLeader(
@@ -538,13 +537,13 @@ public void testResignWillCompleteFetchPurgatory(boolean withKip853Rpc) throws E
 
         // when transition to resign, all request in fetchPurgatory will fail
         context.client.shutdown(1000);
-        context.client.poll();
+        context.poll();
         context.assertSentFetchPartitionResponse(Errors.NOT_LEADER_OR_FOLLOWER, epoch, OptionalInt.of(localId));
         context.assertResignedLeader(epoch, localId);
 
         // shutting down finished
         context.time.sleep(1000);
-        context.client.poll();
+        context.poll();
         assertFalse(context.client.isRunning());
         assertFalse(context.client.isShuttingDown());
     }
@@ -565,11 +564,11 @@ public void testResignInOlderEpochIgnored(boolean withKip853Rpc) throws Exceptio
 
         int currentEpoch = context.currentEpoch();
         context.client.resign(currentEpoch - 1);
-        context.client.poll();
+        context.poll();
 
         // Ensure we are still leader even after expiration of the election timeout.
         context.time.sleep(context.electionTimeoutMs() * 2L);
-        context.client.poll();
+        context.poll();
         context.assertElectedLeader(currentEpoch, localId);
     }
 
@@ -621,16 +620,16 @@ public void testBeginQuorumEpochHeartbeat(boolean withKip853Rpc) throws Exceptio
 
         // begin epoch requests sent out every beginQuorumEpochTimeoutMs if replicas have not fetched
         context.time.sleep(context.beginQuorumEpochTimeoutMs);
-        context.client.poll();
+        context.poll();
         context.assertSentBeginQuorumEpochRequest(epoch, Set.of(remoteId1, remoteId2));
 
         int partialDelay = context.beginQuorumEpochTimeoutMs / 2;
         context.time.sleep(partialDelay);
-        context.client.poll();
+        context.poll();
         context.assertSentBeginQuorumEpochRequest(epoch, Set.of());
 
         context.time.sleep(context.beginQuorumEpochTimeoutMs - partialDelay);
-        context.client.poll();
+        context.poll();
         context.assertSentBeginQuorumEpochRequest(epoch, Set.of(remoteId1, remoteId2));
     }
 
@@ -657,7 +656,7 @@ public void testBeginQuorumShouldNotSendAfterFetchRequest(boolean withKip853Rpc)
 
         // begin epoch requests sent out every beginQuorumEpochTimeoutMs if replicas have not fetched
         context.time.sleep(context.beginQuorumEpochTimeoutMs);
-        context.client.poll();
+        context.poll();
         context.assertSentBeginQuorumEpochRequest(epoch, Set.of(remoteId1, remoteId2));
 
         long partialDelay = context.beginQuorumEpochTimeoutMs / 3;
@@ -666,15 +665,15 @@ public void testBeginQuorumShouldNotSendAfterFetchRequest(boolean withKip853Rpc)
         context.pollUntilResponse();
 
         context.time.sleep(context.beginQuorumEpochTimeoutMs - partialDelay);
-        context.client.poll();
+        context.poll();
         // leader will not send BeginQuorumEpochRequest again for replica 1 since fetchRequest was received
         // before beginQuorumEpochTimeoutMs time has elapsed
         context.assertSentBeginQuorumEpochRequest(epoch, Set.of(remoteId2));
 
         context.deliverRequest(context.fetchRequest(epoch, replicaKey1, 0, 0, 0));
         context.pollUntilResponse();
         context.time.sleep(context.beginQuorumEpochTimeoutMs);
-        context.client.poll();
+        context.poll();
         // leader should send BeginQuorumEpochRequest to a node if beginQuorumEpochTimeoutMs time has elapsed
         // without receiving a fetch request from that node
         context.assertSentBeginQuorumEpochRequest(epoch, Set.of(remoteId1, remoteId2));
@@ -704,7 +703,7 @@ public void testLeaderShouldResignLeadershipIfNotGetFetchRequestFromMajorityVote
 
         // fetch timeout is not expired, the leader should not get resigned
         context.time.sleep(resignLeadershipTimeout / 2);
-        context.client.poll();
+        context.poll();
 
         assertFalse(context.client.quorum().isResigned());
 
@@ -714,7 +713,7 @@ public void testLeaderShouldResignLeadershipIfNotGetFetchRequestFromMajorityVote
 
         // Since the fetch timer is reset, the leader should not get resigned
         context.time.sleep(resignLeadershipTimeout / 2);
-        context.client.poll();
+        context.poll();
 
         assertFalse(context.client.quorum().isResigned());
 
@@ -724,7 +723,7 @@ public void testLeaderShouldResignLeadershipIfNotGetFetchRequestFromMajorityVote
 
         // Since the fetch timer is reset, the leader should not get resigned
         context.time.sleep(resignLeadershipTimeout / 2);
-        context.client.poll();
+        context.poll();
 
         assertFalse(context.client.quorum().isResigned());
 
@@ -734,7 +733,7 @@ public void testLeaderShouldResignLeadershipIfNotGetFetchRequestFromMajorityVote
 
         // After this sleep, the fetch timeout should expire since we don't receive fetch request from the majority voters within fetchTimeoutMs
         context.time.sleep(resignLeadershipTimeout / 2);
-        context.client.poll();
+        context.poll();
 
         // The leadership should get resigned now
         assertTrue(context.client.quorum().isResigned());
@@ -755,7 +754,7 @@ public void testLeaderShouldNotResignLeadershipIfOnlyOneVoters(boolean withKip85
         // checkQuorum timeout is expired without receiving fetch request from other voters, but since there is only 1 voter,
         // the leader should not get resigned
         context.time.sleep(context.checkQuorumTimeoutMs);
-        context.client.poll();
+        context.poll();
 
         assertFalse(context.client.quorum().isResigned());
     }
@@ -788,11 +787,11 @@ public void testElectionTimeoutAfterUserInitiatedResign(boolean withKip853Rpc) t
         );
 
         context.deliverResponse(request.correlationId(), request.destination(), response);
-        context.client.poll();
+        context.poll();
 
         // Local does not resend `EndQuorumRequest` once the other voter has acknowledged it.
         context.time.sleep(context.retryBackoffMs);
-        context.client.poll();
+        context.poll();
         assertFalse(context.channel.hasSentRequests());
 
         // Any `Fetch` received in the resigned state should result in a NOT_LEADER error.
@@ -814,7 +813,7 @@ public void testElectionTimeoutAfterUserInitiatedResign(boolean withKip853Rpc) t
 
         // Local will become prospective right away
         assertEquals(0, context.client.quorum().unattachedStateOrThrow().electionTimeoutMs());
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
     }
 
@@ -874,7 +873,7 @@ public void testCannotResignIfObserver(boolean withKip853Rpc) throws Exception {
             context.fetchResponse(epoch, leaderId, MemoryRecords.EMPTY, 0L, Errors.FENCED_LEADER_EPOCH)
         );
 
-        context.client.poll();
+        context.poll();
         context.assertElectedLeader(epoch, leaderId);
         assertThrows(IllegalStateException.class, () -> context.client.resign(epoch));
     }
@@ -924,7 +923,7 @@ public void testInitializeAsUnattachedAndBecomeLeader(boolean withKip853Rpc) thr
         );
 
         // should remain unattached voter
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isUnattached());
         assertTrue(context.client.quorum().isVoter());
 
@@ -955,7 +954,7 @@ public void testInitializeAsUnattachedAndBecomeLeader(boolean withKip853Rpc) thr
         assertEquals(1L, context.log.firstUnflushedOffset());
 
         // Send BeginQuorumEpoch to voters
-        context.client.poll();
+        context.poll();
         context.assertSentBeginQuorumEpochRequest(1, Set.of(otherNodeId));
 
         Records records = context.log.read(0,
@@ -1007,7 +1006,7 @@ public void testInitializeAsCandidateAndBecomeLeaderQuorumOfThree(boolean withKi
         assertEquals(1L, context.log.firstUnflushedOffset());
 
         // Send BeginQuorumEpoch to voters
-        context.client.poll();
+        context.poll();
         context.assertSentBeginQuorumEpochRequest(2, Set.of(firstNodeId, secondNodeId));
 
         Records records = context.log.read(
@@ -1109,7 +1108,7 @@ public void testHandleBeginQuorumRequestMoreEndpoints() throws Exception {
             .withKip853Rpc(true)
             .build();
 
-        context.client.poll();
+        context.poll();
 
         HashMap<ListenerName, InetSocketAddress> leaderListenersMap = new HashMap<>(2);
         leaderListenersMap.put(
@@ -1179,17 +1178,17 @@ public void testEndQuorumIgnoredAsCandidateIfOlderEpoch(boolean withKip853Rpc) t
             )
         );
 
-        context.client.poll();
+        context.poll();
         context.assertSentEndQuorumEpochResponse(Errors.FENCED_LEADER_EPOCH, epoch, OptionalInt.empty());
 
         // Replica should still be candidate until expiration of election timeout
         context.time.sleep(context.electionTimeoutMs() + jitterMs - 1);
-        context.client.poll();
+        context.poll();
         context.assertVotedCandidate(epoch, localId);
 
         // After election timeout, replica will become prospective again
         context.time.sleep(1);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
     }
 
@@ -1218,7 +1217,7 @@ public void testEndQuorumIgnoredAsLeaderIfOlderEpoch(boolean withKip853Rpc) thro
 
         // Replica should still be leader as long as fetch timeout has not expired
         context.time.sleep(context.fetchTimeoutMs - 1);
-        context.client.poll();
+        context.poll();
         context.assertElectedLeader(epoch, localId);
     }
 
@@ -1250,7 +1249,7 @@ public void testEndQuorumStartsNewElectionImmediatelyIfFollowerUnattached(
         context.assertSentEndQuorumEpochResponse(Errors.NONE, epoch, OptionalInt.of(voter2));
 
         // Should become a prospective immediately
-        context.client.poll();
+        context.poll();
         context.client.quorum().isProspective();
     }
 
@@ -1378,15 +1377,15 @@ public void testChannelWokenUpIfLingerTimeoutReachedWithoutAppend(boolean withKi
         context.client.schedulePreparedAppend();
         assertTrue(context.messageQueue.wakeupRequested());
 
-        context.client.poll();
+        context.poll();
         assertEquals(OptionalLong.of(lingerMs), context.messageQueue.lastPollTimeoutMs());
 
         context.time.sleep(20);
-        context.client.poll();
+        context.poll();
         assertEquals(OptionalLong.of(30), context.messageQueue.lastPollTimeoutMs());
 
         context.time.sleep(30);
-        context.client.poll();
+        context.poll();
         assertEquals(2L, context.log.endOffset().offset());
     }
 
@@ -1414,7 +1413,7 @@ public void testChannelWokenUpIfLingerTimeoutReachedDuringAppend(boolean withKip
         context.client.schedulePreparedAppend();
         assertTrue(context.messageQueue.wakeupRequested());
 
-        context.client.poll();
+        context.poll();
         assertFalse(context.messageQueue.wakeupRequested());
         assertEquals(OptionalLong.of(lingerMs), context.messageQueue.lastPollTimeoutMs());
 
@@ -1423,7 +1422,7 @@ public void testChannelWokenUpIfLingerTimeoutReachedDuringAppend(boolean withKip
         context.client.schedulePreparedAppend();
         assertTrue(context.messageQueue.wakeupRequested());
 
-        context.client.poll();
+        context.poll();
         assertEquals(3L, context.log.endOffset().offset());
     }
 
@@ -1451,7 +1450,7 @@ public void testHandleEndQuorumRequest(boolean withKip853Rpc) throws Exception {
         context.pollUntilResponse();
         context.assertSentEndQuorumEpochResponse(Errors.NONE, leaderEpoch, OptionalInt.of(oldLeaderId));
 
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
         context.assertElectedLeader(leaderEpoch, oldLeaderId);
     }
@@ -1484,14 +1483,14 @@ public void testHandleEndQuorumRequestWithLowerPriorityToBecomeLeader(boolean wi
         // The election won't trigger by one round retry backoff
         context.time.sleep(1);
 
-        context.client.poll();
+        context.poll();
         context.assertSentFetchRequest(leaderEpoch, 0, 0, OptionalLong.empty());
 
         context.time.sleep(context.electionBackoffMaxMs);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
 
-        context.client.poll();
+        context.poll();
         List<RaftRequest.Outbound> voteRequests = context.collectPreVoteRequests(leaderEpoch, 0, 0);
         assertEquals(2, voteRequests.size());
 
@@ -1519,7 +1518,7 @@ public void testVoteRequestTimeout(boolean withKip853Rpc) throws Exception {
         RaftRequest.Outbound request = context.assertSentVoteRequest(epoch, 0, 0L, 1);
 
         context.time.sleep(context.requestTimeoutMs());
-        context.client.poll();
+        context.poll();
         RaftRequest.Outbound retryRequest = context.assertSentVoteRequest(epoch, 0, 0L, 1);
 
         // We will ignore the timed out response if it arrives late
@@ -1528,7 +1527,7 @@ public void testVoteRequestTimeout(boolean withKip853Rpc) throws Exception {
             request.destination(),
             context.voteResponse(true, OptionalInt.empty(), 1)
         );
-        context.client.poll();
+        context.poll();
         context.assertVotedCandidate(epoch, localId);
 
         // Become leader after receiving the retry response
@@ -1537,7 +1536,7 @@ public void testVoteRequestTimeout(boolean withKip853Rpc) throws Exception {
             retryRequest.destination(),
             context.voteResponse(true, OptionalInt.empty(), 1)
         );
-        context.client.poll();
+        context.poll();
         context.assertElectedLeader(epoch, localId);
     }
 
@@ -1621,7 +1620,7 @@ public void testHandleVoteRequestAsProspective(boolean withKip853Rpc) throws Exc
 
         // Sleep a little to ensure that we become a prospective
         context.time.sleep(context.fetchTimeoutMs);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
 
         context.deliverRequest(context.voteRequest(epoch + 1, otherNodeKey, epoch, 1));
@@ -1649,7 +1648,7 @@ public void testHandleVoteRequestAsProspectiveWithVotedCandidate(boolean withKip
 
         // Sleep a little to ensure that we become a prospective
         context.time.sleep(context.electionTimeoutMs() * 2L);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspectiveAndVoted());
         context.assertVotedCandidate(epoch, votedCandidateKey.id());
 
@@ -1718,7 +1717,7 @@ public void testLeaderIgnoreVoteRequestOnSameEpoch(boolean withKip853Rpc) throws
 
         context.deliverRequest(context.voteRequest(leaderEpoch, otherNodeKey, leaderEpoch - 1, 1));
 
-        context.client.poll();
+        context.poll();
 
         context.assertSentVoteResponse(Errors.NONE, leaderEpoch, OptionalInt.of(localId), false);
         context.assertElectedLeader(leaderEpoch, localId);
@@ -1740,7 +1739,7 @@ public void testListenerCommitCallbackAfterLeaderWrite(boolean withKip853Rpc) th
         int epoch = context.currentEpoch();
 
         // First poll has no high watermark advance
-        context.client.poll();
+        context.poll();
         assertEquals(OptionalLong.empty(), context.client.highWatermark());
         assertEquals(1L, context.log.endOffset().offset());
 
@@ -1754,7 +1753,7 @@ public void testListenerCommitCallbackAfterLeaderWrite(boolean withKip853Rpc) th
         List<String> records = List.of("a", "b", "c");
         long offset = context.client.prepareAppend(epoch, records);
         context.client.schedulePreparedAppend();
-        context.client.poll();
+        context.poll();
         assertEquals(OptionalLong.of(0L), context.listener.lastCommitOffset());
 
         // Let the follower send a fetch, it should advance the high watermark
@@ -1791,7 +1790,7 @@ public void testLeaderImmediatelySendsDivergingEpoch(boolean withKip853Rpc) thro
 
         // Send a fetch request for an end offset and epoch which has diverged
         context.deliverRequest(context.fetchRequest(epoch, otherNodeKey, 6, 2, 500));
-        context.client.poll();
+        context.poll();
 
         // Expect that the leader replies immediately with a diverging epoch
         FetchResponseData.PartitionData partitionResponse = context.assertSentFetchPartitionResponse();
@@ -1818,7 +1817,7 @@ public void testCandidateIgnoreVoteRequestOnSameEpoch(boolean withKip853Rpc) thr
         context.pollUntilRequest();
 
         context.deliverRequest(context.voteRequest(leaderEpoch, otherNodeKey, leaderEpoch - 1, 1));
-        context.client.poll();
+        context.poll();
         context.assertSentVoteResponse(Errors.NONE, leaderEpoch, OptionalInt.empty(), false);
         context.assertVotedCandidate(leaderEpoch, localId);
     }
@@ -1857,7 +1856,7 @@ public void testCandidateWaitsRestOfElectionTimeoutAfterElectionLoss(boolean wit
             context.voteResponse(false, OptionalInt.empty(), 1)
         );
 
-        context.client.poll();
+        context.poll();
         assertTrue(candidate.epochElection().isVoteRejected());
 
         // Election is lost, but local replica should still remember that it has voted
@@ -1866,12 +1865,12 @@ public void testCandidateWaitsRestOfElectionTimeoutAfterElectionLoss(boolean wit
         // Even though candidacy was rejected, local replica will backoff for remaining election timeout
         // before transitioning to prospective and starting a new election.
         context.time.sleep(context.electionTimeoutMs() + jitter - 1);
-        context.client.poll();
+        context.poll();
         context.assertVotedCandidate(epoch, localId);
 
         // After election timeout expires, become a prospective again
         context.time.sleep(1);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
         ProspectiveState prospective = context.client.quorum().prospectiveStateOrThrow();
         context.pollUntilRequest();
@@ -1911,7 +1910,7 @@ public void testCandidateElectionTimeout(boolean withKip853Rpc) throws Exception
 
         // If election times out, replica transition to prospective without any additional backoff
         context.time.sleep(candidate.remainingElectionTimeMs(context.time.milliseconds()));
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
 
         ProspectiveState prospective = context.client.quorum().prospectiveStateOrThrow();
@@ -1984,9 +1983,9 @@ public void testVoterBecomeProspectiveAfterFetchTimeout(boolean withKip853Rpc) t
         context.assertSentFetchRequest(epoch, 1L, lastEpoch, OptionalLong.empty());
 
         context.time.sleep(context.fetchTimeoutMs);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
-        context.client.poll();
+        context.poll();
         context.assertSentPreVoteRequest(epoch, lastEpoch, 1L, 1);
     }
 
@@ -2084,7 +2083,7 @@ public void testUnattachedAsVoterCanBecomeFollowerAfterFindingLeader(boolean wit
             context.fetchResponse(epoch, leaderNodeId, MemoryRecords.EMPTY, 0L, responseError)
         );
 
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isFollower());
     }
 
@@ -2112,7 +2111,7 @@ public void testInitializeObserverNoPreviousState(boolean withKip853Rpc) throws
             context.fetchResponse(epoch, leaderId, MemoryRecords.EMPTY, 0L, Errors.FENCED_LEADER_EPOCH)
         );
 
-        context.client.poll();
+        context.poll();
         context.assertElectedLeader(epoch, leaderId);
     }
 
@@ -2143,7 +2142,7 @@ public void testObserverQuorumDiscoveryFailure(boolean withKip853Rpc) throws Exc
             fetchRequest.destination(),
             context.fetchResponse(-1, -1, MemoryRecords.EMPTY, -1, Errors.UNKNOWN_SERVER_ERROR)
         );
-        context.client.poll();
+        context.poll();
 
         context.time.sleep(context.retryBackoffMs);
         context.pollUntilRequest();
@@ -2157,7 +2156,7 @@ public void testObserverQuorumDiscoveryFailure(boolean withKip853Rpc) throws Exc
             fetchRequest.destination(),
             context.fetchResponse(epoch, leaderId, MemoryRecords.EMPTY, 0L, Errors.FENCED_LEADER_EPOCH)
         );
-        context.client.poll();
+        context.poll();
 
         context.assertElectedLeader(epoch, leaderId);
     }
@@ -2194,7 +2193,7 @@ public void testObserverUnattachedSendFetchToBootstrapServers(boolean withKip853
         );
 
         // unattached observer becomes a follower after discovering leader
-        context.client.poll();
+        context.poll();
         context.assertElectedLeader(epoch, leaderId);
     }
 
@@ -2217,7 +2216,7 @@ public void testObserverFollowerSendFetchToBestNode(boolean withKip853Rpc) throw
             .withKip853Rpc(withKip853Rpc)
             .build();
 
-        context.client.poll();
+        context.poll();
 
         // observer will send fetch to the leader
         RaftRequest.Outbound fetchRequest = context.assertSentFetchRequest();
@@ -2226,15 +2225,15 @@ public void testObserverFollowerSendFetchToBestNode(boolean withKip853Rpc) throw
 
         // if request times out, observer will retry to a bootstrap server
         context.time.sleep(context.requestTimeoutMs());
-        context.client.poll();
+        context.poll();
         fetchRequest = context.assertSentFetchRequest();
         assertNotEquals(leaderId, fetchRequest.destination().id());
         assertTrue(context.bootstrapIds.contains(fetchRequest.destination().id()));
         context.assertFetchRequestData(fetchRequest, epoch, 0L, 0, context.client.highWatermark());
 
         // observer will retry to the leader
         context.time.sleep(context.requestTimeoutMs());
-        context.client.poll();
+        context.poll();
         fetchRequest = context.assertSentFetchRequest();
         assertEquals(leaderId, fetchRequest.destination().id());
         context.assertFetchRequestData(fetchRequest, epoch, 0L, 0, context.client.highWatermark());
@@ -2274,7 +2273,7 @@ public void testObserverHandleRetryFetchToBootstrapServer(boolean withKip853Rpc)
             context.fetchResponse(epoch, leaderId, MemoryRecords.EMPTY, 0L, Errors.FENCED_LEADER_EPOCH)
         );
 
-        context.client.poll();
+        context.poll();
         context.assertElectedLeader(epoch, leaderId);
 
         // Expect a fetch request to the leader
@@ -2300,7 +2299,7 @@ public void testObserverHandleRetryFetchToBootstrapServer(boolean withKip853Rpc)
             context.fetchResponse(epoch, leaderId, records, 0L, Errors.NONE)
         );
 
-        context.client.poll();
+        context.poll();
 
         // Deliver the same delayed responses from the bootstrap server and assume that it is the leader
         records = context.buildBatch(0L, 3, List.of("a", "b"));
@@ -2311,7 +2310,7 @@ public void testObserverHandleRetryFetchToBootstrapServer(boolean withKip853Rpc)
         );
 
         // This poll should not fail when handling the duplicate response from the bootstrap server
-        context.client.poll();
+        context.poll();
     }
 
     @ParameterizedTest
@@ -2348,7 +2347,7 @@ public void testObserverHandleRetryFetchToLeader(boolean withKip853Rpc) throws E
             context.fetchResponse(epoch, leaderId, MemoryRecords.EMPTY, 0L, Errors.FENCED_LEADER_EPOCH)
         );
 
-        context.client.poll();
+        context.poll();
         context.assertElectedLeader(epoch, leaderId);
 
         // Expect a fetch request to the leader
@@ -2369,7 +2368,7 @@ public void testObserverHandleRetryFetchToLeader(boolean withKip853Rpc) throws E
         // At this point toLeaderFetchRequest has timed out but retryToBootstrapServerFetchRequest
         // is still waiting for a response.
         // Confirm that no new fetch request has been sent
-        context.client.poll();
+        context.poll();
         assertFalse(context.channel.hasSentRequests());
     }
 
@@ -2434,7 +2433,7 @@ public void testLeaderStateUpdateWithDifferentFetchRequestVersions(short version
         context.unattachedToLeader();
 
         // First poll has no high watermark advance.
-        context.client.poll();
+        context.poll();
         assertEquals(OptionalLong.empty(), context.client.highWatermark());
         assertEquals(1L, context.log.endOffset().offset());
 
@@ -2712,11 +2711,11 @@ public void testLeaderAcceptVoteFromObserver(boolean withKip853Rpc) throws Excep
 
         ReplicaKey observerKey = replicaKey(localId + 2, withKip853Rpc);
         context.deliverRequest(context.voteRequest(epoch - 1, observerKey, 0, 0));
-        context.client.poll();
+        context.poll();
         context.assertSentVoteResponse(Errors.FENCED_LEADER_EPOCH, epoch, OptionalInt.of(localId), false);
 
         context.deliverRequest(context.voteRequest(epoch, observerKey, 0, 0));
-        context.client.poll();
+        context.poll();
         context.assertSentVoteResponse(Errors.NONE, epoch, OptionalInt.of(localId), false);
     }
 
@@ -2783,12 +2782,12 @@ public void testPurgatoryFetchTimeout(boolean withKip853Rpc) throws Exception {
         // Follower sends a fetch which cannot be satisfied immediately
         int maxWaitTimeMs = 500;
         context.deliverRequest(context.fetchRequest(epoch, otherNodeKey, 1L, epoch, maxWaitTimeMs));
-        context.client.poll();
+        context.poll();
         assertEquals(0, context.channel.drainSendQueue().size());
 
         // After expiration of the max wait time, the fetch returns an empty record set
         context.time.sleep(maxWaitTimeMs);
-        context.client.poll();
+        context.poll();
         MemoryRecords fetchedRecords = context.assertSentFetchPartitionResponse(Errors.NONE, epoch, OptionalInt.of(localId));
         assertEquals(0, fetchedRecords.sizeInBytes());
     }
@@ -2810,14 +2809,14 @@ public void testPurgatoryFetchSatisfiedByWrite(boolean withKip853Rpc) throws Exc
 
         // Follower sends a fetch which cannot be satisfied immediately
         context.deliverRequest(context.fetchRequest(epoch, otherNodeKey, 1L, epoch, 500));
-        context.client.poll();
+        context.poll();
         assertEquals(0, context.channel.drainSendQueue().size());
 
         // Append some records that can fulfill the Fetch request
         String[] appendRecords = new String[]{"a", "b", "c"};
         context.client.prepareAppend(epoch, List.of(appendRecords));
         context.client.schedulePreparedAppend();
-        context.client.poll();
+        context.poll();
 
         MemoryRecords fetchedRecords = context.assertSentFetchPartitionResponse(Errors.NONE, epoch, OptionalInt.of(localId));
         RaftClientTestContext.assertMatchingRecords(appendRecords, fetchedRecords);
@@ -2841,7 +2840,7 @@ public void testPurgatoryFetchCompletedByFollowerTransition(boolean withKip853Rp
 
         // Follower sends a fetch which cannot be satisfied immediately
         context.deliverRequest(context.fetchRequest(epoch, voterKey2, 1L, epoch, 500));
-        context.client.poll();
+        context.poll();
         assertTrue(context.channel.drainSendQueue().stream()
             .noneMatch(msg -> msg.data() instanceof FetchResponseData));
 
@@ -2880,7 +2879,7 @@ public void testFetchResponseIgnoredAfterBecomingProspective(boolean withKip853R
 
         // Now await the fetch timeout and become prospective
         context.time.sleep(context.fetchTimeoutMs);
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isProspective());
 
         // The fetch response from the old leader returns, but it should be ignored
@@ -2891,7 +2890,7 @@ public void testFetchResponseIgnoredAfterBecomingProspective(boolean withKip853R
             context.fetchResponse(epoch, otherNodeId, records, 0L, Errors.NONE)
         );
 
-        context.client.poll();
+        context.poll();
         assertEquals(0, context.log.endOffset().offset());
         context.expectAndGrantPreVotes(epoch);
     }
@@ -2920,7 +2919,7 @@ public void testFetchResponseIgnoredAfterBecomingFollowerOfDifferentLeader(
 
         // Now receive a BeginEpoch from `voter3`
         context.deliverRequest(context.beginEpochRequest(epoch + 1, voter3));
-        context.client.poll();
+        context.poll();
         context.assertElectedLeader(epoch + 1, voter3);
 
         // The fetch response from the old leader returns, but it should be ignored
@@ -2932,7 +2931,7 @@ public void testFetchResponseIgnoredAfterBecomingFollowerOfDifferentLeader(
             response
         );
 
-        context.client.poll();
+        context.poll();
         assertEquals(0, context.log.endOffset().offset());
         context.assertElectedLeader(epoch + 1, voter3);
     }
@@ -2961,7 +2960,7 @@ public void testVoteResponseIgnoredAfterBecomingFollower(boolean withKip853Rpc)
 
         // While the vote requests are still inflight, we receive a BeginEpoch for the same epoch
         context.deliverRequest(context.beginEpochRequest(epoch + 1, voter3));
-        context.client.poll();
+        context.poll();
         context.assertElectedLeaderAndVotedKey(
             epoch + 1,
             voter3,
@@ -2983,7 +2982,7 @@ public void testVoteResponseIgnoredAfterBecomingFollower(boolean withKip853Rpc)
             voteResponse2
         );
 
-        context.client.poll();
+        context.poll();
         context.assertElectedLeaderAndVotedKey(
             epoch + 1,
             voter3,
@@ -3109,7 +3108,7 @@ public void testObserverLeaderRediscoveryAfterBrokerNotAvailableError(boolean wi
             fetchRequest2.destination(),
             context.fetchResponse(epoch, leaderId, MemoryRecords.EMPTY, 0L, Errors.NOT_LEADER_OR_FOLLOWER)
         );
-        context.client.poll();
+        context.poll();
 
         context.assertElectedLeader(epoch, leaderId);
     }
@@ -3154,7 +3153,7 @@ public void testObserverLeaderRediscoveryAfterRequestTimeout(boolean withKip853R
             fetchRequest2.destination(),
             context.fetchResponse(epoch, leaderId, MemoryRecords.EMPTY, 0L, Errors.FENCED_LEADER_EPOCH)
         );
-        context.client.poll();
+        context.poll();
 
         context.assertElectedLeader(epoch, leaderId);
     }
@@ -3175,7 +3174,7 @@ public void testLeaderGracefulShutdown(boolean withKip853Rpc) throws Exception {
 
         // Now shutdown
         int shutdownTimeoutMs = 5000;
-        CompletableFuture<Void> shutdownFuture = context.client.shutdown(shutdownTimeoutMs);
+        var shutdownFuture = context.client.shutdown(shutdownTimeoutMs).toCompletableFuture();
 
         // We should still be running until we have had a chance to send EndQuorumEpoch
         assertTrue(context.client.isShuttingDown());
@@ -3191,14 +3190,14 @@ public void testLeaderGracefulShutdown(boolean withKip853Rpc) throws Exception {
         // We should still be able to handle vote requests during graceful shutdown
         // in order to help the new leader get elected
         context.deliverRequest(context.voteRequest(epoch + 1, otherNodeKey, epoch, 1L));
-        context.client.poll();
+        context.poll();
         context.assertSentVoteResponse(Errors.NONE, epoch + 1, OptionalInt.empty(), true);
 
         // Graceful shutdown completes when a new leader is elected
         context.deliverRequest(context.beginEpochRequest(2, otherNodeKey.id()));
 
         TestUtils.waitForCondition(() -> {
-            context.client.poll();
+            context.poll();
             return !context.client.isRunning();
         }, 5000, "Client failed to shutdown before expiration of timeout");
         assertFalse(context.client.isShuttingDown());
@@ -3229,7 +3228,7 @@ public void testEndQuorumEpochSentBasedOnFetchOffset(boolean withKip853Rpc) thro
         // Append some records, so that the close follower will be able to advance further.
         context.client.prepareAppend(epoch, List.of("foo", "bar"));
         context.client.schedulePreparedAppend();
-        context.client.poll();
+        context.poll();
 
         context.deliverRequest(context.fetchRequest(epoch, closeFollower, 3L, epoch, 0));
         context.pollUntilResponse();
@@ -3391,7 +3390,7 @@ public void testDescribeQuorumWithFollowers(boolean withKip853Rpc, boolean withB
         long nextFetchOffset = fetchOffset + records.size();
         context.client.prepareAppend(epoch, records);
         context.client.schedulePreparedAppend();
-        context.client.poll();
+        context.poll();
 
         context.time.sleep(100);
         context.deliverRequest(context.describeQuorumRequest());
@@ -3531,7 +3530,7 @@ public void testDescribeQuorumWithObserver(boolean withKip853Rpc, boolean withBo
         List<String> records = List.of("foo", "bar");
         context.client.prepareAppend(epoch, records);
         context.client.schedulePreparedAppend();
-        context.client.poll();
+        context.poll();
 
         context.deliverRequest(context.describeQuorumRequest());
         context.pollUntilResponse();
@@ -3607,7 +3606,7 @@ public void testDescribeQuorumNonMonotonicFollowerFetch(boolean withKip853Rpc, b
         List<String> batch = List.of("foo", "bar");
         context.client.prepareAppend(epoch, batch);
         context.client.schedulePreparedAppend();
-        context.client.poll();
+        context.poll();
         long fetchOffset = withBootstrapSnapshot ? 5L : 3L;
         long followerFetchTime = context.time.milliseconds();
         context.deliverRequest(context.fetchRequest(epoch, follower, fetchOffset, epoch, 0));
@@ -3714,7 +3713,7 @@ public void testLeaderGracefulShutdownTimeout(boolean withKip853Rpc) throws Exce
 
         // Now shutdown
         int shutdownTimeoutMs = 5000;
-        CompletableFuture<Void> shutdownFuture = context.client.shutdown(shutdownTimeoutMs);
+        var shutdownFuture = context.client.shutdown(shutdownTimeoutMs).toCompletableFuture();
 
         // We should still be running until we have had a chance to send EndQuorumEpoch
         assertTrue(context.client.isRunning());
@@ -3729,7 +3728,7 @@ public void testLeaderGracefulShutdownTimeout(boolean withKip853Rpc) throws Exce
         // The shutdown timeout is hit before we receive any requests or responses indicating an epoch bump
         context.time.sleep(shutdownTimeoutMs);
 
-        context.client.poll();
+        context.poll();
         assertFalse(context.client.isRunning());
         assertTrue(shutdownFuture.isCompletedExceptionally());
         assertFutureThrows(TimeoutException.class, shutdownFuture);
@@ -3749,14 +3748,14 @@ public void testFollowerGracefulShutdown(boolean withKip853Rpc) throws Exception
             .build();
         context.assertElectedLeader(epoch, otherNodeId);
 
-        context.client.poll();
+        context.poll();
 
         int shutdownTimeoutMs = 5000;
-        CompletableFuture<Void> shutdownFuture = context.client.shutdown(shutdownTimeoutMs);
+        var shutdownFuture = context.client.shutdown(shutdownTimeoutMs).toCompletableFuture();
         assertTrue(context.client.isRunning());
         assertFalse(shutdownFuture.isDone());
 
-        context.client.poll();
+        context.poll();
         assertFalse(context.client.isRunning());
         assertTrue(shutdownFuture.isDone());
         assertNull(shutdownFuture.get());
@@ -3774,16 +3773,16 @@ public void testObserverGracefulShutdown(boolean withKip853Rpc) throws Exception
             .withUnknownLeader(5)
             .withKip853Rpc(withKip853Rpc)
             .build();
-        context.client.poll();
+        context.poll();
         context.assertUnknownLeaderAndNoVotedCandidate(5);
 
         // Observer shutdown should complete immediately even if the
         // current leader is unknown
-        CompletableFuture<Void> shutdownFuture = context.client.shutdown(5000);
+        var shutdownFuture = context.client.shutdown(5000).toCompletableFuture();
         assertTrue(context.client.isRunning());
         assertFalse(shutdownFuture.isDone());
 
-        context.client.poll();
+        context.poll();
         assertFalse(context.client.isRunning());
         assertTrue(shutdownFuture.isDone());
         assertNull(shutdownFuture.get());
@@ -3798,12 +3797,12 @@ public void testGracefulShutdownSingleMemberQuorum(boolean withKip853Rpc) throws
             .build();
 
         context.assertElectedLeader(1, localId);
-        context.client.poll();
+        context.poll();
         assertEquals(0, context.channel.drainSendQueue().size());
         int shutdownTimeoutMs = 5000;
         context.client.shutdown(shutdownTimeoutMs);
         assertTrue(context.client.isRunning());
-        context.client.poll();
+        context.poll();
         assertFalse(context.client.isRunning());
     }
 
@@ -3832,7 +3831,7 @@ public void testFollowerReplication(boolean withKip853Rpc) throws Exception {
             response
         );
 
-        context.client.poll();
+        context.poll();
         assertEquals(2L, context.log.endOffset().offset());
         assertEquals(2L, context.log.firstUnflushedOffset());
     }
@@ -3863,7 +3862,7 @@ public void testObserverReplication(boolean withKip853Rpc, boolean canBecomeVote
             response
         );
 
-        context.client.poll();
+        context.poll();
         assertEquals(2L, context.log.endOffset().offset());
         long firstUnflushedOffset = canBecomeVoter ? 2L : 0L;
         assertEquals(firstUnflushedOffset, context.log.firstUnflushedOffset());
@@ -3898,7 +3897,7 @@ public void testEmptyRecordSetInFetchResponse(boolean withKip853Rpc) throws Exce
             fetchQuorumRequest.destination(),
             fetchResponse
         );
-        context.client.poll();
+        context.poll();
         assertEquals(0L, context.log.endOffset().offset());
         assertEquals(OptionalLong.of(0L), context.client.highWatermark());
 
@@ -3912,7 +3911,7 @@ public void testEmptyRecordSetInFetchResponse(boolean withKip853Rpc) throws Exce
             fetchQuorumRequest.destination(),
             fetchResponse
         );
-        context.client.poll();
+        context.poll();
         assertEquals(2L, context.log.endOffset().offset());
         assertEquals(OptionalLong.of(0L), context.client.highWatermark());
 
@@ -3931,7 +3930,7 @@ public void testEmptyRecordSetInFetchResponse(boolean withKip853Rpc) throws Exce
             fetchQuorumRequest.destination(),
             fetchResponse
         );
-        context.client.poll();
+        context.poll();
         assertEquals(2L, context.log.endOffset().offset());
         assertEquals(OptionalLong.of(2L), context.client.highWatermark());
     }
@@ -3960,13 +3959,13 @@ public void testFetchShouldBeTreatedAsLeaderAcknowledgement(boolean withKip853Rp
 
         context.deliverRequest(context.fetchRequest(epoch, otherNodeKey, 0L, 0, 500));
 
-        context.client.poll();
+        context.poll();
 
         // The BeginEpoch request eventually times out. We should not send another one.
         context.assertSentFetchPartitionResponse(Errors.NONE, epoch, OptionalInt.of(localId));
         context.time.sleep(context.requestTimeoutMs());
 
-        context.client.poll();
+        context.poll();
 
         List<RaftRequest.Outbound> sentMessages = context.channel.drainSendQueue();
         assertEquals(0, sentMessages.size());
@@ -3992,14 +3991,14 @@ public void testLeaderAppendSingleMemberQuorum(boolean withKip853Rpc) throws Exc
         String[] appendRecords = new String[]{"a", "b", "c"};
 
         // First poll has no high watermark advance
-        context.client.poll();
+        context.poll();
         assertEquals(OptionalLong.of(1L), context.client.highWatermark());
 
         context.client.prepareAppend(context.currentEpoch(), List.of(appendRecords));
         context.client.schedulePreparedAppend();
 
         // Then poll the appended data with leader change record
-        context.client.poll();
+        context.poll();
         assertEquals(OptionalLong.of(4L), context.client.highWatermark());
 
         // Now try reading it
@@ -4087,12 +4086,12 @@ public void testFollowerLogReconciliation(boolean withKip853Rpc) throws Exceptio
         context.deliverResponse(request.correlationId(), request.destination(), response);
 
         // Poll again to complete truncation
-        context.client.poll();
+        context.poll();
         assertEquals(2L, context.log.endOffset().offset());
         assertEquals(2L, context.log.firstUnflushedOffset());
 
         // Now we should be fetching
-        context.client.poll();
+        context.poll();
         context.assertSentFetchRequest(epoch, 2L, lastEpoch, context.client.highWatermark());
     }
 
@@ -4128,7 +4127,7 @@ public void testMetrics(boolean withKip853Rpc) throws Exception {
 
         context.client.prepareAppend(epoch, List.of("a", "b", "c"));
         context.client.schedulePreparedAppend();
-        context.client.poll();
+        context.poll();
 
         assertEquals(4L, getMetric(context.metrics, "high-watermark").metricValue());
         assertEquals(4L, getMetric(context.metrics, "log-end-offset").metricValue());
@@ -4154,7 +4153,7 @@ public void testHandleLeaderChangeFiresAfterListenerReachesEpochStartOffsetOnEmp
             .build();
 
         context.unattachedToLeader();
-        context.client.poll();
+        context.poll();
         int epoch = context.currentEpoch();
 
         // After becoming leader, we expect the `LeaderChange` record to be appended.
@@ -4169,7 +4168,7 @@ public void testHandleLeaderChangeFiresAfterListenerReachesEpochStartOffsetOnEmp
         // be exposed until it is able to reach the start of the leader epoch,
         // so we are unable to deliver committed data or fire `handleLeaderChange`.
         context.deliverRequest(context.fetchRequest(epoch, otherNodeKey, 0L, 0, 0));
-        context.client.poll();
+        context.poll();
         assertEquals(OptionalInt.empty(), context.listener.currentClaimedEpoch());
         assertEquals(OptionalLong.empty(), context.listener.lastCommitOffset());
 
@@ -4178,11 +4177,11 @@ public void testHandleLeaderChangeFiresAfterListenerReachesEpochStartOffsetOnEmp
         // listener. Note that the `LeaderChange` control record is included
         // in the committed batches.
         context.deliverRequest(context.fetchRequest(epoch, otherNodeKey, 1L, epoch, 0));
-        context.client.poll();
+        context.poll();
         assertEquals(OptionalLong.of(0), context.listener.lastCommitOffset());
 
         // Poll again now that the listener has caught up to the HWM
-        context.client.poll();
+        context.poll();
         assertEquals(OptionalInt.of(epoch), context.listener.currentClaimedEpoch());
         assertEquals(0, context.listener.claimedEpochStartOffset(epoch));
     }
@@ -4211,7 +4210,7 @@ public void testHandleLeaderChangeFiresAfterListenerReachesEpochStartOffset(
             .build();
 
         context.unattachedToLeader();
-        context.client.poll();
+        context.poll();
 
         // After becoming leader, we expect the `LeaderChange` record to be appended
         // in addition to the initial 9 records in the log.
@@ -4226,7 +4225,7 @@ public void testHandleLeaderChangeFiresAfterListenerReachesEpochStartOffset(
         // be exposed until it is able to reach the start of the leader epoch,
         // so we are unable to deliver committed data or fire `handleLeaderChange`.
         context.deliverRequest(context.fetchRequest(epoch, otherNodeKey, 3L, 1, 500));
-        context.client.poll();
+        context.poll();
         assertEquals(OptionalInt.empty(), context.listener.currentClaimedEpoch());
         assertEquals(OptionalLong.empty(), context.listener.lastCommitOffset());
 
@@ -4277,7 +4276,7 @@ public void testLateRegisteredListenerCatchesUp(boolean withKip853Rpc) throws Ex
             .build();
 
         context.unattachedToLeader();
-        context.client.poll();
+        context.poll();
         assertEquals(10L, context.log.endOffset().offset());
 
         // Let the initial listener catch up
@@ -4320,7 +4319,7 @@ public void testReregistrationChangesListenerContext(boolean withKip853Rpc) thro
             .build();
 
         context.unattachedToLeader();
-        context.client.poll();
+        context.poll();
         assertEquals(10L, context.log.endOffset().offset());
 
         // Let the initial listener catch up
@@ -4336,7 +4335,7 @@ public void testReregistrationChangesListenerContext(boolean withKip853Rpc) thro
         // Write to the log and show that the default listener gets updated...
         assertEquals(10L, context.client.prepareAppend(epoch, List.of("a")));
         context.client.schedulePreparedAppend();
-        context.client.poll();
+        context.poll();
         context.advanceLocalLeaderHighWatermarkToLogEndOffset();
         context.pollUntil(() -> OptionalLong.of(10).equals(context.listener.lastCommitOffset()));
         // ... but unregister listener doesn't
@@ -4371,7 +4370,7 @@ public void testHandleCommitCallbackFiresAfterFollowerHighWatermarkAdvances(bool
             fetchRequest.destination(),
             context.fetchResponse(epoch, otherNodeId, batch1, 0L, Errors.NONE)
         );
-        context.client.poll();
+        context.poll();
 
         // The listener should not have seen any data
         assertEquals(OptionalLong.of(0L), context.client.highWatermark());
@@ -4392,7 +4391,7 @@ public void testHandleCommitCallbackFiresAfterFollowerHighWatermarkAdvances(bool
             fetchRequest.destination(),
             context.fetchResponse(epoch, otherNodeId, batch2, 3L, Errors.NONE)
         );
-        context.client.poll();
+        context.poll();
 
         // The listener should have seen only the data from the first batch
         assertEquals(OptionalLong.of(3L), context.client.highWatermark());
@@ -4423,7 +4422,7 @@ public void testHandleCommitCallbackFiresInVotedState(boolean withKip853Rpc) thr
         // Start off as the leader and receive a fetch to initialize the high watermark
         context.unattachedToLeader();
         context.deliverRequest(context.fetchRequest(epoch, otherNodeKey, 10L, epoch, 500));
-        context.client.poll();
+        context.poll();
         assertEquals(OptionalLong.of(10L), context.client.highWatermark());
 
         // Now we receive a vote request which transitions us to the 'voted' state
@@ -4438,7 +4437,7 @@ public void testHandleCommitCallbackFiresInVotedState(boolean withKip853Rpc) thr
             OptionalInt.of(localId)
         );
         context.client.register(secondListener);
-        context.client.poll();
+        context.poll();
         context.assertVotedCandidate(candidateEpoch, otherNodeKey.id());
 
         // Note the offset is 9 because from offsets 0 to 8 there are data records,
@@ -4485,15 +4484,15 @@ public void testHandleCommitCallbackFiresInCandidateState(boolean withKip853Rpc)
         // Timeout the election and become prospective then candidate
         context.unattachedToCandidate();
         int candidateEpoch = epoch + 2;
-        context.client.poll();
+        context.poll();
         context.assertVotedCandidate(candidateEpoch, localId);
 
         // Register another listener and verify that it catches up
         RaftClientTestContext.MockListener secondListener = new RaftClientTestContext.MockListener(
             OptionalInt.of(localId)
         );
         context.client.register(secondListener);
-        context.client.poll();
+        context.poll();
         context.assertVotedCandidate(candidateEpoch, localId);
 
         // Note the offset is 9 because from offsets 0 to 8 there are data records,
@@ -4527,7 +4526,7 @@ public void testHandleLeaderChangeFiresAfterUnattachedRegistration(
             OptionalInt.of(localId)
         );
         context.client.register(secondListener);
-        context.client.poll();
+        context.poll();
 
         // Expected leader change notification
         LeaderAndEpoch expectedLeaderAndEpoch = new LeaderAndEpoch(OptionalInt.empty(), epoch);
@@ -4562,7 +4561,7 @@ public void testHandleLeaderChangeFiresAfterFollowerRegistration(boolean withKip
             OptionalInt.of(localId)
         );
         context.client.register(secondListener);
-        context.client.poll();
+        context.poll();
 
         LeaderAndEpoch expectedLeaderAndEpoch = new LeaderAndEpoch(OptionalInt.of(otherNodeId), epoch);
         assertEquals(expectedLeaderAndEpoch, secondListener.currentLeaderAndEpoch());
@@ -4583,7 +4582,7 @@ public void testHandleLeaderChangeFiresAfterResignRegistration(boolean withKip85
             .withKip853Rpc(withKip853Rpc)
             .build();
 
-        context.client.poll();
+        context.poll();
         assertTrue(context.client.quorum().isResigned());
         assertEquals(LeaderAndEpoch.UNKNOWN, context.listener.currentLeaderAndEpoch());
 
@@ -4592,7 +4591,7 @@ public void testHandleLeaderChangeFiresAfterResignRegistration(boolean withKip85
             OptionalInt.of(localId)
         );
         context.client.register(secondListener);
-        context.client.poll();
+        context.poll();
 
         assertTrue(context.client.quorum().isResigned());
         assertEquals(LeaderAndEpoch.UNKNOWN, secondListener.currentLeaderAndEpoch());
@@ -4629,7 +4628,7 @@ public void testObserverFetchWithNoLocalId(boolean withKip853Rpc) throws Excepti
             fetchRequest1.destination(),
             context.fetchResponse(5, leaderId, MemoryRecords.EMPTY, 0L, Errors.FENCED_LEADER_EPOCH)
         );
-        context.client.poll();
+        context.poll();
         context.assertElectedLeader(leaderEpoch, leaderId);
 
         // Second fetch goes to the discovered leader
@@ -4646,7 +4645,7 @@ public void testObserverFetchWithNoLocalId(boolean withKip853Rpc) throws Excepti
             fetchRequest2.destination(),
             context.fetchResponse(leaderEpoch, leaderId, batch1, 0L, Errors.NONE)
         );
-        context.client.poll();
+        context.poll();
         assertEquals(3L, context.log.endOffset().offset());
         assertEquals(3, context.log.lastFetchedEpoch());
     }
diff --git a/raft/src/test/java/org/apache/kafka/raft/RaftEventSimulationTest.java b/raft/src/test/java/org/apache/kafka/raft/RaftEventSimulationTest.java
--- a/raft/src/test/java/org/apache/kafka/raft/RaftEventSimulationTest.java
+++ b/raft/src/test/java/org/apache/kafka/raft/RaftEventSimulationTest.java
@@ -1405,13 +1405,12 @@ void deliver(int senderId, RaftRequest.Outbound outbound) {
             cluster.nodeIfRunning(destination.id()).ifPresent(node -> {
                 inflight.put(correlationId, new InflightRequest(senderId, destination));
 
-                inbound.completion.whenComplete((response, exception) -> {
+                node.client.handle(inbound).whenComplete((response, exception) -> {
                     if (response != null && filters.get(destination.id()).acceptOutbound(response)) {
                         deliver(response);
                     }
                 });
 
-                node.client.handle(inbound);
             });
         }
 
diff --git a/raft/src/test/java/org/apache/kafka/raft/internals/BlockingMessageQueueTest.java b/raft/src/test/java/org/apache/kafka/raft/internals/BlockingMessageQueueTest.java
--- a/raft/src/test/java/org/apache/kafka/raft/internals/BlockingMessageQueueTest.java
+++ b/raft/src/test/java/org/apache/kafka/raft/internals/BlockingMessageQueueTest.java
@@ -21,40 +21,90 @@
 import org.junit.jupiter.api.Test;
 import org.mockito.Mockito;
 
+import java.util.Optional;
+
 import static org.junit.jupiter.api.Assertions.assertEquals;
 import static org.junit.jupiter.api.Assertions.assertFalse;
-import static org.junit.jupiter.api.Assertions.assertNull;
+import static org.junit.jupiter.api.Assertions.assertThrows;
 import static org.junit.jupiter.api.Assertions.assertTrue;
 
 class BlockingMessageQueueTest {
 
     @Test
     public void testOfferAndPoll() {
-        BlockingMessageQueue queue = new BlockingMessageQueue();
+        var queue = new BlockingMessageQueue();
         assertTrue(queue.isEmpty());
-        assertNull(queue.poll(0));
+        assertEquals(Optional.empty(), queue.poll(0));
 
-        RaftMessage message1 = Mockito.mock(RaftMessage.class);
-        queue.add(message1);
+        var mockMessage1 = Mockito.mock(RaftMessage.class);
+        queue.add(mockMessage1);
         assertFalse(queue.isEmpty());
-        assertEquals(message1, queue.poll(0));
+        var entry1 = queue.poll(0);
+        assertTrue(entry1.isPresent());
+        assertEquals(mockMessage1, entry1.get().message());
         assertTrue(queue.isEmpty());
 
-        RaftMessage message2 = Mockito.mock(RaftMessage.class);
-        RaftMessage message3 = Mockito.mock(RaftMessage.class);
-        queue.add(message2);
-        queue.add(message3);
+        var mockMessage2 = Mockito.mock(RaftMessage.class);
+        var mockMessage3 = Mockito.mock(RaftMessage.class);
+        queue.add(mockMessage2);
+        queue.add(mockMessage3);
         assertFalse(queue.isEmpty());
-        assertEquals(message2, queue.poll(0));
-        assertEquals(message3, queue.poll(0));
+        var entry2 = queue.poll(0);
+        var entry3 = queue.poll(0);
+        assertTrue(entry2.isPresent());
+        assertTrue(entry3.isPresent());
+        assertEquals(mockMessage2, entry2.get().message());
+        assertEquals(mockMessage3, entry3.get().message());
 
     }
 
     @Test
     public void testWakeupFromPoll() {
-        BlockingMessageQueue queue = new BlockingMessageQueue();
+        var queue = new BlockingMessageQueue();
         queue.wakeup();
-        assertNull(queue.poll(Long.MAX_VALUE));
+        assertEquals(Optional.empty(), queue.poll(Long.MAX_VALUE));
     }
 
-}
\ No newline at end of file
+    @Test
+    public void testWakeupsAreTransparentToIsEmptyAndDrainedOnPoll() {
+        var queue = new BlockingMessageQueue();
+
+        // Wakeups alone should not affect isEmpty
+        queue.wakeup();
+        queue.wakeup();
+        assertTrue(queue.isEmpty());
+
+        // Adding a real message makes the queue non-empty
+        var mockMessage = Mockito.mock(RaftMessage.class);
+        queue.add(mockMessage);
+        assertFalse(queue.isEmpty());
+
+        // Poll should drain all wakeups and return the message in one call
+        var entry = queue.poll(0);
+        assertTrue(entry.isPresent());
+        assertEquals(mockMessage, entry.get().message());
+        assertTrue(queue.isEmpty());
+    }
+
+    @Test
+    public void testAddRejectsNullMessage() {
+        var queue = new BlockingMessageQueue();
+
+        // Null message should be rejected
+        IllegalArgumentException exception = assertThrows(
+            IllegalArgumentException.class,
+            () -> queue.add(null)
+        );
+        assertTrue(exception.getMessage().contains("message cannot be null"));
+        assertTrue(queue.isEmpty());
+
+        // Valid message should succeed
+        var validMessage = Mockito.mock(RaftMessage.class);
+        queue.add(validMessage);
+        assertFalse(queue.isEmpty());
+        var entry = queue.poll(0);
+        assertTrue(entry.isPresent());
+        assertEquals(validMessage, entry.get().message());
+        assertTrue(queue.isEmpty());
+    }
+}
diff --git a/raft/src/test/java/org/apache/kafka/raft/internals/ChangeVoterHandlerStateTest.java b/raft/src/test/java/org/apache/kafka/raft/internals/ChangeVoterHandlerStateTest.java
new file mode 100644
--- /dev/null
+++ b/raft/src/test/java/org/apache/kafka/raft/internals/ChangeVoterHandlerStateTest.java
@@ -0,0 +1,437 @@
+/*
+ * Licensed to the Apache Software Foundation (ASF) under one or more
+ * contributor license agreements. See the NOTICE file distributed with
+ * this work for additional information regarding copyright ownership.
+ * The ASF licenses this file to You under the Apache License, Version 2.0
+ * (the "License"); you may not use this file except in compliance with
+ * the License. You may obtain a copy of the License at
+ *
+ *    http://www.apache.org/licenses/LICENSE-2.0
+ *
+ * Unless required by applicable law or agreed to in writing, software
+ * distributed under the License is distributed on an "AS IS" BASIS,
+ * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
+ * See the License for the specific language governing permissions and
+ * limitations under the License.
+ */
+package org.apache.kafka.raft.internals;
+
+import org.apache.kafka.common.Uuid;
+import org.apache.kafka.common.message.AddRaftVoterResponseData;
+import org.apache.kafka.common.message.RemoveRaftVoterResponseData;
+import org.apache.kafka.common.metrics.KafkaMetric;
+import org.apache.kafka.common.metrics.Metrics;
+import org.apache.kafka.common.protocol.Errors;
+import org.apache.kafka.common.utils.MockTime;
+import org.apache.kafka.raft.Endpoints;
+import org.apache.kafka.raft.ReplicaKey;
+
+import org.junit.jupiter.api.Test;
+
+import java.util.Optional;
+import java.util.concurrent.CompletableFuture;
+
+import static org.junit.jupiter.api.Assertions.assertEquals;
+import static org.junit.jupiter.api.Assertions.assertFalse;
+import static org.junit.jupiter.api.Assertions.assertThrows;
+import static org.junit.jupiter.api.Assertions.assertTrue;
+
+public class ChangeVoterHandlerStateTest {
+
+    private KafkaMetric getMetric(Metrics metrics, String name) {
+        return metrics.metrics().get(metrics.metricName(name, "raft-metrics"));
+    }
+
+    @Test
+    public void testAddVoterLifecycle() {
+        MockTime time = new MockTime();
+        Metrics metrics = new Metrics(time);
+        KafkaRaftMetrics raftMetrics = new KafkaRaftMetrics(metrics, "raft");
+        raftMetrics.addLeaderMetrics();
+
+        try {
+            ChangeVoterHandlerState state = new ChangeVoterHandlerState(raftMetrics);
+
+            assertFalse(state.addVoterHandlerState().isPresent());
+            assertEquals(0, getMetric(metrics, "uncommitted-voter-change").metricValue());
+
+            ReplicaKey voterKey = ReplicaKey.of(1, Uuid.randomUuid());
+            AddVoterHandlerState addVoterState = new AddVoterHandlerState(
+                voterKey,
+                Endpoints.empty(),
+                false,
+                time.timer(1000)
+            );
+            CompletableFuture<AddRaftVoterResponseData> future = addVoterState.future();
+
+            state.resetAddVoterHandlerState(Errors.NONE, null, Optional.of(addVoterState));
+            assertTrue(state.addVoterHandlerState().isPresent());
+            assertEquals(addVoterState, state.addVoterHandlerState().get());
+            assertEquals(1, getMetric(metrics, "uncommitted-voter-change").metricValue());
+
+            assertFalse(future.isDone());
+            state.resetAddVoterHandlerState(Errors.INVALID_REQUEST, "test error", Optional.empty());
+            assertFalse(state.addVoterHandlerState().isPresent());
+            assertEquals(0, getMetric(metrics, "uncommitted-voter-change").metricValue());
+
+            assertTrue(future.isDone());
+            assertEquals(Errors.INVALID_REQUEST, Errors.forCode(future.join().errorCode()));
+            assertEquals("test error", future.join().errorMessage());
+        } finally {
+            raftMetrics.close();
+            metrics.close();
+        }
+    }
+
+    @Test
+    public void testRemoveVoterLifecycle() {
+        MockTime time = new MockTime();
+        Metrics metrics = new Metrics(time);
+        KafkaRaftMetrics raftMetrics = new KafkaRaftMetrics(metrics, "raft");
+        raftMetrics.addLeaderMetrics();
+
+        try {
+            ChangeVoterHandlerState state = new ChangeVoterHandlerState(raftMetrics);
+
+            assertFalse(state.removeVoterHandlerState().isPresent());
+            assertEquals(0, getMetric(metrics, "uncommitted-voter-change").metricValue());
+
+            RemoveVoterHandlerState removeVoterState = new RemoveVoterHandlerState(
+                100L,
+                time.timer(1000)
+            );
+            CompletableFuture<RemoveRaftVoterResponseData> future = removeVoterState.future();
+
+            state.resetRemoveVoterHandlerState(Errors.NONE, null, Optional.of(removeVoterState));
+            assertTrue(state.removeVoterHandlerState().isPresent());
+            assertEquals(removeVoterState, state.removeVoterHandlerState().get());
+            assertEquals(1, getMetric(metrics, "uncommitted-voter-change").metricValue());
+
+            assertFalse(future.isDone());
+            state.resetRemoveVoterHandlerState(Errors.INVALID_REQUEST, "test error", Optional.empty());
+            assertFalse(state.removeVoterHandlerState().isPresent());
+            assertEquals(0, getMetric(metrics, "uncommitted-voter-change").metricValue());
+
+            assertTrue(future.isDone());
+            assertEquals(Errors.INVALID_REQUEST, Errors.forCode(future.join().errorCode()));
+            assertEquals("test error", future.join().errorMessage());
+        } finally {
+            raftMetrics.close();
+            metrics.close();
+        }
+    }
+
+    @Test
+    public void testMaybeExpirePendingAddVoter() {
+        MockTime time = new MockTime();
+        Metrics metrics = new Metrics(time);
+        KafkaRaftMetrics raftMetrics = new KafkaRaftMetrics(metrics, "raft");
+        raftMetrics.addLeaderMetrics();
+
+        try {
+            ChangeVoterHandlerState state = new ChangeVoterHandlerState(raftMetrics);
+
+            assertEquals(Long.MAX_VALUE, state.maybeExpirePendingOperation(time.milliseconds()));
+
+            AddVoterHandlerState addVoterState = new AddVoterHandlerState(
+                ReplicaKey.of(1, Uuid.randomUuid()),
+                Endpoints.empty(),
+                false,
+                time.timer(1000)
+            );
+            state.resetAddVoterHandlerState(Errors.NONE, null, Optional.of(addVoterState));
+
+            time.sleep(500);
+            assertEquals(500, state.maybeExpirePendingOperation(time.milliseconds()));
+            assertTrue(state.addVoterHandlerState().isPresent());
+            assertEquals(1, getMetric(metrics, "uncommitted-voter-change").metricValue());
+
+            time.sleep(500);
+            assertEquals(Long.MAX_VALUE, state.maybeExpirePendingOperation(time.milliseconds()));
+            assertFalse(state.addVoterHandlerState().isPresent());
+            assertEquals(0, getMetric(metrics, "uncommitted-voter-change").metricValue());
+            assertTrue(addVoterState.future().isDone());
+            assertEquals(Errors.REQUEST_TIMED_OUT, Errors.forCode(addVoterState.future().join().errorCode()));
+        } finally {
+            raftMetrics.close();
+            metrics.close();
+        }
+    }
+
+    @Test
+    public void testMaybeExpirePendingRemoveVoter() {
+        MockTime time = new MockTime();
+        Metrics metrics = new Metrics(time);
+        KafkaRaftMetrics raftMetrics = new KafkaRaftMetrics(metrics, "raft");
+        raftMetrics.addLeaderMetrics();
+
+        try {
+            ChangeVoterHandlerState state = new ChangeVoterHandlerState(raftMetrics);
+
+            RemoveVoterHandlerState removeVoterState = new RemoveVoterHandlerState(
+                100L,
+                time.timer(1000)
+            );
+            state.resetRemoveVoterHandlerState(Errors.NONE, null, Optional.of(removeVoterState));
+
+            time.sleep(500);
+            assertEquals(500, state.maybeExpirePendingOperation(time.milliseconds()));
+            assertTrue(state.removeVoterHandlerState().isPresent());
+            assertEquals(1, getMetric(metrics, "uncommitted-voter-change").metricValue());
+
+            time.sleep(500);
+            assertEquals(Long.MAX_VALUE, state.maybeExpirePendingOperation(time.milliseconds()));
+            assertFalse(state.removeVoterHandlerState().isPresent());
+            assertEquals(0, getMetric(metrics, "uncommitted-voter-change").metricValue());
+            assertTrue(removeVoterState.future().isDone());
+            assertEquals(Errors.REQUEST_TIMED_OUT, Errors.forCode(removeVoterState.future().join().errorCode()));
+        } finally {
+            raftMetrics.close();
+            metrics.close();
+        }
+    }
+
+    @Test
+    public void testIsOperationPendingWithAddVoter() {
+        MockTime time = new MockTime();
+        Metrics metrics = new Metrics(time);
+        KafkaRaftMetrics raftMetrics = new KafkaRaftMetrics(metrics, "raft");
+        raftMetrics.addLeaderMetrics();
+
+        try {
+            ChangeVoterHandlerState state = new ChangeVoterHandlerState(raftMetrics);
+
+            assertFalse(state.isOperationPending(time.milliseconds()));
+            assertEquals(0, getMetric(metrics, "uncommitted-voter-change").metricValue());
+
+            AddVoterHandlerState addVoterState = new AddVoterHandlerState(
+                ReplicaKey.of(1, Uuid.randomUuid()),
+                Endpoints.empty(),
+                false,
+                time.timer(1000)
+            );
+            state.resetAddVoterHandlerState(Errors.NONE, null, Optional.of(addVoterState));
+
+            assertTrue(state.isOperationPending(time.milliseconds()));
+            assertEquals(1, getMetric(metrics, "uncommitted-voter-change").metricValue());
+
+            time.sleep(1000);
+            assertFalse(state.isOperationPending(time.milliseconds()));
+            assertFalse(state.addVoterHandlerState().isPresent());
+            assertEquals(0, getMetric(metrics, "uncommitted-voter-change").metricValue());
+        } finally {
+            raftMetrics.close();
+            metrics.close();
+        }
+    }
+
+    @Test
+    public void testIsOperationPendingWithRemoveVoter() {
+        MockTime time = new MockTime();
+        Metrics metrics = new Metrics(time);
+        KafkaRaftMetrics raftMetrics = new KafkaRaftMetrics(metrics, "raft");
+        raftMetrics.addLeaderMetrics();
+
+        try {
+            ChangeVoterHandlerState state = new ChangeVoterHandlerState(raftMetrics);
+
+            assertFalse(state.isOperationPending(time.milliseconds()));
+
+            RemoveVoterHandlerState removeVoterState = new RemoveVoterHandlerState(
+                100L,
+                time.timer(1000)
+            );
+            state.resetRemoveVoterHandlerState(Errors.NONE, null, Optional.of(removeVoterState));
+
+            assertTrue(state.isOperationPending(time.milliseconds()));
+            assertEquals(1, getMetric(metrics, "uncommitted-voter-change").metricValue());
+
+            time.sleep(1000);
+            assertFalse(state.isOperationPending(time.milliseconds()));
+            assertFalse(state.removeVoterHandlerState().isPresent());
+            assertEquals(0, getMetric(metrics, "uncommitted-voter-change").metricValue());
+        } finally {
+            raftMetrics.close();
+            metrics.close();
+        }
+    }
+
+    @Test
+    public void testMaybeResetPendingVoterHandlerState() {
+        MockTime time = new MockTime();
+        Metrics metrics = new Metrics(time);
+        KafkaRaftMetrics raftMetrics = new KafkaRaftMetrics(metrics, "raft");
+        raftMetrics.addLeaderMetrics();
+
+        try {
+            ChangeVoterHandlerState state = new ChangeVoterHandlerState(raftMetrics);
+
+            AddVoterHandlerState addVoterState = new AddVoterHandlerState(
+                ReplicaKey.of(1, Uuid.randomUuid()),
+                Endpoints.empty(),
+                false,
+                time.timer(1000)
+            );
+            state.resetAddVoterHandlerState(Errors.NONE, null, Optional.of(addVoterState));
+
+            CompletableFuture<AddRaftVoterResponseData> addFuture = addVoterState.future();
+
+            assertFalse(addFuture.isDone());
+            assertEquals(1, getMetric(metrics, "uncommitted-voter-change").metricValue());
+
+            state.maybeResetPendingVoterHandlerState(Errors.NOT_LEADER_OR_FOLLOWER);
+
+            assertFalse(state.addVoterHandlerState().isPresent());
+            assertEquals(0, getMetric(metrics, "uncommitted-voter-change").metricValue());
+            assertTrue(addFuture.isDone());
+            assertEquals(Errors.NOT_LEADER_OR_FOLLOWER, Errors.forCode(addFuture.join().errorCode()));
+        } finally {
+            raftMetrics.close();
+            metrics.close();
+        }
+    }
+
+    @Test
+    public void testCannotSetAddVoterWhenRemoveVoterPresent() {
+        MockTime time = new MockTime();
+        Metrics metrics = new Metrics(time);
+        KafkaRaftMetrics raftMetrics = new KafkaRaftMetrics(metrics, "raft");
+        raftMetrics.addLeaderMetrics();
+
+        try {
+            ChangeVoterHandlerState state = new ChangeVoterHandlerState(raftMetrics);
+
+            RemoveVoterHandlerState removeVoterState = new RemoveVoterHandlerState(
+                100L,
+                time.timer(1000)
+            );
+            state.resetRemoveVoterHandlerState(Errors.NONE, null, Optional.of(removeVoterState));
+            assertTrue(state.removeVoterHandlerState().isPresent());
+
+            AddVoterHandlerState addVoterState = new AddVoterHandlerState(
+                ReplicaKey.of(1, Uuid.randomUuid()),
+                Endpoints.empty(),
+                false,
+                time.timer(1000)
+            );
+
+            assertThrows(IllegalStateException.class, () -> {
+                state.resetAddVoterHandlerState(Errors.NONE, null, Optional.of(addVoterState));
+            });
+
+            assertTrue(state.removeVoterHandlerState().isPresent());
+            assertFalse(state.addVoterHandlerState().isPresent());
+        } finally {
+            raftMetrics.close();
+            metrics.close();
+        }
+    }
+
+    @Test
+    public void testCannotSetRemoveVoterWhenAddVoterPresent() {
+        MockTime time = new MockTime();
+        Metrics metrics = new Metrics(time);
+        KafkaRaftMetrics raftMetrics = new KafkaRaftMetrics(metrics, "raft");
+        raftMetrics.addLeaderMetrics();
+
+        try {
+            ChangeVoterHandlerState state = new ChangeVoterHandlerState(raftMetrics);
+
+            AddVoterHandlerState addVoterState = new AddVoterHandlerState(
+                ReplicaKey.of(1, Uuid.randomUuid()),
+                Endpoints.empty(),
+                false,
+                time.timer(1000)
+            );
+            state.resetAddVoterHandlerState(Errors.NONE, null, Optional.of(addVoterState));
+            assertTrue(state.addVoterHandlerState().isPresent());
+
+            RemoveVoterHandlerState removeVoterState = new RemoveVoterHandlerState(
+                100L,
+                time.timer(1000)
+            );
+
+            assertThrows(IllegalStateException.class, () -> {
+                state.resetRemoveVoterHandlerState(Errors.NONE, null, Optional.of(removeVoterState));
+            });
+
+            assertTrue(state.addVoterHandlerState().isPresent());
+            assertFalse(state.removeVoterHandlerState().isPresent());
+        } finally {
+            raftMetrics.close();
+            metrics.close();
+        }
+    }
+
+    @Test
+    public void testCanReplaceAddVoterWithAnotherAddVoter() {
+        MockTime time = new MockTime();
+        Metrics metrics = new Metrics(time);
+        KafkaRaftMetrics raftMetrics = new KafkaRaftMetrics(metrics, "raft");
+        raftMetrics.addLeaderMetrics();
+
+        try {
+            ChangeVoterHandlerState state = new ChangeVoterHandlerState(raftMetrics);
+
+            AddVoterHandlerState firstAddVoter = new AddVoterHandlerState(
+                ReplicaKey.of(1, Uuid.randomUuid()),
+                Endpoints.empty(),
+                false,
+                time.timer(1000)
+            );
+            CompletableFuture<AddRaftVoterResponseData> firstFuture = firstAddVoter.future();
+            state.resetAddVoterHandlerState(Errors.NONE, null, Optional.of(firstAddVoter));
+
+            AddVoterHandlerState secondAddVoter = new AddVoterHandlerState(
+                ReplicaKey.of(2, Uuid.randomUuid()),
+                Endpoints.empty(),
+                false,
+                time.timer(1000)
+            );
+            state.resetAddVoterHandlerState(Errors.OPERATION_NOT_ATTEMPTED, null, Optional.of(secondAddVoter));
+
+            assertTrue(state.addVoterHandlerState().isPresent());
+            assertEquals(secondAddVoter, state.addVoterHandlerState().get());
+            assertFalse(state.removeVoterHandlerState().isPresent());
+            assertTrue(firstFuture.isDone());
+            assertEquals(Errors.OPERATION_NOT_ATTEMPTED, Errors.forCode(firstFuture.join().errorCode()));
+        } finally {
+            raftMetrics.close();
+            metrics.close();
+        }
+    }
+
+    @Test
+    public void testCanReplaceRemoveVoterWithAnotherRemoveVoter() {
+        MockTime time = new MockTime();
+        Metrics metrics = new Metrics(time);
+        KafkaRaftMetrics raftMetrics = new KafkaRaftMetrics(metrics, "raft");
+        raftMetrics.addLeaderMetrics();
+
+        try {
+            ChangeVoterHandlerState state = new ChangeVoterHandlerState(raftMetrics);
+
+            RemoveVoterHandlerState firstRemoveVoter = new RemoveVoterHandlerState(
+                100L,
+                time.timer(1000)
+            );
+            CompletableFuture<RemoveRaftVoterResponseData> firstFuture = firstRemoveVoter.future();
+            state.resetRemoveVoterHandlerState(Errors.NONE, null, Optional.of(firstRemoveVoter));
+
+            RemoveVoterHandlerState secondRemoveVoter = new RemoveVoterHandlerState(
+                200L,
+                time.timer(1000)
+            );
+            state.resetRemoveVoterHandlerState(Errors.OPERATION_NOT_ATTEMPTED, null, Optional.of(secondRemoveVoter));
+
+            assertTrue(state.removeVoterHandlerState().isPresent());
+            assertEquals(secondRemoveVoter, state.removeVoterHandlerState().get());
+            assertFalse(state.addVoterHandlerState().isPresent());
+            assertTrue(firstFuture.isDone());
+            assertEquals(Errors.OPERATION_NOT_ATTEMPTED, Errors.forCode(firstFuture.join().errorCode()));
+        } finally {
+            raftMetrics.close();
+            metrics.close();
+        }
+    }
+}
diff --git a/raft/src/test/java/org/apache/kafka/raft/internals/ThresholdPurgatoryTest.java b/raft/src/test/java/org/apache/kafka/raft/internals/ThresholdPurgatoryTest.java
--- a/raft/src/test/java/org/apache/kafka/raft/internals/ThresholdPurgatoryTest.java
+++ b/raft/src/test/java/org/apache/kafka/raft/internals/ThresholdPurgatoryTest.java
@@ -23,8 +23,6 @@
 
 import org.junit.jupiter.api.Test;
 
-import java.util.concurrent.CompletableFuture;
-
 import static org.apache.kafka.test.TestUtils.assertFutureThrows;
 import static org.junit.jupiter.api.Assertions.assertEquals;
 import static org.junit.jupiter.api.Assertions.assertFalse;
@@ -37,9 +35,9 @@ class ThresholdPurgatoryTest {
 
     @Test
     public void testThresholdCompletion() throws Exception {
-        CompletableFuture<Long> future1 = purgatory.await(3L, 500);
-        CompletableFuture<Long> future2 = purgatory.await(1L, 500);
-        CompletableFuture<Long> future3 = purgatory.await(5L, 500);
+        var future1 = purgatory.await(3L, 500).toCompletableFuture();
+        var future2 = purgatory.await(1L, 500).toCompletableFuture();
+        var future3 = purgatory.await(5L, 500).toCompletableFuture();
         assertEquals(3, purgatory.numWaiting());
 
         long completionTime1 = time.milliseconds();
@@ -77,14 +75,14 @@ public void testThresholdCompletion() throws Exception {
 
     @Test
     public void testExpiration() {
-        CompletableFuture<Long> future1 = purgatory.await(1L, 200);
-        CompletableFuture<Long> future2 = purgatory.await(1L, 200);
+        var future1 = purgatory.await(1L, 200).toCompletableFuture();
+        var future2 = purgatory.await(1L, 200).toCompletableFuture();
         assertEquals(2, purgatory.numWaiting());
 
         time.sleep(100);
-        CompletableFuture<Long> future3 = purgatory.await(5L, 50);
-        CompletableFuture<Long> future4 = purgatory.await(5L, 200);
-        CompletableFuture<Long> future5 = purgatory.await(5L, 100);
+        var future3 = purgatory.await(5L, 50).toCompletableFuture();
+        var future4 = purgatory.await(5L, 200).toCompletableFuture();
+        var future5 = purgatory.await(5L, 100).toCompletableFuture();
         assertEquals(5, purgatory.numWaiting());
 
         time.sleep(50);
@@ -113,9 +111,9 @@ public void testExpiration() {
 
     @Test
     public void testCompleteAll() throws Exception {
-        CompletableFuture<Long> future1 = purgatory.await(3L, 500);
-        CompletableFuture<Long> future2 = purgatory.await(1L, 500);
-        CompletableFuture<Long> future3 = purgatory.await(5L, 500);
+        var future1 = purgatory.await(3L, 500).toCompletableFuture();
+        var future2 = purgatory.await(1L, 500).toCompletableFuture();
+        var future3 = purgatory.await(5L, 500).toCompletableFuture();
         assertEquals(3, purgatory.numWaiting());
 
         long completionTime = time.milliseconds();
@@ -128,9 +126,9 @@ public void testCompleteAll() throws Exception {
 
     @Test
     public void testCompleteAllExceptionally() {
-        CompletableFuture<Long> future1 = purgatory.await(3L, 500);
-        CompletableFuture<Long> future2 = purgatory.await(1L, 500);
-        CompletableFuture<Long> future3 = purgatory.await(5L, 500);
+        var future1 = purgatory.await(3L, 500).toCompletableFuture();
+        var future2 = purgatory.await(1L, 500).toCompletableFuture();
+        var future3 = purgatory.await(5L, 500).toCompletableFuture();
         assertEquals(3, purgatory.numWaiting());
 
         purgatory.completeAllExceptionally(new NotLeaderOrFollowerException());
@@ -141,22 +139,68 @@ public void testCompleteAllExceptionally() {
     }
 
     @Test
-    public void testExternalCompletion() {
-        CompletableFuture<Long> future1 = purgatory.await(3L, 500);
-        CompletableFuture<Long> future2 = purgatory.await(1L, 500);
-        CompletableFuture<Long> future3 = purgatory.await(5L, 500);
+    public void testMultipleAwaitersWithSameThreshold() throws Exception {
+        var future1 = purgatory.await(3L, 500).toCompletableFuture();
+        var future2 = purgatory.await(3L, 500).toCompletableFuture();
+        var future3 = purgatory.await(3L, 500).toCompletableFuture();
         assertEquals(3, purgatory.numWaiting());
 
-        future2.complete(time.milliseconds());
-        assertFalse(future1.isDone());
-        assertFalse(future3.isDone());
-        assertEquals(2, purgatory.numWaiting());
+        long completionTime = time.milliseconds();
+        purgatory.maybeComplete(3L, completionTime);
+        assertTrue(future1.isDone());
+        assertTrue(future2.isDone());
+        assertTrue(future3.isDone());
+        assertEquals(completionTime, future1.get());
+        assertEquals(completionTime, future2.get());
+        assertEquals(completionTime, future3.get());
+        assertEquals(0, purgatory.numWaiting());
+    }
 
-        future1.complete(time.milliseconds());
-        assertFalse(future3.isDone());
+    @Test
+    public void testMaybeCompleteWithHigherValue() throws Exception {
+        var future1 = purgatory.await(1L, 500).toCompletableFuture();
+        var future2 = purgatory.await(3L, 500).toCompletableFuture();
+        var future3 = purgatory.await(5L, 500).toCompletableFuture();
+        assertEquals(3, purgatory.numWaiting());
+
+        long completionTime = time.milliseconds();
+        purgatory.maybeComplete(10L, completionTime);
+        assertTrue(future1.isDone());
+        assertTrue(future2.isDone());
+        assertTrue(future3.isDone());
+        assertEquals(completionTime, future1.get());
+        assertEquals(completionTime, future2.get());
+        assertEquals(completionTime, future3.get());
+        assertEquals(0, purgatory.numWaiting());
+    }
+
+    @Test
+    public void testNumWaitingWithMixedCompletions() {
+        purgatory.await(1L, 500);
+        purgatory.await(2L, 500);
+        purgatory.await(3L, 500);
+        purgatory.await(4L, 500);
+        assertEquals(4, purgatory.numWaiting());
+
+        purgatory.maybeComplete(1L, time.milliseconds());
+        assertEquals(3, purgatory.numWaiting());
+
+        purgatory.maybeComplete(3L, time.milliseconds());
         assertEquals(1, purgatory.numWaiting());
 
-        future3.complete(time.milliseconds());
+        purgatory.completeAll(time.milliseconds());
+        assertEquals(0, purgatory.numWaiting());
+    }
+
+    @Test
+    public void testExpirationReducesWaitingCount() {
+        var future1 = purgatory.await(1L, 100).toCompletableFuture();
+        var future2 = purgatory.await(2L, 100).toCompletableFuture();
+        assertEquals(2, purgatory.numWaiting());
+
+        time.sleep(100);
+        assertFutureThrows(TimeoutException.class, future1);
+        assertFutureThrows(TimeoutException.class, future2);
         assertEquals(0, purgatory.numWaiting());
     }
 
diff --git a/raft/src/testFixtures/java/org/apache/kafka/raft/MockMessageQueue.java b/raft/src/testFixtures/java/org/apache/kafka/raft/MockMessageQueue.java
--- a/raft/src/testFixtures/java/org/apache/kafka/raft/MockMessageQueue.java
+++ b/raft/src/testFixtures/java/org/apache/kafka/raft/MockMessageQueue.java
@@ -17,29 +17,62 @@
 package org.apache.kafka.raft;
 
 import java.util.ArrayDeque;
+import java.util.Optional;
 import java.util.OptionalLong;
 import java.util.Queue;
+import java.util.concurrent.CompletableFuture;
+import java.util.concurrent.CompletionStage;
 import java.util.concurrent.atomic.AtomicBoolean;
 import java.util.concurrent.atomic.AtomicLong;
 
 /**
  * Mocked implementation which does not block in {@link #poll(long)}..
  */
 public class MockMessageQueue implements RaftMessageQueue {
-    private final Queue<RaftMessage> messages = new ArrayDeque<>();
+    private final Queue<QueueEntry> messages = new ArrayDeque<>();
     private final AtomicBoolean wakeupRequested = new AtomicBoolean(false);
     private final AtomicLong lastPollTimeout = new AtomicLong(-1);
 
+    private static final class MessageEntry implements QueueEntry {
+        private final CompletableFuture<RaftMessage> future = new CompletableFuture<>();
+        private final RaftMessage message;
+
+        MessageEntry(RaftMessage message) {
+            this.message = message;
+        }
+
+        @Override
+        public RaftMessage message() {
+            return message;
+        }
+
+        @Override
+        public CompletableFuture<RaftMessage> future() {
+            return future;
+        }
+
+        @Override
+        public String toString() {
+            return String.format(
+                "MessageEntry(message=%s, future.isDone=%s)",
+                message,
+                future.isDone()
+            );
+        }
+    }
+
     @Override
-    public RaftMessage poll(long timeoutMs) {
+    public Optional<QueueEntry> poll(long timeoutMs) {
         wakeupRequested.set(false);
         lastPollTimeout.set(timeoutMs);
-        return messages.poll();
+        return Optional.ofNullable(messages.poll());
     }
 
     @Override
-    public void add(RaftMessage message) {
-        messages.offer(message);
+    public CompletionStage<RaftMessage> add(RaftMessage message) {
+        MessageEntry entry = new MessageEntry(message);
+        messages.offer(entry);
+        return entry.future();
     }
 
     public OptionalLong lastPollTimeoutMs() {
diff --git a/raft/src/testFixtures/java/org/apache/kafka/raft/MockNetworkChannel.java b/raft/src/testFixtures/java/org/apache/kafka/raft/MockNetworkChannel.java
--- a/raft/src/testFixtures/java/org/apache/kafka/raft/MockNetworkChannel.java
+++ b/raft/src/testFixtures/java/org/apache/kafka/raft/MockNetworkChannel.java
@@ -21,18 +21,19 @@
 
 import java.util.ArrayList;
 import java.util.HashMap;
-import java.util.Iterator;
 import java.util.List;
 import java.util.Map;
 import java.util.Optional;
+import java.util.concurrent.CompletableFuture;
+import java.util.concurrent.CompletionStage;
 import java.util.concurrent.atomic.AtomicInteger;
 
 public class MockNetworkChannel implements NetworkChannel {
     public static final ListenerName LISTENER_NAME = VoterSetTestUtil.DEFAULT_LISTENER_NAME;
 
     private final AtomicInteger correlationIdCounter;
-    private final List<RaftRequest.Outbound> sendQueue = new ArrayList<>();
-    private final Map<Integer, RaftRequest.Outbound> awaitingResponse = new HashMap<>();
+    private final List<RequestEntry> sendQueue = new ArrayList<>();
+    private final Map<Integer, CompletableFuture<RaftResponse.Inbound>> awaitingResponse = new HashMap<>();
 
     public MockNetworkChannel(AtomicInteger correlationIdCounter) {
         this.correlationIdCounter = correlationIdCounter;
@@ -48,26 +49,33 @@ public int newCorrelationId() {
     }
 
     @Override
-    public void send(RaftRequest.Outbound request) {
-        sendQueue.add(request);
+    public CompletionStage<RaftResponse.Inbound> send(RaftRequest.Outbound request) {
+        var future = new CompletableFuture<RaftResponse.Inbound>();
+        sendQueue.add(new RequestEntry(request, future));
+        return future;
     }
 
     @Override
     public ListenerName listenerName() {
         return LISTENER_NAME;
     }
 
+    @Override
+    public void close() { }
+
     public List<RaftRequest.Outbound> drainSendQueue() {
         return drainSentRequests(Optional.empty());
     }
 
     public List<RaftRequest.Outbound> drainSentRequests(Optional<ApiKeys> apiKeyFilter) {
-        List<RaftRequest.Outbound> requests = new ArrayList<>();
-        Iterator<RaftRequest.Outbound> iterator = sendQueue.iterator();
+        var requests = new ArrayList<RaftRequest.Outbound>();
+        var iterator = sendQueue.iterator();
         while (iterator.hasNext()) {
-            RaftRequest.Outbound request = iterator.next();
+            var requestEntry = iterator.next();
+            var request = requestEntry.request();
+            var future = requestEntry.future();
             if (apiKeyFilter.isEmpty() || request.data().apiKey() == apiKeyFilter.get().id) {
-                awaitingResponse.put(request.correlationId(), request);
+                awaitingResponse.put(request.correlationId(), future);
                 requests.add(request);
                 iterator.remove();
             }
@@ -80,10 +88,15 @@ public boolean hasSentRequests() {
     }
 
     public void mockReceive(RaftResponse.Inbound response) {
-        RaftRequest.Outbound request = awaitingResponse.get(response.correlationId());
-        if (request == null) {
+        var future = awaitingResponse.get(response.correlationId());
+        if (future == null) {
             throw new IllegalStateException("Received response for a request which is not being awaited");
         }
-        request.completion.complete(response);
+        future.complete(response);
     }
+
+    private record RequestEntry(
+        RaftRequest.Outbound request,
+        CompletableFuture<RaftResponse.Inbound> future
+    ) { }
 }
diff --git a/raft/src/testFixtures/java/org/apache/kafka/raft/RaftClientTestContext.java b/raft/src/testFixtures/java/org/apache/kafka/raft/RaftClientTestContext.java
--- a/raft/src/testFixtures/java/org/apache/kafka/raft/RaftClientTestContext.java
+++ b/raft/src/testFixtures/java/org/apache/kafka/raft/RaftClientTestContext.java
@@ -148,6 +148,7 @@ public final class RaftClientTestContext {
     final boolean canBecomeVoter;
 
     private final List<RaftResponse.Outbound> sentResponses = new ArrayList<>();
+    private final List<Throwable> uncaughtExceptions = new ArrayList<>();
 
     private static final int NUMBER_FETCH_TIMEOUTS_IN_UPDATE_VOTER_SET_PERIOD = 1;
 
@@ -687,13 +688,37 @@ private void expectBeginEpoch(int epoch) throws Exception {
         for (RaftRequest.Outbound request : collectBeginEpochRequests(epoch)) {
             BeginQuorumEpochResponseData beginEpochResponse = beginEpochResponse(epoch, localIdOrThrow());
             deliverResponse(request.correlationId(), request.destination(), beginEpochResponse);
-            client.poll();
+            poll();
+        }
+    }
+
+    /**
+     * Asserts that no uncaught exceptions occurred in async callbacks (e.g., CompletionStage.whenComplete).
+     * This method is automatically called by the poll() wrapper method, but can also be called directly
+     * by tests to check for async exceptions at any point.
+     *
+     * @throws AssertionError if any uncaught exceptions were captured
+     */
+    public void assertNoAsyncExceptions() {
+        if (!uncaughtExceptions.isEmpty()) {
+            Throwable first = uncaughtExceptions.get(0);
+            uncaughtExceptions.clear();
+            throw new AssertionError("Uncaught exception in async callback", first);
         }
     }
 
+    /**
+     * Poll for new events and check for any uncaught exceptions in async callbacks.
+     * This is a wrapper around client.poll() that also calls assertNoAsyncExceptions().
+     */
+    public void poll() {
+        client.poll();
+        assertNoAsyncExceptions();
+    }
+
     public void pollUntil(TestCondition condition) throws InterruptedException {
         TestUtils.waitForCondition(() -> {
-            client.poll();
+            poll();
             return condition.conditionMet();
         }, 5000, "Condition failed to be satisfied before timeout");
     }
@@ -968,14 +993,13 @@ void deliverRequest(ApiMessage request, short version) {
             versionedRequest,
             time.milliseconds()
         );
-        inboundRequest.completion.whenComplete((response, exception) -> {
+        client.handle(inboundRequest).whenComplete((response, exception) -> {
             if (exception != null) {
-                throw new RuntimeException(exception);
+                uncaughtExceptions.add(exception);
             } else {
                 sentResponses.add(response);
             }
         });
-        client.handle(inboundRequest);
     }
 
     void deliverResponse(int correlationId, Node source, ApiMessage response) {
@@ -989,7 +1013,7 @@ void deliverResponse(int correlationId, Node source, ApiMessage response) {
      * This is used to expire the update voter set timer without also expiring the fetch timer,
      * which is needed for add, remove, and update voter tests.
      * For voters and observers, polling after exiting this method expires the update voter set timer.
-     * @param epoch - the current epoch 
+     * @param epoch - the current epoch
      * @param leaderId - the leader id
      * @param expireUpdateVoterSetTimer - if true, advance time again to expire this timer
      */
OMNIGRIL_EMBEDDED_TEST_PATCH_EOF
# Restore every path the test patch touches (both sides of any rename) to the base
# commit, so the graded tests cannot be influenced by what the candidate patch did.
for f in raft/src/test/java/org/apache/kafka/raft/KafkaNetworkChannelTest.java raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientAutoJoinTest.java raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientFetchTest.java raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientPreVoteTest.java raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientReconfigTest.java raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientSnapshotTest.java raft/src/test/java/org/apache/kafka/raft/KafkaRaftClientTest.java raft/src/test/java/org/apache/kafka/raft/RaftEventSimulationTest.java raft/src/test/java/org/apache/kafka/raft/internals/BlockingMessageQueueTest.java raft/src/test/java/org/apache/kafka/raft/internals/ChangeVoterHandlerStateTest.java raft/src/test/java/org/apache/kafka/raft/internals/ThresholdPurgatoryTest.java raft/src/testFixtures/java/org/apache/kafka/raft/MockMessageQueue.java raft/src/testFixtures/java/org/apache/kafka/raft/MockNetworkChannel.java raft/src/testFixtures/java/org/apache/kafka/raft/RaftClientTestContext.java; do
  if git cat-file -e e835bc4e3eadde40d5423bccae0054dbb199f4a8:"$f" 2>/dev/null; then
    git checkout e835bc4e3eadde40d5423bccae0054dbb199f4a8 -- "$f"
  else
    rm -f "$f"
  fi
done

if ! git apply -p1 -v /tmp/test.patch; then
    if ! patch --batch --fuzz=5 -p1 -i /tmp/test.patch; then
        echo "TEST_PATCH_APPLY_FAILED"
        echo "OMNIGRIL_EXIT_CODE=1"
        exit 1
    fi
fi

# Pre-test commands
./gradlew --no-daemon -PmaxParallelForks=2 raft:testClasses

# Run target tests
set +e
./gradlew --no-daemon -PmaxParallelForks=2 raft:test --tests org.apache.kafka.raft.KafkaNetworkChannelTest --tests org.apache.kafka.raft.KafkaRaftClientAutoJoinTest --tests org.apache.kafka.raft.KafkaRaftClientFetchTest
exit_code=$?
set -e

# Mandatory exit protocol
echo "OMNIGRIL_EXIT_CODE=${exit_code}"
exit $exit_code
