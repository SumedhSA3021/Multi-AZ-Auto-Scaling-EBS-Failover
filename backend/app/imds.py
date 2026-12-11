import socket
import httpx

from app.models import NodeMetadata

IMDS_BASE_URL = "http://169.254.169.254/latest"
IMDS_TOKEN_TTL = "21600"
IMDS_TIMEOUT_SECONDS = 0.5


def _local_fallback() -> NodeMetadata:
    return NodeMetadata(
        instance_id=socket.gethostname(),
        az="local-dev-az",
        local_ipv4="127.0.0.1",
    )


def get_node_metadata(timeout: float = IMDS_TIMEOUT_SECONDS) -> NodeMetadata:
    try:
        with httpx.Client(timeout=timeout) as client:
            token_resp = client.put(
                f"{IMDS_BASE_URL}/api/token",
                headers={"X-aws-ec2-metadata-token-ttl-seconds": IMDS_TOKEN_TTL},
            )
            if token_resp.status_code != 200 or not token_resp.text:
                return _local_fallback()

            headers = {"X-aws-ec2-metadata-token": token_resp.text}
            instance_resp = client.get(
                f"{IMDS_BASE_URL}/meta-data/instance-id", headers=headers
            )
            az_resp = client.get(
                f"{IMDS_BASE_URL}/meta-data/placement/availability-zone",
                headers=headers,
            )
            ip_resp = client.get(
                f"{IMDS_BASE_URL}/meta-data/local-ipv4", headers=headers
            )

            if (
                instance_resp.status_code != 200
                or az_resp.status_code != 200
                or ip_resp.status_code != 200
            ):
                return _local_fallback()

            return NodeMetadata(
                instance_id=instance_resp.text.strip(),
                az=az_resp.text.strip(),
                local_ipv4=ip_resp.text.strip(),
            )
    except Exception:
        return _local_fallback()
