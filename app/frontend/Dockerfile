FROM nginxinc/nginx-unprivileged:1.31-alpine

ARG APP_VERSION=dev

# Pick up Alpine security fixes released after the base image was built
# (the Trivy gate fails on fixable CRITICAL vulnerabilities)
USER root
# hadolint ignore=DL3018
RUN apk upgrade --no-cache

# Read by the envsubst step of the nginx entrypoint (see default.conf.template)
ENV APP_VERSION=${APP_VERSION} \
    BACKEND_URL=http://backend:8000 \
    DNS_RESOLVER=127.0.0.11 \
    NODE_NAME=local

LABEL org.opencontainers.image.title="campus-portal-frontend" \
      org.opencontainers.image.version="${APP_VERSION}"

COPY nginx/default.conf.template /etc/nginx/templates/default.conf.template
COPY html/ /usr/share/nginx/html/

# Runs as the image's unprivileged user (UID 101) on port 8080
USER 101
EXPOSE 8080
