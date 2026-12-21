# Upstream apache/kafka on a Temurin 25 JRE that negotiates X25519MLKEM768.
# Upstream's Temurin 21 stays at /opt/java/openjdk-21 for the chart's no-deploy
# revert. build.sh passes the pins from source.env; see README.md.
ARG KAFKA_IMAGE
ARG JRE_IMAGE

FROM ${JRE_IMAGE} AS jre

FROM ${KAFKA_IMAGE}
ARG JAVA_VERSION
USER root
RUN mv /opt/java/openjdk /opt/java/openjdk-21
COPY --from=jre /opt/java/openjdk /opt/java/openjdk
COPY --from=jre /__cacert_entrypoint.sh /__cacert_entrypoint.sh
ENV JAVA_VERSION=${JAVA_VERSION}
USER appuser
RUN java --version && /opt/java/openjdk-21/bin/java --version
