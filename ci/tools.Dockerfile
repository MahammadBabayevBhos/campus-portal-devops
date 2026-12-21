# Small image for the lint/deploy/verify jobs: kubectl, kubeconform, envsubst, jq, curl.
# Binaries are checksum-verified at build time.
FROM alpine:3.22

ARG KUBECTL_VERSION=v1.37.4
ARG KUBECONFORM_VERSION=v0.7.0

# hadolint ignore=DL3018
RUN apk add --no-cache bash curl jq gettext ca-certificates coreutils

SHELL ["/bin/bash", "-o", "pipefail", "-c"]
RUN curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
 && echo "$(curl -fsSL "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl.sha256")  /usr/local/bin/kubectl" | sha256sum -c - \
 && chmod 0755 /usr/local/bin/kubectl \
 && curl -fsSLo /tmp/kubeconform.tgz "https://github.com/yannh/kubeconform/releases/download/${KUBECONFORM_VERSION}/kubeconform-linux-amd64.tar.gz" \
 && curl -fsSL "https://github.com/yannh/kubeconform/releases/download/${KUBECONFORM_VERSION}/CHECKSUMS" | grep ' kubeconform-linux-amd64.tar.gz$' | sed 's#  .*#  /tmp/kubeconform.tgz#' | sha256sum -c - \
 && tar -xzf /tmp/kubeconform.tgz -C /usr/local/bin kubeconform \
 && rm /tmp/kubeconform.tgz

RUN adduser -D -u 10002 ci
USER 10002
