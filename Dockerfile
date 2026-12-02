FROM flyway/flyway:13.13.0-alpine@sha256:ebea270d71794bf0fd2bd4d0282dd12be324d0efc0a55a81c0f654180591c124

# BoxEU connects only to PostgreSQL. Do not ship unrelated JDBC driver bundles.
RUN apk upgrade --no-cache \
    && apk add --no-cache 'busybox>=1.37.0-r32' 'musl>=1.2.6-r3' 'musl-utils>=1.2.6-r3' 'brotli-libs>=1.2.1-r0' 'zlib>=1.4-r0' 'libexpat>=2.11.0-r0' 'libfontenc>=1.1.10-r0' 'openssl>=3.5.10-r0' 'libssl3>=3.5.10-r0' 'libcrypto3>=3.5.10-r0' \
    && find /flyway/drivers -mindepth 1 -maxdepth 1 ! -name 'postgresql-*.jar' -exec rm -rf {} + \
    && find /flyway/lib/flyway -maxdepth 1 -name 'flyway-database-*.jar' \
       ! -name 'flyway-database-postgresql-*.jar' -delete \
    && rm -f /flyway/lib/flyway/flyway-mysql-*.jar /flyway/lib/flyway/flyway-sqlserver-*.jar \
       /flyway/lib/flyway/flyway-singlestore-*.jar /flyway/lib/flyway/flyway-firebird-*.jar \
       /flyway/lib/flyway/flyway-gcp-*.jar /flyway/lib/flyway/flyway-locations-s3-*.jar

COPY migrations /flyway/migrations
COPY fixtures /flyway/fixtures

ENV FLYWAY_LOCATIONS=filesystem:/flyway/migrations,filesystem:/flyway/fixtures \
    FLYWAY_CONNECT_RETRIES=30 \
    FLYWAY_CLEAN_DISABLED=true \
    FLYWAY_OUT_OF_ORDER=false \
    FLYWAY_VALIDATE_MIGRATION_NAMING=true \
    FLYWAY_ENCODING=UTF-8

USER 10001:10001
CMD ["migrate"]

# One-shot migration job; successful exit is its deployment readiness gate.
HEALTHCHECK NONE
