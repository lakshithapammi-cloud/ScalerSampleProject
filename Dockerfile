FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

WORKDIR /app

# PostgreSQL client library (psycopg) for the v2 image.
COPY devops-task-board/requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt && rm /tmp/requirements.txt

# Fixed numeric UID so Kubernetes runAsNonRoot can verify the image
# does not run as root.
RUN groupadd --system --gid 10001 appgroup && \
    useradd --system --uid 10001 --gid appgroup appuser

COPY --chown=appuser:appgroup devops-task-board/ /app/

# Numeric UID (matches appuser above) so Kubernetes runAsNonRoot can
# verify the image does not run as root.
USER 10001

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD ["python", "-c", "import urllib.request,sys;sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8080/healthcheck', timeout=2).status == 200 else 1)"]

CMD ["python", "app.py"]
