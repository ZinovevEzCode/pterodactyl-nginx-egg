FROM debian:bookworm-slim

LABEL org.opencontainers.image.title="ANDLINE Pterodactyl Runtime"

ARG PHP_VERSION=8.5
ARG NODE_MAJOR=24
ARG NEWT_VERSION=1.18.1
ARG PG_MAJOR=17
ARG TIMESCALE_VERSION=2.30.2

ENV DEBIAN_FRONTEND=noninteractive \
    PHP_VERSION=${PHP_VERSION} \
    NODE_MAJOR=${NODE_MAJOR} \
    PG_MAJOR=${PG_MAJOR} \
    NEWT_VERSION=${NEWT_VERSION} \
    HOME=/home/container \
    APP_DIR=/home/container/www

RUN printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d && chmod +x /usr/sbin/policy-rc.d \
    && apt-get update && apt-get install -y --no-install-recommends \
    bash ca-certificates curl git gnupg2 unzip nginx supervisor gettext-base procps tini \
    && mkdir -p /etc/apt/keyrings \
    && curl -fsSL https://packages.sury.org/php/apt.gpg | gpg --dearmor -o /etc/apt/keyrings/php-sury.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/php-sury.gpg] https://packages.sury.org/php/ bookworm main" > /etc/apt/sources.list.d/php.list \
    && curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | bash - \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
       nodejs \
       php${PHP_VERSION}-fpm php${PHP_VERSION}-cli php${PHP_VERSION}-common \
       php${PHP_VERSION}-mysql php${PHP_VERSION}-pgsql php${PHP_VERSION}-sqlite3 \
       php${PHP_VERSION}-curl php${PHP_VERSION}-mbstring php${PHP_VERSION}-xml \
       php${PHP_VERSION}-bcmath php${PHP_VERSION}-intl php${PHP_VERSION}-gd \
       php${PHP_VERSION}-zip php${PHP_VERSION}-sockets \
    && ln -sf "/usr/sbin/php-fpm${PHP_VERSION}" /usr/local/bin/php-fpm-runtime \
    && curl -fsSL https://getcomposer.org/installer -o /tmp/composer-setup.php \
    && php /tmp/composer-setup.php --quiet --install-dir=/usr/local/bin --filename=composer \
    && rm -f /tmp/composer-setup.php \
    && rm -rf /var/lib/apt/lists/*

# The loader ships timescaledb.control. Its default must match the installed SQL files.
RUN mkdir -p /etc/postgresql-common /etc/apt/keyrings \
    && echo 'create_main_cluster = false' > /etc/postgresql-common/createcluster.conf \
    && curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc | gpg --dearmor -o /etc/apt/keyrings/postgresql.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/postgresql.gpg] https://apt.postgresql.org/pub/repos/apt bookworm-pgdg main" > /etc/apt/sources.list.d/postgresql.list \
    && curl -fsSL https://packagecloud.io/timescale/timescaledb/gpgkey | gpg --dearmor -o /etc/apt/keyrings/timescaledb.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/timescaledb.gpg] https://packagecloud.io/timescale/timescaledb/debian/ bookworm main" > /etc/apt/sources.list.d/timescaledb.list \
    && apt-get update \
    && ts_package="timescaledb-2-${TIMESCALE_VERSION}-postgresql-${PG_MAJOR}" \
    && ts_release="$(apt-cache show "$ts_package" | awk '/^Version: / {print $2; exit}')" \
    && test -n "$ts_release" \
    && apt-get install -y --no-install-recommends \
       postgresql-${PG_MAJOR} \
       postgresql-client-${PG_MAJOR} \
       "timescaledb-2-loader-postgresql-${PG_MAJOR}=${ts_release}" \
       "${ts_package}=${ts_release}" \
    && grep -Fx "default_version = '${TIMESCALE_VERSION}'" "/usr/share/postgresql/${PG_MAJOR}/extension/timescaledb.control" \
    && rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) asset="newt_linux_amd64"; checksum="26deaf4478375b1f7380c4b8be18c8266ab4c476c6d5715972d629a512915832" ;; \
      arm64) asset="newt_linux_arm64"; checksum="4def626ea3a7c25591e00855c32f5456295a871590571958d28ce470831d9952" ;; \
      *) echo "Unsupported architecture for Newt: $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://github.com/fosrl/newt/releases/download/${NEWT_VERSION}/$asset" -o /usr/local/bin/newt; \
    echo "$checksum  /usr/local/bin/newt" | sha256sum -c -; \
    chmod +x /usr/local/bin/newt

RUN useradd -m -d /home/container -s /bin/bash container \
    && mkdir -p /home/container/www /home/container/logs/nginx /home/container/logs/php /home/container/logs/node \
       /home/container/logs/laravel /home/container/logs/build /home/container/logs/newt \
       /home/container/runtime/nginx /home/container/runtime/newt \
       /home/container/tmp/nginx/client_temp /home/container/tmp/nginx/proxy_temp \
       /home/container/tmp/nginx/fastcgi_temp \
    && chown -R container:container /home/container

# CPU inference runs without network access after the image is built.
ARG E5_SOURCE=https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/onnx
RUN apt-get update && apt-get install -y --no-install-recommends python3-venv libgomp1 \
    && rm -rf /var/lib/apt/lists/* \
    && python3 -m venv /opt/andline/e5 \
    && /opt/andline/e5/bin/pip install --no-cache-dir onnxruntime==1.22.1 tokenizers==0.21.4 numpy==2.2.6 \
    && mkdir -p /opt/andline/e5/model \
    && curl --retry 3 -fsSL "$E5_SOURCE/model.onnx" -o /opt/andline/e5/model/model.onnx \
    && curl --retry 3 -fsSL "$E5_SOURCE/tokenizer.json" -o /opt/andline/e5/model/tokenizer.json \
    && cd /opt/andline/e5/model \
    && echo "ca456c06b3a9505ddfd9131408916dd79290368331e7d76bb621f1cba6bc8665  model.onnx" | sha256sum -c - \
    && echo "0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39  tokenizer.json" | sha256sum -c -

COPY --chmod=644 scripts/rule-search.py /opt/andline/e5/search.py

COPY nginx/nginx.conf /opt/andline/nginx/nginx.conf
COPY nginx/conf.d/andline.conf.template /opt/andline/nginx/andline.conf.template
COPY php/php-fpm.conf /opt/andline/php/php-fpm.conf
COPY php/pool.d/www.conf /opt/andline/php/pool.d/www.conf
COPY php/php.ini /opt/andline/php/php.ini
COPY supervisor/supervisord.conf /opt/andline/supervisor/supervisord.conf
COPY scripts/deploy.sh /usr/local/bin/andline-deploy
COPY scripts/maintain-storage.sh /usr/local/bin/andline-maintain-storage
COPY scripts/disk-usage.sh /usr/local/bin/andline-disk-usage
COPY scripts/run-rule-search.sh /usr/local/bin/andline-rule-search
COPY scripts/start.sh /usr/local/bin/andline-start
COPY scripts/run-timescaledb.sh /usr/local/bin/andline-timescaledb
COPY scripts/run-websocket.sh /usr/local/bin/andline-websocket
COPY scripts/run-queue.sh /usr/local/bin/andline-queue
COPY scripts/run-plugin-release-queue.sh /usr/local/bin/andline-plugin-release-queue
COPY scripts/run-scheduler.sh /usr/local/bin/andline-scheduler
COPY scripts/run-newt.sh /usr/local/bin/andline-newt
COPY entrypoint.sh /entrypoint.sh

RUN chmod +x /entrypoint.sh /usr/local/bin/andline-* \
    && ln -sf /opt/andline/php/php.ini "/etc/php/${PHP_VERSION}/cli/conf.d/99-andline.ini" \
    && ln -sf /opt/andline/php/php.ini "/etc/php/${PHP_VERSION}/fpm/conf.d/99-andline.ini"

WORKDIR /home/container
USER container
STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/bin/tini","--"]
CMD ["/entrypoint.sh"]
