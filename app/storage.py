"""Object storage for attachments: local directory, Amazon S3 or Google Cloud Storage.

Credentials are never read here: boto3 and google-cloud-storage use their
default chains (instance role / service account / env), which is what the
project requires. boto3 also honours AWS_ENDPOINT_URL (moto, MinIO...).
"""

from pathlib import Path
from threading import Lock
from time import monotonic


class LocalStorage:
    def __init__(self, directory: str):
        self.root = Path(directory)
        self.root.mkdir(parents=True, exist_ok=True)

    def put(self, key: str, data: bytes, content_type: str) -> None:
        path = self.root / key
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)

    def get(self, key: str) -> bytes:
        return (self.root / key).read_bytes()

    def check(self) -> bool:
        return self.root.is_dir()


class S3Storage:
    def __init__(self, bucket: str):
        import boto3
        from botocore.config import Config

        self.bucket = bucket
        self.client = boto3.client("s3")
        self.health_client = boto3.client(
            "s3",
            config=Config(
                connect_timeout=1,
                read_timeout=2,
                retries={"total_max_attempts": 1},
            ),
        )
        self._health_checked_at = 0.0
        self._health_result = False
        self._health_lock = Lock()

    def put(self, key: str, data: bytes, content_type: str) -> None:
        self.client.put_object(Bucket=self.bucket, Key=key, Body=data, ContentType=content_type)

    def get(self, key: str) -> bytes:
        return self.client.get_object(Bucket=self.bucket, Key=key)["Body"].read()

    def presigned_get_url(self, key: str, expires_in: int = 300) -> str:
        if not 1 <= expires_in <= 3600:
            raise ValueError("expires_in must be between 1 and 3600 seconds")
        return self.client.generate_presigned_url(
            "get_object",
            Params={"Bucket": self.bucket, "Key": key},
            ExpiresIn=expires_in,
        )

    def check(self) -> bool:
        now = monotonic()
        cache_ttl = 60 if self._health_result else 5
        if self._health_checked_at and now - self._health_checked_at < cache_ttl:
            return self._health_result

        # ALB and Kubernetes can probe simultaneously. Only one caller should
        # make the network request; the others return the last known state
        # instead of queuing behind a slow S3 request.
        if not self._health_lock.acquire(blocking=False):
            return self._health_result
        try:
            now = monotonic()
            if self._health_checked_at and now - self._health_checked_at < cache_ttl:
                return self._health_result
            try:
                self.health_client.get_bucket_location(Bucket=self.bucket)
                self._health_result = True
            except Exception:
                self._health_result = False
            self._health_checked_at = monotonic()
            return self._health_result
        finally:
            self._health_lock.release()


class GCSStorage:
    def __init__(self, bucket: str):
        from google.cloud import storage

        self.bucket = storage.Client().bucket(bucket)

    def put(self, key: str, data: bytes, content_type: str) -> None:
        self.bucket.blob(key).upload_from_string(data, content_type=content_type)

    def get(self, key: str) -> bytes:
        return self.bucket.blob(key).download_as_bytes()

    def check(self) -> bool:
        try:
            return self.bucket.exists()
        except Exception:
            return False


def make_storage(backend: str, bucket: str):
    return {"local": LocalStorage, "s3": S3Storage, "gcs": GCSStorage}[backend](bucket)
