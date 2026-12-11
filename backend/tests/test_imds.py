import httpx
from unittest.mock import MagicMock, patch

from app.imds import get_node_metadata
from app.models import NodeMetadata


def test_get_node_metadata_reads_imdsv2_when_available() -> None:
    token_response = MagicMock(status_code=200, text="token-xyz")
    id_response = MagicMock(status_code=200, text="i-0abc123456789def0")
    az_response = MagicMock(status_code=200, text="ap-southeast-2a")
    ip_response = MagicMock(status_code=200, text="172.31.10.25")

    client = MagicMock()
    client.__enter__.return_value = client
    client.put.return_value = token_response
    client.get.side_effect = [id_response, az_response, ip_response]

    with patch("app.imds.httpx.Client", return_value=client):
        metadata = get_node_metadata(timeout=0.5)

    assert metadata == NodeMetadata(
        instance_id="i-0abc123456789def0",
        az="ap-southeast-2a",
        local_ipv4="172.31.10.25",
    )
    client.put.assert_called_once()
    assert client.get.call_count == 3


def test_get_node_metadata_falls_back_cleanly_outside_aws() -> None:
    client = MagicMock()
    client.__enter__.return_value = client
    client.put.side_effect = httpx.ConnectTimeout("timeout")

    with (
        patch("app.imds.httpx.Client", return_value=client),
        patch("app.imds.socket.gethostname", return_value="local-dev-host"),
    ):
        metadata = get_node_metadata(timeout=0.1)

    assert metadata.instance_id == "local-dev-host"
    assert metadata.az == "local-dev-az"
    assert metadata.local_ipv4 == "127.0.0.1"


def test_get_node_metadata_falls_back_on_non_200_token() -> None:
    client = MagicMock()
    client.__enter__.return_value = client
    client.put.return_value = MagicMock(status_code=403, text="forbidden")

    with (
        patch("app.imds.httpx.Client", return_value=client),
        patch("app.imds.socket.gethostname", return_value="fallback-node"),
    ):
        metadata = get_node_metadata(timeout=0.1)

    assert metadata.instance_id == "fallback-node"
    assert metadata.az == "local-dev-az"
