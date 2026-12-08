"""Shared by galaxy-get, galaxy-put and galaxy-run: keep requests on GALAXY_URL.

Galaxy sometimes answers with a full address of its own for the next request:
the redirect of a dataset download (always, from Galaxy 26.2) and the upload
address of a resumable upload. Behind a proxy that ends TLS for it (Terra),
Galaxy is told that every request arrived over HTTPS, so for a session that
reaches it inside the cluster at http://galaxy-nginx:8000 those addresses come
back as https://galaxy-nginx:8000 and the next request fails in the TLS
handshake ("wrong version number"). pin() sends such a request to the address
in GALAXY_URL instead.
"""

from urllib.parse import urlsplit, urlunsplit

import requests

try:
    from tusclient.exceptions import TusCommunicationError
except ImportError:  # bioblend without resumable uploads
    class TusCommunicationError(Exception):
        pass

# Failures to reach Galaxy at all, which bioblend does not wrap in its own error.
NETWORK_ERRORS = (requests.exceptions.RequestException, TusCommunicationError)


def pin(galaxy_url):
    """Send https requests for GALAXY_URL's own host and port over http, as GALAXY_URL says."""
    base = urlsplit(galaxy_url)
    # Only with an explicit port: one port cannot serve both, so https there is
    # never right. Without a port, https (443) may be a real second listener.
    if base.scheme != "http" or base.port is None:
        return
    send = requests.Session.send

    def pinned(self, request, **kwargs):
        target = urlsplit(request.url)
        if target.scheme == "https" and target.netloc == base.netloc:
            request.url = urlunsplit(target._replace(scheme="http"))
        return send(self, request, **kwargs)

    requests.Session.send = pinned
