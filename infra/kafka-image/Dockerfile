# Upstream apache/kafka with its Temurin 21 JRE replaced by a Temurin 25 that
# negotiates X25519MLKEM768. build.sh passes the pins from source.env; see
# README.md.
ARG KAFKA_IMAGE
ARG JRE_IMAGE

FROM ${JRE_IMAGE} AS jre

FROM ${KAFKA_IMAGE}
ARG JAVA_VERSION
USER root
RUN rm -rf /opt/java/openjdk
COPY --from=jre /opt/java/openjdk /opt/java/openjdk
COPY --from=jre /__cacert_entrypoint.sh /__cacert_entrypoint.sh
ENV JAVA_VERSION=${JAVA_VERSION}
USER appuser
RUN java --version
