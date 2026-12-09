# Fills the dependency caches that this instance's offline evaluation needs.
#
# `:raft:checkstyleMain` resolves the `com.gradleup.shadow` plugin and `checkstyle` from Maven, which
# a `--network none` evaluation cannot reach, so the reference patch failed on an otherwise valid
# image. warmup.sh runs the instance's own eval script once at build time with the empty patch and
# network on, then removes everything that run created -- under /testbed and under /tmp, where the
# eval script writes the hidden test patch.
#
# BASE is the instance's image before this step. The published
# key4127/refactor-dockerhub:v2-apache__kafka-22505 already contains it; this directory records how
# it was made.
ARG BASE
FROM ${BASE}

ENV http_proxy="" https_proxy="" HTTP_PROXY="" HTTPS_PROXY="" no_proxy="" NO_PROXY="" all_proxy="" ALL_PROXY=""
WORKDIR /testbed
RUN mkdir -p /logs

COPY warmup_eval.sh /tmp/warmup_eval.sh
COPY warmup.sh /tmp/warmup.sh
RUN bash /tmp/warmup.sh && rm -f /tmp/warmup.sh /tmp/warmup_eval.sh
