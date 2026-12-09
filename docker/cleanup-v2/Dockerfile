ARG BASE
FROM ${BASE}
ARG WIPE_BUILD=0
COPY cleanup.sh /tmp/.cleanup.sh
RUN bash /tmp/.cleanup.sh "$WIPE_BUILD" && rm -f /tmp/.cleanup.sh
