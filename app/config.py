from functools import lru_cache

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    app_name: str = "Enterprise Cloud Platform API"
    app_version: str = "1.0.0"
    aws_region: str = "us-east-1"
    aws_endpoint_url: str = "http://localhost:4566"
    artifacts_bucket: str = "enterprise-platform-artifacts"
    metadata_table: str = "enterprise-platform-metadata"
    events_queue: str = "enterprise-platform-events"


@lru_cache
def get_settings() -> Settings:
    return Settings()
