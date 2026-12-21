FROM python:3.12-slim

ARG APP_VERSION=dev
ARG GIT_COMMIT=local

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    APP_VERSION=${APP_VERSION} \
    GIT_COMMIT=${GIT_COMMIT}

LABEL org.opencontainers.image.title="campus-portal-backend" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${GIT_COMMIT}"

WORKDIR /app

# Dependencies first: code changes do not invalidate this layer
COPY requirements.txt .
RUN pip install -r requirements.txt

COPY portal/ portal/
COPY wsgi.py gunicorn.conf.py ./

# Numeric UID so Kubernetes can verify runAsNonRoot
RUN useradd --system --uid 10001 --no-create-home portal
USER 10001

EXPOSE 8000
CMD ["gunicorn", "-c", "gunicorn.conf.py", "wsgi:app"]
