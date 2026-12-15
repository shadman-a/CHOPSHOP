# CHOPSHOP local changes

Based on alexeichhorn/YouTubeKit commit `7618e15c0fe10c8b0aff86b7241cd90cbe447f35` (MIT; see LICENSE).

Adds `YouTube.audioStreams`, which keeps native local extraction but selects an AAC-capable client sequentially, filters the manifest to audio-only AAC before signature processing, and skips progressive video-client fallback. Full `streams` behavior remains available. Audio and full-stream caches are separate. This avoids preparing unused video formats and waiting for unrelated clients when importing songs.

The copied JSONExtractionTests preserve upstream Unicode, escaping, and malformed JSON regression coverage. The package manifest retains the library/resources and this regression test target.
