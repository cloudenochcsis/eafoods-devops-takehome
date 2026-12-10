# Build stage: compilers and MySQL headers are needed to build mysqlclient, but not to run it
FROM python:3.13-slim AS builder
RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential pkg-config default-libmysqlclient-dev \
    && rm -rf /var/lib/apt/lists/*
RUN python -m venv /venv
COPY requirements.txt .
RUN /venv/bin/pip install --no-cache-dir -r requirements.txt

# Final stage: only the runtime MySQL client library, the venv and the code
FROM python:3.13-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends libmariadb3 \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system app
COPY --from=builder /venv /venv
ENV PATH="/venv/bin:$PATH" PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /app
COPY manage.py .
COPY config config
COPY orders orders
USER app
EXPOSE 8000
# shortcut: migrate on start is fine for one small service; move to a one-off ECS task when migrations get slow or risky
# --threads 4 lets /health answer while another request waits on the database
# --keep-alive 65 outlasts the ALB idle timeout (60s), so the ALB never reuses a connection gunicorn just closed
# --no-control-socket and --worker-tmp-dir /dev/shm keep gunicorn from writing to disk, so ECS can run the container with a read-only root filesystem
CMD ["sh", "-c", "python manage.py migrate --noinput && exec gunicorn config.wsgi --bind 0.0.0.0:8000 --threads 4 --keep-alive 65 --access-logfile - --no-control-socket --worker-tmp-dir /dev/shm"]
