FROM dart:3.11 AS build
WORKDIR /app

COPY packages/ooma_client /app/packages/ooma_client
COPY packages/diallad_server/pubspec.* /app/packages/diallad_server/
WORKDIR /app/packages/diallad_server
RUN dart pub get

COPY packages/diallad_server /app/packages/diallad_server
RUN dart compile exe bin/diallad_server.dart -o /app/diallad_server

FROM debian:bookworm-slim
LABEL io.modelcontextprotocol.server.name="io.github.grimmdev/diallad"
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --create-home --uid 10001 diallad \
    && mkdir -p /data && chown diallad:diallad /data
USER diallad
COPY --from=build /app/diallad_server /usr/local/bin/diallad_server

VOLUME ["/data"]
ENV DIALLAD_HOST=0.0.0.0
ENV DIALLAD_PORT=8080
ENV DIALLAD_DATA_DIR=/data
ENV DIALLAD_ADMIN_USER=admin
ENV DIALLAD_ADMIN_PASSWORD=diallad
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/diallad_server"]
