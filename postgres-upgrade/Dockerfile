# Postgres 16 to match the server. Pinned by digest, so a rebuild gives the same base: update both together.
FROM postgres:16-bookworm@sha256:cd0e9518bda5f2ea667ff84d22795d089720c883f288e215d97ce57437e8ef37

ARG SOURCE
ARG COMMIT_HASH
ARG COMMIT_ID
ARG BUILD_TIME
LABEL source=${SOURCE}
LABEL commit_hash=${COMMIT_HASH}
LABEL commit_id=${COMMIT_ID}
LABEL build_time=${BUILD_TIME}

ARG container_user=mosip
ARG container_user_group=mosip
ARG container_user_uid=1001
ARG container_user_gid=1001

# Install packages and create user in a single layer to minimize image size
RUN apt-get update \
  && apt-get install -y --no-install-recommends git ca-certificates \
  && apt-get clean \
  && rm -rf /var/lib/apt/lists/* \
  && groupadd -g ${container_user_gid} ${container_user_group} \
  && useradd -u ${container_user_uid} -g ${container_user_group} -s /bin/sh -m ${container_user}

WORKDIR /home/${container_user}/repos/

# Runtime environment variables (overridden at deploy time via ConfigMap / secrets)
ENV GIT_REPO_URL=
ENV GIT_BRANCH=
ENV DB_SCRIPTS_DIR=
ENV UPGRADE_CSV=
ENV DB_SERVERIP=
ENV DB_PORT=5432
ENV DEFAULT_DB_NAME=postgres
ENV SU_USER=postgres
ENV SU_USER_PWD=
ENV DB_UNAME=
# Service repos disagree on this name, so both are supported
ENV DB_USER_PWD=
ENV DBUSER_PWD=
ENV PRIMARY_LANGUAGE_CODE=eng

COPY postgres-upgrade.sh ./

# Change permissions of file inside working dir
RUN chown -R ${container_user_uid}:${container_user_gid} /home/${container_user}/repos/

# Run as non-root user
USER ${container_user_uid}:${container_user_gid}

ENTRYPOINT ["./postgres-upgrade.sh"]

