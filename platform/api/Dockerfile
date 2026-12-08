# syntax=docker/dockerfile:1.7

FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1
ENV PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app

RUN groupadd --system app && \
    useradd --system --gid app app

COPY requirements.txt .

# Cache downloaded wheels between builds and fail quickly when the package
# index is unreachable instead of spending many minutes retrying.
RUN --mount=type=cache,target=/root/.cache/pip \
    pip install \
        --no-input \
        --retries 2 \
        --timeout 30 \
        -r requirements.txt

COPY app/ ./app/

RUN chown -R app:app /app

USER app

EXPOSE 8000

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
