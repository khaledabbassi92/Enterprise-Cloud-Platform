# syntax=docker/dockerfile:1.7

FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1
ENV PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app

RUN groupadd --system app && \
    useradd --system --gid app app

COPY requirements.txt .

# Keep wheels cached between builds and fail promptly if the package index
# cannot be reached. The Linux build uses host networking to avoid Docker
# bridge DNS/routing problems on local Debian installations.
RUN --mount=type=cache,target=/root/.cache/pip \
    pip install \
        --no-input \
        --retries 1 \
        --timeout 15 \
        -r requirements.txt

COPY app/ ./app/

RUN chown -R app:app /app

USER app

EXPOSE 8000

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
