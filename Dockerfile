FROM node:24-trixie AS frontend-builder

# ECR scans all image layers; refresh OS packages in the Node build stage too.
RUN set -eux; \
  printf 'deb http://deb.debian.org/debian-security trixie-security main\n' \
    > /etc/apt/sources.list.d/trixie-security.list; \
  printf 'deb http://deb.debian.org/debian trixie-updates main\n' \
    > /etc/apt/sources.list.d/trixie-updates.list; \
  apt-get update && \
  DEBIAN_FRONTEND=noninteractive apt-get -y -t trixie-security upgrade && \
  DEBIAN_FRONTEND=noninteractive apt-get -y -t trixie-updates upgrade && \
  DEBIAN_FRONTEND=noninteractive apt-get -y upgrade && \
  printf 'deb http://deb.debian.org/debian sid main\n' > /etc/apt/sources.list.d/sid.list && \
  printf 'Package: *\nPin: release a=sid\nPin-Priority: 100\n\nPackage: zlib1g\nPin: release a=sid\nPin-Priority: 1001\n' \
    > /etc/apt/preferences.d/sid-zlib.pref && \
  apt-get update && \
  DEBIAN_FRONTEND=noninteractive apt-get -y -t sid install zlib1g && \
  DEBIAN_FRONTEND=noninteractive apt-get -y install --only-upgrade gzip libpcre2-8-0 && \
  apt-get clean && rm -rf /var/lib/apt/lists/*

RUN npm install --global pnpm@10.30.3

# Controls whether to build the frontend assets
ARG skip_frontend_build

ENV CYPRESS_INSTALL_BINARY=0
ENV PUPPETEER_SKIP_CHROMIUM_DOWNLOAD=1

RUN useradd -m -d /frontend redash
USER redash

WORKDIR /frontend
COPY --chown=redash package.json pnpm-lock.yaml pnpm-workspace.yaml .npmrc /frontend/
COPY --chown=redash patches /frontend/patches
COPY --chown=redash viz-lib /frontend/viz-lib
COPY --chown=redash scripts /frontend/scripts

# Controls whether to instrument code for coverage information
ARG code_coverage
ENV BABEL_ENV=${code_coverage:+test}

# Use BuildKit cache mount for pnpm store to speed rebuilds
RUN --mount=type=cache,id=pnpm-store,target=/frontend/.cache/pnpm,uid=1001,gid=1001 \
  pnpm config set store-dir /frontend/.cache/pnpm && \
  if [ "x$skip_frontend_build" = "x" ] ; then pnpm install --frozen-lockfile; fi

COPY --chown=redash client /frontend/client
COPY --chown=redash webpack.config.js /frontend/

# Use the same cache mount for the build step
RUN --mount=type=cache,id=pnpm-store,target=/frontend/.cache/pnpm,uid=1001,gid=1001 <<EOF
  if [ "x$skip_frontend_build" = "x" ]; then
    pnpm run build
  else
    mkdir -p /frontend/client/dist
    touch /frontend/client/dist/multi_org.html
    touch /frontend/client/dist/index.html
  fi
EOF

FROM python:3.13-slim-trixie AS python-builder

# trixie-security / trixie-updates for stable security fixes; trixie-proposed-updates for
# in-flight fixes. CVE backports for glibc/zlib may require a pinned sid install after upgrades.
RUN set -eux; \
  printf 'deb http://deb.debian.org/debian-security trixie-security main\n' \
    > /etc/apt/sources.list.d/trixie-security.list; \
  printf 'deb http://deb.debian.org/debian trixie-updates main\n' \
    > /etc/apt/sources.list.d/trixie-updates.list; \
  printf 'deb http://deb.debian.org/debian trixie-proposed-updates main\n' \
    > /etc/apt/sources.list.d/trixie-proposed-updates.list

RUN apt-get update && \
  DEBIAN_FRONTEND=noninteractive apt-get -y -t trixie-security upgrade && \
  DEBIAN_FRONTEND=noninteractive apt-get -y -t trixie-updates upgrade && \
  DEBIAN_FRONTEND=noninteractive apt-get -y upgrade && \
  printf 'deb http://deb.debian.org/debian sid main\n' > /etc/apt/sources.list.d/sid.list && \
  printf 'Package: *\nPin: release a=sid\nPin-Priority: 100\n\nPackage: libc6 libc-bin libc-gconv-modules-extra zlib1g\nPin: release a=sid\nPin-Priority: 1001\n' \
    > /etc/apt/preferences.d/sid-glibc.pref && \
  apt-get update && \
  DEBIAN_FRONTEND=noninteractive apt-get -y -t sid install libc6 libc-bin zlib1g && \
  DEBIAN_FRONTEND=noninteractive apt-get -y install --only-upgrade gzip libpcre2-8-0 && \
  apt-get install -y --no-install-recommends \
  pkg-config \
  curl \
  gnupg \
  build-essential \
  git-core \
  libffi-dev \
  libpq-dev \
  libssl-dev \
  unzip && \
  apt-get clean && \
  rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY --from=ghcr.io/astral-sh/uv:0.11.15 /uv /usr/local/bin/uv

ENV UV_PROJECT_ENVIRONMENT=/usr/local
ENV UV_COMPILE_BYTECODE=1
ENV UV_LINK_MODE=copy

COPY pyproject.toml uv.lock ./

ARG UV_OPTIONS="--frozen --no-install-project --no-default-groups"
# Slim Athena-only image: install_groups="main,athena"
ARG install_groups="main,athena"
# Set to 1 for TeamForm ECR Athena images; CI passes athena_only_image=0
ARG athena_only_image=1
ARG TARGETPLATFORM
ARG databricks_odbc_driver_url=https://databricks-bi-artifacts.s3.us-east-2.amazonaws.com/simbaspark-drivers/odbc/2.6.26/SimbaSparkODBC-2.6.26.1045-Debian-64bit.zip

RUN --mount=type=cache,target=/root/.cache/uv <<EOF
  set -eux
  if echo ",${install_groups}," | grep -q ',all_ds,'; then
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      libkrb5-dev \
      default-libmysqlclient-dev \
      freetds-dev \
      unixodbc-dev \
      g++ \
      libsasl2-dev \
      libsasl2-modules-gssapi-mit
    apt-get clean
    rm -rf /var/lib/apt/lists/*
    if [ "$TARGETPLATFORM" = "linux/amd64" ]; then
      curl -fsSL \
        https://packages.microsoft.com/keys/microsoft.asc \
        https://packages.microsoft.com/keys/microsoft-2025.asc \
        | gpg --dearmor -o /usr/share/keyrings/microsoft-prod.gpg
      curl -fsSL https://packages.microsoft.com/config/debian/13/prod.list \
        > /etc/apt/sources.list.d/mssql-release.list
      apt-get update
      ACCEPT_EULA=Y DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends msodbcsql18
      apt-get clean
      rm -rf /var/lib/apt/lists/*
      curl "$databricks_odbc_driver_url" --location --output /tmp/simba_odbc.zip
      chmod 600 /tmp/simba_odbc.zip
      unzip /tmp/simba_odbc.zip -d /tmp/simba
      dpkg -i /tmp/simba/*.deb
      printf "[Simba]\nDriver = /opt/simba/spark/lib/64/libsparkodbc_sb64.so" >> /etc/odbcinst.ini
      rm -rf /tmp/simba_odbc.zip /tmp/simba
    fi
  fi
  group_flags=""
  for group in $(echo "$install_groups" | tr ',' ' '); do
    if [ "$group" != "main" ]; then
      group_flags="$group_flags --group $group"
    fi
  done
  uv sync $UV_OPTIONS $group_flags
EOF

# Ensure COPY sources exist when install_groups omits all_ds (e.g. Cypress compose).
RUN mkdir -p /opt/microsoft /opt/simba && touch /etc/odbcinst.ini

FROM python:3.13-slim-trixie

EXPOSE 5000

RUN useradd --create-home redash

RUN set -eux; \
  printf 'deb http://deb.debian.org/debian-security trixie-security main\n' \
    > /etc/apt/sources.list.d/trixie-security.list; \
  printf 'deb http://deb.debian.org/debian trixie-updates main\n' \
    > /etc/apt/sources.list.d/trixie-updates.list; \
  printf 'deb http://deb.debian.org/debian trixie-proposed-updates main\n' \
    > /etc/apt/sources.list.d/trixie-proposed-updates.list

# Runtime OS packages only (build tools stay in python-builder).
ARG install_groups=main,athena
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked <<EOF
  set -eux
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get -y -t trixie-security upgrade
  DEBIAN_FRONTEND=noninteractive apt-get -y -t trixie-updates upgrade
  DEBIAN_FRONTEND=noninteractive apt-get -y upgrade
  printf 'deb http://deb.debian.org/debian sid main\n' > /etc/apt/sources.list.d/sid.list
  printf 'Package: *\nPin: release a=sid\nPin-Priority: 100\n\nPackage: libc6 libc-bin libc-gconv-modules-extra zlib1g\nPin: release a=sid\nPin-Priority: 1001\n' \
    > /etc/apt/preferences.d/sid-glibc.pref
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get -y -t sid install libc6 libc-bin zlib1g
  DEBIAN_FRONTEND=noninteractive apt-get -y install --only-upgrade gzip libpcre2-8-0
  # psycopg2-binary bundles its own libpq/krb5, so Athena-only images need neither from Debian
  # (krb5 1.21.3 has no trixie fix for CVE-2026-137717/144713/144714/144715).
  runtime_pkgs="xmlsec1"
  security_pkgs="libbrotli1 zlib1g libc6 libc-bin sudo libnghttp2-14 libzstd1"
  if echo ",${install_groups}," | grep -q ',all_ds,'; then
    runtime_pkgs="${runtime_pkgs} libpq5 libmariadb3 libsybdb5 freetds-common unixodbc libodbc2 libodbcinst2 libsasl2-2 libsasl2-modules-gssapi-mit"
    security_pkgs="${security_pkgs} libkrb5-3 libgssapi-krb5-2 libk5crypto3 libkrb5support0 libcom-err2"
  fi
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ${runtime_pkgs}
  # trixie-security point releases (glibc, krb5, sudo/deb13u8+ for DSA-6727, nghttp2, zlib, brotli, zstd, …).
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends -t trixie-security ${security_pkgs}
  # Athena-only ECR images are immutable (no in-container apt); drop perl for CVE surface.
  if ! echo ",${install_groups}," | grep -q ',all_ds,'; then
    DEBIAN_FRONTEND=noninteractive apt-get remove -y --allow-remove-essential --purge \
      perl-base libncursesw6 ncurses-bin ncurses-base
    apt-get autoremove -y
  fi
  apt-get clean
  rm -rf /var/lib/apt/lists/*
EOF

WORKDIR /app

COPY --from=python-builder /usr/local /usr/local
COPY --from=python-builder /etc/odbcinst.ini /etc/odbcinst.ini
COPY --from=python-builder /opt/microsoft /opt/microsoft
COPY --from=python-builder /opt/simba /opt/simba

ARG athena_only_image=1

COPY --chown=redash . /app
COPY --from=frontend-builder --chown=redash /frontend/client/dist /app/client/dist
# Frontend lockfiles are build-only; drop them so Inspector does not flag devDependency CVEs.
RUN rm -f \
  /app/package.json \
  /app/pnpm-lock.yaml \
  /app/pnpm-workspace.yaml \
  /app/.npmrc \
  /app/viz-lib/package.json
RUN if [ "$athena_only_image" = "1" ] || [ "$athena_only_image" = "true" ]; then \
  printf '%s\n' 'export REDASH_ENABLED_QUERY_RUNNERS=redash.query_runner.athena,redash.query_runner.query_results' \
    > /app/.athena_only_query_runners; \
  fi
RUN chown redash /app
USER redash

ENTRYPOINT ["/app/bin/docker-entrypoint"]
CMD ["server"]